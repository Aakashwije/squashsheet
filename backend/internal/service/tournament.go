package service

import (
	"context"
	"errors"
	"strings"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"

	"github.com/Aakashwije/squashsheet/backend/internal/auth"
	"github.com/Aakashwije/squashsheet/backend/internal/domain"
	"github.com/Aakashwije/squashsheet/backend/internal/repository"
)

type TournamentService struct {
	tournaments TournamentStore
	limits      Limits
	now         Clock
	newID       IDGenerator
}

type CreateTournamentInput struct {
	ID       string
	Name     string
	Division string
	Venue    string
	StartsAt *time.Time
	EndsAt   *time.Time
}

func (s *TournamentService) Create(
	ctx context.Context,
	identity auth.Identity,
	clubID string,
	input CreateTournamentInput,
) (domain.Tournament, error) {
	if _, err := requireWriter(identity, clubID); err != nil {
		return domain.Tournament{}, err
	}

	name := strings.TrimSpace(input.Name)
	if name == "" {
		return domain.Tournament{}, domain.Validationf("name is required")
	}

	id := input.ID
	if id == "" {
		id = s.newID()
	} else if !validUUID(id) {
		return domain.Tournament{}, domain.Validationf("id must be a UUID")
	}

	if input.StartsAt != nil && input.EndsAt != nil && input.EndsAt.Before(*input.StartsAt) {
		return domain.Tournament{}, domain.Validationf("endsAt must not be before startsAt")
	}

	now := s.now()
	tournament := domain.Tournament{
		ID:        id,
		ClubID:    clubID,
		Name:      name,
		Division:  strings.TrimSpace(input.Division),
		Venue:     strings.TrimSpace(input.Venue),
		StartsAt:  input.StartsAt,
		EndsAt:    input.EndsAt,
		CreatedAt: now,
		UpdatedAt: now,
	}

	if err := s.tournaments.Create(ctx, tournament); err != nil {
		if errors.Is(err, repository.ErrDuplicate) {
			existing, getErr := s.tournaments.Get(ctx, clubID, id)
			if getErr == nil {
				return existing, nil
			}
		}
		return domain.Tournament{}, domain.Internalf(err, "could not create the tournament")
	}
	return tournament, nil
}

func (s *TournamentService) Get(
	ctx context.Context,
	identity auth.Identity,
	clubID, id string,
) (domain.Tournament, error) {
	if _, err := requireClub(identity, clubID); err != nil {
		return domain.Tournament{}, err
	}
	tournament, err := s.tournaments.Get(ctx, clubID, id)
	if errors.Is(err, repository.ErrNotFound) {
		return domain.Tournament{}, domain.NotFoundf("tournament not found")
	}
	if err != nil {
		return domain.Tournament{}, domain.Internalf(err, "could not load the tournament")
	}
	return tournament, nil
}

func (s *TournamentService) List(
	ctx context.Context,
	identity auth.Identity,
	clubID string,
	cursorToken string,
	limit int,
) (repository.Page[domain.Tournament], error) {
	if _, err := requireClub(identity, clubID); err != nil {
		return repository.Page[domain.Tournament]{}, err
	}

	var cursor *repository.Cursor
	if cursorToken != "" {
		decoded, err := repository.DecodeCursor(cursorToken)
		if err != nil {
			return repository.Page[domain.Tournament]{}, domain.Validationf("%s", err.Error())
		}
		cursor = &decoded
	}

	page, err := s.tournaments.List(ctx, clubID, cursor, s.limits.pageSize(limit))
	if err != nil {
		return repository.Page[domain.Tournament]{}, domain.Internalf(err, "could not list tournaments")
	}
	return page, nil
}

type PatchTournamentInput struct {
	Name     *string
	Division *string
	Venue    *string
	StartsAt *time.Time
	EndsAt   *time.Time
}

func (s *TournamentService) Patch(
	ctx context.Context,
	identity auth.Identity,
	clubID, id string,
	input PatchTournamentInput,
) (domain.Tournament, error) {
	if _, err := requireWriter(identity, clubID); err != nil {
		return domain.Tournament{}, err
	}

	set := bson.M{}
	if input.Name != nil {
		name := strings.TrimSpace(*input.Name)
		if name == "" {
			return domain.Tournament{}, domain.Validationf("name must not be empty")
		}
		set["name"] = name
	}
	if input.Division != nil {
		set["division"] = strings.TrimSpace(*input.Division)
	}
	if input.Venue != nil {
		set["venue"] = strings.TrimSpace(*input.Venue)
	}
	if input.StartsAt != nil {
		set["startsAt"] = *input.StartsAt
	}
	if input.EndsAt != nil {
		set["endsAt"] = *input.EndsAt
	}

	if len(set) == 0 {
		return s.Get(ctx, identity, clubID, id)
	}

	tournament, err := s.tournaments.Update(ctx, clubID, id, set, s.now())
	if errors.Is(err, repository.ErrNotFound) {
		return domain.Tournament{}, domain.NotFoundf("tournament not found")
	}
	if err != nil {
		return domain.Tournament{}, domain.Internalf(err, "could not update the tournament")
	}
	if tournament.StartsAt != nil && tournament.EndsAt != nil &&
		tournament.EndsAt.Before(*tournament.StartsAt) {
		return domain.Tournament{}, domain.Validationf("endsAt must not be before startsAt")
	}
	return tournament, nil
}
