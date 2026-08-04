package service

import (
	"context"
	"errors"

	"github.com/Aakashwije/squashsheet/backend/internal/auth"
	"github.com/Aakashwije/squashsheet/backend/internal/domain"
	"github.com/Aakashwije/squashsheet/backend/internal/repository"
)

// IdentityService resolves who a verified caller is inside the application.
type IdentityService struct {
	members MembershipStore
	clubs   ClubStore
}

// Memberships loads the caller's club memberships.
//
// This is the single point where a token becomes an authorisation. Roles are
// read here, from the database, on every request — so removing someone's admin
// rights takes effect immediately rather than whenever their token expires.
func (s *IdentityService) Memberships(ctx context.Context, userID string) ([]domain.Membership, error) {
	memberships, err := s.members.ListByUser(ctx, userID)
	if err != nil {
		return nil, domain.Internalf(err, "could not load memberships")
	}
	return memberships, nil
}

// MeClub is one club the caller belongs to, with their role in it.
type MeClub struct {
	ClubID string      `json:"clubId"`
	Name   string      `json:"name"`
	Role   domain.Role `json:"role"`
}

// Me describes the authenticated caller.
type Me struct {
	UserID       string   `json:"userId"`
	Email        string   `json:"email,omitempty"`
	Name         string   `json:"name,omitempty"`
	ActiveClubID string   `json:"activeClubId,omitempty"`
	Clubs        []MeClub `json:"clubs"`
}

// Me returns the caller's identity and memberships, resolving club names.
func (s *IdentityService) Me(ctx context.Context, identity auth.Identity) (Me, error) {
	me := Me{
		UserID:       identity.UserID,
		Email:        identity.Email,
		Name:         identity.Name,
		ActiveClubID: identity.ActiveClubID,
		Clubs:        make([]MeClub, 0, len(identity.Memberships)),
	}

	for _, membership := range identity.Memberships {
		entry := MeClub{ClubID: membership.ClubID, Role: membership.Role}

		club, err := s.clubs.Get(ctx, membership.ClubID)
		switch {
		case err == nil:
			entry.Name = club.Name
		case errors.Is(err, repository.ErrNotFound):
			// A membership pointing at a deleted club still describes the
			// caller's access; report it without a name rather than failing.
		default:
			return Me{}, domain.Internalf(err, "could not load a club")
		}

		me.Clubs = append(me.Clubs, entry)
	}
	return me, nil
}
