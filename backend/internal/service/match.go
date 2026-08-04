package service

import (
	"context"
	"errors"
	"strings"
	"time"

	"github.com/Aakashwije/squashsheet/backend/internal/auth"
	"github.com/Aakashwije/squashsheet/backend/internal/domain"
	"github.com/Aakashwije/squashsheet/backend/internal/repository"
	"github.com/Aakashwije/squashsheet/backend/internal/scoring"
)

type MatchService struct {
	matches MatchStore
	limits  Limits
	now     Clock
	newID   IDGenerator
}

// CreateMatchInput is the immutable setup of a new match.
//
// ID is optional so a device that started a match offline keeps the id it
// already wrote into its local record.
type CreateMatchInput struct {
	ID string

	BestOf          scoring.BestOf
	Mode            scoring.MatchMode
	PlayerA         scoring.PlayerRef
	PlayerB         scoring.PlayerRef
	FirstServer     scoring.Side
	FirstServiceBox scoring.ServiceBox

	TournamentID string
	Event        string
	Division     string
	Round        string
	Court        string
	RefereeName  string
	MarkerName   string

	// CreatedAt is the device's match-creation time, preserved because it is
	// when the match actually started.
	CreatedAt time.Time
}

// Create stores a new match with an immutable setup and an empty event log.
//
// Creation is idempotent on the supplied id: a device retrying after a dropped
// response gets the match it already created rather than a duplicate or an
// error.
func (s *MatchService) Create(
	ctx context.Context,
	identity auth.Identity,
	clubID string,
	input CreateMatchInput,
) (domain.Match, bool, error) {
	if _, err := requireWriter(identity, clubID); err != nil {
		return domain.Match{}, false, err
	}

	matchID := input.ID
	if matchID == "" {
		matchID = s.newID()
	} else if !validUUID(matchID) {
		return domain.Match{}, false, domain.Validationf("id must be a UUID")
	}

	now := s.now()
	createdAt := input.CreatedAt
	if createdAt.IsZero() {
		createdAt = now
	}

	mode := input.Mode
	if mode == "" {
		mode = scoring.ModeRegular
	}
	box := input.FirstServiceBox
	if box == "" {
		box = scoring.DefaultChoiceBox
	}

	setup := scoring.Setup{
		MatchID:         matchID,
		CreatedAt:       createdAt.UTC(),
		Mode:            mode,
		BestOf:          input.BestOf,
		PlayerA:         input.PlayerA,
		PlayerB:         input.PlayerB,
		FirstServer:     input.FirstServer,
		FirstServiceBox: box,
		TournamentID:    input.TournamentID,
		Event:           strings.TrimSpace(input.Event),
		Division:        strings.TrimSpace(input.Division),
		Round:           strings.TrimSpace(input.Round),
		Court:           strings.TrimSpace(input.Court),
		RefereeName:     strings.TrimSpace(input.RefereeName),
		MarkerName:      strings.TrimSpace(input.MarkerName),
	}
	if err := setup.Validate(); err != nil {
		return domain.Match{}, false, domain.Validationf("%s", err.Error())
	}

	// An empty log still has a projection: 0-0, first server on serve.
	projection, err := domain.BuildProjection(setup, nil, false)
	if err != nil {
		return domain.Match{}, false, domain.Internalf(err, "could not project a new match")
	}

	match := domain.Match{
		ID:         matchID,
		ClubID:     clubID,
		CreatedBy:  identity.UserID,
		Setup:      setup,
		Events:     []domain.Event{},
		Projection: projection,
		Version:    0,
		CreatedAt:  now,
		UpdatedAt:  now,
	}

	if err := s.matches.Create(ctx, match); err != nil {
		// Idempotent retry: the id is already ours, so hand back what is
		// stored instead of failing a request the client cannot resolve.
		existing, getErr := s.matches.Get(ctx, clubID, matchID)
		if getErr == nil {
			return existing, false, nil
		}
		return domain.Match{}, false, domain.Conflictf("match %s already exists", matchID)
	}
	return match, true, nil
}

func (s *MatchService) Get(
	ctx context.Context,
	identity auth.Identity,
	clubID, matchID string,
) (domain.Match, error) {
	if _, err := requireClub(identity, clubID); err != nil {
		return domain.Match{}, err
	}
	match, err := s.matches.Get(ctx, clubID, matchID)
	if errors.Is(err, repository.ErrNotFound) {
		return domain.Match{}, domain.NotFoundf("match not found")
	}
	if err != nil {
		return domain.Match{}, domain.Internalf(err, "could not load the match")
	}
	return match, nil
}

