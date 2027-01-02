package reader

import "github.com/wabarurse/raven/internal/inknotes"

const (
	pagesPerRead = 4
	maxTotalB64  = 10 << 20 // all pictures of one read_pages reply, as base64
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

// views pairs every page with the picture that shows it best.
func views(pages []inknotes.PageRef, stored []inknotes.Preview) []pageView {
	best := inknotes.Best(pages, stored)
	out := make([]pageView, len(pages))
	for i, pg := range pages {
		out[i] = pageView{Number: i + 1, Page: pg}
		if pv, ok := best[pg.ID]; ok {
			out[i].State, out[i].Hash = stateOlder, pv.Hash
			if pv.Hash == pg.Hash {
				out[i].State = stateCurrent
			}
		}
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
