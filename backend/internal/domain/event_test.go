package domain

import (
	"testing"
	"time"

	"github.com/Aakashwije/squashsheet/backend/internal/scoring"
)

var eventTime = time.Date(2026, 8, 4, 9, 0, 0, 0, time.UTC)

func rallyEvent(id string, version int64, winner scoring.Side, box scoring.ServiceBox) Event {
	return Event{
		ID: id, Kind: KindRally, Version: version,
		OccurredAt: eventTime, ReceivedAt: eventTime,
		Payload: EventPayload{Winner: winner, ServedFrom: box},
	}
}

func controlEvent(id string, kind EventKind, version int64, target string) Event {
	return Event{
		ID: id, Kind: kind, Version: version,
		OccurredAt: eventTime, ReceivedAt: eventTime,
		Payload: EventPayload{TargetEventID: target},
	}
}

func testSetup() scoring.Setup {
	return scoring.Setup{
		MatchID: "m1", CreatedAt: eventTime, Mode: scoring.ModeRegular,
		BestOf:      scoring.BestOfThree,
		PlayerA:     scoring.PlayerRef{ID: "pa", FullName: "Player A"},
		PlayerB:     scoring.PlayerRef{ID: "pb", FullName: "Player B"},
		FirstServer: scoring.SideA, FirstServiceBox: scoring.BoxRight,
	}
}

func TestEffectiveEventsAppliesVoidsAndRestores(t *testing.T) {
	log := []Event{
		rallyEvent("r1", 1, scoring.SideA, scoring.BoxRight),
		rallyEvent("r2", 2, scoring.SideA, scoring.BoxLeft),
		rallyEvent("r3", 3, scoring.SideA, scoring.BoxRight),
		controlEvent("v1", KindVoid, 4, "r3"),
		controlEvent("v2", KindVoid, 5, "r2"),
		controlEvent("x1", KindRestore, 6, "r2"),
	}

	effective := EffectiveEvents(log)

	// r3 is voided; r2 was voided then restored; control events never project.
	var ids []string
	for _, event := range effective {
		ids = append(ids, event.ID)
	}
	if len(ids) != 2 || ids[0] != "r1" || ids[1] != "r2" {
		t.Fatalf("effective events are %v, want [r1 r2]", ids)
	}

	// The full log is untouched: undo is additive.
	if len(log) != 6 {
		t.Fatalf("EffectiveEvents mutated the log: %d entries", len(log))
	}
}

func TestVoidedIDsTracksTheCurrentSet(t *testing.T) {
	log := []Event{
		rallyEvent("r1", 1, scoring.SideA, scoring.BoxRight),
		rallyEvent("r2", 2, scoring.SideA, scoring.BoxLeft),
		controlEvent("v1", KindVoid, 3, "r1"),
		controlEvent("v2", KindVoid, 4, "r2"),
		controlEvent("x1", KindRestore, 5, "r1"),
	}

	voided := VoidedIDs(log)
	if _, gone := voided["r1"]; gone {
		t.Error("r1 was restored and should not be voided")
	}
	if _, gone := voided["r2"]; !gone {
		t.Error("r2 should still be voided")
	}
}

func TestBuildProjectionDerivesScoreAndStats(t *testing.T) {
	setup := testSetup()
	log := []Event{
		rallyEvent("r1", 1, scoring.SideA, scoring.BoxRight),
		{
			ID: "a1", Kind: KindAppeal, Version: 2,
			OccurredAt: eventTime, ReceivedAt: eventTime,
			Payload: EventPayload{
				By: scoring.SideB, Decision: scoring.DecisionStroke,
				ServedFrom: scoring.BoxLeft,
			},
		},
		{
			ID: "c1", Kind: KindConduct, Version: 3,
			OccurredAt: eventTime, ReceivedAt: eventTime,
			Payload: EventPayload{
				Against: scoring.SideA, Penalty: scoring.ConductWarning,
				ServedFrom: scoring.BoxRight,
			},
		},
	}

	projection, err := BuildProjection(setup, log, false)
	if err != nil {
		t.Fatal(err)
	}

	if projection.Status != StatusInProgress {
		t.Errorf("status %q", projection.Status)
	}
	if projection.Score.CurrentScoreA != 1 || projection.Score.CurrentScoreB != 1 {
		t.Errorf("score %d-%d, want 1-1",
			projection.Score.CurrentScoreA, projection.Score.CurrentScoreB)
	}
	if projection.Stats.Appeals != 1 || projection.Stats.Conduct != 1 {
		t.Errorf("appeals %d conduct %d, want 1 and 1",
			projection.Stats.Appeals, projection.Stats.Conduct)
	}
	if projection.Stats.AppealsByDecision[string(scoring.DecisionStroke)] != 1 {
		t.Errorf("appeal breakdown %v", projection.Stats.AppealsByDecision)
	}
	// The warning is on the record but scored nothing.
	if projection.Stats.EntryCount != 3 || projection.Stats.PointCount != 2 {
		t.Errorf("entries %d points %d, want 3 and 2",
			projection.Stats.EntryCount, projection.Stats.PointCount)
	}
}

