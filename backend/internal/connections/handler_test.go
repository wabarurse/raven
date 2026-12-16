package connections

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/raven/internal/shared"
)

// fakeService lets the handler tests drive the routes without Linear/DB.
type fakeService struct {
	// WAB-217
	linearErr     error
	gotAPIKey     string
	gotIdentifier string
	gotWorkspace  string
}

func (f *fakeService) List(context.Context) ([]Connection, error)     { return nil, nil }
func (f *fakeService) Delete(context.Context, string) (string, error) { return "", nil }
func (f *fakeService) ConnectLinear(_ context.Context, apiKey string) (Connection, error) {
	f.gotAPIKey = apiKey
	if f.linearErr != nil {
		return Connection{}, f.linearErr
	}
	ws := "wabarurse"
	name := "richard@example.com"
	return Connection{ID: "lin-1", Application: "linear", Scopes: []string{"read"}, DisplayName: &name, Workspace: &ws}, nil
}
func (f *fakeService) LookupLinearIssue(_ context.Context, identifier, workspace string) (LinearIssue, error) {
	f.gotIdentifier, f.gotWorkspace = identifier, workspace
	if f.linearErr != nil {
		return LinearIssue{}, f.linearErr
	}
	return LinearIssue{Identifier: identifier, Title: "linear", URL: "https://linear.app/" + workspace + "/issue/" + identifier + "/linear", State: "Todo", Workspace: workspace}, nil
}

func newRouter(svc Service) http.Handler {
	r := chi.NewRouter()
	r.Route("/api", func(r chi.Router) { NewHandler(svc).RegisterRoutes(r) })
	return r
}

// WAB-217: Linear accounts are added with a personal API key posted as JSON.
func TestConnectLinearPostsAPIKey(t *testing.T) {
	svc := &fakeService{}
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/api/connections/linear", strings.NewReader(`{"apiKey":"lin_api_abc"}`))
	req.Header.Set("Content-Type", "application/json")
	newRouter(svc).ServeHTTP(rec, req)

	if rec.Code != http.StatusCreated {
		t.Fatalf("status = %d, want 201: %s", rec.Code, rec.Body.String())
	}
	if svc.gotAPIKey != "lin_api_abc" {
		t.Errorf("service got apiKey %q", svc.gotAPIKey)
	}
	body := rec.Body.String()
	for _, want := range []string{`"application":"linear"`, `"workspace":"wabarurse"`, `"displayName":"richard@example.com"`} {
		if !strings.Contains(body, want) {
			t.Errorf("response lacks %s: %s", want, body)
		}
	}
	if strings.Contains(body, "lin_api_abc") {
		t.Errorf("the API key must never be echoed back: %s", body)
	}
}

func TestConnectLinearRejectsMissingKey(t *testing.T) {
	for _, payload := range []string{``, `{}`, `{"apiKey":""}`, `not json`} {
		svc := &fakeService{}
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodPost, "/api/connections/linear", strings.NewReader(payload))
		newRouter(svc).ServeHTTP(rec, req)
		if rec.Code != http.StatusBadRequest {
			t.Errorf("payload %q: status = %d, want 400", payload, rec.Code)
		}
		if svc.gotAPIKey != "" {
			t.Errorf("payload %q: service must not be called", payload)
		}
	}
}

func TestLookupLinearIssueRoute(t *testing.T) {
	svc := &fakeService{}
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/api/connections/linear/issues/WAB-217?workspace=wabarurse", nil)
	newRouter(svc).ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d: %s", rec.Code, rec.Body.String())
	}
	if svc.gotIdentifier != "WAB-217" || svc.gotWorkspace != "wabarurse" {
		t.Errorf("service got identifier=%q workspace=%q", svc.gotIdentifier, svc.gotWorkspace)
	}
	body := rec.Body.String()
	for _, want := range []string{`"identifier":"WAB-217"`, `"title":"linear"`, `"url":"https://linear.app/wabarurse/issue/WAB-217/linear"`, `"state":"Todo"`} {
		if !strings.Contains(body, want) {
			t.Errorf("response lacks %s: %s", want, body)
		}
	}

	// Service errors keep their status (404 when no account can see the issue).
	svc = &fakeService{linearErr: shared.NotFound("issue not found")}
	rec = httptest.NewRecorder()
	newRouter(svc).ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/connections/linear/issues/NOPE-1", nil))
	if rec.Code != http.StatusNotFound {
		t.Errorf("status = %d, want 404", rec.Code)
	}
}
