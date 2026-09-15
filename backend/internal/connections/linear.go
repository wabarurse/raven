package connections

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/wabarurse/twozero2/internal/shared"
)

// WAB-217 — Linear accounts.
//
// A Linear account is connected with a personal API key (Settings → Linear).
// The key is checked against Linear's GraphQL API, which also tells us who the
// key belongs to (viewer) and which workspace it opens (organization.urlKey —
// the `linear.app/<workspace>/…` segment of every issue URL). Several accounts
// may be connected, one row per workspace + user; the key is stored encrypted
// in `access_token` exactly like the Google OAuth tokens.

// linearAPIURL is Linear's single GraphQL endpoint.
const linearAPIURL = "https://api.linear.app/graphql"

// linearScopes is what a personal API key grants us, recorded for the UI.
var linearScopes = []string{"read"}

// LinearIssue is what a note needs to render a pasted issue link nicely.
type LinearIssue struct {
	Identifier string `json:"identifier"`
	Title      string `json:"title"`
	URL        string `json:"url"`
	State      string `json:"state"`
	Workspace  string `json:"workspace"`
}

type linearClient struct {
	endpoint string
	http     *http.Client
}

func newLinearClient() *linearClient {
	return &linearClient{endpoint: linearAPIURL, http: &http.Client{Timeout: 15 * time.Second}}
}

type linearGraphQLError struct {
	Message    string `json:"message"`
	Extensions struct {
		Code string `json:"code"`
		Type string `json:"type"`
	} `json:"extensions"`
}

// errLinearUnauthorized is returned when Linear rejects the API key itself.
type errLinearUnauthorized struct{ msg string }

func (e errLinearUnauthorized) Error() string { return e.msg }

// errLinearGraphQL is a GraphQL-level error from Linear (e.g. an issue this
// account cannot see) as opposed to a transport failure.
type errLinearGraphQL struct{ code, msg string }

func (e errLinearGraphQL) Error() string { return "linear: " + e.msg }

