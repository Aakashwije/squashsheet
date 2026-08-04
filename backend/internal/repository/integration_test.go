package repository_test

import (
	"context"
	"fmt"
	"os"
	"testing"
	"time"

	"github.com/google/uuid"
	"go.mongodb.org/mongo-driver/v2/bson"

	"github.com/Aakashwije/squashsheet/backend/internal/config"
	"github.com/Aakashwije/squashsheet/backend/internal/domain"
	"github.com/Aakashwije/squashsheet/backend/internal/repository"
	"github.com/Aakashwije/squashsheet/backend/internal/scoring"
)

// These tests need a real MongoDB, because what they check is the part the
// in-memory fakes cannot stand in for: the unique indexes, the conditional
// update that guards a version, keyset pagination, and the statistics
// aggregation pipeline.
//
// They are skipped unless MONGO_TEST_URI is set:
//
//	make compose-up            # starts MongoDB on localhost:27017
//	make test-integration      # runs with MONGO_TEST_URI set
//
// Skipping is the documented behaviour, not a silent pass — a skipped run
// prints why, and `go test ./...` still runs every other suite.

const skipReason = "MONGO_TEST_URI is not set; start MongoDB (make compose-up) " +
	"and run `make test-integration` to include the repository integration tests"

var testStart = time.Date(2026, 8, 4, 9, 0, 0, 0, time.UTC).UTC()

// newStore connects to the test database and drops it, so each run starts
// clean and a failed run leaves its data behind for inspection.
func newStore(t *testing.T) *repository.Store {
	t.Helper()

	uri := os.Getenv("MONGO_TEST_URI")
	if uri == "" {
		t.Skip(skipReason)
	}

	// A database per test keeps parallel packages from colliding.
	database := "squashsheet_test_" + uuid.NewString()[:8]

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	store, err := repository.Connect(ctx, config.Mongo{
		URI:            uri,
		Database:       database,
		ConnectTimeout: 10 * time.Second,
		QueryTimeout:   10 * time.Second,
	})
	if err != nil {
		t.Fatalf("connect to %s: %v", uri, err)
	}

	if err := store.Migrate(ctx); err != nil {
		t.Fatalf("migrate: %v", err)
	}

	t.Cleanup(func() {
		cleanupCtx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		if err := store.Database().Drop(cleanupCtx); err != nil {
			t.Logf("could not drop %s: %v", database, err)
		}
		if err := store.Close(cleanupCtx); err != nil {
			t.Logf("could not disconnect: %v", err)
		}
	})

	return store
}

func testMatch(clubID string, createdAt time.Time) domain.Match {
	id := uuid.NewString()
	setup := scoring.Setup{
		MatchID: id, CreatedAt: createdAt, Mode: scoring.ModeRegular,
		BestOf:      scoring.BestOfThree,
		PlayerA:     scoring.PlayerRef{ID: "pa", FullName: "Ali Farag"},
		PlayerB:     scoring.PlayerRef{ID: "pb", FullName: "Diego Elias"},
		FirstServer: scoring.SideA, FirstServiceBox: scoring.BoxRight,
	}
	projection, err := domain.BuildProjection(setup, nil, false)
	if err != nil {
		panic(err)
	}

	return domain.Match{
		ID: id, ClubID: clubID, CreatedBy: "referee-1",
		Setup: setup, Events: []domain.Event{}, Projection: projection,
		Version: 0, CreatedAt: createdAt, UpdatedAt: createdAt,
	}
}

func rallyEvent(version int64, winner scoring.Side) domain.Event {
	return domain.Event{
		ID: uuid.NewString(), Kind: domain.KindRally, Version: version,
		ActorID: "referee-1", ClientID: "device-1", ClientSequence: version,
		OccurredAt: testStart, ReceivedAt: testStart,
		Payload: domain.EventPayload{Winner: winner, ServedFrom: scoring.BoxRight},
	}
}

// --- schema ---------------------------------------------------------------

