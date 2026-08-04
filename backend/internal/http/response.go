// Package http is the transport layer: routing, request decoding, response
// rendering, and nothing else. Every decision it makes is about HTTP; the rules
// live in service, domain, and scoring.
package http

import (
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/Aakashwije/squashsheet/backend/internal/auth"
	"github.com/Aakashwije/squashsheet/backend/internal/domain"
	"github.com/Aakashwije/squashsheet/backend/internal/service"
)

// errorEnvelope is the one error shape this API returns, for every failure at
// every status. Clients branch on error.code; error.requestId is the string to
// quote when reporting a problem.
type errorEnvelope struct {
	Error errorBody `json:"error"`

	// ServerVersion and EventsSinceBaseVersion are present only on a sync
	// conflict, where the client needs the current state to reconcile.
	ServerVersion          *int64             `json:"serverVersion,omitempty"`
	EventsSinceBaseVersion []domain.Event     `json:"eventsSinceBaseVersion,omitempty"`
	Projection             *domain.Projection `json:"projection,omitempty"`
}

type errorBody struct {
	Code      domain.ErrorCode `json:"code"`
	Message   string           `json:"message"`
	RequestID string           `json:"requestId"`
}

// writeJSON renders a successful response.
func writeJSON(w http.ResponseWriter, status int, payload any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	if payload == nil {
		return
	}
	// A write failure here means the client is gone; there is no second
	// response to send, so it is not actionable.
	_ = json.NewEncoder(w).Encode(payload)
}

// errorRenderer renders any error as the standard envelope.
type errorRenderer struct {
	logger *slog.Logger
}

func (e errorRenderer) render(w http.ResponseWriter, r *http.Request, err error) {
	requestID := auth.RequestIDFrom(r.Context())

	// A sync conflict carries the state the client needs to catch up.
	var conflict *service.ConflictError
	if errors.As(err, &conflict) {
		version := conflict.ServerVersion
		projection := conflict.Projection
		writeJSON(w, http.StatusConflict, errorEnvelope{
			Error: errorBody{
				Code:      domain.CodeVersionConflict,
				Message:   conflict.Message,
				RequestID: requestID,
			},
			ServerVersion:          &version,
			EventsSinceBaseVersion: conflict.EventsSinceBaseVersion,
			Projection:             &projection,
		})
		return
	}

	if appErr, ok := domain.AsError(err); ok {
		if appErr.Status >= 500 {
			// The wrapped cause is for us, not the caller.
			e.logger.ErrorContext(r.Context(), "request failed",
				slog.String("request_id", requestID),
				slog.String("code", string(appErr.Code)),
				slog.String("error", appErr.Error()),
			)
		}
		writeJSON(w, appErr.Status, errorEnvelope{Error: errorBody{
			Code:      appErr.Code,
			Message:   appErr.Message,
			RequestID: requestID,
		}})
		return
	}

	// Anything unclassified is a bug. Log it in full, return nothing useful.
	e.logger.ErrorContext(r.Context(), "unhandled error",
		slog.String("request_id", requestID),
		slog.String("error", err.Error()),
	)
	writeJSON(w, http.StatusInternalServerError, errorEnvelope{Error: errorBody{
		Code:      domain.CodeInternal,
		Message:   "something went wrong",
		RequestID: requestID,
	}})
}

// decodeJSON reads a JSON body into dst.
//
// Unknown fields are rejected so a client typo ("winnner") fails loudly instead
// of being silently dropped, and a trailing second document is rejected so a
// request means exactly one thing.
func decodeJSON(r *http.Request, dst any) error {
	if r.Body == nil {
		return domain.Validationf("a JSON body is required")
	}
	if contentType := r.Header.Get("Content-Type"); contentType != "" {
		if media, _, _ := strings.Cut(contentType, ";"); strings.TrimSpace(media) != "application/json" {
			return domain.Validationf("Content-Type must be application/json")
		}
	}

	decoder := json.NewDecoder(r.Body)
	decoder.DisallowUnknownFields()

	if err := decoder.Decode(dst); err != nil {
		var maxBytes *http.MaxBytesError
		if errors.As(err, &maxBytes) {
			return domain.TooLargef("request body exceeds %d bytes", maxBytes.Limit)
		}

		var syntax *json.SyntaxError
		if errors.As(err, &syntax) {
			return domain.Validationf("malformed JSON at byte %d", syntax.Offset)
		}

		var unmarshalType *json.UnmarshalTypeError
		if errors.As(err, &unmarshalType) {
			return domain.Validationf("field %q expects %s",
				unmarshalType.Field, unmarshalType.Type.String())
		}

		if strings.HasPrefix(err.Error(), "json: unknown field ") {
			field := strings.TrimPrefix(err.Error(), "json: unknown field ")
			return domain.Validationf("unknown field %s", field)
		}

		if errors.Is(err, io.EOF) {
			return domain.Validationf("a JSON body is required")
		}
		return domain.Validationf("could not read the request body")
	}

	if decoder.More() {
		return domain.Validationf("the request body must contain exactly one JSON object")
	}
	return nil
}

// --- query parameters -----------------------------------------------------

func queryInt(r *http.Request, name string) (int, error) {
	raw := r.URL.Query().Get(name)
	if raw == "" {
		return 0, nil
	}
	value, err := strconv.Atoi(raw)
	if err != nil {
		return 0, domain.Validationf("%s must be a number", name)
	}
	return value, nil
}

func queryInt64(r *http.Request, name string) (int64, error) {
	raw := r.URL.Query().Get(name)
	if raw == "" {
		return 0, nil
	}
	value, err := strconv.ParseInt(raw, 10, 64)
	if err != nil {
		return 0, domain.Validationf("%s must be a number", name)
	}
	return value, nil
}

func queryTime(r *http.Request, name string) (*time.Time, error) {
	raw := r.URL.Query().Get(name)
	if raw == "" {
		return nil, nil
	}
	value, err := time.Parse(time.RFC3339, raw)
	if err != nil {
		return nil, domain.Validationf("%s must be an RFC 3339 timestamp", name)
	}
	utc := value.UTC()
	return &utc, nil
}
