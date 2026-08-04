// Package service holds the application logic that sits between HTTP and
// MongoDB.
//
// Two rules run through everything here:
//
//   - Identity and tenancy come from the verified token and the stored
//     membership, never from the request body.
//   - Derived state is derived. A projection is always rebuilt from the setup
//     and the event log; a client-supplied score is ignored.
package service

import (
	"context"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"

	"github.com/Aakashwije/squashsheet/backend/internal/auth"
	"github.com/Aakashwije/squashsheet/backend/internal/domain"
	"github.com/Aakashwije/squashsheet/backend/internal/repository"
	"github.com/google/uuid"
)

// The services depend on these interfaces rather than on the Mongo repositories
// directly. That is what lets the sync rules — idempotency, version conflicts,
// tenant isolation — be tested against an in-memory store, so the cases that
// matter most run in `go test ./...` with no database present.

// MatchStore is the persistence MatchService needs.
type MatchStore interface {
	Create(ctx context.Context, match domain.Match) error
	Get(ctx context.Context, clubID, matchID string) (domain.Match, error)
	List(ctx context.Context, clubID string, filter repository.MatchFilter,
		cursor *repository.Cursor, limit int) (repository.Page[domain.Match], error)
	AppendEvents(ctx context.Context, clubID, matchID string, expectedVersion int64,
		events []domain.Event, projection domain.Projection, newVersion int64,
		now time.Time) (bool, error)
	SetArchived(ctx context.Context, clubID, matchID string, expectedVersion int64,
		projection domain.Projection, now time.Time) (bool, error)
	Statistics(ctx context.Context, clubID string, filter repository.MatchFilter) (repository.Statistics, error)
}

// PlayerStore is the persistence PlayerService needs.
type PlayerStore interface {
	Create(ctx context.Context, player domain.Player) error
	Get(ctx context.Context, clubID, playerID string) (domain.Player, error)
	List(ctx context.Context, clubID, search string, cursor *repository.Cursor,
		limit int) (repository.Page[domain.Player], error)
	ResolveByName(ctx context.Context, clubID, name string) (domain.Player, error)
	Update(ctx context.Context, clubID, playerID string, set bson.M,
		addAliases []string, now time.Time) (domain.Player, error)
	Merge(ctx context.Context, clubID, fromID, intoID string, now time.Time) error
}

// TournamentStore is the persistence TournamentService needs.
type TournamentStore interface {
	Create(ctx context.Context, tournament domain.Tournament) error
	Get(ctx context.Context, clubID, id string) (domain.Tournament, error)
	List(ctx context.Context, clubID string, cursor *repository.Cursor,
		limit int) (repository.Page[domain.Tournament], error)
	Update(ctx context.Context, clubID, id string, set bson.M, now time.Time) (domain.Tournament, error)
}

// MembershipStore and ClubStore back IdentityService.
type MembershipStore interface {
	ListByUser(ctx context.Context, userID string) ([]domain.Membership, error)
}

type ClubStore interface {
	Get(ctx context.Context, clubID string) (domain.Club, error)
}

// Clock is injectable so tests can pin server timestamps.
type Clock func() time.Time

// IDGenerator mints server-side identifiers.
type IDGenerator func() string

// Limits mirrors the configured request bounds the service needs to enforce.
type Limits struct {
	MaxSyncBatch    int
	MaxPageSize     int
	DefaultPageSize int
}

// Services bundles the application services.
type Services struct {
	Matches     *MatchService
	Players     *PlayerService
	Tournaments *TournamentService
	Identity    *IdentityService
}

func New(store *repository.Store, limits Limits, clock Clock, newID IDGenerator) *Services {
	return NewWithStores(Stores{
		Matches:     store.Matches,
		Players:     store.Players,
		Tournaments: store.Tourneys,
		Memberships: store.Members,
		Clubs:       store.Clubs,
	}, limits, clock, newID)
}

// Stores is the persistence the services need, as interfaces.
type Stores struct {
	Matches     MatchStore
	Players     PlayerStore
	Tournaments TournamentStore
	Memberships MembershipStore
	Clubs       ClubStore
}

// NewWithStores builds the services over any implementation of the store
// interfaces. Production wiring goes through New; the HTTP tests use this to
// run the real handlers and services against in-memory stores.
func NewWithStores(stores Stores, limits Limits, clock Clock, newID IDGenerator) *Services {
	if clock == nil {
		clock = func() time.Time { return time.Now().UTC() }
	}
	if newID == nil {
		newID = func() string { return uuid.NewString() }
	}

	return &Services{
		Matches: &MatchService{
			matches: stores.Matches,
			limits:  limits,
			now:     clock,
			newID:   newID,
		},
		Players: &PlayerService{
			players: stores.Players,
			limits:  limits,
			now:     clock,
			newID:   newID,
		},
		Tournaments: &TournamentService{
			tournaments: stores.Tournaments,
			limits:      limits,
			now:         clock,
			newID:       newID,
		},
		Identity: &IdentityService{
			members: stores.Memberships,
			clubs:   stores.Clubs,
		},
	}
}

// pageSize clamps a caller-supplied page size to the configured maximum.
// A caller asking for a million rows gets the maximum, not an error, because
// the useful response is a page.
func (l Limits) pageSize(requested int) int {
	if requested <= 0 {
		return l.DefaultPageSize
	}
	if requested > l.MaxPageSize {
		return l.MaxPageSize
	}
	return requested
}

// requireClub checks the caller belongs to the club a request is scoped to.
//
// Every club-scoped service call starts here, and the clubId used for the query
// is the one returned by this function — never a value from the body — so a
// caller cannot reach another club's data by naming it.
func requireClub(identity auth.Identity, clubID string) (domain.Role, error) {
	if clubID == "" {
		return "", domain.Validationf("no club selected: send X-Club-Id, or join a club")
	}
	role, ok := identity.RoleIn(clubID)
	if !ok {
		// Deliberately the same answer as a club that does not exist.
		return "", domain.NotFoundf("club not found")
	}
	return role, nil
}

// requireWriter authorises a mutating call.
func requireWriter(identity auth.Identity, clubID string) (domain.Role, error) {
	role, err := requireClub(identity, clubID)
	if err != nil {
		return "", err
	}
	if !role.CanWrite() {
		return "", domain.Forbiddenf("role %q is read-only", role)
	}
	return role, nil
}

// requireAdmin authorises a club-administration call.
func requireAdmin(identity auth.Identity, clubID string) (domain.Role, error) {
	role, err := requireClub(identity, clubID)
	if err != nil {
		return "", err
	}
	if !role.CanAdminister() {
		return "", domain.Forbiddenf("role %q may not administer the club", role)
	}
	return role, nil
}

// validUUID reports whether a client-supplied identifier is a UUID.
//
// Public ids are UUID strings on both sides so the device can mint an id for a
// match it started offline and keep it after syncing. MongoDB ObjectIDs are
// never exposed.
func validUUID(value string) bool {
	_, err := uuid.Parse(value)
	return err == nil
}