func TestMigrateIsIdempotentAndCreatesTheRequiredIndexes(t *testing.T) {
	store := newStore(t)
	ctx := context.Background()

	// Startup runs on every boot, so it must survive being run twice.
	if err := store.Migrate(ctx); err != nil {
		t.Fatalf("second migrate: %v", err)
	}

	want := map[string][]string{
		"matches": {
			"club_updated", "club_status_completed", "club_tournament_updated",
			"club_status_updated", "club_playerA_updated", "club_playerB_updated",
		},
		"players":     {"club_normalized_name_unique", "club_aliases", "club_updated"},
		"tournaments": {"club_updated"},
		"memberships": {"club_user_unique", "by_user"},
	}

	for collection, names := range want {
		cursor, err := store.Database().Collection(collection).Indexes().List(ctx)
		if err != nil {
			t.Fatalf("%s: list indexes: %v", collection, err)
		}

		var indexes []bson.M
		if err := cursor.All(ctx, &indexes); err != nil {
			t.Fatal(err)
		}

		found := map[string]bool{}
		for _, index := range indexes {
			if name, ok := index["name"].(string); ok {
				found[name] = true
			}
		}
		for _, name := range names {
			if !found[name] {
				t.Errorf("%s is missing index %q (have %v)", collection, name, found)
			}
		}
	}
}

func TestCollectionValidatorRejectsAMalformedMatch(t *testing.T) {
	store := newStore(t)
	ctx := context.Background()

	// Bypasses the service layer entirely: this is the backstop that catches a
	// document written by a future bug or a hand-edit in the shell.
	_, err := store.Database().Collection("matches").InsertOne(ctx, bson.M{
		"_id":    uuid.NewString(),
		"clubId": "club-a",
		// no createdBy, setup, events, projection, version, timestamps
	})
	if err == nil {
		t.Fatal("the validator accepted a match with no setup or projection")
	}
}

// --- matches --------------------------------------------------------------

func TestMatchReadsAreScopedToTheClub(t *testing.T) {
	store := newStore(t)
	ctx := context.Background()

	match := testMatch("club-a", testStart)
	if err := store.Matches.Create(ctx, match); err != nil {
		t.Fatal(err)
	}

	if _, err := store.Matches.Get(ctx, "club-a", match.ID); err != nil {
		t.Fatalf("the owning club cannot read its match: %v", err)
	}

	// Another club naming the id exactly gets the same answer as for a match
	// that does not exist.
	if _, err := store.Matches.Get(ctx, "club-b", match.ID); err != repository.ErrNotFound {
		t.Fatalf("cross-club read returned %v, want ErrNotFound", err)
	}

	page, err := store.Matches.List(ctx, "club-b", repository.MatchFilter{}, nil, 25)
	if err != nil {
		t.Fatal(err)
	}
	if len(page.Items) != 0 {
		t.Fatalf("another club's list returned %d matches", len(page.Items))
	}
}

// TestAppendEventsIsGuardedByVersion is the concurrency control that keeps two
// devices from interleaving one scorecard.
func TestAppendEventsIsGuardedByVersion(t *testing.T) {
	store := newStore(t)
	ctx := context.Background()

	match := testMatch("club-a", testStart)
	if err := store.Matches.Create(ctx, match); err != nil {
		t.Fatal(err)
	}

	events := []domain.Event{rallyEvent(1, scoring.SideA)}
	projection, err := domain.BuildProjection(match.Setup, events, false)
	if err != nil {
		t.Fatal(err)
	}

	applied, err := store.Matches.AppendEvents(ctx, "club-a", match.ID, 0, events, projection, 1, testStart)
	if err != nil {
		t.Fatal(err)
	}
	if !applied {
		t.Fatal("the first append should apply")
	}

	// A second writer still holding version 0 must not land.
	stale := []domain.Event{rallyEvent(1, scoring.SideB)}
	applied, err = store.Matches.AppendEvents(ctx, "club-a", match.ID, 0, stale, projection, 1, testStart)
	if err != nil {
		t.Fatal(err)
	}
	if applied {
		t.Fatal("a stale-version append was applied")
	}

	stored, err := store.Matches.Get(ctx, "club-a", match.ID)
	if err != nil {
		t.Fatal(err)
	}
	if len(stored.Events) != 1 || stored.Version != 1 {
		t.Fatalf("log has %d events at version %d, want 1 and 1", len(stored.Events), stored.Version)
	}
}

