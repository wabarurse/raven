// Package inkbackfill is the one-time backfill of converted Goodnotes notebooks into the server: it reads ravenink notebook packages (written by the Swift tool
// mobile/ink ravenink-goodnotes-import, with a <name>.backfill.json beside each) and stores them through the inknotes service and its blob keys, so
// the row, its revision and its object keys are exactly what a ravenink device's sync pushes and pulls. It never touches the hnotes or notes tables.
package inkbackfill

import (
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"hash/crc32"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"
)

// Meta is `<name>.backfill.json`: what the package does not say itself (see mobile/ink GoodnotesImport/BackfillMetadata.swift).
type Meta struct {
	Version             int    `json:"version"`
	Source              string `json:"source"`
	GoodnotesDocumentID string `json:"goodnotesDocumentId"`
	NotebookID          string `json:"notebookId"`
	Title               string `json:"title"`
	Package             string `json:"package"`
	PageCount           int    `json:"pageCount"`
	CoverTone           string `json:"coverTone"`
	CreatedAt           string `json:"createdAt"`
	EditedAt            string `json:"editedAt"`
}

// File is one blob of a package: its bytes' SHA-256 (hex) and where it is on disk.
type File struct {
	ID   string // page id (pages only), lower case
	Hash string
	Path string
	Size int64
}

// PageEntry is what the package's manifest says of one page.
type PageEntry struct {
	ID      string
	Strokes int
	Images  int
	// File is the page's file; nil for a page with no ink and no picture (it has none).
	File *File
}

// Package is one converted notebook, read from disk.
type Package struct {
	Meta      Meta
	Dir       string
	Manifest  File
	Pages     []PageEntry
	PageFiles []File
	Assets    []File
	CreatedAt time.Time
	EditedAt  time.Time
	// LeftOut is how many records of the Goodnotes file the converter could not read and left out of the package (their bytes are in
	// `<name>.unknown-records.json` beside it, never uploaded); the run says so for every such notebook.
	LeftOut int
}

var (
	uuidRE = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)
	hashRE = regexp.MustCompile(`^[0-9a-f]{64}$`)
)

// Strokes and Bytes: what a package holds, for the report.
func (p *Package) Strokes() (n int) {
	for _, e := range p.Pages {
		n += e.Strokes
	}
	return
}

func (p *Package) Bytes() int64 {
	total := p.Manifest.Size
	for _, f := range p.PageFiles {
		total += f.Size
	}
	for _, f := range p.Assets {
		total += f.Size
	}
	return total
}

// LoadDir reads every `*.backfill.json` in dir (not recursive) and the package beside it. A directory with none is an error.
func LoadDir(dir string) ([]Package, error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, err
	}
	var out []Package
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".backfill.json") {
			continue
		}
		p, err := LoadPackage(filepath.Join(dir, e.Name()))
		if err != nil {
			return nil, fmt.Errorf("%s: %w", e.Name(), err)
		}
		out = append(out, *p)
	}
	if len(out) == 0 {
		return nil, fmt.Errorf("no *.backfill.json in %s (run ravenink-goodnotes-import first)", dir)
	}
	seen := map[string]string{}
	for _, p := range out {
		if other, dup := seen[p.Meta.NotebookID]; dup {
			return nil, fmt.Errorf("%s and %s are the same notebook %s", other, p.Meta.Package, p.Meta.NotebookID)
		}
		seen[p.Meta.NotebookID] = p.Meta.Package
	}
	return out, nil
}

