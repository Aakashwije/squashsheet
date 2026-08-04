package service

import (
	"context"
	"sort"
	"strings"
	"sync"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"

	"github.com/Aakashwije/squashsheet/backend/internal/domain"
	"github.com/Aakashwije/squashsheet/backend/internal/repository"
)

// fakeMatchStore is an in-memory MatchStore that reproduces the two properties
// of the Mongo implementation the sync rules depend on: reads are scoped by
// clubId, and AppendEvents only applies when the stored version still matches.
//
// Everything else about MongoDB is irrelevant to the sync contract, so the
// service tests run without a database and the repository integration tests
// cover the query layer separately.
type fakeMatchStore struct {
	mu      sync.Mutex
	matches map[string]domain.Match

	// appendHook runs inside AppendEvents before the version check, so a test
	// can simulate another device landing a write in the same instant.
	appendHook func()

	// failStatistics makes the aggregation return an error.
	failStatistics error
}

func newFakeMatchStore() *fakeMatchStore {
	return &fakeMatchStore{matches: map[string]domain.Match{}}
}

func key(clubID, matchID string) string { return clubID + "/" + matchID }

func (f *fakeMatchStore) Create(_ context.Context, match domain.Match) error {
	f.mu.Lock()
	defer f.mu.Unlock()

	if _, exists := f.matches[key(match.ClubID, match.ID)]; exists {
		return repository.ErrDuplicate
	}
	f.matches[key(match.ClubID, match.ID)] = match
	return nil
}

func (f *fakeMatchStore) Get(_ context.Context, clubID, matchID string) (domain.Match, error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	match, ok := f.matches[key(clubID, matchID)]
	if !ok {
		return domain.Match{}, repository.ErrNotFound
	}
	return cloneMatch(match), nil
}

func (f *fakeMatchStore) List(
	_ context.Context,
	clubID string,
	filter repository.MatchFilter,
	_ *repository.Cursor,
	limit int,
) (repository.Page[domain.Match], error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	var items []domain.Match
	for _, match := range f.matches {
		if match.ClubID != clubID {
			continue
		}
		if filter.Status != "" && match.Projection.Status != filter.Status {
			continue
		}
		if filter.TournamentID != "" && match.Setup.TournamentID != filter.TournamentID {
			continue
		}
		if filter.PlayerID != "" &&
			match.Setup.PlayerA.ID != filter.PlayerID &&
			match.Setup.PlayerB.ID != filter.PlayerID {
			continue
		}
		items = append(items, cloneMatch(match))
	}

	sort.Slice(items, func(i, j int) bool {
		return items[i].UpdatedAt.After(items[j].UpdatedAt)
	})
	if len(items) > limit {
		items = items[:limit]
	}
	if items == nil {
		items = []domain.Match{}
	}
	return repository.Page[domain.Match]{Items: items}, nil
}

func (f *fakeMatchStore) AppendEvents(
	_ context.Context,
	clubID, matchID string,
	expectedVersion int64,
	events []domain.Event,
	projection domain.Projection,
	newVersion int64,
	now time.Time,
) (bool, error) {
	if f.appendHook != nil {
		f.appendHook()
	}

	f.mu.Lock()
	defer f.mu.Unlock()

	match, ok := f.matches[key(clubID, matchID)]
	if !ok || match.Version != expectedVersion {
		return false, nil
	}

	match.Events = append(append([]domain.Event(nil), match.Events...), events...)
	match.Projection = projection
	match.Version = newVersion
	match.UpdatedAt = now
	f.matches[key(clubID, matchID)] = match
	return true, nil
}

func (f *fakeMatchStore) SetArchived(
	_ context.Context,
	clubID, matchID string,
	expectedVersion int64,
	projection domain.Projection,
	now time.Time,
) (bool, error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	match, ok := f.matches[key(clubID, matchID)]
	if !ok || match.Version != expectedVersion {
		return false, nil
	}
	match.Archived = true
	match.Projection = projection
	match.UpdatedAt = now
	f.matches[key(clubID, matchID)] = match
	return true, nil
}