// query posts a GraphQL document with a personal API key (Linear takes it raw
// in Authorization, no "Bearer") and decodes `data` into out. GraphQL-level
// errors become Go errors; authentication ones are errLinearUnauthorized.
func (c *linearClient) query(ctx context.Context, apiKey, document string, variables map[string]any, out any) error {
	payload, err := json.Marshal(map[string]any{"query": document, "variables": variables})
	if err != nil {
		return fmt.Errorf("connections.linear: encode query: %w", err)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.endpoint, bytes.NewReader(payload))
	if err != nil {
		return fmt.Errorf("connections.linear: build request: %w", err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", apiKey)
	resp, err := c.http.Do(req)
	if err != nil {
		return fmt.Errorf("connections.linear: %w", err)
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return fmt.Errorf("connections.linear: read response: %w", err)
	}
	if resp.StatusCode == http.StatusUnauthorized || resp.StatusCode == http.StatusForbidden {
		return errLinearUnauthorized{"Linear rejected the API key"}
	}
	var envelope struct {
		Data   json.RawMessage      `json:"data"`
		Errors []linearGraphQLError `json:"errors"`
	}
	if err := json.Unmarshal(body, &envelope); err != nil {
		return fmt.Errorf("connections.linear: unexpected response (HTTP %d): %.200s", resp.StatusCode, body)
	}
	if len(envelope.Errors) > 0 {
		first := envelope.Errors[0]
		if first.Extensions.Code == "AUTHENTICATION_ERROR" || strings.Contains(first.Extensions.Type, "authentication") {
			return errLinearUnauthorized{"Linear rejected the API key"}
		}
		return errLinearGraphQL{code: first.Extensions.Code, msg: first.Message}
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("connections.linear: HTTP %d: %.200s", resp.StatusCode, body)
	}
	if out != nil && len(envelope.Data) > 0 {
		if err := json.Unmarshal(envelope.Data, out); err != nil {
			return fmt.Errorf("connections.linear: decode data: %w", err)
		}
	}
	return nil
}

const linearViewerQuery = `{ viewer { id name email } organization { name urlKey } }`

const linearIssueQuery = `query Issue($id: String!) { issue(id: $id) { identifier title url state { name } } }`

func (s *service) ConnectLinear(ctx context.Context, apiKey string) (Connection, error) {
	apiKey = strings.TrimSpace(apiKey)
	if apiKey == "" {
		return Connection{}, shared.Validation("apiKey is required")
	}

	var who struct {
		Viewer struct {
			ID    string `json:"id"`
			Name  string `json:"name"`
			Email string `json:"email"`
		} `json:"viewer"`
		Organization struct {
			Name   string `json:"name"`
			URLKey string `json:"urlKey"`
		} `json:"organization"`
	}
	if err := s.linear.query(ctx, apiKey, linearViewerQuery, nil, &who); err != nil {
		if errors.As(err, new(errLinearUnauthorized)) {
			return Connection{}, shared.Validation("Linear rejected this API key — create a personal API key under Linear › Settings › Security & access and paste it here")
		}
		return Connection{}, fmt.Errorf("connections.ConnectLinear: %w", err)
	}
	if who.Viewer.ID == "" || who.Organization.URLKey == "" {
		return Connection{}, shared.Validation("Linear did not identify this API key's account")
	}

	enc, err := s.encryptToken(apiKey)
	if err != nil {
		return Connection{}, err
	}
	var displayName *string
	switch {
	case who.Viewer.Email != "":
		displayName = &who.Viewer.Email
	case who.Viewer.Name != "":
		displayName = &who.Viewer.Name
	}
	row, err := s.repo.UpsertLinear(ctx, UpsertLinearParams{
		Workspace:      who.Organization.URLKey,
		AccountID:      who.Viewer.ID,
		DisplayName:    displayName,
		AccessTokenEnc: enc,
	})
	if err != nil {
		return Connection{}, err
	}
	return toDTO(row), nil
}

// LookupLinearIssue resolves "WAB-217" through the connected Linear accounts:
// the account for `workspace` (from the pasted URL) first, then every other
// one, so a link to any connected workspace resolves.
func (s *service) LookupLinearIssue(ctx context.Context, identifier, workspace string) (LinearIssue, error) {
	identifier = strings.ToUpper(strings.TrimSpace(identifier))
	if identifier == "" {
		return LinearIssue{}, shared.Validation("identifier is required")
	}
	rows, err := s.repo.List(ctx)
	if err != nil {
		return LinearIssue{}, err
	}
	var ordered []ConnectionRow
	for _, row := range rows {
		if row.Application == "linear" && row.Workspace != nil && *row.Workspace == workspace {
			ordered = append(ordered, row)
		}
	}
	for _, row := range rows {
		if row.Application == "linear" && (row.Workspace == nil || *row.Workspace != workspace) {
			ordered = append(ordered, row)
		}
	}
	if len(ordered) == 0 {
		return LinearIssue{}, shared.NotFound("no Linear account connected")
	}

	var lastErr error
	for _, row := range ordered {
		apiKey, err := s.decryptToken(row.AccessTokenEnc)
		if err != nil {
			lastErr = err
			continue
		}
		var data struct {
			Issue *struct {
				Identifier string `json:"identifier"`
				Title      string `json:"title"`
				URL        string `json:"url"`
				State      struct {
					Name string `json:"name"`
				} `json:"state"`
			} `json:"issue"`
		}
		if err := s.linear.query(ctx, apiKey, linearIssueQuery, map[string]any{"id": identifier}, &data); err != nil {
			lastErr = err
			continue
		}
		if data.Issue == nil {
			continue
		}
		ws := ""
		if row.Workspace != nil {
			ws = *row.Workspace
		}
		return LinearIssue{
			Identifier: data.Issue.Identifier,
			Title:      data.Issue.Title,
			URL:        data.Issue.URL,
			State:      data.Issue.State.Name,
			Workspace:  ws,
		}, nil
	}
	// A GraphQL "not found" / revoked key from every account is a 404; a
	// transport failure is not (the issue may well exist).
	if lastErr != nil && !errors.As(lastErr, new(errLinearGraphQL)) && !errors.As(lastErr, new(errLinearUnauthorized)) {
		return LinearIssue{}, fmt.Errorf("connections.LookupLinearIssue: %w", lastErr)
	}
	return LinearIssue{}, shared.NotFound(fmt.Sprintf("issue %s not found in any connected Linear account", identifier))
}

func (s *service) decryptToken(enc *string) (string, error) {
	if enc == nil || *enc == "" {
		return "", fmt.Errorf("connections.decryptToken: connection has no stored key")
	}
	raw, err := base64.StdEncoding.DecodeString(*enc)
	if err != nil {
		return "", fmt.Errorf("connections.decryptToken: %w", err)
	}
	plain, err := s.cipher.Decrypt(raw)
	if err != nil {
		return "", fmt.Errorf("connections.decryptToken: %w", err)
	}
	return string(plain), nil
}