// ListInput narrows and pages a club's match list.
type ListInput struct {
	TournamentID string
	PlayerID     string
	Status       domain.MatchStatus
	From         *time.Time
	To           *time.Time
	Cursor       string
	Limit        int
}

func (s *MatchService) List(
	ctx context.Context,
	identity auth.Identity,
	clubID string,
	input ListInput,
) (repository.Page[domain.Match], error) {
	if _, err := requireClub(identity, clubID); err != nil {
		return repository.Page[domain.Match]{}, err
	}

	filter, cursor, limit, err := s.listArgs(input)
	if err != nil {
		return repository.Page[domain.Match]{}, err
	}

	page, err := s.matches.List(ctx, clubID, filter, cursor, limit)
	if err != nil {
		return repository.Page[domain.Match]{}, domain.Internalf(err, "could not list matches")
	}
	return page, nil
}

func (s *MatchService) listArgs(input ListInput) (repository.MatchFilter, *repository.Cursor, int, error) {
	if input.Status != "" && !input.Status.Valid() {
		return repository.MatchFilter{}, nil, 0,
			domain.Validationf("status must be inProgress, completed or archived")
	}

	var cursor *repository.Cursor
	if input.Cursor != "" {
		decoded, err := repository.DecodeCursor(input.Cursor)
		if err != nil {
			return repository.MatchFilter{}, nil, 0, domain.Validationf("%s", err.Error())
		}
		cursor = &decoded
	}

	filter := repository.MatchFilter{
		TournamentID: input.TournamentID,
		PlayerID:     input.PlayerID,
		Status:       input.Status,
		From:         input.From,
		To:           input.To,
	}
	return filter, cursor, s.limits.pageSize(input.Limit), nil
}

// Events returns the log entries a client is missing.
func (s *MatchService) Events(
	ctx context.Context,
	identity auth.Identity,
	clubID, matchID string,
	afterVersion int64,
) ([]domain.Event, int64, error) {
	match, err := s.Get(ctx, identity, clubID, matchID)
	if err != nil {
		return nil, 0, err
	}
	if afterVersion < 0 {
		return nil, 0, domain.Validationf("afterVersion must not be negative")
	}
	return match.EventsSince(afterVersion), match.Version, nil
}

// Statistics aggregates the club's matches.
func (s *MatchService) Statistics(
	ctx context.Context,
	identity auth.Identity,
	clubID string,
	input ListInput,
) (repository.Statistics, error) {
	if _, err := requireClub(identity, clubID); err != nil {
		return repository.Statistics{}, err
	}
	filter, _, _, err := s.listArgs(input)
	if err != nil {
		return repository.Statistics{}, err
	}

	stats, err := s.matches.Statistics(ctx, clubID, filter)
	if err != nil {
		return repository.Statistics{}, domain.Internalf(err, "could not aggregate statistics")
	}
	return stats, nil
}

// Archive retires a match.
//
// There is no delete. An official record is never removed through the public
// API, so this is the only way a match leaves the working list, and the event
// log stays intact underneath it.
func (s *MatchService) Archive(
	ctx context.Context,
	identity auth.Identity,
	clubID, matchID string,
) (domain.Match, error) {
	role, err := requireWriter(identity, clubID)
	if err != nil {
		return domain.Match{}, err
	}

	match, err := s.Get(ctx, identity, clubID, matchID)
	if err != nil {
		return domain.Match{}, err
	}

	// A referee may retire their own match; retiring someone else's is an
	// administrative act.
	if !role.CanAdminister() && match.CreatedBy != identity.UserID {
		return domain.Match{}, domain.Forbiddenf("only an admin may archive a match created by someone else")
	}
	if match.Archived {
		return match, nil
	}

	projection, err := domain.BuildProjection(match.Setup, match.Events, true)
	if err != nil {
		return domain.Match{}, domain.Internalf(err, "could not project the match")
	}

	ok, err := s.matches.SetArchived(ctx, clubID, matchID, match.Version, projection, s.now())
	if err != nil {
		return domain.Match{}, domain.Internalf(err, "could not archive the match")
	}
	if !ok {
		return domain.Match{}, domain.Conflictf("the match changed while it was being archived; retry")
	}

	match.Archived = true
	match.Projection = projection
	return match, nil
}