func (f *fakeMatchStore) Statistics(
	_ context.Context,
	clubID string,
	_ repository.MatchFilter,
) (repository.Statistics, error) {
	if f.failStatistics != nil {
		return repository.Statistics{}, f.failStatistics
	}

	f.mu.Lock()
	defer f.mu.Unlock()

	stats := repository.Statistics{
		Appeals: repository.DecisionCounts{ByType: map[string]int{}},
		Conduct: repository.PenaltyCounts{ByType: map[string]int{}},
	}
	for _, match := range f.matches {
		if match.ClubID != clubID {
			continue
		}
		stats.Matches.Total++
		switch match.Projection.Status {
		case domain.StatusCompleted:
			stats.Matches.Completed++
		case domain.StatusInProgress:
			stats.Matches.InProgress++
		case domain.StatusArchived:
			stats.Matches.Archived++
		}
		stats.Rallies.Points += match.Projection.Stats.PointCount
	}
	return stats, nil
}

func cloneMatch(match domain.Match) domain.Match {
	match.Events = append([]domain.Event(nil), match.Events...)
	return match
}

// --- players --------------------------------------------------------------

type fakePlayerStore struct {
	mu      sync.Mutex
	players map[string]domain.Player
}

func newFakePlayerStore() *fakePlayerStore {
	return &fakePlayerStore{players: map[string]domain.Player{}}
}

func (f *fakePlayerStore) Create(_ context.Context, player domain.Player) error {
	f.mu.Lock()
	defer f.mu.Unlock()

	// Reproduces the unique (clubId, normalizedName) index.
	for _, existing := range f.players {
		if existing.ClubID == player.ClubID && existing.NormalizedName == player.NormalizedName {
			return repository.ErrDuplicate
		}
	}
	f.players[key(player.ClubID, player.ID)] = player
	return nil
}

func (f *fakePlayerStore) Get(_ context.Context, clubID, playerID string) (domain.Player, error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	player, ok := f.players[key(clubID, playerID)]
	if !ok {
		return domain.Player{}, repository.ErrNotFound
	}
	return player, nil
}

func (f *fakePlayerStore) List(
	_ context.Context,
	clubID, search string,
	_ *repository.Cursor,
	limit int,
) (repository.Page[domain.Player], error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	normalised := domain.NormaliseName(search)
	var items []domain.Player
	for _, player := range f.players {
		if player.ClubID != clubID {
			continue
		}
		if normalised != "" && !strings.HasPrefix(player.NormalizedName, normalised) {
			continue
		}
		items = append(items, player)
	}
	sort.Slice(items, func(i, j int) bool { return items[i].ID < items[j].ID })
	if len(items) > limit {
		items = items[:limit]
	}
	if items == nil {
		items = []domain.Player{}
	}
	return repository.Page[domain.Player]{Items: items}, nil
}

func (f *fakePlayerStore) ResolveByName(_ context.Context, clubID, name string) (domain.Player, error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	normalised := domain.NormaliseName(name)
	if normalised == "" {
		return domain.Player{}, repository.ErrNotFound
	}

	for _, player := range f.players {
		if player.ClubID != clubID || player.MergedInto != "" {
			continue
		}
		if player.NormalizedName == normalised {
			return player, nil
		}
		for _, alias := range player.Aliases {
			if alias == normalised {
				return player, nil
			}
		}
	}
	return domain.Player{}, repository.ErrNotFound
}

func (f *fakePlayerStore) Update(
	_ context.Context,
	clubID, playerID string,
	set bson.M,
	addAliases []string,
	now time.Time,
) (domain.Player, error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	player, ok := f.players[key(clubID, playerID)]
	if !ok {
		return domain.Player{}, repository.ErrNotFound
	}

	if name, ok := set["normalizedName"].(string); ok {
		for id, other := range f.players {
			if id != key(clubID, playerID) && other.ClubID == clubID && other.NormalizedName == name {
				return domain.Player{}, repository.ErrDuplicate
			}
		}
		player.NormalizedName = name
	}
	if name, ok := set["fullName"].(string); ok {
		player.FullName = name
	}
	if club, ok := set["club"].(string); ok {
		player.Club = club
	}
	if country, ok := set["country"].(string); ok {
		player.Country = country
	}

	for _, alias := range addAliases {
		if !contains(player.Aliases, alias) {
			player.Aliases = append(player.Aliases, alias)
		}
	}
	player.UpdatedAt = now

	f.players[key(clubID, playerID)] = player
	return player, nil
}

