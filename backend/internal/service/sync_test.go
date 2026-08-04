package service

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/Aakashwije/squashsheet/backend/internal/auth"
	"github.com/Aakashwije/squashsheet/backend/internal/domain"
	"github.com/Aakashwije/squashsheet/backend/internal/scoring"
)

const (
	clubHome  = "11111111-1111-4111-8111-111111111111"
	clubRival = "22222222-2222-4222-8222-222222222222"
)

var testStart = time.Date(2026, 8, 4, 9, 0, 0, 0, time.UTC)

type harness struct {
	matches *fakeMatchStore
	service *MatchService
	tick    int
}

func newHarness(t *testing.T) *harness {
	t.Helper()

	store := newFakeMatchStore()
	h := &harness{matches: store}
	h.service = &MatchService{
		matches: store,
		limits:  Limits{MaxSyncBatch: 100, MaxPageSize: 100, DefaultPageSize: 25},
		now:     func() time.Time { h.tick++; return testStart.Add(time.Duration(h.tick) * time.Second) },
		newID:   uuid.NewString,
	}
	return h
}

func identity(userID, clubID string, role domain.Role) auth.Identity {
	return auth.Identity{
		UserID:       userID,
		ActiveClubID: clubID,
		Memberships: []domain.Membership{
			{ClubID: clubID, UserID: userID, Role: role},
		},
	}
}

func refereeOf(clubID string) auth.Identity { return identity("referee-1", clubID, domain.RoleReferee) }

func (h *harness) createMatch(t *testing.T, id auth.Identity, clubID string) domain.Match {
	t.Helper()

	match, _, err := h.service.Create(context.Background(), id, clubID, CreateMatchInput{
		BestOf:          scoring.BestOfThree,
		PlayerA:         scoring.PlayerRef{ID: "pa", FullName: "Player A"},
		PlayerB:         scoring.PlayerRef{ID: "pb", FullName: "Player B"},
		FirstServer:     scoring.SideA,
		FirstServiceBox: scoring.BoxRight,
		CreatedAt:       testStart,
	})
	if err != nil {
		t.Fatalf("create match: %v", err)
	}
	return match
}

// rally builds a rally event with a fresh id.
func rally(sequence int64, winner scoring.Side) IncomingEvent {
	return IncomingEvent{
		ID:             uuid.NewString(),
		Kind:           domain.KindRally,
		ClientSequence: sequence,
		OccurredAt:     testStart.Add(time.Duration(sequence) * time.Second),
		Payload:        domain.EventPayload{Winner: winner},
	}
}

func voidOf(sequence int64, targetID string) IncomingEvent {
	return IncomingEvent{
		ID:             uuid.NewString(),
		Kind:           domain.KindVoid,
		ClientSequence: sequence,
		OccurredAt:     testStart.Add(time.Duration(sequence) * time.Second),
		Payload:        domain.EventPayload{TargetEventID: targetID},
	}
}

func restoreOf(sequence int64, targetID string) IncomingEvent {
	return IncomingEvent{
		ID:             uuid.NewString(),
		Kind:           domain.KindRestore,
		ClientSequence: sequence,
		OccurredAt:     testStart.Add(time.Duration(sequence) * time.Second),
		Payload:        domain.EventPayload{TargetEventID: targetID},
	}
}

func (h *harness) sync(
	t *testing.T,
	id auth.Identity,
	clubID, matchID string,
	baseVersion int64,
	events ...IncomingEvent,
) SyncResult {
	t.Helper()

	result, err := h.service.Sync(context.Background(), id, clubID, matchID, SyncInput{
		BaseVersion: baseVersion,
		ClientID:    "device-1",
		Events:      events,
	})
	if err != nil {
		t.Fatalf("sync: %v", err)
	}
	return result
}

// --- idempotency ----------------------------------------------------------

