package connections

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/go-chi/chi/v5"
)

// fakeService lets the handler tests drive the callback without OAuth/DB.
type fakeService struct {
	callbackErr error
	gotCode     string
	gotState    string
}

func (f *fakeService) List(context.Context) ([]Connection, error)     { return nil, nil }
func (f *fakeService) Delete(context.Context, string) (string, error) { return "", nil }
func (f *fakeService) GoogleAuthURL(context.Context) (string, error)  { return "", nil }
func (f *fakeService) HandleGoogleCallback(_ context.Context, code, state string) error {
	f.gotCode, f.gotState = code, state
	return f.callbackErr
}

func newRouter(svc Service) http.Handler {
	r := chi.NewRouter()
	r.Route("/api", func(r chi.Router) { NewHandler(svc).RegisterRoutes(r) })
	return r
}

// WAB-179: the success page must try to hand the user back to the desktop app
// via the twozero:// scheme and keep the "close this tab" text as the fallback.
func TestGoogleCallbackSuccessRedirectsToApp(t *testing.T) {
	svc := &fakeService{}
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/api/connections/google/callback?code=c0de&state=st4te", nil)
	newRouter(svc).ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200", rec.Code)
	}
	if ct := rec.Header().Get("Content-Type"); !strings.HasPrefix(ct, "text/html") {
		t.Fatalf("content-type = %q, want text/html", ct)
	}
	if svc.gotCode != "c0de" || svc.gotState != "st4te" {
		t.Fatalf("service got code=%q state=%q", svc.gotCode, svc.gotState)
	}
	body := rec.Body.String()
	if !strings.Contains(body, "location.replace('twozero://connected/google')") {
		t.Errorf("success page does not redirect to the app:\n%s", body)
	}
	if !strings.Contains(body, "You can close this tab and return to TwoZero.") {
		t.Errorf("success page lost its fallback text:\n%s", body)
	}
}

func TestGoogleCallbackFailureDoesNotRedirect(t *testing.T) {
	svc := &fakeService{callbackErr: errors.New("boom")}
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/api/connections/google/callback?code=x&state=y", nil)
	newRouter(svc).ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200", rec.Code)
	}
	body := rec.Body.String()
	if strings.Contains(body, "twozero://") {
		t.Errorf("failure page must not redirect to the app:\n%s", body)
	}
	if !strings.Contains(body, "Connection failed") {
		t.Errorf("failure page lost its text:\n%s", body)
	}
}