// LoadPackage reads one notebook: its sidecar, and the package named in it (a directory beside the sidecar).
func LoadPackage(metaPath string) (*Package, error) {
	raw, err := os.ReadFile(metaPath)
	if err != nil {
		return nil, err
	}
	var meta Meta
	if err := json.Unmarshal(raw, &meta); err != nil {
		return nil, fmt.Errorf("bad sidecar: %w", err)
	}
	if meta.Version != 1 {
		return nil, fmt.Errorf("sidecar version %d is not supported (this tool reads 1)", meta.Version)
	}
	if !uuidRE.MatchString(meta.NotebookID) {
		return nil, errors.New("sidecar has no notebook id")
	}
	meta.NotebookID = strings.ToLower(meta.NotebookID)
	if meta.CoverTone != "dark" && meta.CoverTone != "light" {
		return nil, fmt.Errorf("sidecar coverTone %q", meta.CoverTone)
	}
	p := &Package{Meta: meta, Dir: filepath.Join(filepath.Dir(metaPath), filepath.Base(meta.Package))}
	if p.CreatedAt, err = time.Parse(time.RFC3339, meta.CreatedAt); err != nil {
		return nil, fmt.Errorf("sidecar createdAt: %w", err)
	}
	if p.EditedAt, err = time.Parse(time.RFC3339, meta.EditedAt); err != nil {
		return nil, fmt.Errorf("sidecar editedAt: %w", err)
	}
	if filepath.Base(meta.Package) != meta.Package || !strings.HasSuffix(meta.Package, ".inkbook") {
		return nil, fmt.Errorf("sidecar package %q is not a package directory name", meta.Package)
	}

	if p.LeftOut, err = leftOutCount(filepath.Join(filepath.Dir(metaPath), strings.TrimSuffix(meta.Package, ".inkbook")+".unknown-records.json")); err != nil {
		return nil, err
	}

	manifest, err := os.ReadFile(filepath.Join(p.Dir, "manifest.rinkm"))
	if err != nil {
		return nil, fmt.Errorf("package has no manifest: %w", err)
	}
	p.Manifest = File{Hash: sum(manifest), Path: filepath.Join(p.Dir, "manifest.rinkm"), Size: int64(len(manifest))}
	pages, err := ParseManifest(manifest)
	if err != nil {
		return nil, fmt.Errorf("manifest: %w", err)
	}
	if len(pages) != meta.PageCount {
		return nil, fmt.Errorf("sidecar says %d pages, the manifest lists %d", meta.PageCount, len(pages))
	}
	byID := map[string]*PageEntry{}
	for i := range pages {
		byID[pages[i].ID] = &pages[i]
	}

	pageDir := filepath.Join(p.Dir, "pages")
	files, _ := os.ReadDir(pageDir)
	for _, f := range files {
		name := f.Name()
		if f.IsDir() || !strings.HasSuffix(name, ".rinkp") {
			continue
		}
		id := strings.ToLower(strings.TrimSuffix(name, ".rinkp"))
		if !uuidRE.MatchString(id) {
			continue
		}
		data, err := os.ReadFile(filepath.Join(pageDir, name))
		if err != nil {
			return nil, err
		}
		if err := checkChecksum(data, "RINP"); err != nil {
			return nil, fmt.Errorf("page file %s: %w", name, err)
		}
		file := File{ID: id, Hash: sum(data), Path: filepath.Join(pageDir, name), Size: int64(len(data))}
		entry, ok := byID[id]
		if !ok {
			return nil, fmt.Errorf("page file %s is not a page of the manifest", name)
		}
		entry.File = &file
		p.PageFiles = append(p.PageFiles, file)
	}
	sort.Slice(p.PageFiles, func(i, j int) bool { return p.PageFiles[i].ID < p.PageFiles[j].ID })
	for _, e := range pages {
		if (e.Strokes > 0 || e.Images > 0) && e.File == nil {
			return nil, fmt.Errorf("page %s has content in the manifest but no page file", e.ID)
		}
	}
	p.Pages = pages

	assetDir := filepath.Join(p.Dir, "assets")
	assets, _ := os.ReadDir(assetDir)
	for _, f := range assets {
		name := f.Name()
		hash := strings.ToLower(strings.TrimSuffix(name, ".img"))
		if f.IsDir() || !strings.HasSuffix(name, ".img") || !hashRE.MatchString(hash) {
			continue
		}
		data, err := os.ReadFile(filepath.Join(assetDir, name))
		if err != nil {
			return nil, err
		}
		if sum(data) != hash {
			return nil, fmt.Errorf("asset %s does not match its name", name)
		}
		p.Assets = append(p.Assets, File{Hash: hash, Path: filepath.Join(assetDir, name), Size: int64(len(data))})
	}
	sort.Slice(p.Assets, func(i, j int) bool { return p.Assets[i].Hash < p.Assets[j].Hash })
	return p, nil
}

