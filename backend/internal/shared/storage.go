package shared

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"time"

	"github.com/aws/aws-sdk-go-v2/aws"
	awshttp "github.com/aws/aws-sdk-go-v2/aws/transport/http"
	awsconfig "github.com/aws/aws-sdk-go-v2/config"
	"github.com/aws/aws-sdk-go-v2/credentials"
	"github.com/aws/aws-sdk-go-v2/service/s3"
)

// Storage wraps the S3-compatible MinIO client.
type Storage struct {
	client         *s3.Client
	presignClient  *s3.Client // configured with the public endpoint so presigned URLs are browser-reachable
	bucket         string
	publicEndpoint string // base URL for unsigned public object URLs
}

// NewStorage creates an S3 client pointed at a MinIO endpoint.
// publicEndpoint is the base URL embedded in object URLs returned to clients
// (e.g. https://s3.example.com); it may differ from the internal endpoint used
// by the Go binary inside Docker.
func NewStorage(endpoint, publicEndpoint, accessKey, secretKey, bucket string) *Storage {
	cfg, _ := awsconfig.LoadDefaultConfig(context.Background(),
		awsconfig.WithRegion("us-east-1"),
		awsconfig.WithCredentialsProvider(
			credentials.NewStaticCredentialsProvider(accessKey, secretKey, ""),
		),
	)

	client := s3.NewFromConfig(cfg, func(o *s3.Options) {
		o.BaseEndpoint = aws.String(endpoint)
		o.UsePathStyle = true
	})

	// Presigned URLs embed the host they're signed against, so they must be
	// signed against the publicly reachable endpoint — otherwise the browser
	// following our 302 redirect would hit the internal Docker host.
	presignClient := s3.NewFromConfig(cfg, func(o *s3.Options) {
		o.BaseEndpoint = aws.String(publicEndpoint)
		o.UsePathStyle = true
	})

	return &Storage{
		client:         client,
		presignClient:  presignClient,
		bucket:         bucket,
		publicEndpoint: publicEndpoint,
	}
}

// EnsureBucket creates the bucket if it does not already exist.
func (s *Storage) EnsureBucket(ctx context.Context) error {
	_, err := s.client.HeadBucket(ctx, &s3.HeadBucketInput{
		Bucket: aws.String(s.bucket),
	})
	if err == nil {
		return nil
	}

	_, err = s.client.CreateBucket(ctx, &s3.CreateBucketInput{
		Bucket: aws.String(s.bucket),
	})
	if err != nil {
		return fmt.Errorf("create bucket %q: %w", s.bucket, err)
	}
	return nil
}

// PublicURL returns a direct unsigned URL for the given object key.
// Requires the bucket to have a public-read policy — no expiry, no signing.
func (s *Storage) PublicURL(key string) string {
	return fmt.Sprintf("%s/%s/%s", s.publicEndpoint, s.bucket, key)
}

// PutObject uploads data to MinIO under the given key with the specified content type.
// Every key this codebase writes is content-addressed by a freshly generated id and
// is never overwritten with different content, so it's safe to mark objects as
// long-lived immutable for any future CDN/edge layer in front of MinIO.
func (s *Storage) PutObject(ctx context.Context, key string, data []byte, contentType string) error {
	_, err := s.client.PutObject(ctx, &s3.PutObjectInput{
		Bucket:       aws.String(s.bucket),
		Key:          aws.String(key),
		Body:         bytes.NewReader(data),
		ContentType:  aws.String(contentType),
		CacheControl: aws.String("public, max-age=31536000, immutable"),
	})
	if err != nil {
		return fmt.Errorf("put object %q: %w", key, err)
	}
	return nil
}

// PresignedURL generates a short-lived (15 min) presigned GET URL for the given
// object key. Used by file proxy redirect endpoints so the bucket doesn't need
// to be publicly readable.
func (s *Storage) PresignedURL(ctx context.Context, key string) (string, error) {
	pc := s3.NewPresignClient(s.presignClient)
	req, err := pc.PresignGetObject(ctx, &s3.GetObjectInput{
		Bucket: aws.String(s.bucket),
		Key:    aws.String(key),
	}, s3.WithPresignExpires(15*time.Minute))
	if err != nil {
		return "", fmt.Errorf("presign %q: %w", key, err)
	}
	return req.URL, nil
}

