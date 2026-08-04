package service

import (
	"context"
	"errors"
	"strings"

	"go.mongodb.org/mongo-driver/v2/bson"

	"github.com/Aakashwije/squashsheet/backend/internal/auth"
	"github.com/Aakashwije/squashsheet/backend/internal/domain"
	"github.com/Aakashwije/squashsheet/backend/internal/repository"
)

type PlayerService struct {
	players PlayerStore
	limits  Limits
	now     Clock
	newID   IDGenerator
}

type CreatePlayerInput struct {
	FullName string
	Club     string
	Country  string
}

// Create registers a player, or returns the one that name already refers to.
//
// This mirrors the device's registerOrResolve: a name that already resolves —
// by its own spelling or by an alias folded in during a merge — is that person,
// not a new one. Two devices registering "Ali Farag" independently converge on
// one record rather than racing to create duplicates.
func (s *PlayerService) Create(
	ctx context.Context,
	identity auth.Identity,
	clubID string,
	input CreatePlayerInput,
) (domain.Player, bool, error) {
	if _, err := requireWriter(identity, clubID); err != nil {
		return domain.Player{}, false, err
	}

	fullName := strings.TrimSpace(input.FullName)
	normalised := domain.NormaliseName(fullName)
	if normalised == "" {
		return domain.Player{}, false, domain.Validationf("fullName is required")
	}

	existing, err := s.players.ResolveByName(ctx, clubID, fullName)
	if err == nil {
		return s.fillMissingDetails(ctx, clubID, existing, input)
	}
	if !errors.Is(err, repository.ErrNotFound) {
		return domain.Player{}, false, domain.Internalf(err, "could not resolve the player")
	}

	now := s.now()
	player := domain.Player{
		ID:             s.newID(),
		ClubID:         clubID,
		FullName:       fullName,
		NormalizedName: normalised,
		Club:           strings.TrimSpace(input.Club),
		Country:        strings.TrimSpace(input.Country),
		Aliases:        []string{normalised},
		CreatedAt:      now,
		UpdatedAt:      now,
	}

	if err := s.players.Create(ctx, player); err != nil {
		if errors.Is(err, repository.ErrDuplicate) {
			// Another device won the race on the unique index. Their record is
			// the same person, so return it.
			existing, getErr := s.players.ResolveByName(ctx, clubID, fullName)
			if getErr == nil {
				return existing, false, nil
			}
			return domain.Player{}, false, domain.Conflictf("player %q already exists", fullName)
		}
		return domain.Player{}, false, domain.Internalf(err, "could not create the player")
	}
	return player, true, nil
}

// fillMissingDetails adds a club or country the registry did not have yet,
// the way the device fills them in the first time they are supplied.
func (s *PlayerService) fillMissingDetails(
	ctx context.Context,
	clubID string,
	player domain.Player,
	input CreatePlayerInput,
) (domain.Player, bool, error) {
	set := bson.M{}
	if player.Club == "" && strings.TrimSpace(input.Club) != "" {
		set["club"] = strings.TrimSpace(input.Club)
	}
	if player.Country == "" && strings.TrimSpace(input.Country) != "" {
		set["country"] = strings.TrimSpace(input.Country)
	}
	if len(set) == 0 {
		return player, false, nil
	}

	updated, err := s.players.Update(ctx, clubID, player.ID, set, nil, s.now())
	if err != nil {
		return domain.Player{}, false, domain.Internalf(err, "could not update the player")
	}
	return updated, false, nil
}

func (s *PlayerService) Get(
	ctx context.Context,
	identity auth.Identity,
	clubID, playerID string,
) (domain.Player, error) {
	if _, err := requireClub(identity, clubID); err != nil {
		return domain.Player{}, err
	}
	player, err := s.players.Get(ctx, clubID, playerID)
	if errors.Is(err, repository.ErrNotFound) {
		return domain.Player{}, domain.NotFoundf("player not found")
	}
	if err != nil {
		return domain.Player{}, domain.Internalf(err, "could not load the player")
	}
	return player, nil
}

type ListPlayersInput struct {
	Search string
	Cursor string
	Limit  int
}

