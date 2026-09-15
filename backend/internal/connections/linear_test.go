package connections

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"

	"github.com/wabarurse/twozero2/internal/shared"
)

// WAB-217: Linear accounts connect with a personal API key. The key is
// validated against Linear's GraphQL API, stored encrypted, and several
// accounts (one per workspace + user) can coexist; reconnecting the same
// account replaces its key. Issue lookups pick the account for the issue's
// workspace and fall back to the others.

// memRepo is an in-memory Repository that mimics the partial unique index on
// (workspace, account_id) WHERE application = 'linear'.
type memRepo struct {
	rows []ConnectionRow
	seq  int
}

func (m *memRepo) List(context.Context) ([]ConnectionRow, error) {
	out := make([]ConnectionRow, len(m.rows))
	copy(out, m.rows)
	return out, nil
}

func (m *memRepo) Delete(_ context.Context, id string) (string, error) {
	for i, r := range m.rows {
		if r.ID == id {
			m.rows = append(m.rows[:i], m.rows[i+1:]...)
			return id, nil
		}
	}
	return "", shared.NotFound("connection " + id + " not found")
}

func (m *memRepo) UpsertGoogle(context.Context, UpsertGoogleParams) (ConnectionRow, error) {
	return ConnectionRow{}, errors.New("not used")
}

func (m *memRepo) UpsertLinear(_ context.Context, p UpsertLinearParams) (ConnectionRow, error) {
	for i, r := range m.rows {
		if r.Application == "linear" && r.Workspace != nil && *r.Workspace == p.Workspace && r.AccountID != nil && *r.AccountID == p.AccountID {
			m.rows[i].DisplayName = p.DisplayName
			m.rows[i].AccessTokenEnc = &p.AccessTokenEnc
			return m.rows[i], nil
		}
	}
	m.seq++
	ws, acc, tok := p.Workspace, p.AccountID, p.AccessTokenEnc
	row := ConnectionRow{
		ID:             "linear-" + strconv.Itoa(m.seq),
		Application:    "linear",
		Scopes:         []string{"read"},
		DisplayName:    p.DisplayName,
		AccessTokenEnc: &tok,
		Workspace:      &ws,
		AccountID:      &acc,
	}
	m.rows = append(m.rows, row)
	return row, nil
}

// fakeLinear is a stand-in for api.linear.app/graphql: accounts maps an API key
// to the viewer/organization it returns, issues maps "<workspace>/<identifier>"
// to a title. Unknown keys get Linear's 401 shape.
type fakeLinear struct {
	accounts map[string]linearAccount
	issues   map[string]string
	requests []linearRequest
}

type linearAccount struct{ id, name, email, org, urlKey string }

type linearRequest struct {
	auth  string
	query string
	vars  map[string]any
}

