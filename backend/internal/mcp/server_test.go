package mcp

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func testServer() *Server {
	tools := []Tool{
		{Name: "echo", Description: "says back", Schema: json.RawMessage(`{"type":"object"}`), Run: func(_ context.Context, raw json.RawMessage) ([]Content, error) {
			var a struct {
				Word string `json:"word"`
			}
			if err := DecodeArgs(raw, &a); err != nil {
				return nil, err
			}
			return []Content{Text(a.Word)}, nil
		}},
		{Name: "refuse", Schema: json.RawMessage(`{"type":"object"}`), Run: func(context.Context, json.RawMessage) ([]Content, error) {
			return nil, Failf("nothing here")
		}},
		{Name: "break", Schema: json.RawMessage(`{"type":"object"}`), Run: func(context.Context, json.RawMessage) ([]Content, error) {
			return nil, errors.New("pq: password authentication failed for user secret")
		}},
	}
	return New(Info{Name: "raven", Version: "1", Instructions: "read only"}, tools, []string{"http://allowed.example"})
}

func post(t *testing.T, body string, headers ...string) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(http.MethodPost, "/mcp", strings.NewReader(body))
	for i := 0; i+1 < len(headers); i += 2 {
		req.Header.Set(headers[i], headers[i+1])
	}
	rec := httptest.NewRecorder()
	testServer().ServeHTTP(rec, req)
	return rec
}

// reply decodes a JSON-RPC reply into a loose map.
func reply(t *testing.T, rec *httptest.ResponseRecorder) map[string]any {
	t.Helper()
	var out map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("reply is not JSON: %q", rec.Body.String())
	}
	return out
}

func errCode(out map[string]any) float64 {
	e, _ := out["error"].(map[string]any)
	code, _ := e["code"].(float64)
	return code
}

func TestRequests(t *testing.T) {
	cases := []struct {
		name, body string
		status     int
		code       float64 // JSON-RPC error code, 0 = a result
		contains   string  // in the reply body
	}{
		{"initialize echoes a known version", `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}`, 200, 0, `"protocolVersion":"2025-03-26"`},
		{"initialize offers ours for an unknown version", `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}`, 200, 0, `"protocolVersion":"2025-11-25"`},
		{"initialize names the server", `{"jsonrpc":"2.0","id":"a","method":"initialize"}`, 200, 0, `"name":"raven"`},
		{"ping", `{"jsonrpc":"2.0","id":7,"method":"ping"}`, 200, 0, `"id":7`},
		{"a tool call", `{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"echo","arguments":{"word":"hi"}}}`, 200, 0, `"text":"hi"`},
		{"a tool call without arguments", `{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"echo"}}`, 200, 0, `"isError":false`},
		{"an unknown argument is said", `{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"echo","arguments":{"wrod":"x"}}}`, 200, 0, `unknown field`},
		{"a refusal is a readable tool error", `{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"refuse"}}`, 200, 0, `"isError":true`},
		{"an internal error leaks nothing", `{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"break"}}`, 200, 0, `"text":"internal error"`},
		{"an unknown tool", `{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"delete_note"}}`, 200, codeInvalidParams, ""},
		{"a call without a name", `{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{}}`, 200, codeInvalidParams, ""},
		{"a call with params that are not an object", `{"jsonrpc":"2.0","id":2,"method":"tools/call","params":"x"}`, 200, codeInvalidParams, ""},
		{"an unknown method", `{"jsonrpc":"2.0","id":3,"method":"resources/write"}`, 200, codeMethodNotFound, ""},
		{"not JSON", `{`, 400, codeParse, ""},
		{"empty body", ``, 400, codeParse, ""},
		{"a batch", `[{"jsonrpc":"2.0","id":1,"method":"ping"}]`, 400, codeParse, ""},
		{"the wrong jsonrpc version", `{"jsonrpc":"1.0","id":1,"method":"ping"}`, 400, codeInvalidRequest, ""},
		{"an id that is null", `{"jsonrpc":"2.0","id":null,"method":"ping"}`, 400, codeInvalidRequest, ""},
		{"an id that is an object", `{"jsonrpc":"2.0","id":{"a":1},"method":"ping"}`, 400, codeInvalidRequest, ""},
		{"a request bigger than 64 KB", `{"jsonrpc":"2.0","id":1,"method":"ping","params":{"x":"` + strings.Repeat("a", 70<<10) + `"}}`, 413, codeInvalidRequest, ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			rec := post(t, c.body)
			if rec.Code != c.status {
				t.Fatalf("status %d, want %d: %s", rec.Code, c.status, rec.Body)
			}
			out := reply(t, rec)
			if got := errCode(out); got != c.code {
				t.Fatalf("error code %v, want %v: %s", got, c.code, rec.Body)
			}
			if !strings.Contains(rec.Body.String(), c.contains) {
				t.Fatalf("reply lacks %q: %s", c.contains, rec.Body)
			}
			if ct := rec.Header().Get("Content-Type"); ct != "application/json" {
				t.Fatalf("content type %q", ct)
			}
		})
	}
}

