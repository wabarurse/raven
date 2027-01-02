package reader

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/inknotes"
)

// PgLibrary is the Library over the notes and ink_notebooks tables.
type PgLibrary struct{ pool *pgxpool.Pool }

func NewPgLibrary(pool *pgxpool.Pool) *PgLibrary { return &PgLibrary{pool: pool} }

// read runs fn in a READ ONLY transaction: PostgreSQL itself refuses any write made through it.
func (l *PgLibrary) read(ctx context.Context, fn func(pgx.Tx) error) error {
	tx, err := l.pool.BeginTx(ctx, pgx.TxOptions{AccessMode: pgx.ReadOnly})
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	return fn(tx)
}

// escapeLike makes a query a literal inside LIKE: the user's % and _ are not wildcards.
func escapeLike(s string) string {
	return strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`).Replace(s)
}

const (
	noteSelect     = `SELECT 'note' AS kind, id::text, title, updated_at AS at, 0 AS pages, %s AS rank FROM notes WHERE deleted_at IS NULL%s`
	notebookSelect = `SELECT 'notebook' AS kind, id::text, title, edited_at AS at, page_count AS pages, %s AS rank FROM ink_notebooks WHERE deleted_at IS NULL%s`
	titleMatch     = ` AND lower(title) LIKE '%' || lower($1) || '%' ESCAPE '\'`
	titleRank      = `CASE WHEN lower(title) = lower($2) THEN 0 WHEN lower(title) LIKE lower($1) || '%' ESCAPE '\' THEN 1 ELSE 2 END`
)

func (l *PgLibrary) entries(ctx context.Context, kinds []Kind, limit int, query *string) ([]Entry, error) {
	rank, where := "0", ""
	var args []any
	if query != nil {
		rank, where = titleRank, titleMatch
		args = []any{escapeLike(*query), *query}
	}
	var parts []string
	for _, k := range kinds {
		switch k {
		case KindNote:
			parts = append(parts, fmt.Sprintf(noteSelect, rank, where))
		case KindNotebook:
			parts = append(parts, fmt.Sprintf(notebookSelect, rank, where))
		}
	}
	args = append(args, limit)
	sql := `SELECT kind, id, title, at, pages FROM (` + strings.Join(parts, ` UNION ALL `) + `) AS hits ORDER BY rank, at DESC, id LIMIT $` + strconv.Itoa(len(args))
	var out []Entry
	err := l.read(ctx, func(tx pgx.Tx) error {
		rows, err := tx.Query(ctx, sql, args...)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var e Entry
			var kind string
			if err := rows.Scan(&kind, &e.ID, &e.Title, &e.Edited, &e.Pages); err != nil {
				return err
			}
			e.Kind = Kind(kind)
			out = append(out, e)
		}
		return rows.Err()
	})
	return out, err
}

func (l *PgLibrary) Search(ctx context.Context, query string, kinds []Kind, limit int) ([]Entry, error) {
	return l.entries(ctx, kinds, limit, &query)
}

func (l *PgLibrary) Recent(ctx context.Context, kinds []Kind, limit int) ([]Entry, error) {
	return l.entries(ctx, kinds, limit, nil)
}

func (l *PgLibrary) Note(ctx context.Context, id string) (Note, error) {
	var n Note
	err := l.read(ctx, func(tx pgx.Tx) error {
		return tx.QueryRow(ctx, `SELECT id::text, title, content, updated_at FROM notes WHERE id = $1 AND deleted_at IS NULL`, id).
			Scan(&n.ID, &n.Title, &n.Content, &n.Edited)
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return Note{}, ErrNotFound
	}
	return n, err
}

func (l *PgLibrary) Notebook(ctx context.Context, id string) (Notebook, error) {
	var nb Notebook
	err := l.read(ctx, func(tx pgx.Tx) error {
		var pages []byte
		if err := tx.QueryRow(ctx, `SELECT id::text, title, edited_at, pages FROM ink_notebooks WHERE id = $1 AND deleted_at IS NULL`, id).
			Scan(&nb.ID, &nb.Title, &nb.Edited, &pages); err != nil {
			return err
		}
		return json.Unmarshal(pages, &nb.Pages)
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return Notebook{}, ErrNotFound
	}
	if nb.Pages == nil {
		nb.Pages = []inknotes.PageRef{}
	}
	return nb, err
}