func TestRetryingAnAcceptedBatchDoesNotDuplicateEvents(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	match := h.createMatch(t, referee, clubHome)

	first := rally(1, scoring.SideA)
	second := rally(2, scoring.SideA)

	initial := h.sync(t, referee, clubHome, match.ID, 0, first, second)
	if len(initial.AcceptedEventIDs) != 2 || initial.ServerVersion != 2 {
		t.Fatalf("first sync: accepted %v at version %d", initial.AcceptedEventIDs, initial.ServerVersion)
	}

	// The response was lost, so the device retries the identical batch from the
	// same base version.
	retry := h.sync(t, referee, clubHome, match.ID, 0, first, second)

	if len(retry.AcceptedEventIDs) != 0 {
		t.Errorf("retry accepted %v; nothing should be new", retry.AcceptedEventIDs)
	}
	if len(retry.DuplicateEventIDs) != 2 {
		t.Errorf("retry reported %d duplicates, want 2", len(retry.DuplicateEventIDs))
	}
	if retry.ServerVersion != 2 {
		t.Errorf("retry moved the version to %d, want 2", retry.ServerVersion)
	}

	stored, err := h.matches.Get(context.Background(), clubHome, match.ID)
	if err != nil {
		t.Fatal(err)
	}
	if len(stored.Events) != 2 {
		t.Fatalf("the log holds %d events after a retry, want 2", len(stored.Events))
	}
	if stored.Projection.Score.CurrentScoreA != 2 {
		t.Errorf("score is %d-%d after a retry, want 2-0",
			stored.Projection.Score.CurrentScoreA, stored.Projection.Score.CurrentScoreB)
	}
}

func TestPartiallyAppliedBatchResumesWithoutDuplicating(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	match := h.createMatch(t, referee, clubHome)

	first := rally(1, scoring.SideA)
	h.sync(t, referee, clubHome, match.ID, 0, first)

	// The device never saw the response, so it resends the first event along
	// with the next one, still from base version 0.
	second := rally(2, scoring.SideB)
	result := h.sync(t, referee, clubHome, match.ID, 0, first, second)

	if len(result.DuplicateEventIDs) != 1 || result.DuplicateEventIDs[0] != first.ID {
		t.Errorf("want the first event reported as duplicate, got %v", result.DuplicateEventIDs)
	}
	if len(result.AcceptedEventIDs) != 1 || result.AcceptedEventIDs[0] != second.ID {
		t.Errorf("want only the second event accepted, got %v", result.AcceptedEventIDs)
	}
	if result.ServerVersion != 2 {
		t.Errorf("server version %d, want 2", result.ServerVersion)
	}
}

// --- version conflicts ----------------------------------------------------

func TestStaleBaseVersionProducesAConflict(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	deskAdmin := identity("admin-1", clubHome, domain.RoleAdmin)
	match := h.createMatch(t, referee, clubHome)

	// The referee's device scores a rally.
	h.sync(t, referee, clubHome, match.ID, 0, rally(1, scoring.SideA))

	// A second device, still believing the match is at version 0, submits a
	// different rally.
	_, err := h.service.Sync(context.Background(), deskAdmin, clubHome, match.ID, SyncInput{
		BaseVersion: 0,
		ClientID:    "device-2",
		Events:      []IncomingEvent{rally(1, scoring.SideB)},
	})

	var conflict *ConflictError
	if !errors.As(err, &conflict) {
		t.Fatalf("want a ConflictError, got %v", err)
	}
	if conflict.ServerVersion != 1 {
		t.Errorf("conflict reports version %d, want 1", conflict.ServerVersion)
	}
	if len(conflict.EventsSinceBaseVersion) != 1 {
		t.Fatalf("conflict should carry the 1 event the client is missing, got %d",
			len(conflict.EventsSinceBaseVersion))
	}
	if conflict.Projection.Score.CurrentScoreA != 1 {
		t.Error("the conflict must carry the authoritative projection")
	}

	// The losing device's rally was not merged in.
	stored, _ := h.matches.Get(context.Background(), clubHome, match.ID)
	if len(stored.Events) != 1 {
		t.Fatalf("a conflicting write was merged: log holds %d events", len(stored.Events))
	}
	if stored.Projection.Score.CurrentScoreB != 0 {
		t.Error("the losing device's point reached the score")
	}
}