func (f *fakeLinear) handler() http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			Query     string         `json:"query"`
			Variables map[string]any `json:"variables"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		f.requests = append(f.requests, linearRequest{auth: r.Header.Get("Authorization"), query: body.Query, vars: body.Variables})
		acct, ok := f.accounts[r.Header.Get("Authorization")]
		w.Header().Set("Content-Type", "application/json")
		if !ok {
			w.WriteHeader(http.StatusUnauthorized)
			_, _ = w.Write([]byte(`{"errors":[{"message":"Authentication required, not authenticated","extensions":{"code":"AUTHENTICATION_ERROR","type":"authentication error"}}]}`))
			return
		}
		switch {
		case strings.Contains(body.Query, "viewer"):
			_ = json.NewEncoder(w).Encode(map[string]any{"data": map[string]any{
				"viewer":       map[string]any{"id": acct.id, "name": acct.name, "email": acct.email},
				"organization": map[string]any{"name": acct.org, "urlKey": acct.urlKey},
			}})
		case strings.Contains(body.Query, "issue("):
			id, _ := body.Variables["id"].(string)
			title, found := f.issues[acct.urlKey+"/"+id]
			if !found {
				_, _ = w.Write([]byte(`{"errors":[{"message":"Entity not found: Issue - Could not find referenced Issue.","extensions":{"code":"INVALID_INPUT"}}]}`))
				return
			}
			_ = json.NewEncoder(w).Encode(map[string]any{"data": map[string]any{
				"issue": map[string]any{
					"identifier": id, "title": title,
					"url":   "https://linear.app/" + acct.urlKey + "/issue/" + id + "/slug",
					"state": map[string]any{"name": "In Progress"},
				},
			}})
		default:
			w.WriteHeader(http.StatusBadRequest)
		}
	}
}

func newLinearService(t *testing.T, fake *fakeLinear) (*service, *memRepo, *shared.Cipher) {
	t.Helper()
	srv := httptest.NewServer(fake.handler())
	t.Cleanup(srv.Close)
	key := []byte("0123456789abcdef0123456789abcdef")
	cipher, err := shared.NewCipher(key)
	if err != nil {
		t.Fatal(err)
	}
	repo := &memRepo{}
	svc := NewService(repo, cipher, &shared.Config{EncryptionKey: key}).(*service)
	svc.linear = &linearClient{endpoint: srv.URL, http: srv.Client()}
	return svc, repo, cipher
}

func TestConnectLinearStoresEncryptedKeyAndAccount(t *testing.T) {
	fake := &fakeLinear{accounts: map[string]linearAccount{
		"lin_api_one": {id: "user-1", name: "Richard", email: "richard@example.com", org: "Phoebe", urlKey: "wabarurse"},
	}}
	svc, repo, cipher := newLinearService(t, fake)

	conn, err := svc.ConnectLinear(context.Background(), "  lin_api_one \n")
	if err != nil {
		t.Fatalf("ConnectLinear: %v", err)
	}
	if conn.Application != "linear" {
		t.Errorf("application = %q, want linear", conn.Application)
	}
	if conn.DisplayName == nil || *conn.DisplayName != "richard@example.com" {
		t.Errorf("displayName = %v, want the account e-mail", conn.DisplayName)
	}
	if conn.Workspace == nil || *conn.Workspace != "wabarurse" {
		t.Errorf("workspace = %v, want wabarurse", conn.Workspace)
	}
	if len(fake.requests) != 1 || fake.requests[0].auth != "lin_api_one" {
		t.Fatalf("Linear must be called once with the trimmed key as Authorization, got %+v", fake.requests)
	}
	if len(repo.rows) != 1 {
		t.Fatalf("rows = %d, want 1", len(repo.rows))
	}
	row := repo.rows[0]
	if row.AccountID == nil || *row.AccountID != "user-1" {
		t.Errorf("account_id = %v, want user-1", row.AccountID)
	}
	if row.AccessTokenEnc == nil || strings.Contains(*row.AccessTokenEnc, "lin_api_one") {
		t.Fatalf("the API key must be stored encrypted, got %v", row.AccessTokenEnc)
	}
	raw, err := base64.StdEncoding.DecodeString(*row.AccessTokenEnc)
	if err != nil {
		t.Fatal(err)
	}
	plain, err := cipher.Decrypt(raw)
	if err != nil || string(plain) != "lin_api_one" {
		t.Errorf("decrypted key = %q (%v), want lin_api_one", plain, err)
	}
}

func TestConnectLinearAllowsMultipleAccountsAndReplacesTheSameOne(t *testing.T) {
	fake := &fakeLinear{accounts: map[string]linearAccount{
		"lin_api_one":     {id: "user-1", email: "richard@example.com", urlKey: "wabarurse"},
		"lin_api_two":     {id: "user-2", email: "richard@client.com", urlKey: "client-co"},
		"lin_api_one_new": {id: "user-1", email: "richard@example.com", urlKey: "wabarurse"},
	}}
	svc, repo, _ := newLinearService(t, fake)
	ctx := context.Background()

	for _, key := range []string{"lin_api_one", "lin_api_two"} {
		if _, err := svc.ConnectLinear(ctx, key); err != nil {
			t.Fatalf("ConnectLinear(%s): %v", key, err)
		}
	}
	if len(repo.rows) != 2 {
		t.Fatalf("two different accounts must yield two rows, got %d", len(repo.rows))
	}

	// A fresh key for an already-connected account replaces it (no third row).
	if _, err := svc.ConnectLinear(ctx, "lin_api_one_new"); err != nil {
		t.Fatalf("reconnect: %v", err)
	}
	if len(repo.rows) != 2 {
		t.Fatalf("reconnecting the same account must not add a row, got %d", len(repo.rows))
	}

	list, err := svc.List(ctx)
	if err != nil {
		t.Fatal(err)
	}
	var workspaces []string
	for _, c := range list {
		if c.Workspace != nil {
			workspaces = append(workspaces, *c.Workspace)
		}
	}
	if strings.Join(workspaces, ",") != "wabarurse,client-co" {
		t.Errorf("workspaces = %v", workspaces)
	}
}

func TestConnectLinearRejectsBadKeys(t *testing.T) {
	fake := &fakeLinear{accounts: map[string]linearAccount{}}
	svc, repo, _ := newLinearService(t, fake)

	for _, key := range []string{"", "   ", "lin_api_wrong"} {
		_, err := svc.ConnectLinear(context.Background(), key)
		var appErr *shared.AppError
		if !errors.As(err, &appErr) || appErr.Status != http.StatusBadRequest {
			t.Errorf("ConnectLinear(%q) err = %v, want a 400 validation error", key, err)
		}
	}
	if len(repo.rows) != 0 {
		t.Errorf("no row may be stored for a rejected key, got %d", len(repo.rows))
	}
	if len(fake.requests) != 1 {
		t.Errorf("blank keys must be rejected before calling Linear; requests = %d", len(fake.requests))
	}
}

func TestLookupLinearIssuePrefersTheIssuesWorkspace(t *testing.T) {
	fake := &fakeLinear{
		accounts: map[string]linearAccount{
			"lin_api_one": {id: "user-1", email: "a@example.com", urlKey: "wabarurse"},
			"lin_api_two": {id: "user-2", email: "b@example.com", urlKey: "client-co"},
		},
		issues: map[string]string{
			"wabarurse/WAB-217": "linear",
			"client-co/CL-9":    "Client issue",
		},
	}
	svc, _, _ := newLinearService(t, fake)
	ctx := context.Background()
	for _, key := range []string{"lin_api_one", "lin_api_two"} {
		if _, err := svc.ConnectLinear(ctx, key); err != nil {
			t.Fatal(err)
		}
	}
	fake.requests = nil

	issue, err := svc.LookupLinearIssue(ctx, "CL-9", "client-co")
	if err != nil {
		t.Fatalf("lookup: %v", err)
	}
	if issue.Title != "Client issue" || issue.Identifier != "CL-9" || issue.Workspace != "client-co" || issue.State != "In Progress" {
		t.Errorf("issue = %+v", issue)
	}
	if issue.URL != "https://linear.app/client-co/issue/CL-9/slug" {
		t.Errorf("url = %q", issue.URL)
	}
	if len(fake.requests) != 1 || fake.requests[0].auth != "lin_api_two" {
		t.Errorf("the workspace's own account must be asked first and only: %+v", fake.requests)
	}

	// Unknown workspace hint (or none): every account is tried in turn.
	fake.requests = nil
	issue, err = svc.LookupLinearIssue(ctx, "wab-217", "")
	if err != nil {
		t.Fatalf("lookup without workspace: %v", err)
	}
	if issue.Title != "linear" || issue.Identifier != "WAB-217" {
		t.Errorf("issue = %+v", issue)
	}
	if len(fake.requests) < 1 || fake.requests[0].vars["id"] != "WAB-217" {
		t.Errorf("identifier must be upper-cased for Linear: %+v", fake.requests)
	}

	// Not found anywhere → 404, after asking every account.
	fake.requests = nil
	_, err = svc.LookupLinearIssue(ctx, "NOPE-1", "wabarurse")
	var appErr *shared.AppError
	if !errors.As(err, &appErr) || appErr.Status != http.StatusNotFound {
		t.Errorf("err = %v, want 404", err)
	}
	if len(fake.requests) != 2 {
		t.Errorf("both accounts must be tried, got %d requests", len(fake.requests))
	}
}

func TestLookupLinearIssueWithoutAccounts(t *testing.T) {
	fake := &fakeLinear{accounts: map[string]linearAccount{}}
	svc, _, _ := newLinearService(t, fake)
	_, err := svc.LookupLinearIssue(context.Background(), "WAB-217", "wabarurse")
	var appErr *shared.AppError
	if !errors.As(err, &appErr) || appErr.Status != http.StatusNotFound {
		t.Errorf("err = %v, want 404 when no Linear account is connected", err)
	}
	if _, err := svc.LookupLinearIssue(context.Background(), "", ""); err == nil {
		t.Error("a blank identifier must be rejected")
	}
}
