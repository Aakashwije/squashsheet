package middleware

import (
	"context"
	"errors"
	"log/slog"
	"net/http"

	"github.com/Aakashwije/squashsheet/backend/internal/auth"
	"github.com/Aakashwije/squashsheet/backend/internal/domain"
)

// ClubHeader selects which club a request is scoped to. A caller who belongs
// to exactly one club may omit it.
const ClubHeader = "X-Club-Id"

// MembershipLoader loads a user's club memberships. It is an interface here so
// the middleware does not depend on the service package.
type MembershipLoader interface {
	Memberships(ctx context.Context, userID string) ([]domain.Membership, error)
}

// Authenticate verifies the bearer token, loads the caller's memberships, and
// resolves the club this request is scoped to.
//
// Nothing from the request body reaches the identity: the user id comes from
// the signed token's subject and every role comes from a stored membership.
// The club header is only ever a selection among clubs the caller already
// belongs to — naming a club they are not in resolves to "not found", not to
// access.
func Authenticate(
	verifier auth.Verifier,
	loader MembershipLoader,
	logger *slog.Logger,
	render func(http.ResponseWriter, *http.Request, error),
) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			token, err := auth.BearerToken(r)
			if err != nil {
				if errors.Is(err, auth.ErrNoToken) {
					render(w, r, domain.Unauthorizedf("authentication required"))
					return
				}
				render(w, r, domain.Unauthorizedf("malformed Authorization header"))
				return
			}

			claims, err := verifier.Verify(r.Context(), token)
			if err != nil {
				// The reason a token failed is logged, never returned: telling
				// a caller whether the signature or the audience was wrong
				// helps an attacker more than it helps a client.
				logger.WarnContext(r.Context(), "token rejected",
					slog.String("request_id", auth.RequestIDFrom(r.Context())),
					slog.String("error", err.Error()),
				)
				render(w, r, domain.Unauthorizedf("invalid or expired token"))
				return
			}

			memberships, err := loader.Memberships(r.Context(), claims.Subject)
			if err != nil {
				render(w, r, err)
				return
			}

			identity := auth.Identity{
				UserID:      claims.Subject,
				Email:       claims.Email,
				Name:        claims.Name,
				Memberships: memberships,
			}
			identity.ActiveClubID = resolveClub(r.Header.Get(ClubHeader), memberships)

			next.ServeHTTP(w, r.WithContext(auth.WithIdentity(r.Context(), identity)))
		})
	}
}

// resolveClub picks the club a request is scoped to. An explicit header always
// wins — including when it names a club the caller is not in, so that the
// service layer answers "not found" rather than silently operating on a
// different club than the caller asked for.
func resolveClub(requested string, memberships []domain.Membership) string {
	if requested != "" {
		return requested
	}
	if len(memberships) == 1 {
		return memberships[0].ClubID
	}
	return ""
}
