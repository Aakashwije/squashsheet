package auth

import (
	"context"

	"github.com/Aakashwije/squashsheet/backend/internal/domain"
)

// Identity is a verified caller together with the memberships loaded for them
// from the database.
//
// Roles live on the membership, never on the token, so revoking someone's admin
// rights takes effect on their next request rather than when their token
// happens to expire.
type Identity struct {
	UserID string
	Email  string
	Name   string

	Memberships []domain.Membership

	// ActiveClubID is the club this request is scoped to, resolved from the
	// X-Club-Id header or from a sole membership.
	ActiveClubID string
}

// RoleIn returns the caller's role in a club.
func (i Identity) RoleIn(clubID string) (domain.Role, bool) {
	for _, membership := range i.Memberships {
		if membership.ClubID == clubID {
			return membership.Role, true
		}
	}
	return "", false
}

// IsMemberOf reports whether the caller belongs to a club at all. Every
// club-scoped query runs through this before it reaches MongoDB.
func (i Identity) IsMemberOf(clubID string) bool {
	_, ok := i.RoleIn(clubID)
	return ok
}

// ActiveRole is the caller's role in the club this request is scoped to.
func (i Identity) ActiveRole() (domain.Role, bool) {
	if i.ActiveClubID == "" {
		return "", false
	}
	return i.RoleIn(i.ActiveClubID)
}

// ClubIDs lists every club the caller belongs to.
func (i Identity) ClubIDs() []string {
	out := make([]string, 0, len(i.Memberships))
	for _, membership := range i.Memberships {
		out = append(out, membership.ClubID)
	}
	return out
}

type contextKey int

const (
	identityKey contextKey = iota
	requestIDKey
)

// WithIdentity attaches a verified identity to the request context.
func WithIdentity(ctx context.Context, identity Identity) context.Context {
	return context.WithValue(ctx, identityKey, identity)
}

// IdentityFrom reads the verified identity. ok is false on an unauthenticated
// request, which handlers behind the auth middleware should treat as a bug
// rather than a client error.
func IdentityFrom(ctx context.Context) (Identity, bool) {
	identity, ok := ctx.Value(identityKey).(Identity)
	return identity, ok
}

// WithRequestID attaches the correlation id used in logs and error bodies.
func WithRequestID(ctx context.Context, id string) context.Context {
	return context.WithValue(ctx, requestIDKey, id)
}

// RequestIDFrom reads the correlation id, or "" if none was set.
func RequestIDFrom(ctx context.Context) string {
	id, _ := ctx.Value(requestIDKey).(string)
	return id
}