func TestBuildProjectionMarksACompletedMatch(t *testing.T) {
	setup := testSetup()

	var log []Event
	var version int64
	box := scoring.BoxRight
	for game := range 2 {
		for point := range 11 {
			version++
			log = append(log, rallyEvent(
				"r"+string(rune('a'+game))+string(rune('a'+point)),
				version, scoring.SideA, box))
			box = box.Other()
		}
	}

	projection, err := BuildProjection(setup, log, false)
	if err != nil {
		t.Fatal(err)
	}

	if projection.Status != StatusCompleted {
		t.Fatalf("status %q, want completed", projection.Status)
	}
	if projection.WinnerSide != scoring.SideA || projection.WinnerID != "pa" {
		t.Errorf("winner %q/%q, want A/pa", projection.WinnerSide, projection.WinnerID)
	}
	if projection.CompletedAt == nil {
		t.Error("a completed match needs a completedAt")
	}
	if projection.Score.Summary != "11-0, 11-0" {
		t.Errorf("summary %q", projection.Score.Summary)
	}
}

func TestArchivedOverridesTheDerivedStatus(t *testing.T) {
	projection, err := BuildProjection(testSetup(), nil, true)
	if err != nil {
		t.Fatal(err)
	}
	if projection.Status != StatusArchived {
		t.Fatalf("status %q, want archived", projection.Status)
	}
}

func TestPayloadValidationRejectsCrossKindFields(t *testing.T) {
	cases := map[string]Event{
		"rally with no winner": {
			ID: "e", Kind: KindRally, Payload: EventPayload{ServedFrom: scoring.BoxRight},
		},
		"rally with a decision": {
			ID: "e", Kind: KindRally,
			Payload: EventPayload{Winner: scoring.SideA, Decision: scoring.DecisionStroke},
		},
		"rally with votes": {
			ID: "e", Kind: KindRally,
			Payload: EventPayload{
				Winner: scoring.SideA,
				Votes:  []scoring.Decision{scoring.DecisionStroke},
			},
		},
		"appeal with a winner": {
			ID: "e", Kind: KindAppeal,
			Payload: EventPayload{
				By: scoring.SideA, Decision: scoring.DecisionStroke, Winner: scoring.SideA,
			},
		},
		"appeal with an unknown reason": {
			ID: "e", Kind: KindAppeal,
			Payload: EventPayload{
				By: scoring.SideA, Decision: scoring.DecisionStroke, Reason: "vibes",
			},
		},
		"conduct with an unknown penalty": {
			ID: "e", Kind: KindConduct,
			Payload: EventPayload{Against: scoring.SideA, Penalty: "expulsion"},
		},
		"void with a winner": {
			ID: "e", Kind: KindVoid,
			Payload: EventPayload{TargetEventID: "r1", Winner: scoring.SideA},
		},
		"restore with no target": {
			ID: "e", Kind: KindRestore, Payload: EventPayload{},
		},
		"no id": {
			Kind: KindRally, Payload: EventPayload{Winner: scoring.SideA},
		},
		"unknown kind": {
			ID: "e", Kind: "forfeit", Payload: EventPayload{},
		},
	}

	for name, event := range cases {
		t.Run(name, func(t *testing.T) {
			if err := event.ValidatePayload(); err == nil {
				t.Fatalf("%s should not validate", name)
			}
		})
	}
}

