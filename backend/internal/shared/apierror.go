package shared

import "net/http"

// AppError is the single error type propagated across all layers.
// Code is machine-readable; Message is safe to expose to clients.
// Status is the HTTP status code and is not serialised.
type AppError struct {
	Code    string `json:"code"`
	Message string `json:"message"`
	Status  int    `json:"-"`
}

func (e *AppError) Error() string { return e.Message }

func NotFound(msg string) *AppError      { return &AppError{"NOT_FOUND", msg, http.StatusNotFound} }
func Validation(msg string) *AppError    { return &AppError{"VALIDATION", msg, http.StatusBadRequest} }
func Conflict(msg string) *AppError      { return &AppError{"CONFLICT", msg, http.StatusConflict} }
func InternalError(msg string) *AppError { return &AppError{"INTERNAL", msg, http.StatusInternalServerError} }