func TestAppendEventsCannotCrossClubs(t *testing.T) {
	store := newStore(t)
	ctx := context.Background()

	match := testMatch("club-a", testStart)
	if err := store.Matches.Create(ctx, match); err != nil {
		t.Fatal(err)
	}

	events := []domain.Event{rallyEvent(1, scoring.SideB)}
	applied, err := store.Matches.AppendEvents(
		ctx, "club-b", match.ID, 0, events, match.Projection, 1, testStart)
	if err != nil {
		t.Fatal(err)
	}
	if applied {
		t.Fatal("another club wrote to this match")
	}

	stored, _ := store.Matches.Get(ctx, "club-a", match.ID)
	if len(stored.Events) != 0 {
		t.Fatal("the match was modified from another club")
	}
}

func TestCursorPaginationWalksEveryMatchExactlyOnce(t *testing.T) {
	store := newStore(t)
	ctx := context.Background()

	const total = 12
	seen := map[string]bool{}
	for i := range total {
		match := testMatch("club-a", testStart.Add(time.Duration(i)*time.Minute))
		match.UpdatedAt = testStart.Add(time.Duration(i) * time.Minute)
		if err := store.Matches.Create(ctx, match); err != nil {
			t.Fatal(err)
		}
	}

	var cursor *repository.Cursor
	pages := 0
	for {
		page, err := store.Matches.List(ctx, "club-a", repository.MatchFilter{}, cursor, 5)
		if err != nil {
			t.Fatal(err)
		}
		pages++

		for _, match := range page.Items {
			if seen[match.ID] {
				t.Fatalf("match %s appeared on two pages", match.ID)
			}
			seen[match.ID] = true
		}

		if page.NextCursor == "" {
			break
		}
		decoded, err := repository.DecodeCursor(page.NextCursor)
		if err != nil {
			t.Fatal(err)
		}
		cursor = &decoded

		if pages > total {
			t.Fatal("pagination did not terminate")
		}
	}

	if len(seen) != total {
		t.Fatalf("walked %d matches, want %d", len(seen), total)
	}
}

func TestMatchFiltersNarrowTheList(t *testing.T) {
	store := newStore(t)
	ctx := context.Background()

	tournamentID := uuid.NewString()

	inTournament := testMatch("club-a", testStart)
	inTournament.Setup.TournamentID = tournamentID
	if err := store.Matches.Create(ctx, inTournament); err != nil {
		t.Fatal(err)
	}

	other := testMatch("club-a", testStart.Add(time.Minute))
	other.Setup.PlayerB = scoring.PlayerRef{ID: "pc", FullName: "Paul Coll"}
	if err := store.Matches.Create(ctx, other); err != nil {
		t.Fatal(err)
	}

	cases := map[string]struct {
		filter repository.MatchFilter
		want   int
	}{
		"by tournament":       {repository.MatchFilter{TournamentID: tournamentID}, 1},
		"by player on side A": {repository.MatchFilter{PlayerID: "pa"}, 2},
		"by player on side B": {repository.MatchFilter{PlayerID: "pc"}, 1},
		"by status":           {repository.MatchFilter{Status: domain.StatusInProgress}, 2},
		"by absent status":    {repository.MatchFilter{Status: domain.StatusCompleted}, 0},
	}

	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			page, err := store.Matches.List(ctx, "club-a", tc.filter, nil, 25)
			if err != nil {
				t.Fatal(err)
			}
			if len(page.Items) != tc.want {
				t.Fatalf("got %d matches, want %d", len(page.Items), tc.want)
			}
		})
	}
}

