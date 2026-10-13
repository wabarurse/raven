package files

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
)

type videoService struct{ Service }

func (videoService) ContentBytes(context.Context, string) ([]byte, string, error) {
	return []byte("0123456789"), "video/mp4", nil
}
func TestVideoByteRanges(t *testing.T) {
	h := NewHandler(videoService{})
	for _, tc := range []struct {
		name, rangeHeader, body, contentRange string
		status                                int
	}{
		{"full", "", "0123456789", "", http.StatusOK},
		{"probe", "bytes=0-1", "01", "bytes 0-1/10", http.StatusPartialContent},
		{"seek", "bytes=7-", "789", "bytes 7-9/10", http.StatusPartialContent},
	} {
		t.Run(tc.name, func(t *testing.T) {
			req := httptest.NewRequest("GET", "/files/clip/content", nil)
			if tc.rangeHeader != "" {
				req.Header.Set("Range", tc.rangeHeader)
			}
			res := httptest.NewRecorder()
			if err := h.serveContent(res, req); err != nil {
				t.Fatal(err)
			}
			if res.Code != tc.status || res.Body.String() != tc.body || res.Header().Get("Content-Range") != tc.contentRange {
				t.Fatalf("unexpected response: %d %v %q", res.Code, res.Header(), res.Body.String())
			}
			if res.Header().Get("Content-Type") != "video/mp4" || res.Header().Get("Accept-Ranges") != "bytes" {
				t.Fatal(res.Header())
			}
		})
	}
}
