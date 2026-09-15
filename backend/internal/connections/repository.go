package connections

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/twozero2/internal/shared"
)

// ConnectionRow is the raw DB row. AccessTokenEnc/RefreshTokenEnc hold the
// base64-encoded AES-256-GCM ciphertext — never decrypted or exposed outside
// the service layer that performs the OAuth token exchange/refresh.
type ConnectionRow struct {
	ID              string
	Application     string
	Scopes          []string
	DisplayName     *string
	AccessTokenEnc  *string
	RefreshTokenEnc *string
	TokenExpiresAt  *time.Time
	// WAB-217: Linear only — workspace URL key + Linear user id (unique pair).
	Workspace *string
	AccountID *string
	CreatedAt time.Time
	UpdatedAt time.Time
}

// UpsertGoogleParams holds validated inputs for the Google connection upsert.
type UpsertGoogleParams struct {
	Scopes          []string
	DisplayName     *string
	AccessTokenEnc  string
	RefreshTokenEnc string
	TokenExpiresAt  *time.Time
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
	UpsertGoogle(ctx context.Context, params UpsertGoogleParams) (ConnectionRow, error)
	UpsertLinear(ctx context.Context, params UpsertLinearParams) (ConnectionRow, error)
}

type pgRepository struct {
	pool *pgxpool.Pool
}

func NewRepository(pool *pgxpool.Pool) Repository {
	return &pgRepository{pool: pool}
}

const connectionColumns = "id, application, scopes, display_name, access_token, refresh_token, token_expires_at, workspace, account_id, created_at, updated_at"

func scanConnectionRow(row pgx.Row) (ConnectionRow, error) {
	var c ConnectionRow
	err := row.Scan(
		&c.ID, &c.Application, &c.Scopes, &c.DisplayName,
		&c.AccessTokenEnc, &c.RefreshTokenEnc, &c.TokenExpiresAt,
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

func (r *pgRepository) UpsertGoogle(ctx context.Context, params UpsertGoogleParams) (ConnectionRow, error) {
	c, err := scanConnectionRow(r.pool.QueryRow(ctx, `
		INSERT INTO connections (application, scopes, display_name, access_token, refresh_token, token_expires_at)
		VALUES ('google', $1, $2, $3, $4, $5)
		ON CONFLICT (application) WHERE application = 'google'
		DO UPDATE SET
			scopes = EXCLUDED.scopes,
			display_name = EXCLUDED.display_name,
			access_token = EXCLUDED.access_token,
			refresh_token = EXCLUDED.refresh_token,
			token_expires_at = EXCLUDED.token_expires_at
		RETURNING `+connectionColumns,
		params.Scopes, params.DisplayName, params.AccessTokenEnc, params.RefreshTokenEnc, params.TokenExpiresAt,
	))
	if err != nil {
		return ConnectionRow{}, shared.DBError(err)
	}
	return c, nil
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