func TestConcurrentWriteDuringSyncIsAConflictNotAMerge(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	match := h.createMatch(t, referee, clubHome)

	// Another device lands a write between our read and our conditional
	// update, which is the race the version guard exists for.
	var fired bool
	h.matches.appendHook = func() {
		if fired {
			return
		}
		fired = true
		intruder := domain.Event{
			ID: uuid.NewString(), Kind: domain.KindRally, Version: 1,
			OccurredAt: testStart, ReceivedAt: testStart,
			Payload: domain.EventPayload{Winner: scoring.SideB, ServedFrom: scoring.BoxRight},
		}
		stored := h.matches.matches[key(clubHome, match.ID)]
		stored.Events = append(stored.Events, intruder)
		stored.Version = 1
		h.matches.matches[key(clubHome, match.ID)] = stored
	}

	_, err := h.service.Sync(context.Background(), referee, clubHome, match.ID, SyncInput{
		BaseVersion: 0,
		ClientID:    "device-1",
		Events:      []IncomingEvent{rally(1, scoring.SideA)},
	})

	var conflict *ConflictError
	if !errors.As(err, &conflict) {
		t.Fatalf("want a ConflictError, got %v", err)
	}

	stored, _ := h.matches.Get(context.Background(), clubHome, match.ID)
	if len(stored.Events) != 1 {
		t.Fatalf("log holds %d events; the losing batch must not have been appended", len(stored.Events))
	}
}

func TestBaseVersionAheadOfServerIsRejected(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	match := h.createMatch(t, referee, clubHome)

	_, err := h.service.Sync(context.Background(), referee, clubHome, match.ID, SyncInput{
		BaseVersion: 99,
		ClientID:    "device-1",
		Events:      []IncomingEvent{rally(1, scoring.SideA)},
	})

	appErr, ok := domain.AsError(err)
	if !ok || appErr.Code != domain.CodeValidation {
		t.Fatalf("want a validation error, got %v", err)
	}
}

// --- tenant isolation -----------------------------------------------------

func TestOneClubCannotReachAnotherClubsMatch(t *testing.T) {
	h := newHarness(t)
	homeReferee := refereeOf(clubHome)
	match := h.createMatch(t, homeReferee, clubHome)

	// A fully legitimate referee, at a different club, who knows the match id.
	outsider := refereeOf(clubRival)

	t.Run("get", func(t *testing.T) {
		_, err := h.service.Get(context.Background(), outsider, clubRival, match.ID)
		assertNotFound(t, err)
	})

	t.Run("get by naming the owning club", func(t *testing.T) {
		// Naming a club they are not a member of must not grant access, and
		// must not confirm the club exists either.
		_, err := h.service.Get(context.Background(), outsider, clubHome, match.ID)
		assertNotFound(t, err)
	})

	t.Run("sync", func(t *testing.T) {
		_, err := h.service.Sync(context.Background(), outsider, clubHome, match.ID, SyncInput{
			BaseVersion: 0,
			ClientID:    "device-x",
			Events:      []IncomingEvent{rally(1, scoring.SideA)},
		})
		assertNotFound(t, err)
	})

	t.Run("archive", func(t *testing.T) {
		_, err := h.service.Archive(context.Background(), outsider, clubHome, match.ID)
		assertNotFound(t, err)
	})

	t.Run("list", func(t *testing.T) {
		page, err := h.service.List(context.Background(), outsider, clubRival, ListInput{})
		if err != nil {
			t.Fatal(err)
		}
		if len(page.Items) != 0 {
			t.Fatalf("another club's list returned %d matches", len(page.Items))
		}
	})

	// The match is untouched.
	stored, _ := h.matches.Get(context.Background(), clubHome, match.ID)
	if len(stored.Events) != 0 {
		t.Fatal("an outsider modified the match")
	}
}

