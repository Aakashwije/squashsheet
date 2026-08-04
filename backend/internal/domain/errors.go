package domain

import (
	"errors"
	"fmt"
	"net/http"
)

// ErrorCode is the stable, machine-readable half of an API error. Clients
// branch on this; the message is for humans and may change.
type ErrorCode string

const (
	CodeValidation      ErrorCode = "validation_failed"
	CodeNotFound        ErrorCode = "not_found"
	CodeConflict        ErrorCode = "conflict"
	CodeVersionConflict ErrorCode = "version_conflict"
	CodeUnauthorized    ErrorCode = "unauthorized"
	CodeForbidden       ErrorCode = "forbidden"
	CodePayloadTooLarge ErrorCode = "payload_too_large"
	CodeUnavailable     ErrorCode = "service_unavailable"
	CodeInternal        ErrorCode = "internal_error"
)

// Error is an application error carrying the HTTP status and error code the
// handler should render. Everything that reaches the HTTP layer is either one
// of these or is rendered as an opaque internal error, so an unexpected failure
// can never leak a driver message to a client.
type Error struct {
	Code    ErrorCode
	Message string
	Status  int
	Err     error
}

func (e *Error) Error() string {
	if e.Err != nil {
		return fmt.Sprintf("%s: %s: %v", e.Code, e.Message, e.Err)
	}
	return fmt.Sprintf("%s: %s", e.Code, e.Message)
}

func (e *Error) Unwrap() error { return e.Err }

func newError(code ErrorCode, status int, format string, args ...any) *Error {
	return &Error{Code: code, Status: status, Message: fmt.Sprintf(format, args...)}
}

func Validationf(format string, args ...any) *Error {
	return newError(CodeValidation, http.StatusBadRequest, format, args...)
}

func NotFoundf(format string, args ...any) *Error {
	return newError(CodeNotFound, http.StatusNotFound, format, args...)
}

func Conflictf(format string, args ...any) *Error {
	return newError(CodeConflict, http.StatusConflict, format, args...)
}

func Forbiddenf(format string, args ...any) *Error {
	return newError(CodeForbidden, http.StatusForbidden, format, args...)
}

func Unauthorizedf(format string, args ...any) *Error {
	return newError(CodeUnauthorized, http.StatusUnauthorized, format, args...)
}

func TooLargef(format string, args ...any) *Error {
	return newError(CodePayloadTooLarge, http.StatusRequestEntityTooLarge, format, args...)
}

func Unavailablef(format string, args ...any) *Error {
	return newError(CodeUnavailable, http.StatusServiceUnavailable, format, args...)
}

// Internalf wraps an unexpected failure. The wrapped error is logged, never
// returned to the caller.
func Internalf(err error, format string, args ...any) *Error {
	e := newError(CodeInternal, http.StatusInternalServerError, format, args...)
	e.Err = err
	return e
}

// AsError extracts an *Error from an error chain, reporting whether one was
// found.
func AsError(err error) (*Error, bool) {
	var appErr *Error
	if errors.As(err, &appErr) {
		return appErr, true
	}
	return nil, false
}