func sum(b []byte) string {
	h := sha256.Sum256(b)
	return hex.EncodeToString(h[:])
}

// checkChecksum verifies a ravenink package file: magic, and the CRC-32 (IEEE) of every byte before the last four.
func checkChecksum(data []byte, magic string) error {
	if len(data) < 16 || string(data[:4]) != magic {
		return fmt.Errorf("not a %s file", magic)
	}
	if version := binary.LittleEndian.Uint16(data[4:6]); version < 2 || version > 5 {
		return fmt.Errorf("format version %d is not supported", version)
	}
	if crc32.ChecksumIEEE(data[:len(data)-4]) != binary.LittleEndian.Uint32(data[len(data)-4:]) {
		return errors.New("checksum mismatch")
	}
	return nil
}

// ParseManifest reads the page list of a ravenink manifest (version 4 or 5; see mobile/ink InkCore/NotebookPackage.swift):
//
//	"RINM" u16 version u16 flags u32 pageCount u64 nextStrokeID  string newPageTemplate
//	pageCount x ( u32 strokeCount u32 imageCount u32 length header[length] )   u32 CRC-32
//
// The header's first 16 bytes are the page's UUID.
func ParseManifest(data []byte) ([]PageEntry, error) {
	if err := checkChecksum(data, "RINM"); err != nil {
		return nil, err
	}
	if version := binary.LittleEndian.Uint16(data[4:6]); version < 4 {
		return nil, fmt.Errorf("manifest version %d is older than this tool reads (4)", version)
	}
	body := data[:len(data)-4]
	count := int(binary.LittleEndian.Uint32(body[8:12]))
	p := 20
	n, w := binary.Uvarint(body[p:])
	if w <= 0 || p+w+int(n) > len(body) {
		return nil, errors.New("truncated at the new-page template")
	}
	p += w + int(n)
	var out []PageEntry
	for i := 0; i < count; i++ {
		if p+12 > len(body) {
			return nil, errors.New("truncated page entry")
		}
		strokes := int(binary.LittleEndian.Uint32(body[p:]))
		images := int(binary.LittleEndian.Uint32(body[p+4:]))
		length := int(binary.LittleEndian.Uint32(body[p+8:]))
		p += 12
		if length < 16 || p+length > len(body) {
			return nil, errors.New("truncated page header")
		}
		out = append(out, PageEntry{ID: uuidString(body[p : p+16]), Strokes: strokes, Images: images})
		p += length
	}
	if p != len(body) {
		return nil, errors.New("bytes after the last page entry")
	}
	return out, nil
}

func uuidString(b []byte) string {
	h := hex.EncodeToString(b)
	return h[0:8] + "-" + h[8:12] + "-" + h[12:16] + "-" + h[16:20] + "-" + h[20:32]
}

// leftOutCount reads the converter's unknown-records sidecar (absent when nothing was left out) and returns how many records it holds.
func leftOutCount(path string) (int, error) {
	raw, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return 0, nil
	}
	if err != nil {
		return 0, err
	}
	var side struct {
		Entries []json.RawMessage `json:"entries"`
	}
	if err := json.Unmarshal(raw, &side); err != nil {
		return 0, fmt.Errorf("%s: %w", filepath.Base(path), err)
	}
	return len(side.Entries), nil
}