func assertNotFound(t *testing.T, err error) {
	t.Helper()

	appErr, ok := domain.AsError(err)
	if !ok || appErr.Code != domain.CodeNotFound {
		t.Fatalf("want not_found, got %v", err)
	}
}

// --- authorisation --------------------------------------------------------

func TestViewersAreReadOnly(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	match := h.createMatch(t, referee, clubHome)

	viewer := identity("viewer-1", clubHome, domain.RoleViewer)

	if _, err := h.service.Get(context.Background(), viewer, clubHome, match.ID); err != nil {
		t.Fatalf("a viewer should be able to read: %v", err)
	}

	_, err := h.service.Sync(context.Background(), viewer, clubHome, match.ID, SyncInput{
		BaseVersion: 0, ClientID: "device-v", Events: []IncomingEvent{rally(1, scoring.SideA)},
	})
	appErr, ok := domain.AsError(err)
	if !ok || appErr.Code != domain.CodeForbidden {
		t.Fatalf("a viewer must not score: got %v", err)
	}

	if _, _, err := h.service.Create(context.Background(), viewer, clubHome, CreateMatchInput{
		BestOf:      scoring.BestOfThree,
		PlayerA:     scoring.PlayerRef{ID: "pa", FullName: "A"},
		PlayerB:     scoring.PlayerRef{ID: "pb", FullName: "B"},
		FirstServer: scoring.SideA,
		CreatedAt:   testStart,
	}); err == nil {
		t.Fatal("a viewer must not create a match")
	}
}

func TestRefereeCannotArchiveSomeoneElsesMatch(t *testing.T) {
	h := newHarness(t)
	owner := identity("referee-owner", clubHome, domain.RoleReferee)
	match := h.createMatch(t, owner, clubHome)

	other := identity("referee-other", clubHome, domain.RoleReferee)
	_, err := h.service.Archive(context.Background(), other, clubHome, match.ID)
	appErr, ok := domain.AsError(err)
	if !ok || appErr.Code != domain.CodeForbidden {
		t.Fatalf("want forbidden, got %v", err)
	}

	admin := identity("admin-1", clubHome, domain.RoleAdmin)
	if _, err := h.service.Archive(context.Background(), admin, clubHome, match.ID); err != nil {
		t.Fatalf("an admin should be able to archive: %v", err)
	}
}

func TestArchivedMatchAcceptsNoFurtherEvents(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	match := h.createMatch(t, referee, clubHome)

	if _, err := h.service.Archive(context.Background(), referee, clubHome, match.ID); err != nil {
		t.Fatal(err)
	}

	_, err := h.service.Sync(context.Background(), referee, clubHome, match.ID, SyncInput{
		BaseVersion: 0, ClientID: "device-1", Events: []IncomingEvent{rally(1, scoring.SideA)},
	})
	appErr, ok := domain.AsError(err)
	if !ok || appErr.Code != domain.CodeConflict {
		t.Fatalf("want conflict, got %v", err)
	}
}

// --- void and restore -----------------------------------------------------

