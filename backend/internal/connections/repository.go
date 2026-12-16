package connections

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/shared"
)

// ConnectionRow is the raw DB row. AccessTokenEnc holds the base64-encoded
// AES-256-GCM ciphertext of the Linear API key — never decrypted or exposed
// outside the service layer.
type ConnectionRow struct {
	ID             string
	Application    string
	Scopes         []string
	DisplayName    *string
	AccessTokenEnc *string
	// WAB-217: Linear only — workspace URL key + Linear user id (unique pair).
	Workspace *string
	AccountID *string
	CreatedAt time.Time
	UpdatedAt time.Time
}

// UpsertLinearParams holds validated inputs for a Linear account upsert
// (WAB-217). AccessTokenEnc is the encrypted personal API key.
type UpsertLinearParams struct {
	Workspace      string
	AccountID      string
	DisplayName    *string
	AccessTokenEnc string
}

// Repository defines the data access contract for connections.
type Repository interface {
	List(ctx context.Context) ([]ConnectionRow, error)
	Delete(ctx context.Context, id string) (string, error)
	UpsertLinear(ctx context.Context, params UpsertLinearParams) (ConnectionRow, error)
}

type pgRepository struct {
	pool *pgxpool.Pool
}

func NewRepository(pool *pgxpool.Pool) Repository {
	return &pgRepository{pool: pool}
}

const connectionColumns = "id, application, scopes, display_name, access_token, workspace, account_id, created_at, updated_at"

func scanConnectionRow(row pgx.Row) (ConnectionRow, error) {
	var c ConnectionRow
	err := row.Scan(
		&c.ID, &c.Application, &c.Scopes, &c.DisplayName,
		&c.AccessTokenEnc,
		&c.Workspace, &c.AccountID,
		&c.CreatedAt, &c.UpdatedAt,
	)
	return c, err
}

func (r *pgRepository) List(ctx context.Context) ([]ConnectionRow, error) {
	rows, err := r.pool.Query(ctx, `SELECT `+connectionColumns+` FROM connections ORDER BY created_at DESC`)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()

	var list []ConnectionRow
	for rows.Next() {
		c, err := scanConnectionRow(rows)
		if err != nil {
			return nil, shared.DBError(err)
		}
		list = append(list, c)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	if list == nil {
		list = []ConnectionRow{}
	}
	return list, nil
}

func (r *pgRepository) Delete(ctx context.Context, id string) (string, error) {
	var deletedID string
	err := r.pool.QueryRow(ctx, `DELETE FROM connections WHERE id=$1 RETURNING id`, id).Scan(&deletedID)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return "", shared.NotFound(fmt.Sprintf("connection %s not found", id))
		}
		return "", shared.DBError(err)
	}
	return deletedID, nil
}

// UpsertLinear inserts a Linear account or, when the same workspace + user is
// already connected, replaces its stored key and display name (partial unique
// index `connections_linear_account_idx`, migration 0016). Different accounts
// coexist as separate rows.
func (r *pgRepository) UpsertLinear(ctx context.Context, params UpsertLinearParams) (ConnectionRow, error) {
	c, err := scanConnectionRow(r.pool.QueryRow(ctx, `
		INSERT INTO connections (application, scopes, display_name, access_token, workspace, account_id)
		VALUES ('linear', $1, $2, $3, $4, $5)
		ON CONFLICT (workspace, account_id) WHERE application = 'linear'
		DO UPDATE SET
			scopes = EXCLUDED.scopes,
			display_name = EXCLUDED.display_name,
			access_token = EXCLUDED.access_token
		RETURNING `+connectionColumns,
		linearScopes, params.DisplayName, params.AccessTokenEnc, params.Workspace, params.AccountID,
	))
	if err != nil {
		return ConnectionRow{}, shared.DBError(err)
	}
	return c, nil
}