func TestStatisticsAggregatesStoredCounters(t *testing.T) {
	store := newStore(t)
	ctx := context.Background()

	// One completed match in our club, one in someone else's.
	for _, clubID := range []string{"club-a", "club-b"} {
		match := testMatch(clubID, testStart)

		var events []domain.Event
		box := scoring.BoxRight
		for i := range 22 {
			event := rallyEvent(int64(i+1), scoring.SideA)
			event.Payload.ServedFrom = box
			box = box.Other()
			events = append(events, event)
		}

		projection, err := domain.BuildProjection(match.Setup, events, false)
		if err != nil {
			t.Fatal(err)
		}
		match.Events = events
		match.Projection = projection
		match.Version = int64(len(events))
		if err := store.Matches.Create(ctx, match); err != nil {
			t.Fatal(err)
		}
	}

	stats, err := store.Matches.Statistics(ctx, "club-a", repository.MatchFilter{})
	if err != nil {
		t.Fatal(err)
	}

	if stats.Matches.Total != 1 || stats.Matches.Completed != 1 {
		t.Fatalf("matches %+v, want 1 total and 1 completed", stats.Matches)
	}
	if stats.Rallies.Points != 22 {
		t.Errorf("points %d, want 22", stats.Rallies.Points)
	}
	if stats.Games.Completed != 2 {
		t.Errorf("completed games %d, want 2", stats.Games.Completed)
	}

	// An empty club is zeroes, not an error.
	empty, err := store.Matches.Statistics(ctx, "club-with-nothing", repository.MatchFilter{})
	if err != nil {
		t.Fatal(err)
	}
	if empty.Matches.Total != 0 || empty.Appeals.ByType == nil {
		t.Fatalf("an empty club should aggregate to zero, got %+v", empty)
	}
}

func TestStatisticsCountsAppealsAndConductByType(t *testing.T) {
	store := newStore(t)
	ctx := context.Background()

	match := testMatch("club-a", testStart)
	events := []domain.Event{
		{
			ID: uuid.NewString(), Kind: domain.KindAppeal, Version: 1,
			OccurredAt: testStart, ReceivedAt: testStart,
			Payload: domain.EventPayload{
				By: scoring.SideA, Decision: scoring.DecisionStroke,
				ServedFrom: scoring.BoxRight,
			},
		},
		{
			ID: uuid.NewString(), Kind: domain.KindConduct, Version: 2,
			OccurredAt: testStart, ReceivedAt: testStart,
			Payload: domain.EventPayload{
				Against: scoring.SideB, Penalty: scoring.ConductWarning,
				ServedFrom: scoring.BoxLeft,
			},
		},
	}

	projection, err := domain.BuildProjection(match.Setup, events, false)
	if err != nil {
		t.Fatal(err)
	}
	match.Events = events
	match.Projection = projection
	match.Version = 2
	if err := store.Matches.Create(ctx, match); err != nil {
		t.Fatal(err)
	}

	stats, err := store.Matches.Statistics(ctx, "club-a", repository.MatchFilter{})
	if err != nil {
		t.Fatal(err)
	}

	if stats.Appeals.ByType[string(scoring.DecisionStroke)] != 1 {
		t.Errorf("appeals by type %v", stats.Appeals.ByType)
	}
	if stats.Conduct.ByType[string(scoring.ConductWarning)] != 1 {
		t.Errorf("conduct by type %v", stats.Conduct.ByType)
	}
}

// --- players --------------------------------------------------------------