func TestVoidChangesTheProjectionWithoutDeletingHistory(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	match := h.createMatch(t, referee, clubHome)

	first := rally(1, scoring.SideA)
	second := rally(2, scoring.SideA)
	h.sync(t, referee, clubHome, match.ID, 0, first, second)

	// The marker undoes the last rally. On the device that pops the log; in the
	// cloud it appends a void.
	result := h.sync(t, referee, clubHome, match.ID, 2, voidOf(3, second.ID))

	if result.Projection.Score.CurrentScoreA != 1 {
		t.Errorf("score after the void is %d, want 1", result.Projection.Score.CurrentScoreA)
	}

	stored, _ := h.matches.Get(context.Background(), clubHome, match.ID)
	if len(stored.Events) != 3 {
		t.Fatalf("the log holds %d events; a void must add to it, never remove", len(stored.Events))
	}
	if !stored.HasEvent(second.ID) {
		t.Fatal("the voided event was deleted from the audit trail")
	}
	if stored.Projection.Stats.VoidedEvents != 1 {
		t.Errorf("voidedEvents is %d, want 1", stored.Projection.Stats.VoidedEvents)
	}

	// Redo: the same rally is restored, verbatim, with its original timestamp.
	redone := h.sync(t, referee, clubHome, match.ID, 3, restoreOf(4, second.ID))
	if redone.Projection.Score.CurrentScoreA != 2 {
		t.Errorf("score after the restore is %d, want 2", redone.Projection.Score.CurrentScoreA)
	}

	stored, _ = h.matches.Get(context.Background(), clubHome, match.ID)
	if len(stored.Events) != 4 {
		t.Fatalf("the log holds %d events after a restore, want 4", len(stored.Events))
	}
	for _, event := range stored.Events {
		if event.ID == second.ID && !event.OccurredAt.Equal(second.OccurredAt) {
			t.Error("a restore must not rewrite the original timestamp")
		}
	}
}

func TestVoidUnwindsACompletedMatch(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	match := h.createMatch(t, referee, clubHome)

	// Win a best-of-three 11-0, 11-0.
	var events []IncomingEvent
	for i := range 22 {
		events = append(events, rally(int64(i+1), scoring.SideA))
	}
	result := h.sync(t, referee, clubHome, match.ID, 0, events...)
	if result.Projection.Status != domain.StatusCompleted {
		t.Fatalf("match should be completed, got %s", result.Projection.Status)
	}

	// A completed match rejects new rallies...
	rejected := h.sync(t, referee, clubHome, match.ID, result.ServerVersion, rally(100, scoring.SideB))
	if len(rejected.RejectedEvents) != 1 {
		t.Fatalf("a rally on a completed match should be rejected, got %v", rejected.RejectedEvents)
	}

	// ...but voiding the deciding rally must still be allowed, because that is
	// how a marker corrects a mistaken match point.
	deciding := events[len(events)-1]
	unwound := h.sync(t, referee, clubHome, match.ID, result.ServerVersion, voidOf(101, deciding.ID))
	if unwound.Projection.Status != domain.StatusInProgress {
		t.Fatalf("voiding the deciding rally should reopen the match, got %s", unwound.Projection.Status)
	}
	if unwound.Projection.WinnerID != "" {
		t.Error("the match still has a winner after the deciding rally was voided")
	}
}

func TestVoidRejectsAnUnknownOrAlreadyVoidedTarget(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	match := h.createMatch(t, referee, clubHome)

	first := rally(1, scoring.SideA)
	h.sync(t, referee, clubHome, match.ID, 0, first)

	unknown := h.sync(t, referee, clubHome, match.ID, 1, voidOf(2, uuid.NewString()))
	if len(unknown.RejectedEvents) != 1 {
		t.Fatalf("voiding an unknown event should be rejected, got %v", unknown.RejectedEvents)
	}

	h.sync(t, referee, clubHome, match.ID, 1, voidOf(3, first.ID))
	twice := h.sync(t, referee, clubHome, match.ID, 2, voidOf(4, first.ID))
	if len(twice.RejectedEvents) != 1 {
		t.Fatalf("voiding the same event twice should be rejected, got %v", twice.RejectedEvents)
	}

	notVoided := h.sync(t, referee, clubHome, match.ID, 2, restoreOf(5, uuid.NewString()))
	if len(notVoided.RejectedEvents) != 1 {
		t.Fatalf("restoring an unknown event should be rejected, got %v", notVoided.RejectedEvents)
	}
}

// --- event validation -----------------------------------------------------

