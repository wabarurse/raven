// Package mcp is a small read-only Model Context Protocol server over stateless streamable HTTP: one POST, one JSON reply.
//
// It is hand-written instead of the official Go SDK (decision in docs/mcp.md): the part of the protocol a read-only tool server needs is five
// methods (initialize, notifications/initialized, ping, tools/list, tools/call) in about 250 lines and no new module, where the SDK brings its
// own session, schema and auth machinery and a dependency tree for the same five methods.
//
// It has no login, no key and no OAuth, and it must stay that way: who may reach it is the tailnet ACL in front of the private door. It is
// mounted on that door only (internal/server). Two things guard it from a web page instead of from the network: a request carrying an Origin
// header is refused (DNS rebinding: a page on another site that resolves its name to the tailnet address still sends its own Origin; a
// command-line or agent client sends none), and it sets no CORS headers.
package mcp

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"slices"
	"strings"
	"time"
)

// Protocol versions the server speaks; the first is the newest. A client's version is echoed when it is one of these.
var versions = []string{"2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"}

const (
	maxRequestBytes = 64 << 10
	callTimeout     = 25 * time.Second
)

// JSON-RPC error codes.
const (
	codeParse          = -32700
	codeInvalidRequest = -32600
	codeMethodNotFound = -32601
	codeInvalidParams  = -32602
	codeInternal       = -32603
)

// Info names the server to its clients.
type Info struct {
	Name, Version, Instructions string
}

// Content is one block of a tool result: text, or an image as base64.
type Content struct {
	Type     string `json:"type"`
	Text     string `json:"text,omitempty"`
	Data     string `json:"data,omitempty"`
	MimeType string `json:"mimeType,omitempty"`
}

func Text(s string) Content { return Content{Type: "text", Text: s} }

func Image(base64png string) Content {
	return Content{Type: "image", Data: base64png, MimeType: "image/png"}
}

// UserError is a tool's refusal an agent should read and act on (a bad argument, a missing item). Any other error a tool returns is logged and
// reported as "internal error".
type UserError string

func (e UserError) Error() string { return string(e) }

func Failf(format string, args ...any) error { return UserError(fmt.Sprintf(format, args...)) }

// Tool is one tool. Every tool of this server is read-only, so the annotations say so for all of them and a Tool cannot ask for anything else.
type Tool struct {
	Name        string
	Description string
	// Schema is the JSON schema of the arguments (an object).
	Schema json.RawMessage
	Run    func(ctx context.Context, args json.RawMessage) ([]Content, error)
}

// DecodeArgs reads a tool's arguments strictly: an unknown name is an error the agent can read, not a silently ignored typo.
func DecodeArgs(raw json.RawMessage, into any) error {
	if len(raw) == 0 || string(raw) == "null" {
		raw = json.RawMessage("{}")
	}
	dec := json.NewDecoder(strings.NewReader(string(raw)))
	dec.DisallowUnknownFields()
	if err := dec.Decode(into); err != nil {
		return Failf("bad arguments: %s", err.Error())
	}
	return nil
}

// Server serves the tools at one URL.
type Server struct {
	info    Info
	tools   []Tool
	byName  map[string]Tool
	origins []string
}

// New builds a server. allowedOrigins are the Origin values a browser-based client may send (normally none).
func New(info Info, tools []Tool, allowedOrigins []string) *Server {
	s := &Server{info: info, tools: tools, byName: map[string]Tool{}, origins: allowedOrigins}
	for _, t := range tools {
		s.byName[t.Name] = t
	}
	return s
}

type message struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method,omitempty"`
	Params  json.RawMessage `json:"params,omitempty"`
	Result  json.RawMessage `json:"result,omitempty"`
	Error   json.RawMessage `json:"error,omitempty"`
}