func TestNotificationsAndAnswersGetNoReply(t *testing.T) {
	for _, body := range []string{
		`{"jsonrpc":"2.0","method":"notifications/initialized"}`,
		`{"jsonrpc":"2.0","method":"notifications/whatever","params":{"a":1}}`,
		`{"jsonrpc":"2.0","id":9,"result":{}}`,
	} {
		if rec := post(t, body); rec.Code != http.StatusAccepted || rec.Body.Len() != 0 {
			t.Errorf("%s: %d %q, want 202 and no body", body, rec.Code, rec.Body)
		}
	}
}

func TestEveryToolIsReadOnly(t *testing.T) {
	out := reply(t, post(t, `{"jsonrpc":"2.0","id":1,"method":"tools/list"}`))
	tools := out["result"].(map[string]any)["tools"].([]any)
	if len(tools) != 3 {
		t.Fatalf("tools: %v", tools)
	}
	for _, raw := range tools {
		tool := raw.(map[string]any)
		ann := tool["annotations"].(map[string]any)
		if ann["readOnlyHint"] != true || ann["destructiveHint"] != false {
			t.Errorf("%v is not marked read-only: %v", tool["name"], ann)
		}
		if tool["inputSchema"] == nil {
			t.Errorf("%v has no input schema", tool["name"])
		}
	}
}

func TestOnlyPostAndNoBrowsers(t *testing.T) {
	for _, method := range []string{"GET", "DELETE", "PUT", "PATCH", "OPTIONS", "HEAD"} {
		req := httptest.NewRequest(method, "/mcp", nil)
		rec := httptest.NewRecorder()
		testServer().ServeHTTP(rec, req)
		if rec.Code != http.StatusMethodNotAllowed || rec.Header().Get("Allow") != "POST" {
			t.Errorf("%s: %d allow=%q, want 405 and Allow: POST", method, rec.Code, rec.Header().Get("Allow"))
		}
	}
	ping := `{"jsonrpc":"2.0","id":1,"method":"ping"}`
	// DNS rebinding and cross-site calls: a page always sends its own Origin, even when its name resolves to the tailnet address.
	for _, origin := range []string{"http://evil.example", "https://0x2e82a.tailc92ff8.ts.net:8443", "null", "http://allowed.example.evil.com"} {
		if rec := post(t, ping, "Origin", origin); rec.Code != http.StatusForbidden {
			t.Errorf("Origin %q: %d, want 403", origin, rec.Code)
		}
	}
	if rec := post(t, ping, "Origin", "http://allowed.example"); rec.Code != http.StatusOK {
		t.Errorf("a configured origin: %d, want 200", rec.Code)
	}
	if rec := post(t, ping, "Origin", "http://evil.example", "Content-Type", "text/plain"); rec.Code != http.StatusForbidden {
		t.Errorf("a simple cross-site POST: %d, want 403", rec.Code)
	}
	if rec := post(t, ping, "MCP-Protocol-Version", "1999-01-01"); rec.Code != http.StatusBadRequest {
		t.Errorf("an unknown protocol version header: %d, want 400", rec.Code)
	}
	if rec := post(t, ping, "MCP-Protocol-Version", "2025-06-18"); rec.Code != http.StatusOK {
		t.Errorf("a known protocol version header: %d, want 200", rec.Code)
	}
}