func TestServerDerivesTheScoreAndIgnoresClientClaims(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	match := h.createMatch(t, referee, clubHome)

	// A stroke to B on A's serve: the point goes to B and the serve changes
	// hands. The client says nothing about the score; the server decides.
	appeal := IncomingEvent{
		ID:             uuid.NewString(),
		Kind:           domain.KindAppeal,
		ClientSequence: 1,
		OccurredAt:     testStart,
		Payload: domain.EventPayload{
			By:       scoring.SideB,
			Decision: scoring.DecisionStroke,
			Reason:   string(scoring.ReasonSwing),
		},
	}
	result := h.sync(t, referee, clubHome, match.ID, 0, appeal)

	if result.Projection.Score.CurrentScoreB != 1 {
		t.Errorf("a stroke to B should score for B, got %d-%d",
			result.Projection.Score.CurrentScoreA, result.Projection.Score.CurrentScoreB)
	}
	if result.Projection.Score.Server != scoring.SideB {
		t.Errorf("a stroke to the receiver hands over the serve, server is %s",
			result.Projection.Score.Server)
	}
	if result.Projection.Stats.Appeals != 1 {
		t.Errorf("appeals counted %d, want 1", result.Projection.Stats.Appeals)
	}
}

func TestServiceBoxIsFilledInByTheServerWhenOmitted(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	match := h.createMatch(t, referee, clubHome)

	// A serves from R and wins, so the next serve must be from L.
	h.sync(t, referee, clubHome, match.ID, 0, rally(1, scoring.SideA))
	h.sync(t, referee, clubHome, match.ID, 1, rally(2, scoring.SideA))

	stored, _ := h.matches.Get(context.Background(), clubHome, match.ID)
	boxes := []scoring.ServiceBox{
		stored.Events[0].Payload.ServedFrom,
		stored.Events[1].Payload.ServedFrom,
	}
	if boxes[0] != scoring.BoxRight || boxes[1] != scoring.BoxLeft {
		t.Fatalf("server-filled boxes are %v, want [R L]", boxes)
	}
}

func TestMalformedPayloadsAreRejected(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	match := h.createMatch(t, referee, clubHome)

	for name, event := range map[string]IncomingEvent{
		"rally with no winner": {
			ID: uuid.NewString(), Kind: domain.KindRally, ClientSequence: 1,
			OccurredAt: testStart, Payload: domain.EventPayload{},
		},
		"rally carrying a conduct penalty": {
			ID: uuid.NewString(), Kind: domain.KindRally, ClientSequence: 1,
			OccurredAt: testStart,
			Payload: domain.EventPayload{
				Winner: scoring.SideA, Penalty: scoring.ConductGame,
			},
		},
		"appeal with an invalid decision": {
			ID: uuid.NewString(), Kind: domain.KindAppeal, ClientSequence: 1,
			OccurredAt: testStart,
			Payload:    domain.EventPayload{By: scoring.SideA, Decision: "maybe"},
		},
		"appeal whose ballot contradicts its decision": {
			ID: uuid.NewString(), Kind: domain.KindAppeal, ClientSequence: 1,
			OccurredAt: testStart,
			Payload: domain.EventPayload{
				By: scoring.SideA, Decision: scoring.DecisionStroke,
				Votes: []scoring.Decision{
					scoring.DecisionNoLet, scoring.DecisionNoLet, scoring.DecisionStroke,
				},
			},
		},
		"void with no target": {
			ID: uuid.NewString(), Kind: domain.KindVoid, ClientSequence: 1,
			OccurredAt: testStart, Payload: domain.EventPayload{},
		},
		"unknown kind": {
			ID: uuid.NewString(), Kind: "penalty-shootout", ClientSequence: 1,
			OccurredAt: testStart, Payload: domain.EventPayload{},
		},
	} {
		t.Run(name, func(t *testing.T) {
			result := h.sync(t, referee, clubHome, match.ID, 0, event)
			if len(result.RejectedEvents) != 1 {
				t.Fatalf("want the event rejected, got %+v", result)
			}
			if len(result.AcceptedEventIDs) != 0 {
				t.Fatal("a malformed event must not be accepted")
			}
		})
	}

	stored, _ := h.matches.Get(context.Background(), clubHome, match.ID)
	if len(stored.Events) != 0 {
		t.Fatalf("malformed events reached the log: %d stored", len(stored.Events))
	}
}