func (f *fakePlayerStore) Merge(_ context.Context, clubID, fromID, intoID string, now time.Time) error {
	f.mu.Lock()
	defer f.mu.Unlock()

	from, ok := f.players[key(clubID, fromID)]
	if !ok {
		return repository.ErrNotFound
	}
	into, ok := f.players[key(clubID, intoID)]
	if !ok {
		return repository.ErrNotFound
	}

	for _, alias := range append([]string{from.NormalizedName}, from.Aliases...) {
		if !contains(into.Aliases, alias) {
			into.Aliases = append(into.Aliases, alias)
		}
	}
	if into.Club == "" {
		into.Club = from.Club
	}
	if into.Country == "" {
		into.Country = from.Country
	}
	into.UpdatedAt = now
	from.MergedInto = intoID
	from.UpdatedAt = now

	f.players[key(clubID, intoID)] = into
	f.players[key(clubID, fromID)] = from
	return nil
}

func contains(values []string, needle string) bool {
	for _, value := range values {
		if value == needle {
			return true
		}
	}
	return false
}

// --- tournaments, memberships, clubs --------------------------------------

type fakeTournamentStore struct {
	mu          sync.Mutex
	tournaments map[string]domain.Tournament
}

func newFakeTournamentStore() *fakeTournamentStore {
	return &fakeTournamentStore{tournaments: map[string]domain.Tournament{}}
}

func (f *fakeTournamentStore) Create(_ context.Context, tournament domain.Tournament) error {
	f.mu.Lock()
	defer f.mu.Unlock()

	if _, exists := f.tournaments[key(tournament.ClubID, tournament.ID)]; exists {
		return repository.ErrDuplicate
	}
	f.tournaments[key(tournament.ClubID, tournament.ID)] = tournament
	return nil
}

func (f *fakeTournamentStore) Get(_ context.Context, clubID, id string) (domain.Tournament, error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	tournament, ok := f.tournaments[key(clubID, id)]
	if !ok {
		return domain.Tournament{}, repository.ErrNotFound
	}
	return tournament, nil
}

func (f *fakeTournamentStore) List(
	_ context.Context,
	clubID string,
	_ *repository.Cursor,
	limit int,
) (repository.Page[domain.Tournament], error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	var items []domain.Tournament
	for _, tournament := range f.tournaments {
		if tournament.ClubID == clubID {
			items = append(items, tournament)
		}
	}
	sort.Slice(items, func(i, j int) bool { return items[i].ID < items[j].ID })
	if len(items) > limit {
		items = items[:limit]
	}
	if items == nil {
		items = []domain.Tournament{}
	}
	return repository.Page[domain.Tournament]{Items: items}, nil
}

func (f *fakeTournamentStore) Update(
	_ context.Context,
	clubID, id string,
	set bson.M,
	now time.Time,
) (domain.Tournament, error) {
	f.mu.Lock()
	defer f.mu.Unlock()

	tournament, ok := f.tournaments[key(clubID, id)]
	if !ok {
		return domain.Tournament{}, repository.ErrNotFound
	}
	if name, ok := set["name"].(string); ok {
		tournament.Name = name
	}
	if division, ok := set["division"].(string); ok {
		tournament.Division = division
	}
	if venue, ok := set["venue"].(string); ok {
		tournament.Venue = venue
	}
	tournament.UpdatedAt = now

	f.tournaments[key(clubID, id)] = tournament
	return tournament, nil
}

type fakeMembershipStore struct {
	byUser map[string][]domain.Membership
	err    error
}

func (f *fakeMembershipStore) ListByUser(_ context.Context, userID string) ([]domain.Membership, error) {
	if f.err != nil {
		return nil, f.err
	}
	return f.byUser[userID], nil
}

type fakeClubStore struct {
	clubs map[string]domain.Club
}

func (f *fakeClubStore) Get(_ context.Context, clubID string) (domain.Club, error) {
	club, ok := f.clubs[clubID]
	if !ok {
		return domain.Club{}, repository.ErrNotFound
	}
	return club, nil
}
