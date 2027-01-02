package reader

import (
	"bytes"
	"encoding/base64"
	"image"
	_ "image/png" // registers the decoder DecodeConfig needs
	"sort"

	"github.com/wabarurse/raven/internal/inknotes"
)

// What an agent may be sent: a picture at most 2000 px a side and 5 MB as base64.
const (
	maxSide      = inknotes.PreviewMaxSide
	maxBase64    = 5 << 20
	maxTotalB64  = 10 << 20 // all pictures of one read_pages reply
	pagesPerRead = 4
)

// Picture states of a page.
type state int

const (
	stateNone    state = iota // no picture uploaded yet
	stateCurrent              // drawn from the page's current ink
	stateOlder                // drawn from an earlier version of the page: the ink has changed since
)

// pageView is a page of a notebook and the picture the reader can show for it.
type pageView struct {
	Number int // 1-based
	Page   inknotes.PageRef
	State  state
	Hash   string // the hash of the page file the picture was drawn from (current: Page.Hash)
}

// views pairs every page with its best picture: the one of its current hash, else the newest of an earlier one.
func views(pages []inknotes.PageRef, previews []inknotes.Preview) []pageView {
	byPage := map[string][]inknotes.Preview{}
	for _, p := range previews {
		byPage[p.PageID] = append(byPage[p.PageID], p)
	}
	out := make([]pageView, len(pages))
	for i, pg := range pages {
		v := pageView{Number: i + 1, Page: pg}
		found := byPage[pg.ID]
		sort.Slice(found, func(a, b int) bool { return found[a].Modified.After(found[b].Modified) })
		for _, p := range found {
			if p.Hash == pg.Hash {
				v.State, v.Hash = stateCurrent, p.Hash
				break
			}
		}
		if v.State == stateNone && len(found) > 0 {
			v.State, v.Hash = stateOlder, found[0].Hash
		}
		out[i] = v
	}
	return out
}

func (v pageView) describe() string {
	switch v.State {
	case stateCurrent:
		return "picture matches the page's current ink"
	case stateOlder:
		return "picture is OLDER than the page's ink: the page was changed after it was drawn, so it may differ now"
	}
	return "no picture yet: ravenink has not uploaded one for this page (open the notebook in ravenink and let it sync)"
}

// sendable says whether a picture is within what may be sent to an agent.
func sendable(data []byte) bool {
	if base64.StdEncoding.EncodedLen(len(data)) > maxBase64 {
		return false
	}
	cfg, format, err := image.DecodeConfig(bytes.NewReader(data))
	return err == nil && format == "png" && cfg.Width <= maxSide && cfg.Height <= maxSide
}