func TestRejectionStopsTheRestOfTheBatch(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	match := h.createMatch(t, referee, clubHome)

	good := rally(1, scoring.SideA)
	bad := IncomingEvent{
		ID: uuid.NewString(), Kind: domain.KindRally, ClientSequence: 2,
		OccurredAt: testStart, Payload: domain.EventPayload{Winner: "C"},
	}
	after := rally(3, scoring.SideB)

	result := h.sync(t, referee, clubHome, match.ID, 0, good, bad, after)

	if len(result.AcceptedEventIDs) != 1 || result.AcceptedEventIDs[0] != good.ID {
		t.Errorf("the valid prefix should still commit, accepted %v", result.AcceptedEventIDs)
	}
	if len(result.RejectedEvents) != 2 {
		t.Fatalf("want the bad event and the one after it rejected, got %v", result.RejectedEvents)
	}
	if result.RejectedEvents[1].ID != after.ID {
		t.Errorf("the trailing event should be reported, got %v", result.RejectedEvents[1])
	}
	if result.ServerVersion != 1 {
		t.Errorf("version %d, want 1", result.ServerVersion)
	}
}

func TestBatchLevelValidation(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	match := h.createMatch(t, referee, clubHome)

	duplicate := rally(1, scoring.SideA)
	cases := map[string]SyncInput{
		"no client id": {
			BaseVersion: 0, ClientID: "", Events: []IncomingEvent{rally(1, scoring.SideA)},
		},
		"negative base version": {
			BaseVersion: -1, ClientID: "d", Events: []IncomingEvent{rally(1, scoring.SideA)},
		},
		"duplicate id in one batch": {
			BaseVersion: 0, ClientID: "d", Events: []IncomingEvent{duplicate, duplicate},
		},
		"non-uuid event id": {
			BaseVersion: 0, ClientID: "d",
			Events: []IncomingEvent{{
				ID: "not-a-uuid", Kind: domain.KindRally, ClientSequence: 1,
				OccurredAt: testStart, Payload: domain.EventPayload{Winner: scoring.SideA},
			}},
		},
		"client sequence going backwards": {
			BaseVersion: 0, ClientID: "d",
			Events: []IncomingEvent{rally(5, scoring.SideA), rally(2, scoring.SideA)},
		},
		"missing occurredAt": {
			BaseVersion: 0, ClientID: "d",
			Events: []IncomingEvent{{
				ID: uuid.NewString(), Kind: domain.KindRally, ClientSequence: 1,
				Payload: domain.EventPayload{Winner: scoring.SideA},
			}},
		},
	}

	for name, input := range cases {
		t.Run(name, func(t *testing.T) {
			_, err := h.service.Sync(context.Background(), referee, clubHome, match.ID, input)
			appErr, ok := domain.AsError(err)
			if !ok || appErr.Code != domain.CodeValidation {
				t.Fatalf("want a validation error, got %v", err)
			}
		})
	}
}

func TestBatchSizeIsCapped(t *testing.T) {
	h := newHarness(t)
	h.service.limits.MaxSyncBatch = 2
	referee := refereeOf(clubHome)
	match := h.createMatch(t, referee, clubHome)

	_, err := h.service.Sync(context.Background(), referee, clubHome, match.ID, SyncInput{
		BaseVersion: 0, ClientID: "d",
		Events: []IncomingEvent{
			rally(1, scoring.SideA), rally(2, scoring.SideA), rally(3, scoring.SideA),
		},
	})
	appErr, ok := domain.AsError(err)
	if !ok || appErr.Code != domain.CodeValidation {
		t.Fatalf("want a validation error, got %v", err)
	}
}

// --- create ---------------------------------------------------------------