// GetObject fetches an object from MinIO and returns its raw bytes and content-type.
// Use this when the caller must stream the content to an HTTP client rather than
// redirecting to a presigned URL (e.g. when MinIO is not publicly reachable).
func (s *Storage) GetObject(ctx context.Context, key string) ([]byte, string, error) {
	out, err := s.client.GetObject(ctx, &s3.GetObjectInput{
		Bucket: aws.String(s.bucket),
		Key:    aws.String(key),
	})
	if err != nil {
		return nil, "", fmt.Errorf("get object %q: %w", key, err)
	}
	defer out.Body.Close()
	data, err := io.ReadAll(out.Body)
	if err != nil {
		return nil, "", fmt.Errorf("read object body %q: %w", key, err)
	}
	ct := "application/octet-stream"
	if out.ContentType != nil && *out.ContentType != "" {
		ct = *out.ContentType
	}
	return data, ct, nil
}

// CopyObject copies src to dst server-side. S3 replaces dst as a whole, so a
// concurrent reader sees either the old object or the new one, never a mix.
// Used by the staged blob commit (E2E re-key, internal/blobstage).
func (s *Storage) CopyObject(ctx context.Context, src, dst string) error {
	_, err := s.client.CopyObject(ctx, &s3.CopyObjectInput{
		Bucket:     aws.String(s.bucket),
		Key:        aws.String(dst),
		CopySource: aws.String(s.bucket + "/" + src),
	})
	if err != nil {
		return fmt.Errorf("copy object %q -> %q: %w", src, dst, err)
	}
	return nil
}

// DeleteObject removes an object. Deleting a missing key succeeds (S3 semantics).
func (s *Storage) DeleteObject(ctx context.Context, key string) error {
	_, err := s.client.DeleteObject(ctx, &s3.DeleteObjectInput{
		Bucket: aws.String(s.bucket),
		Key:    aws.String(key),
	})
	if err != nil {
		return fmt.Errorf("delete object %q: %w", key, err)
	}
	return nil
}

// ObjectETag returns an object's ETag (HEAD; exists=false on 404). For
// single-part uploads and server-side copies MinIO's ETag is the MD5 of the
// content, so equal ETags mean equal bytes.
func (s *Storage) ObjectETag(ctx context.Context, key string) (string, bool, error) {
	out, err := s.client.HeadObject(ctx, &s3.HeadObjectInput{
		Bucket: aws.String(s.bucket),
		Key:    aws.String(key),
	})
	if err == nil {
		return aws.ToString(out.ETag), true, nil
	}
	var respErr *awshttp.ResponseError
	if errors.As(err, &respErr) && respErr.HTTPStatusCode() == http.StatusNotFound {
		return "", false, nil
	}
	return "", false, fmt.Errorf("head object %q: %w", key, err)
}

// ObjectInfo is one listed object.
type ObjectInfo struct {
	Key          string
	LastModified time.Time
}

// ListObjects lists every object under prefix (all pages).
func (s *Storage) ListObjects(ctx context.Context, prefix string) ([]ObjectInfo, error) {
	var out []ObjectInfo
	p := s3.NewListObjectsV2Paginator(s.client, &s3.ListObjectsV2Input{
		Bucket: aws.String(s.bucket),
		Prefix: aws.String(prefix),
	})
	for p.HasMorePages() {
		page, err := p.NextPage(ctx)
		if err != nil {
			return nil, fmt.Errorf("list objects %q: %w", prefix, err)
		}
		for _, o := range page.Contents {
			out = append(out, ObjectInfo{Key: aws.ToString(o.Key), LastModified: aws.ToTime(o.LastModified)})
		}
	}
	return out, nil
}

// Client returns the underlying S3 client for direct use in feature packages.
func (s *Storage) Client() *s3.Client { return s.client }

// Bucket returns the configured bucket name.
func (s *Storage) Bucket() string { return s.bucket }