func TestPlayerNameIsUniqueWithinAClubOnly(t *testing.T) {
	store := newStore(t)
	ctx := context.Background()

	first := domain.Player{
		ID: uuid.NewString(), ClubID: "club-a",
		FullName: "Ali Farag", NormalizedName: "ali farag",
		Aliases: []string{"ali farag"}, CreatedAt: testStart, UpdatedAt: testStart,
	}
	if err := store.Players.Create(ctx, first); err != nil {
		t.Fatal(err)
	}

	// The unique index is what stops two devices creating the same person.
	duplicate := first
	duplicate.ID = uuid.NewString()
	if err := store.Players.Create(ctx, duplicate); err != repository.ErrDuplicate {
		t.Fatalf("duplicate create returned %v, want ErrDuplicate", err)
	}

	// The same name at a different club is a different person.
	elsewhere := first
	elsewhere.ID = uuid.NewString()
	elsewhere.ClubID = "club-b"
	if err := store.Players.Create(ctx, elsewhere); err != nil {
		t.Fatalf("the same name in another club was rejected: %v", err)
	}
}

func TestResolveByNameFollowsAliasesAndMerges(t *testing.T) {
	store := newStore(t)
	ctx := context.Background()

	survivor := domain.Player{
		ID: uuid.NewString(), ClubID: "club-a",
		FullName: "Mohamed Elshorbagy", NormalizedName: "mohamed elshorbagy",
		Aliases: []string{"mohamed elshorbagy"}, CreatedAt: testStart, UpdatedAt: testStart,
	}
	duplicate := domain.Player{
		ID: uuid.NewString(), ClubID: "club-a",
		FullName: "M. Elshorbagy", NormalizedName: "m. elshorbagy",
		Aliases: []string{"m. elshorbagy"}, Country: "EGY",
		CreatedAt: testStart, UpdatedAt: testStart,
	}
	for _, player := range []domain.Player{survivor, duplicate} {
		if err := store.Players.Create(ctx, player); err != nil {
			t.Fatal(err)
		}
	}

	if err := store.Players.Merge(ctx, "club-a", duplicate.ID, survivor.ID, testStart); err != nil {
		t.Fatal(err)
	}

	resolved, err := store.Players.ResolveByName(ctx, "club-a", "M. ELSHORBAGY")
	if err != nil {
		t.Fatal(err)
	}
	if resolved.ID != survivor.ID {
		t.Fatalf("the merged spelling resolves to %s, want the survivor %s", resolved.ID, survivor.ID)
	}
	if resolved.Country != "EGY" {
		t.Errorf("the survivor did not absorb the missing detail: %q", resolved.Country)
	}

	// The retired record is kept, so ids already written into stored matches
	// never dangle.
	retired, err := store.Players.Get(ctx, "club-a", duplicate.ID)
	if err != nil {
		t.Fatalf("the merged-away record was deleted: %v", err)
	}
	if retired.MergedInto != survivor.ID {
		t.Errorf("mergedInto %q", retired.MergedInto)
	}

	if _, err := store.Players.ResolveByName(ctx, "club-b", "M. Elshorbagy"); err != repository.ErrNotFound {
		t.Fatalf("resolution crossed a club boundary: %v", err)
	}
}

func TestPlayerSearchIsAnchoredAndEscaped(t *testing.T) {
	store := newStore(t)
	ctx := context.Background()

	for _, name := range []string{"Ali Farag", "Alison Waters", "Diego Elias", "O'Brien (Jr.)"} {
		player := domain.Player{
			ID: uuid.NewString(), ClubID: "club-a",
			FullName: name, NormalizedName: domain.NormaliseName(name),
			Aliases:   []string{domain.NormaliseName(name)},
			CreatedAt: testStart, UpdatedAt: testStart,
		}
		if err := store.Players.Create(ctx, player); err != nil {
			t.Fatal(err)
		}
	}

	page, err := store.Players.List(ctx, "club-a", "ali", nil, 25)
	if err != nil {
		t.Fatal(err)
	}
	if len(page.Items) != 2 {
		t.Fatalf("search for %q returned %d players, want 2", "ali", len(page.Items))
	}

	// Regex metacharacters in a name are searched literally, not compiled.
	literal, err := store.Players.List(ctx, "club-a", "o'brien (jr.)", nil, 25)
	if err != nil {
		t.Fatalf("a name with regex characters broke the search: %v", err)
	}
	if len(literal.Items) != 1 {
		t.Fatalf("literal search returned %d players, want 1", len(literal.Items))
	}
}