func TestCreateIsIdempotentOnTheClientSuppliedID(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	id := uuid.NewString()

	input := CreateMatchInput{
		ID:          id,
		BestOf:      scoring.BestOfFive,
		PlayerA:     scoring.PlayerRef{ID: "pa", FullName: "Player A"},
		PlayerB:     scoring.PlayerRef{ID: "pb", FullName: "Player B"},
		FirstServer: scoring.SideA,
		CreatedAt:   testStart,
	}

	first, created, err := h.service.Create(context.Background(), referee, clubHome, input)
	if err != nil || !created {
		t.Fatalf("first create: %v (created=%v)", err, created)
	}

	second, created, err := h.service.Create(context.Background(), referee, clubHome, input)
	if err != nil {
		t.Fatalf("retry: %v", err)
	}
	if created {
		t.Error("a retry must not report a new match")
	}
	if second.ID != first.ID {
		t.Errorf("retry produced a different match: %s vs %s", second.ID, first.ID)
	}
}

func TestCreateValidatesTheSetup(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)

	for name, input := range map[string]CreateMatchInput{
		"best of four": {
			BestOf:  4,
			PlayerA: scoring.PlayerRef{ID: "pa", FullName: "A"},
			PlayerB: scoring.PlayerRef{ID: "pb", FullName: "B"}, FirstServer: scoring.SideA,
		},
		"no player name": {
			BestOf:  scoring.BestOfThree,
			PlayerA: scoring.PlayerRef{ID: "pa", FullName: ""},
			PlayerB: scoring.PlayerRef{ID: "pb", FullName: "B"}, FirstServer: scoring.SideA,
		},
		"bad first server": {
			BestOf:  scoring.BestOfThree,
			PlayerA: scoring.PlayerRef{ID: "pa", FullName: "A"},
			PlayerB: scoring.PlayerRef{ID: "pb", FullName: "B"}, FirstServer: "C",
		},
		"non-uuid id": {
			ID:      "match-1",
			BestOf:  scoring.BestOfThree,
			PlayerA: scoring.PlayerRef{ID: "pa", FullName: "A"},
			PlayerB: scoring.PlayerRef{ID: "pb", FullName: "B"}, FirstServer: scoring.SideA,
		},
	} {
		t.Run(name, func(t *testing.T) {
			_, _, err := h.service.Create(context.Background(), referee, clubHome, input)
			appErr, ok := domain.AsError(err)
			if !ok || appErr.Code != domain.CodeValidation {
				t.Fatalf("want a validation error, got %v", err)
			}
		})
	}
}

func TestEventsSinceReturnsOnlyWhatTheClientIsMissing(t *testing.T) {
	h := newHarness(t)
	referee := refereeOf(clubHome)
	match := h.createMatch(t, referee, clubHome)

	h.sync(t, referee, clubHome, match.ID, 0, rally(1, scoring.SideA), rally(2, scoring.SideB))

	events, version, err := h.service.Events(context.Background(), referee, clubHome, match.ID, 1)
	if err != nil {
		t.Fatal(err)
	}
	if version != 2 {
		t.Errorf("server version %d, want 2", version)
	}
	if len(events) != 1 || events[0].Version != 2 {
		t.Fatalf("want just the event at version 2, got %d events", len(events))
	}
}

func TestNoClubSelectedIsAValidationError(t *testing.T) {
	h := newHarness(t)
	// A user in two clubs who sent no X-Club-Id header.
	ambiguous := auth.Identity{
		UserID: "u1",
		Memberships: []domain.Membership{
			{ClubID: clubHome, UserID: "u1", Role: domain.RoleReferee},
			{ClubID: clubRival, UserID: "u1", Role: domain.RoleReferee},
		},
	}

	_, err := h.service.List(context.Background(), ambiguous, ambiguous.ActiveClubID, ListInput{})
	appErr, ok := domain.AsError(err)
	if !ok || appErr.Code != domain.CodeValidation {
		t.Fatalf("want a validation error, got %v", err)
	}
}