// TestEliteBallotMustMatchTheAnnouncedDecision guards the one place where a
// client could record a decision the panel did not reach.
func TestEliteBallotMustMatchTheAnnouncedDecision(t *testing.T) {
	honest := Event{
		ID: "a1", Kind: KindAppeal,
		Payload: EventPayload{
			By: scoring.SideA, Decision: scoring.DecisionStroke,
			Votes: []scoring.Decision{
				scoring.DecisionStroke, scoring.DecisionStroke, scoring.DecisionNoLet,
			},
		},
	}
	if err := honest.ValidatePayload(); err != nil {
		t.Fatalf("a decision matching its ballot should validate: %v", err)
	}

	contradictory := honest
	contradictory.Payload.Decision = scoring.DecisionNoLet
	if err := contradictory.ValidatePayload(); err == nil {
		t.Fatal("a decision contradicting its ballot must be rejected")
	}

	// Three different votes resolve to a yes let, per the panel rule.
	split := Event{
		ID: "a2", Kind: KindAppeal,
		Payload: EventPayload{
			By: scoring.SideA, Decision: scoring.DecisionYesLet,
			Votes: []scoring.Decision{
				scoring.DecisionNoLet, scoring.DecisionYesLet, scoring.DecisionStroke,
			},
		},
	}
	if err := split.ValidatePayload(); err != nil {
		t.Fatalf("a split panel resolves to yes let: %v", err)
	}

	short := Event{
		ID: "a3", Kind: KindAppeal,
		Payload: EventPayload{
			By: scoring.SideA, Decision: scoring.DecisionStroke,
			Votes: []scoring.Decision{scoring.DecisionStroke, scoring.DecisionStroke},
		},
	}
	if err := short.ValidatePayload(); err == nil {
		t.Fatal("a two-vote ballot is not a panel")
	}
}

func TestValidPayloadsAreAccepted(t *testing.T) {
	cases := map[string]Event{
		"rally": {
			ID: "e", Kind: KindRally,
			Payload: EventPayload{Winner: scoring.SideA, ServedFrom: scoring.BoxRight},
		},
		"rally leaving the box to the server": {
			ID: "e", Kind: KindRally, Payload: EventPayload{Winner: scoring.SideB},
		},
		"appeal": {
			ID: "e", Kind: KindAppeal,
			Payload: EventPayload{
				By: scoring.SideA, Decision: scoring.DecisionYesLet,
				Reason: string(scoring.ReasonAccess), VideoReview: true,
			},
		},
		"conduct": {
			ID: "e", Kind: KindConduct,
			Payload: EventPayload{
				Against: scoring.SideB, Penalty: scoring.ConductMatch,
				Reason: string(scoring.ConductDangerousPlay),
			},
		},
		"void": {
			ID: "e", Kind: KindVoid, Payload: EventPayload{TargetEventID: "r1"},
		},
	}

	for name, event := range cases {
		t.Run(name, func(t *testing.T) {
			if err := event.ValidatePayload(); err != nil {
				t.Fatalf("%s should validate: %v", name, err)
			}
		})
	}
}

func TestNormaliseNameMatchesTheDeviceRule(t *testing.T) {
	// Case, padding, and repeated inner spaces all fold together — the same
	// three differences frontend/lib/domain/player.dart collapses.
	for _, spelling := range []string{
		"Ali Farag", "ali farag", "  Ali  Farag  ", "ALI\tFARAG", "Ali\nFarag",
	} {
		if got := NormaliseName(spelling); got != "ali farag" {
			t.Errorf("NormaliseName(%q) = %q, want %q", spelling, got, "ali farag")
		}
	}

	if got := NormaliseName("   "); got != "" {
		t.Errorf("a blank name should normalise to empty, got %q", got)
	}
	// Genuinely different people stay different.
	if NormaliseName("Ali Farag") == NormaliseName("Ali Faraq") {
		t.Error("distinct names must not fold together")
	}
}

func TestRolePermissions(t *testing.T) {
	for role, wantWrite := range map[Role]bool{
		RoleAdmin: true, RoleReferee: true, RoleViewer: false,
	} {
		if role.CanWrite() != wantWrite {
			t.Errorf("%s CanWrite = %v, want %v", role, role.CanWrite(), wantWrite)
		}
	}
	if !RoleAdmin.CanAdminister() || RoleReferee.CanAdminister() || RoleViewer.CanAdminister() {
		t.Error("only admins administer")
	}
	if Role("superuser").Valid() {
		t.Error("an unknown role must not validate")
	}
}

func TestMatchHelpers(t *testing.T) {
	match := Match{Events: []Event{
		rallyEvent("r1", 1, scoring.SideA, scoring.BoxRight),
		rallyEvent("r2", 2, scoring.SideB, scoring.BoxLeft),
		rallyEvent("r3", 3, scoring.SideA, scoring.BoxRight),
	}}

	if !match.HasEvent("r2") || match.HasEvent("r9") {
		t.Error("HasEvent is wrong")
	}

	since := match.EventsSince(1)
	if len(since) != 2 || since[0].ID != "r2" {
		t.Fatalf("EventsSince(1) returned %d events", len(since))
	}
	if len(match.EventsSince(3)) != 0 {
		t.Error("EventsSince at head should be empty")
	}
}
