package shared

import (
	"errors"
	"log/slog"

	"github.com/jackc/pgx/v5/pgconn"
)

// DBError translates a raw pgx error into an AppError.
// Callers must handle pgx.ErrNoRows before calling this — DBError does not
// special-case it, so a not-found row would fall through to InternalError.
func DBError(err error) error {
	var pgErr *pgconn.PgError
	if errors.As(err, &pgErr) {
		switch pgErr.Code {
		case "23505": // unique_violation
			return Conflict(pgErr.Detail)
		case "23503": // foreign_key_violation
			return Validation("referenced record does not exist")
		case "22P02": // invalid_text_representation (bad UUID, etc.)
			return Validation("invalid id format")
		}
	}
	slog.Error("db error", "err", err)
	return InternalError("db error")
}
