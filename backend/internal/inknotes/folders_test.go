package inknotes

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"time"
)

func fid(n int) string { return fmt.Sprintf("f0f0f0f0-0000-4000-8000-%012d", n) }
func nid(n int) string { return fmt.Sprintf("a0a0a0a0-0000-4000-8000-%012d", n) }

func ptr(s string) *string { return &s }

func TestPlace(t *testing.T) {
	live := func(id string, above *string) Link { return Link{ID: id, Live: true, Above: above} }
	dead := func(id string, above *string) Link { return Link{ID: id, Above: above} }
	long := make([]Link, maxFolderDepth)
	for i := range long {
		long[i] = live(fid(i), ptr(fid(i+1)))
	}
	cases := []struct {
		name    string
		chain   []Link
		self    string
		want    Placement
		wantErr bool
	}{
		{"the top", nil, fid(1), Placement{}, false},
		{"a live parent", []Link{live("p", nil)}, fid(1), Placement{Parent: ptr("p"), Depth: 1}, false},
		{"depth counts the folders down to the parent", []Link{live("c", ptr("b")), live("b", ptr("a")), live("a", nil)}, fid(1), Placement{Parent: ptr("c"), Depth: 3}, false},
		{"a deleted parent goes to the folder above it", []Link{dead("c", ptr("b")), live("b", ptr("a")), live("a", nil)}, fid(1), Placement{Parent: ptr("b"), Depth: 2}, false},
		{"everything above is deleted: the top", []Link{dead("c", ptr("b")), dead("b", nil)}, fid(1), Placement{}, false},
		{"into itself", []Link{live(fid(1), nil)}, fid(1), Placement{}, true},
		{"into its own subfolder", []Link{live("c", ptr(fid(1))), live(fid(1), nil)}, fid(1), Placement{}, true},
		{"a notebook has no self", []Link{live("c", ptr(fid(1))), live(fid(1), nil)}, "", Placement{Parent: ptr("c"), Depth: 2}, false},
		{"a chain cut at the cap with more above", long, fid(999), Placement{}, true},
	}
	for _, c := range cases {
		got, err := Place(c.chain, c.self)
		if (err != nil) != c.wantErr {
			t.Errorf("%s: err %v", c.name, err)
			continue
		}
		if err == nil && (got.Depth != c.want.Depth || (got.Parent == nil) != (c.want.Parent == nil) || (got.Parent != nil && *got.Parent != *c.want.Parent)) {
			t.Errorf("%s: got %+v want %+v", c.name, got, c.want)
		}
	}
}

func TestValidateFolder(t *testing.T) {
	good := func() Folder { return Folder{ID: strings.ToUpper(fid(1)), Name: "  Math 117  ", EditedAt: t0} }
	f := good()
	if err := ValidateFolder(&f); err != nil || f.ID != fid(1) || f.Name != "Math 117" || !f.CreatedAt.Equal(t0) {
		t.Fatalf("a good folder is cleaned: %+v %v", f, err)
	}
	bad := map[string]func(*Folder){
		"id":              func(f *Folder) { f.ID = "../x" },
		"parent":          func(f *Folder) { f.ParentID = ptr("nope") },
		"own parent":      func(f *Folder) { f.ParentID = ptr(f.ID) },
		"empty name":      func(f *Folder) { f.Name = "   " },
		"long name":       func(f *Folder) { f.Name = strings.Repeat("é", 201) },
		"control char":    func(f *Folder) { f.Name = "a\nb" },
		"no edit clock":   func(f *Folder) { f.EditedAt = time.Time{} },
		"deleted no time": func(f *Folder) { f.Deleted = true; f.EditedAt = time.Time{} },
	}
	for name, mutate := range bad {
		f := good()
		mutate(&f)
		if err := ValidateFolder(&f); err == nil {
			t.Errorf("%s: must be refused", name)
		}
	}
	long := Folder{ID: fid(1), Name: strings.Repeat("é", 200), EditedAt: t0}
	if err := ValidateFolder(&long); err != nil {
		t.Errorf("200 characters (more than 200 bytes) is allowed: %v", err)
	}
	del := Folder{ID: fid(1), Deleted: true, EditedAt: t0}
	if err := ValidateFolder(&del); err != nil {
		t.Errorf("a delete carries no name: %v", err)
	}
}

func TestSuffixedNameStaysWithinTheLimit(t *testing.T) {
	got := suffixedName(strings.Repeat("x", 200), 12)
	if len([]rune(got)) != 200 || !strings.HasSuffix(got, " 12") {
		t.Fatalf("%q", got)
	}
	if suffixedName("Math ", 2) != "Math 2" {
		t.Fatal("trailing space is dropped before the suffix")
	}
}