// --- memberships ----------------------------------------------------------

func TestMembershipUpsertIsUniquePerClubAndUser(t *testing.T) {
	store := newStore(t)
	ctx := context.Background()

	membership := domain.Membership{
		ID: uuid.NewString(), ClubID: "club-a", UserID: "user-1",
		Role: domain.RoleReferee, CreatedAt: testStart, UpdatedAt: testStart,
	}
	if err := store.Members.Upsert(ctx, membership); err != nil {
		t.Fatal(err)
	}

	// Re-roling the same person updates rather than adding a second row.
	promoted := membership
	promoted.ID = uuid.NewString()
	promoted.Role = domain.RoleAdmin
	promoted.UpdatedAt = testStart.Add(time.Hour)
	if err := store.Members.Upsert(ctx, promoted); err != nil {
		t.Fatal(err)
	}

	memberships, err := store.Members.ListByUser(ctx, "user-1")
	if err != nil {
		t.Fatal(err)
	}
	if len(memberships) != 1 {
		t.Fatalf("user has %d memberships, want 1", len(memberships))
	}
	if memberships[0].Role != domain.RoleAdmin {
		t.Errorf("role %q, want admin", memberships[0].Role)
	}
	if memberships[0].ID != membership.ID {
		t.Error("the upsert replaced the membership id")
	}
}

// --- tournaments ----------------------------------------------------------

func TestTournamentScopingAndUpdate(t *testing.T) {
	store := newStore(t)
	ctx := context.Background()

	tournament := domain.Tournament{
		ID: uuid.NewString(), ClubID: "club-a", Name: "Club Championship",
		CreatedAt: testStart, UpdatedAt: testStart,
	}
	if err := store.Tourneys.Create(ctx, tournament); err != nil {
		t.Fatal(err)
	}

	if _, err := store.Tourneys.Get(ctx, "club-b", tournament.ID); err != repository.ErrNotFound {
		t.Fatalf("cross-club read returned %v", err)
	}

	updated, err := store.Tourneys.Update(ctx, "club-a", tournament.ID,
		bson.M{"name": "Club Championship 2026"}, testStart.Add(time.Hour))
	if err != nil {
		t.Fatal(err)
	}
	if updated.Name != "Club Championship 2026" {
		t.Errorf("name %q", updated.Name)
	}

	if _, err := store.Tourneys.Update(ctx, "club-b", tournament.ID,
		bson.M{"name": "hijacked"}, testStart); err != repository.ErrNotFound {
		t.Fatalf("cross-club update returned %v", err)
	}
}

// --- cursors --------------------------------------------------------------

func TestCursorRoundTripsThroughMillisecondPrecision(t *testing.T) {
	// MongoDB stores dates to the millisecond, so a cursor carrying finer
	// precision would never match the value it came from.
	original := time.Date(2026, 8, 4, 9, 0, 0, 123_456_789, time.UTC)
	id := uuid.NewString()

	decoded, err := repository.DecodeCursor(repository.EncodeCursor(original, id))
	if err != nil {
		t.Fatal(err)
	}
	if decoded.ID != id {
		t.Errorf("id %q", decoded.ID)
	}
	if !decoded.UpdatedAt.Equal(original.Truncate(time.Millisecond)) {
		t.Errorf("timestamp %v, want %v", decoded.UpdatedAt, original.Truncate(time.Millisecond))
	}

	for _, bad := range []string{"not-base64!!", "", "YWJj"} {
		if _, err := repository.DecodeCursor(bad); err == nil {
			t.Errorf("cursor %q was accepted", bad)
		}
	}
}

func TestMain(m *testing.M) {
	code := m.Run()
	if os.Getenv("MONGO_TEST_URI") == "" {
		fmt.Fprintln(os.Stderr, "repository integration tests skipped: "+skipReason)
	}
	os.Exit(code)
}