func (s *PlayerService) List(
	ctx context.Context,
	identity auth.Identity,
	clubID string,
	input ListPlayersInput,
) (repository.Page[domain.Player], error) {
	if _, err := requireClub(identity, clubID); err != nil {
		return repository.Page[domain.Player]{}, err
	}

	var cursor *repository.Cursor
	if input.Cursor != "" {
		decoded, err := repository.DecodeCursor(input.Cursor)
		if err != nil {
			return repository.Page[domain.Player]{}, domain.Validationf("%s", err.Error())
		}
		cursor = &decoded
	}

	page, err := s.players.List(ctx, clubID, input.Search, cursor, s.limits.pageSize(input.Limit))
	if err != nil {
		return repository.Page[domain.Player]{}, domain.Internalf(err, "could not list players")
	}
	return page, nil
}

// PatchPlayerInput carries only the fields that were present in the request;
// a nil pointer means "leave alone", which is what distinguishes a patch from
// a replace.
type PatchPlayerInput struct {
	FullName *string
	Club     *string
	Country  *string
}

// Patch updates a player's details.
//
// Renaming keeps the previous spelling as an alias, so every match already
// recorded under the old name still resolves to this person. That is the same
// promise the device's registry makes, and it is why a rename can never orphan
// a scorecard.
func (s *PlayerService) Patch(
	ctx context.Context,
	identity auth.Identity,
	clubID, playerID string,
	input PatchPlayerInput,
) (domain.Player, error) {
	if _, err := requireWriter(identity, clubID); err != nil {
		return domain.Player{}, err
	}

	player, err := s.Get(ctx, identity, clubID, playerID)
	if err != nil {
		return domain.Player{}, err
	}

	set := bson.M{}
	var addAliases []string

	if input.FullName != nil {
		fullName := strings.TrimSpace(*input.FullName)
		normalised := domain.NormaliseName(fullName)
		if normalised == "" {
			return domain.Player{}, domain.Validationf("fullName must not be empty")
		}
		if normalised != player.NormalizedName {
			set["fullName"] = fullName
			set["normalizedName"] = normalised
			// The old spelling keeps resolving to them.
			addAliases = []string{player.NormalizedName, normalised}
		} else if fullName != player.FullName {
			// Same person, different capitalisation or spacing.
			set["fullName"] = fullName
		}
	}
	if input.Club != nil {
		set["club"] = strings.TrimSpace(*input.Club)
	}
	if input.Country != nil {
		set["country"] = strings.TrimSpace(*input.Country)
	}

	if len(set) == 0 && len(addAliases) == 0 {
		return player, nil
	}

	updated, err := s.players.Update(ctx, clubID, playerID, set, addAliases, s.now())
	if errors.Is(err, repository.ErrDuplicate) {
		return domain.Player{}, domain.Conflictf(
			"another player in this club already uses that name; merge them instead")
	}
	if errors.Is(err, repository.ErrNotFound) {
		return domain.Player{}, domain.NotFoundf("player not found")
	}
	if err != nil {
		return domain.Player{}, domain.Internalf(err, "could not update the player")
	}
	return updated, nil
}

// Merge folds one player into another.
//
// Merging is an administrative act: it changes who the club believes a name
// refers to across every scorecard that named them, so it is restricted to
// admins. No stored match is rewritten — only the aliases move.
func (s *PlayerService) Merge(
	ctx context.Context,
	identity auth.Identity,
	clubID, fromID, intoID string,
) (domain.Player, error) {
	if _, err := requireAdmin(identity, clubID); err != nil {
		return domain.Player{}, err
	}
	if intoID == "" {
		return domain.Player{}, domain.Validationf("intoPlayerId is required")
	}
	if fromID == intoID {
		return domain.Player{}, domain.Validationf("a player cannot be merged into themselves")
	}

	if err := s.players.Merge(ctx, clubID, fromID, intoID, s.now()); err != nil {
		if errors.Is(err, repository.ErrNotFound) {
			return domain.Player{}, domain.NotFoundf("player not found")
		}
		return domain.Player{}, domain.Internalf(err, "could not merge the players")
	}

	survivor, err := s.players.Get(ctx, clubID, intoID)
	if err != nil {
		return domain.Player{}, domain.Internalf(err, "could not load the surviving player")
	}
	return survivor, nil
}
