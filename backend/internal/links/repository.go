package links

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/twozero2/internal/shared"
)

// Repository defines the data access contract for links.
type Repository interface {
	ListAll(ctx context.Context) ([]Link, error)
	ListForEntity(ctx context.Context, entityType, entityID string) ([]Link, error)
	Create(ctx context.Context, params CreateParams) (Link, error)
	Delete(ctx context.Context, id string) (string, error)
}

// Link is the raw DB row.
type Link struct {
	ID          string
	EntityAType string
	EntityAID   string
	EntityBType string
	EntityBID   string
	CreatedAt   time.Time
}

type pgRepository struct {
	pool *pgxpool.Pool
}

func NewRepository(pool *pgxpool.Pool) Repository {
	return &pgRepository{pool: pool}
}

const linkColumns = "id, entity_a_type, entity_a_id, entity_b_type, entity_b_id, created_at"

func scanLink(row pgx.Row) (Link, error) {
	var l Link
	err := row.Scan(&l.ID, &l.EntityAType, &l.EntityAID, &l.EntityBType, &l.EntityBID, &l.CreatedAt)
	return l, err
}

// normalizePair orders a (type, id) pair so that the lexicographically
// smaller tuple is always side A — this mirrors the links_ordered_pair
// CHECK constraint and is what makes (A,B) and (B,A) collide as the same row.
func normalizePair(aType, aID, bType, bID string) (string, string, string, string) {
	if aType > bType || (aType == bType && aID > bID) {
		return bType, bID, aType, aID
	}
	return aType, aID, bType, bID
}

func (r *pgRepository) ListAll(ctx context.Context) ([]Link, error) {
	rows, err := r.pool.Query(ctx, `SELECT `+linkColumns+` FROM links ORDER BY created_at DESC`)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()
	return collectLinks(rows)
}

func (r *pgRepository) ListForEntity(ctx context.Context, entityType, entityID string) ([]Link, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT `+linkColumns+` FROM links
		WHERE (entity_a_type=$1 AND entity_a_id=$2) OR (entity_b_type=$1 AND entity_b_id=$2)
		ORDER BY created_at DESC
	`, entityType, entityID)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()
	return collectLinks(rows)
}

func collectLinks(rows pgx.Rows) ([]Link, error) {
	var list []Link
	for rows.Next() {
		l, err := scanLink(rows)
		if err != nil {
			return nil, shared.DBError(err)
		}
		list = append(list, l)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	if list == nil {
		list = []Link{}
	}
	return list, nil
}

func (r *pgRepository) Create(ctx context.Context, params CreateParams) (Link, error) {
	aType, aID, bType, bID := normalizePair(params.EntityAType, params.EntityAID, params.EntityBType, params.EntityBID)

	l, err := scanLink(r.pool.QueryRow(ctx, `
		INSERT INTO links (entity_a_type, entity_a_id, entity_b_type, entity_b_id)
		VALUES ($1, $2, $3, $4)
		RETURNING `+linkColumns,
		aType, aID, bType, bID,
	))
	if err != nil {
		return Link{}, shared.DBError(err)
	}
	return l, nil
}

func (r *pgRepository) Delete(ctx context.Context, id string) (string, error) {
	var deletedID string
	err := r.pool.QueryRow(ctx, `DELETE FROM links WHERE id=$1 RETURNING id`, id).Scan(&deletedID)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return "", shared.NotFound(fmt.Sprintf("link %s not found", id))
		}
		return "", shared.DBError(err)
	}
	return deletedID, nil
}