type rpcError struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if origin := r.Header.Get("Origin"); origin != "" && !slices.Contains(s.origins, origin) {
		http.Error(w, "origin not allowed", http.StatusForbidden)
		return
	}
	if r.Method != http.MethodPost {
		// No server-initiated stream (GET) and no sessions to end (DELETE).
		w.Header().Set("Allow", http.MethodPost)
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	if v := r.Header.Get("MCP-Protocol-Version"); v != "" && !slices.Contains(versions, v) {
		writeError(w, http.StatusBadRequest, nil, codeInvalidRequest, "unsupported MCP-Protocol-Version "+v)
		return
	}
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxRequestBytes))
	if err != nil {
		writeError(w, http.StatusRequestEntityTooLarge, nil, codeInvalidRequest, "request is larger than 64 KB")
		return
	}
	var msg message
	if err := json.Unmarshal(body, &msg); err != nil {
		// A batch (a JSON array) lands here too: the current protocol has none.
		writeError(w, http.StatusBadRequest, nil, codeParse, "the body is not one JSON-RPC message")
		return
	}
	if msg.JSONRPC != "2.0" {
		writeError(w, http.StatusBadRequest, nil, codeInvalidRequest, `"jsonrpc" must be "2.0"`)
		return
	}
	if msg.Method == "" || len(msg.ID) == 0 {
		// A notification (no id), or a client's answer to a request: nothing to reply, and this server never asks.
		w.WriteHeader(http.StatusAccepted)
		return
	}
	if !validID(msg.ID) {
		writeError(w, http.StatusBadRequest, nil, codeInvalidRequest, "id must be a string or a number")
		return
	}
	result, rpcErr := s.dispatch(r.Context(), r, msg)
	if rpcErr != nil {
		writeError(w, http.StatusOK, msg.ID, rpcErr.Code, rpcErr.Message)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"jsonrpc": "2.0", "id": msg.ID, "result": result})
}

func validID(raw json.RawMessage) bool {
	var v any
	if json.Unmarshal(raw, &v) != nil {
		return false
	}
	switch v.(type) {
	case string, float64:
		return true
	}
	return false
}

func (s *Server) dispatch(ctx context.Context, r *http.Request, msg message) (any, *rpcError) {
	switch msg.Method {
	case "initialize":
		var p struct {
			ProtocolVersion string `json:"protocolVersion"`
		}
		_ = json.Unmarshal(msg.Params, &p)
		version := versions[0]
		if slices.Contains(versions, p.ProtocolVersion) {
			version = p.ProtocolVersion
		}
		return map[string]any{
			"protocolVersion": version,
			"capabilities":    map[string]any{"tools": map[string]any{"listChanged": false}},
			"serverInfo":      map[string]any{"name": s.info.Name, "version": s.info.Version},
			"instructions":    s.info.Instructions,
		}, nil
	case "ping":
		return map[string]any{}, nil
	case "tools/list":
		list := make([]map[string]any, 0, len(s.tools))
		for _, t := range s.tools {
			list = append(list, map[string]any{
				"name":        t.Name,
				"description": t.Description,
				"inputSchema": t.Schema,
				"annotations": map[string]any{"readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false},
			})
		}
		return map[string]any{"tools": list}, nil
	case "tools/call":
		return s.call(ctx, msg.Params)
	}
	return nil, &rpcError{codeMethodNotFound, "method not found: " + msg.Method}
}

func (s *Server) call(ctx context.Context, params json.RawMessage) (any, *rpcError) {
	var p struct {
		Name      string          `json:"name"`
		Arguments json.RawMessage `json:"arguments"`
	}
	if err := json.Unmarshal(params, &p); err != nil || p.Name == "" {
		return nil, &rpcError{codeInvalidParams, "tools/call needs a name and arguments"}
	}
	tool, ok := s.byName[p.Name]
	if !ok {
		return nil, &rpcError{codeInvalidParams, "unknown tool: " + p.Name}
	}
	ctx, cancel := context.WithTimeout(ctx, callTimeout)
	defer cancel()
	content, err := tool.Run(ctx, p.Arguments)
	if err != nil {
		var user UserError
		text := "internal error"
		if errors.As(err, &user) {
			text = user.Error()
		} else {
			slog.Error("mcp tool failed", "tool", p.Name, "err", err)
		}
		return map[string]any{"content": []Content{Text(text)}, "isError": true}, nil
	}
	return map[string]any{"content": content, "isError": false}, nil
}

func writeError(w http.ResponseWriter, status int, id json.RawMessage, code int, message string) {
	if len(id) == 0 {
		id = json.RawMessage("null")
	}
	writeJSON(w, status, map[string]any{"jsonrpc": "2.0", "id": id, "error": rpcError{code, message}})
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	if err := json.NewEncoder(w).Encode(v); err != nil {
		slog.Warn("mcp reply not written", "err", err)
	}
}