func TestFolderRefIsThreeStates(t *testing.T) {
	var absent, null, set Notebook
	if err := json.Unmarshal([]byte(`{"id":"x"}`), &absent); err != nil || absent.FolderID.Set {
		t.Fatalf("absent: %+v %v", absent.FolderID, err)
	}
	if err := json.Unmarshal([]byte(`{"id":"x","folderId":null}`), &null); err != nil || !null.FolderID.Set || null.FolderID.ID != nil {
		t.Fatalf("null: %+v %v", null.FolderID, err)
	}
	if err := json.Unmarshal([]byte(`{"id":"x","folderId":"`+fid(1)+`"}`), &set); err != nil || !set.FolderID.Set || set.FolderID.ID == nil || *set.FolderID.ID != fid(1) {
		t.Fatalf("set: %+v %v", set.FolderID, err)
	}
	if err := json.Unmarshal([]byte(`{"id":"x","folderId":5}`), &set); err == nil {
		t.Fatal("a number is not a folder id")
	}
	out, _ := json.Marshal(Notebook{ID: "x"})
	if !strings.Contains(string(out), `"folderId":null`) {
		t.Fatalf("a pulled notebook always says where it is: %s", out)
	}
}

// What the build before folders sees: it decodes with its own struct (no folder fields) and sends pushes without them. These types are that
// build's wire types, copied from before this change.
type legacyNotebook struct {
	ID           string    `json:"id"`
	Title        string    `json:"title"`
	Bookmarked   bool      `json:"bookmarked"`
	PageCount    int       `json:"pageCount"`
	CoverTone    string    `json:"coverTone"`
	HasCover     bool      `json:"hasCover"`
	ManifestHash string    `json:"manifestHash"`
	Pages        []PageRef `json:"pages"`
	Assets       []string  `json:"assets"`
	CreatedAt    time.Time `json:"createdAt"`
	EditedAt     time.Time `json:"editedAt"`
	Revision     int64     `json:"revision"`
	BaseRevision int64     `json:"baseRevision,omitempty"`
	Deleted      bool      `json:"deleted"`
}

type legacyPull struct {
	Notebooks  []legacyNotebook `json:"notebooks"`
	Deleted    []Tombstone      `json:"deleted"`
	Revision   int64            `json:"revision"`
	ServerTime time.Time        `json:"serverTime"`
}

func TestAnOlderClientStillReadsThePullAndItsPushHasNoFolderFields(t *testing.T) {
	svc := NewService(newMemoryRepo())
	ctx := t.Context()
	if _, err := svc.Push(ctx, PushRequest{
		Folders:   []Folder{{ID: fid(1), Name: "Math", EditedAt: t0}},
		Notebooks: []Notebook{{ID: nid(1), Title: "n", PageCount: 1, CoverTone: "dark", EditedAt: t0, FolderID: FolderRef{Set: true, ID: ptr(fid(1))}}},
	}); err != nil {
		t.Fatal(err)
	}
	pull, _ := svc.Pull(ctx, 0)
	wire, _ := json.Marshal(map[string]any{"data": pull})
	var old struct {
		Data legacyPull `json:"data"`
	}
	if err := json.Unmarshal(wire, &old); err != nil || len(old.Data.Notebooks) != 1 || old.Data.Notebooks[0].Title != "n" || old.Data.Revision != pull.Revision {
		t.Fatalf("an older build decodes the pull: %+v %v", old, err)
	}
	var push PushRequest
	oldPush := `{"clientTime":"2026-12-01T10:00:00Z","notebooks":[{"id":"` + nid(1) + `","title":"renamed on an old build","pageCount":1,"coverTone":"dark","createdAt":"2026-12-01T10:00:00Z","editedAt":"2026-12-01T11:00:00Z","baseRevision":` + fmt.Sprint(pull.Notebooks[0].Revision) + `}]}`
	if err := json.Unmarshal([]byte(oldPush), &push); err != nil || push.Notebooks[0].FolderID.Set || len(push.Folders) != 0 {
		t.Fatalf("an older build's push has no folder fields: %+v %v", push, err)
	}
}

func TestFoldersOverHTTP(t *testing.T) {
	srv, _ := server(t)
	body := `{"clientTime":"2026-12-01T10:00:00Z","folders":[{"id":"` + fid(1) + `","parentId":null,"name":"Math","createdAt":"2026-12-01T10:00:00Z","editedAt":"2026-12-01T10:00:00Z"}],` +
		`"notebooks":[{"id":"` + nid(1) + `","title":"n","pageCount":1,"coverTone":"dark","createdAt":"2026-12-01T10:00:00Z","editedAt":"2026-12-01T10:00:00Z","folderId":"` + fid(1) + `"}]}`
	resp, out := do(t, srv, "POST", "/api/inknotes/sync/push", []byte(body))
	if resp.StatusCode != 200 || !strings.Contains(string(out), `"folderResults":[{"id":"`+fid(1)+`","status":"applied"`) {
		t.Fatalf("push: %d %s", resp.StatusCode, out)
	}
	resp, out = do(t, srv, "GET", "/api/inknotes/sync/pull?since=0", nil)
	if resp.StatusCode != 200 || !strings.Contains(string(out), `"folders":[{"id":"`+fid(1)+`","parentId":null,"name":"Math"`) || !strings.Contains(string(out), `"deletedFolders":[]`) {
		t.Fatalf("pull: %d %s", resp.StatusCode, out)
	}
	if resp, _ := do(t, srv, "POST", "/api/inknotes/sync/push", []byte(`{"folders":[{"id":"nope","name":"x","editedAt":"2026-12-01T10:00:00Z"}]}`)); resp.StatusCode != 400 && resp.StatusCode != 422 {
		t.Fatalf("a bad folder id is a client error, got %d", resp.StatusCode)
	}
}
