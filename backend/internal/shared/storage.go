package shared

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"time"

	"github.com/aws/aws-sdk-go-v2/aws"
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

// Object is one key in a listing.
type Object struct {
	Key      string
	Size     int64
	Modified time.Time
}

// ListObjects returns every object whose key starts with prefix (all pages of the listing).
func (s *Storage) ListObjects(ctx context.Context, prefix string) ([]Object, error) {
	var out []Object
	pages := s3.NewListObjectsV2Paginator(s.client, &s3.ListObjectsV2Input{Bucket: aws.String(s.bucket), Prefix: aws.String(prefix)})
	for pages.HasMorePages() {
		page, err := pages.NextPage(ctx)
		if err != nil {
			return nil, fmt.Errorf("list objects %q: %w", prefix, err)
		}
		for _, o := range page.Contents {
			obj := Object{Key: aws.ToString(o.Key), Size: aws.ToInt64(o.Size)}
			if o.LastModified != nil {
				obj.Modified = *o.LastModified
			}
			out = append(out, obj)
		}
	}
	return out, nil
}

// DeleteObject removes one object; a key that is not there is not an error.
func (s *Storage) DeleteObject(ctx context.Context, key string) error {
	if _, err := s.client.DeleteObject(ctx, &s3.DeleteObjectInput{Bucket: aws.String(s.bucket), Key: aws.String(key)}); err != nil {
		return fmt.Errorf("delete object %q: %w", key, err)
	}
	return nil
}

// Client returns the underlying S3 client for direct use in feature packages.
func (s *Storage) Client() *s3.Client { return s.client }

// Bucket returns the configured bucket name.
func (s *Storage) Bucket() string { return s.bucket }
