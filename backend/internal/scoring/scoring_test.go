package scoring

import (
	"fmt"
	"testing"
	"time"
)

// These tests are ported case-for-case from the Flutter app's domain suite:
// frontend/test/domain/match_test.dart and frontend/test/domain/referee_test.dart.
// They exist to prove the Go projection cannot drift from the Dart one — if a
// rule changes on the device, the corresponding case here must fail.

var origin = time.Date(2026, 7, 26, 10, 0, 0, 0, time.UTC)

// clock mirrors the Dart suite's 30-second-per-rally fake clock.
type clock struct{ elapsedMillis int }

func (c *clock) next() time.Time {
	c.elapsedMillis += 30000
	return origin.Add(time.Duration(c.elapsedMillis) * time.Millisecond)
}

type option func(*Setup)

func bestOf(b BestOf) option         { return func(s *Setup) { s.BestOf = b } }
func firstServer(side Side) option   { return func(s *Setup) { s.FirstServer = side } }
func firstBox(box ServiceBox) option { return func(s *Setup) { s.FirstServiceBox = box } }

func makeSetup(opts ...option) Setup {
	setup := Setup{
		MatchID:         "test-match",
		CreatedAt:       origin,
		Mode:            ModeRegular,
		BestOf:          BestOfFive,
		PlayerA:         PlayerRef{ID: "a", FullName: "Player A"},
		PlayerB:         PlayerRef{ID: "b", FullName: "Player B"},
		FirstServer:     SideA,
		FirstServiceBox: BoxRight,
	}
	for _, opt := range opts {
		opt(&setup)
	}
	return setup
}

// play appends a sequence of rally winners, e.g. play(setup, events, "AABAB").
// It mirrors Dart `awardRally`: the service box defaults to the projected one,
// and a completed match silently rejects further rallies.
func play(setup Setup, events []Event, winners string, c *clock) []Event {
	out := append([]Event(nil), events...)
	for _, letter := range winners {
		state := Project(setup, out)
		if state.IsComplete {
			continue
		}
		winner := SideA
		if letter == 'B' {
			winner = SideB
		}
		out = append(out, Event{Winner: &winner, ServedFrom: state.ServiceBox, At: c.next()})
	}
	return out
}

// playFrom appends one rally served from an explicit box.
func playFrom(setup Setup, events []Event, winner Side, box ServiceBox, c *clock) []Event {
	if Project(setup, events).IsComplete {
		return events
	}
	return append(append([]Event(nil), events...), Event{Winner: &winner, ServedFrom: box, At: c.next()})
}

func appeal(setup Setup, events []Event, by Side, decision Decision, c *clock) []Event {
	state := Project(setup, events)
	if state.IsComplete {
		return events
	}
	return append(append([]Event(nil), events...),
		AppealEvent(AppealRecord{By: by, Decision: decision}, state.ServiceBox, c.next()))
}

func conduct(setup Setup, events []Event, against Side, penalty ConductPenalty, c *clock) []Event {
	state := Project(setup, events)
	if state.IsComplete {
		return events
	}
	return append(append([]Event(nil), events...),
		ConductEvent(ConductRecord{Against: against, Penalty: penalty}, state.ServiceBox, c.next()))
}

// undo drops the last entry, the way the device's local undo does. The cloud
// log expresses the same thing as a void event; see domain.EffectiveEvents.
func undo(events []Event) []Event {
	if len(events) == 0 {
		return events
	}
	return events[:len(events)-1]
}

func repeat(letter string, times int) string {
	out := ""
	for range times {
		out += letter
	}
	return out
}

func sideName(s *Side) string {
	if s == nil {
		return "<nil>"
	}
	return string(*s)
}

// --- PAR-11 scoring -------------------------------------------------------

func TestScoresPointToWhoeverWinsTheRally(t *testing.T) {
	c := &clock{}
	setup := makeSetup()
	state := Project(setup, play(setup, nil, "ABB", c))

	if state.CurrentGame.ScoreA != 1 || state.CurrentGame.ScoreB != 2 {
		t.Fatalf("want 1-2, got %d-%d", state.CurrentGame.ScoreA, state.CurrentGame.ScoreB)
	}
}

func TestEndsGameAtElevenWhenMarginIsTwoOrMore(t *testing.T) {
	c := &clock{}
	setup := makeSetup()
	state := Project(setup, play(setup, nil, repeat("A", 11)+"BB", c))

	if state.Games[0].Winner == nil || *state.Games[0].Winner != SideA {
		t.Fatalf("game 1 winner: want A, got %s", sideName(state.Games[0].Winner))
	}
	if state.Games[0].ScoreA != 11 {
		t.Fatalf("game 1 scoreA: want 11, got %d", state.Games[0].ScoreA)
	}
	// Rallies after the game are counted in game 2, not game 1.
	if state.Games[0].ScoreB != 0 {
		t.Fatalf("game 1 scoreB: want 0, got %d", state.Games[0].ScoreB)
	}
	if state.Games[1].ScoreB != 2 {
		t.Fatalf("game 2 scoreB: want 2, got %d", state.Games[1].ScoreB)
	}
}

func TestRequiresTwoPointLeadPastTenAll(t *testing.T) {
	c := &clock{}
	setup := makeSetup()

	atTenAll := play(setup, nil, "ABABABABABABABABABAB", c)
	game := Project(setup, atTenAll).CurrentGame
	if game.ScoreA != 10 || game.ScoreB != 10 {
		t.Fatalf("want 10-10, got %d-%d", game.ScoreA, game.ScoreB)
	}
	if !IsTieBreak(game.ScoreA, game.ScoreB) {
		t.Fatal("10-10 should be a tie-break")
	}

	elevenTen := Project(setup, play(setup, atTenAll, "A", c))
	if elevenTen.CurrentGame.Winner != nil {
		t.Fatal("11-10 must not end the game")
	}
	if len(elevenTen.Games) != 1 {
		t.Fatalf("want 1 game, got %d", len(elevenTen.Games))
	}

	twelveTen := Project(setup, play(setup, atTenAll, "AA", c))
	if twelveTen.Games[0].Winner == nil || *twelveTen.Games[0].Winner != SideA {
		t.Fatalf("12-10 winner: want A, got %s", sideName(twelveTen.Games[0].Winner))
	}
	if twelveTen.Games[0].ScoreA != 12 || twelveTen.Games[0].ScoreB != 10 {
		t.Fatalf("want 12-10, got %d-%d", twelveTen.Games[0].ScoreA, twelveTen.Games[0].ScoreB)
	}
}

func TestGameBallOnlyWhenNextRallyWinsTheGame(t *testing.T) {
	c := &clock{}
	setup := makeSetup()
	atTenNine := Project(setup, play(setup, nil, "ABABABABABABABABABA", c))

	if atTenNine.CurrentGame.ScoreA != 10 || atTenNine.CurrentGame.ScoreB != 9 {
		t.Fatalf("want 10-9, got %d-%d", atTenNine.CurrentGame.ScoreA, atTenNine.CurrentGame.ScoreB)
	}
	for _, tc := range []struct {
		a, b int
		side Side
		want bool
	}{
		{10, 9, SideA, true},
		{10, 9, SideB, false},
		{10, 10, SideA, false},
		{11, 10, SideA, true},
	} {
		if got := IsGameBall(tc.a, tc.b, tc.side); got != tc.want {
			t.Errorf("IsGameBall(%d,%d,%s) = %v, want %v", tc.a, tc.b, tc.side, got, tc.want)
		}
	}
}

// --- service and service box ---------------------------------------------

func TestAlternatesBoxesWhileServerKeepsWinning(t *testing.T) {
	c := &clock{}
	setup := makeSetup(firstServer(SideA), firstBox(BoxRight))

	afterOne := Project(setup, play(setup, nil, "A", c))
	if afterOne.Server != SideA {
		t.Fatalf("server: want A, got %s", afterOne.Server)
	}
	if afterOne.ServiceBox != BoxLeft {
		t.Fatalf("box after retaining serve: want L, got %s", afterOne.ServiceBox)
	}
	if afterOne.BoxChoiceOpen {
		t.Fatal("box choice must be closed while the server keeps winning")
	}

	afterTwo := Project(setup, play(setup, nil, "AA", c))
	if afterTwo.ServiceBox != BoxRight {
		t.Fatalf("box after two: want R, got %s", afterTwo.ServiceBox)
	}
}

func TestHandOutReopensBoxChoice(t *testing.T) {
	c := &clock{}
	setup := makeSetup(firstServer(SideA))
	state := Project(setup, play(setup, nil, "B", c))

	if state.Server != SideB {
		t.Fatalf("server: want B, got %s", state.Server)
	}
	if !state.BoxChoiceOpen {
		t.Fatal("a hand-out must reopen the box choice")
	}
	if state.ServiceBox != BoxRight {
		t.Fatalf("default box: want R, got %s", state.ServiceBox)
	}
}

func TestRecordsBoxEachRallyWasServedFrom(t *testing.T) {
	c := &clock{}
	setup := makeSetup(firstServer(SideA), firstBox(BoxRight))

	var events []Event
	events = play(setup, events, "A", c)                // served R, A retains
	events = play(setup, events, "B", c)                // must be L, hand-out to B
	events = playFrom(setup, events, SideB, BoxLeft, c) // B chose L

	rallies := Project(setup, events).Rallies
	wantBoxes := []ServiceBox{BoxRight, BoxLeft, BoxLeft}
	wantServers := []Side{SideA, SideA, SideB}
	wantHandOut := []bool{false, true, false}

	for i, rally := range rallies {
		if rally.ServedFrom != wantBoxes[i] {
			t.Errorf("rally %d box: want %s, got %s", i, wantBoxes[i], rally.ServedFrom)
		}
		if rally.Server != wantServers[i] {
			t.Errorf("rally %d server: want %s, got %s", i, wantServers[i], rally.Server)
		}
		if rally.HandOut != wantHandOut[i] {
			t.Errorf("rally %d handOut: want %v, got %v", i, wantHandOut[i], rally.HandOut)
		}
	}
}

func TestWinnerOfGameServesFirstInTheNext(t *testing.T) {
	c := &clock{}
	setup := makeSetup(firstServer(SideA))
	state := Project(setup, play(setup, nil, repeat("B", 11), c))

	if state.Games[0].Winner == nil || *state.Games[0].Winner != SideB {
		t.Fatalf("game 1 winner: want B, got %s", sideName(state.Games[0].Winner))
	}
	if state.CurrentGame.GameNo != 2 {
		t.Fatalf("current game: want 2, got %d", state.CurrentGame.GameNo)
	}
	if state.CurrentGame.StartingServer != SideB || state.Server != SideB {
		t.Fatal("winner of game 1 must serve first in game 2")
	}
	if !state.BoxChoiceOpen {
		t.Fatal("box choice is open at the start of a game")
	}
}

// --- game and match detection --------------------------------------------

func TestCompletesMatchAfterRequiredGames(t *testing.T) {
	for _, tc := range []struct {
		bestOf      BestOf
		gamesNeeded int
	}{
		{BestOfThree, 2},
		{BestOfFive, 3},
	} {
		t.Run(fmt.Sprintf("best-of-%d", tc.bestOf), func(t *testing.T) {
			c := &clock{}
			setup := makeSetup(bestOf(tc.bestOf))

			var events []Event
			for range tc.gamesNeeded {
				events = play(setup, events, repeat("A", 11), c)
			}

			state := Project(setup, events)
			if !state.IsComplete {
				t.Fatal("match should be complete")
			}
			if state.Winner == nil || *state.Winner != SideA {
				t.Fatalf("winner: want A, got %s", sideName(state.Winner))
			}
			if state.GamesWonA != tc.gamesNeeded {
				t.Fatalf("gamesWonA: want %d, got %d", tc.gamesNeeded, state.GamesWonA)
			}
			if len(state.Games) != tc.gamesNeeded {
				t.Fatalf("games: want %d, got %d", tc.gamesNeeded, len(state.Games))
			}
		})
	}
}

func TestDoesNotCompleteBestOfFiveEarly(t *testing.T) {
	c := &clock{}
	setup := makeSetup(bestOf(BestOfFive))

	var events []Event
	events = play(setup, events, repeat("A", 11), c)
	events = play(setup, events, repeat("B", 11), c)
	events = play(setup, events, repeat("A", 11), c)

	state := Project(setup, events)
	if state.IsComplete {
		t.Fatal("2-1 is not a completed best-of-five")
	}
	if state.GamesWonA != 2 || state.GamesWonB != 1 {
		t.Fatalf("want 2-1 in games, got %d-%d", state.GamesWonA, state.GamesWonB)
	}
	if state.CurrentGame.GameNo != 4 {
		t.Fatalf("current game: want 4, got %d", state.CurrentGame.GameNo)
	}
}

func TestIgnoresRalliesAfterTheMatchIsDecided(t *testing.T) {
	c := &clock{}
	setup := makeSetup(bestOf(BestOfThree))

	var events []Event
	events = play(setup, events, repeat("A", 11), c)
	events = play(setup, events, repeat("A", 11), c)
	if !Project(setup, events).IsComplete {
		t.Fatal("match should be complete")
	}

	afterStrayTaps := play(setup, events, "B", c)
	if len(afterStrayTaps) != len(events) {
		t.Fatalf("a stray tap must not append: want %d events, got %d", len(events), len(afterStrayTaps))
	}
	if Project(setup, afterStrayTaps).GamesWonB != 0 {
		t.Fatal("a stray tap must not score")
	}
}

// TestProjectionStopsAtTheDecidingRally guards the defensive break in Project:
// even if events past the deciding rally reach storage, they must not score.
func TestProjectionStopsAtTheDecidingRally(t *testing.T) {
	c := &clock{}
	setup := makeSetup(bestOf(BestOfThree))

	var events []Event
	events = play(setup, events, repeat("A", 11), c)
	events = play(setup, events, repeat("A", 11), c)

	// Force-append past completion, bypassing the guard in play.
	winner := SideB
	events = append(events, Event{Winner: &winner, ServedFrom: BoxRight, At: c.next()})

	state := Project(setup, events)
	if state.GamesWonB != 0 || !state.IsComplete || *state.Winner != SideA {
		t.Fatalf("post-completion event changed the result: %+v", state)
	}
	if len(state.Rallies) != 22 {
		t.Fatalf("want 22 projected rallies, got %d", len(state.Rallies))
	}
}

func TestMatchBallOnlyOnTheDecidingGamePoint(t *testing.T) {
	c := &clock{}
	setup := makeSetup(bestOf(BestOfThree))

	events := play(setup, nil, repeat("A", 11), c)
	oneGameUp := Project(setup, play(setup, events, repeat("A", 10), c))
	if oneGameUp.CurrentGame.ScoreA != 10 {
		t.Fatalf("want 10, got %d", oneGameUp.CurrentGame.ScoreA)
	}
	if !IsMatchBall(oneGameUp, SideA) {
		t.Fatal("A should be on match ball")
	}
	if IsMatchBall(oneGameUp, SideB) {
		t.Fatal("B should not be on match ball")
	}

	level := Project(setup, play(setup, nil, repeat("A", 10), c))
	if !IsGameBall(10, 0, SideA) {
		t.Fatal("10-0 is game ball")
	}
	if IsMatchBall(level, SideA) {
		t.Fatal("game ball in game 1 of a best-of-three is not match ball")
	}
}

func TestStampsStartAndEndFromFirstAndDecidingRallies(t *testing.T) {
	c := &clock{}
	setup := makeSetup(bestOf(BestOfThree))

	events := play(setup, nil, repeat("A", 11), c)
	mid := Project(setup, events)
	if mid.StartedAt == nil || !mid.StartedAt.Equal(events[0].At) {
		t.Fatal("startedAt should be the first rally")
	}
	if mid.EndedAt != nil {
		t.Fatal("an unfinished match has no endedAt")
	}

	events = play(setup, events, repeat("A", 11), c)
	finished := Project(setup, events)
	if finished.EndedAt == nil || !finished.EndedAt.Equal(events[len(events)-1].At) {
		t.Fatal("endedAt should be the deciding rally")
	}
	if finished.Games[0].EndedAt == nil || !finished.Games[0].EndedAt.Equal(events[10].At) {
		t.Fatal("game 1 endedAt should be its own deciding rally")
	}
}

// --- undo (log truncation) -----------------------------------------------

func TestUndoRemovesOnlyTheLastRally(t *testing.T) {
	c := &clock{}
	setup := makeSetup()
	state := Project(setup, undo(play(setup, nil, "AAB", c)))

	if state.CurrentGame.ScoreA != 2 || state.CurrentGame.ScoreB != 0 {
		t.Fatalf("want 2-0, got %d-%d", state.CurrentGame.ScoreA, state.CurrentGame.ScoreB)
	}
	if len(state.Rallies) != 2 {
		t.Fatalf("want 2 rallies, got %d", len(state.Rallies))
	}
}

func TestUndoRestoresServerAndBoxThatWereInForce(t *testing.T) {
	c := &clock{}
	setup := makeSetup(firstServer(SideA), firstBox(BoxRight))

	beforeHandOut := Project(setup, play(setup, nil, "A", c))
	afterHandOut := play(setup, nil, "AB", c)
	restored := Project(setup, undo(afterHandOut))

	if restored.Server != beforeHandOut.Server ||
		restored.ServiceBox != beforeHandOut.ServiceBox ||
		restored.BoxChoiceOpen != beforeHandOut.BoxChoiceOpen {
		t.Fatalf("undo did not restore service state: got %s/%s/%v, want %s/%s/%v",
			restored.Server, restored.ServiceBox, restored.BoxChoiceOpen,
			beforeHandOut.Server, beforeHandOut.ServiceBox, beforeHandOut.BoxChoiceOpen)
	}
}

func TestUndoUnwindsACompletedGame(t *testing.T) {
	c := &clock{}
	setup := makeSetup()
	events := play(setup, nil, repeat("A", 11), c)
	if Project(setup, events).GamesWonA != 1 {
		t.Fatal("game should be won")
	}

	undone := Project(setup, undo(events))
	if undone.GamesWonA != 0 {
		t.Fatalf("gamesWonA: want 0, got %d", undone.GamesWonA)
	}
	if len(undone.Games) != 1 {
		t.Fatalf("games: want 1, got %d", len(undone.Games))
	}
	if undone.CurrentGame.GameNo != 1 || undone.CurrentGame.ScoreA != 10 {
		t.Fatalf("want game 1 at 10, got game %d at %d", undone.CurrentGame.GameNo, undone.CurrentGame.ScoreA)
	}
	if undone.CurrentGame.Winner != nil {
		t.Fatal("unwound game must have no winner")
	}
}

func TestUndoUnwindsACompletedMatch(t *testing.T) {
	c := &clock{}
	setup := makeSetup(bestOf(BestOfThree))

	var events []Event
	events = play(setup, events, repeat("A", 11), c)
	events = play(setup, events, repeat("A", 11), c)
	if !Project(setup, events).IsComplete {
		t.Fatal("match should be complete")
	}

	undone := Project(setup, undo(events))
	if undone.IsComplete || undone.Winner != nil || undone.EndedAt != nil {
		t.Fatal("undo must unwind match completion")
	}
	if undone.CurrentGame.ScoreA != 10 {
		t.Fatalf("want 10, got %d", undone.CurrentGame.ScoreA)
	}
}

func TestUndoOnAnUnstartedMatchIsANoOp(t *testing.T) {
	if len(undo(nil)) != 0 {
		t.Fatal("undo on an empty log should stay empty")
	}
}

// --- rally history --------------------------------------------------------

func TestNumbersRalliesFromOneWithinEachGame(t *testing.T) {
	c := &clock{}
	setup := makeSetup()

	var events []Event
	events = play(setup, events, repeat("A", 11), c)
	events = play(setup, events, "BB", c)

	state := Project(setup, events)
	for i, rally := range state.Games[0].Rallies {
		if rally.RallyNo != i+1 {
			t.Fatalf("game 1 rally %d numbered %d", i, rally.RallyNo)
		}
	}
	for i, rally := range state.Games[1].Rallies {
		if rally.RallyNo != i+1 {
			t.Fatalf("game 2 rally %d numbered %d", i, rally.RallyNo)
		}
	}
	if len(state.Rallies) != 13 {
		t.Fatalf("want 13 flat rallies, got %d", len(state.Rallies))
	}
}

func TestRecordsRunningScoreAfterEachRally(t *testing.T) {
	c := &clock{}
	setup := makeSetup()
	state := Project(setup, play(setup, nil, "ABBA", c))

	want := []string{"1-0", "1-1", "1-2", "2-2"}
	for i, rally := range state.Rallies {
		got := fmt.Sprintf("%d-%d", rally.ScoreA, rally.ScoreB)
		if got != want[i] {
			t.Errorf("rally %d: want %s, got %s", i, want[i], got)
		}
	}
}

func TestSummarisesCompletedGamesOnly(t *testing.T) {
	c := &clock{}
	setup := makeSetup()

	var events []Event
	events = play(setup, events, repeat("A", 11), c)
	events = play(setup, events, repeat("B", 11), c)
	events = play(setup, events, "AA", c)

	if got := FormatGameSummary(Project(setup, events)); got != "11-0, 0-11" {
		t.Fatalf("want %q, got %q", "11-0, 0-11", got)
	}
}

// --- referee panel --------------------------------------------------------

func TestPanelResolvesEveryThreeVoteCombination(t *testing.T) {
	for _, first := range Decisions {
		for _, second := range Decisions {
			for _, third := range Decisions {
				votes := []Decision{first, second, third}

				// Expected: any decision with a majority, otherwise yes let.
				want := DecisionYesLet
				for _, candidate := range Decisions {
					count := 0
					for _, vote := range votes {
						if vote == candidate {
							count++
						}
					}
					if count >= 2 {
						want = candidate
						break
					}
				}

				got, ok := ResolvePanelDecision(votes)
				if !ok {
					t.Fatalf("%v: panel should resolve", votes)
				}
				if got != want {
					t.Errorf("%v: want %s, got %s", votes, want, got)
				}
			}
		}
	}
}

func TestPanelWithThreeDifferentDecisionsResolvesToYesLet(t *testing.T) {
	got, ok := ResolvePanelDecision([]Decision{DecisionNoLet, DecisionYesLet, DecisionStroke})
	if !ok || got != DecisionYesLet {
		t.Fatalf("want yes-let, got %s (ok=%v)", got, ok)
	}
}

func TestPanelMajorityWinsRegardlessOfVoteOrder(t *testing.T) {
	for _, votes := range [][]Decision{
		{DecisionStroke, DecisionStroke, DecisionNoLet},
		{DecisionStroke, DecisionNoLet, DecisionStroke},
		{DecisionNoLet, DecisionStroke, DecisionStroke},
	} {
		got, ok := ResolvePanelDecision(votes)
		if !ok || got != DecisionStroke {
			t.Errorf("%v: want stroke, got %s (ok=%v)", votes, got, ok)
		}
	}
}

func TestPanelRejectsAMalformedBallot(t *testing.T) {
	if _, ok := ResolvePanelDecision([]Decision{DecisionStroke, DecisionStroke}); ok {
		t.Fatal("a two-vote ballot is not a panel")
	}
	if _, ok := ResolvePanelDecision([]Decision{DecisionStroke, DecisionStroke, "made-up"}); ok {
		t.Fatal("an unknown vote must be rejected")
	}
}

func TestPanelIsThreeReferees(t *testing.T) {
	if len(PanelRoles) != 3 {
		t.Fatalf("want 3 panel roles, got %d", len(PanelRoles))
	}
}

// --- decision scoring impact ---------------------------------------------

func TestStrokeAwardsThePointToTheAppealingPlayer(t *testing.T) {
	c := &clock{}
	setup := makeSetup()
	state := Project(setup, appeal(setup, nil, SideA, DecisionStroke, c))

	if state.CurrentGame.ScoreA != 1 || state.CurrentGame.ScoreB != 0 {
		t.Fatalf("want 1-0, got %d-%d", state.CurrentGame.ScoreA, state.CurrentGame.ScoreB)
	}
}

func TestNoLetAwardsThePointToTheOpponent(t *testing.T) {
	c := &clock{}
	setup := makeSetup()
	state := Project(setup, appeal(setup, nil, SideA, DecisionNoLet, c))

	if state.CurrentGame.ScoreA != 0 || state.CurrentGame.ScoreB != 1 {
		t.Fatalf("want 0-1, got %d-%d", state.CurrentGame.ScoreA, state.CurrentGame.ScoreB)
	}
}

func TestYesLetLeavesTheScoreUntouched(t *testing.T) {
	c := &clock{}
	setup := makeSetup()
	state := Project(setup, appeal(setup, nil, SideA, DecisionYesLet, c))

	if state.CurrentGame.ScoreA != 0 || state.CurrentGame.ScoreB != 0 {
		t.Fatalf("want 0-0, got %d-%d", state.CurrentGame.ScoreA, state.CurrentGame.ScoreB)
	}
	if len(state.Rallies) != 1 {
		t.Fatal("the let is still on the record")
	}
	if state.Rallies[0].IsPoint() {
		t.Fatal("a let is not a point")
	}
}

func TestYesLetReplaysWithTheSameServerAndBox(t *testing.T) {
	c := &clock{}
	setup := makeSetup(firstServer(SideA), firstBox(BoxRight))

	events := play(setup, nil, "A", c) // A retains; next serve is from L
	before := Project(setup, events)
	if before.ServiceBox != BoxLeft {
		t.Fatalf("precondition: want L, got %s", before.ServiceBox)
	}

	after := Project(setup, appeal(setup, events, SideA, DecisionYesLet, c))
	if after.Server != before.Server {
		t.Fatalf("a let must not change the server: want %s, got %s", before.Server, after.Server)
	}
	if after.ServiceBox != BoxLeft {
		t.Fatalf("a let replays from the same box: want L, got %s", after.ServiceBox)
	}
}

func TestStrokeToTheReceiverHandsOverTheServe(t *testing.T) {
	c := &clock{}
	setup := makeSetup(firstServer(SideA))
	state := Project(setup, appeal(setup, nil, SideB, DecisionStroke, c))

	if state.Server != SideB {
		t.Fatalf("server: want B, got %s", state.Server)
	}
	if !state.BoxChoiceOpen {
		t.Fatal("a hand-out reopens the box choice")
	}
}

func TestNoLetAgainstTheReceiverKeepsTheServe(t *testing.T) {
	c := &clock{}
	setup := makeSetup(firstServer(SideA))
	state := Project(setup, appeal(setup, nil, SideB, DecisionNoLet, c))

	if state.Server != SideA {
		t.Fatalf("server: want A, got %s", state.Server)
	}
	if state.CurrentGame.ScoreA != 1 {
		t.Fatalf("want 1-0, got %d-%d", state.CurrentGame.ScoreA, state.CurrentGame.ScoreB)
	}
}

func TestADecisionCanWinAGameAndTheMatch(t *testing.T) {
	c := &clock{}
	setup := makeSetup(bestOf(BestOfThree))

	var events []Event
	events = play(setup, events, repeat("A", 11), c)
	events = play(setup, events, repeat("A", 10), c)
	events = appeal(setup, events, SideA, DecisionStroke, c)

	state := Project(setup, events)
	if !state.IsComplete || state.Winner == nil || *state.Winner != SideA {
		t.Fatalf("a stroke on match ball should decide the match, got %+v", state.Winner)
	}
}

func TestAnAppealOnADecidedMatchIsIgnored(t *testing.T) {
	c := &clock{}
	setup := makeSetup(bestOf(BestOfThree))

	var events []Event
	events = play(setup, events, repeat("A", 11), c)
	events = play(setup, events, repeat("A", 11), c)

	after := appeal(setup, events, SideB, DecisionStroke, c)
	if len(after) != len(events) {
		t.Fatal("an appeal must not be recorded on a decided match")
	}
}

func TestAppealRecordKeepsPlayerReasonDecisionAndVotes(t *testing.T) {
	c := &clock{}
	setup := makeSetup()
	votes := []Decision{DecisionStroke, DecisionStroke, DecisionNoLet}

	event := AppealEvent(AppealRecord{
		By:       SideB,
		Decision: DecisionStroke,
		Reason:   ReasonSwing,
		Votes:    votes,
	}, BoxRight, c.next())

	state := Project(setup, []Event{event})
	record := state.Rallies[0].Appeal
	if record == nil {
		t.Fatal("the appeal record must survive the projection")
	}
	if record.By != SideB || record.Decision != DecisionStroke || record.Reason != ReasonSwing {
		t.Fatalf("appeal record altered: %+v", record)
	}
	if len(record.Votes) != 3 {
		t.Fatalf("want 3 stored votes, got %d", len(record.Votes))
	}
	if state.CurrentGame.ScoreB != 1 {
		t.Fatal("a stroke to B scores for B")
	}
}

func TestDecisionPointRecipientsFollowTheRules(t *testing.T) {
	if got := DecisionPointTo(SideA, DecisionStroke); got == nil || *got != SideA {
		t.Errorf("stroke should award to the appealing player, got %s", sideName(got))
	}
	if got := DecisionPointTo(SideA, DecisionNoLet); got == nil || *got != SideB {
		t.Errorf("no let should award to the opponent, got %s", sideName(got))
	}
	if got := DecisionPointTo(SideA, DecisionYesLet); got != nil {
		t.Errorf("yes let should award nothing, got %s", sideName(got))
	}
}

func TestEveryDecisionHasAnExplanation(t *testing.T) {
	for _, decision := range Decisions {
		if DecisionExplanation(decision) == "" {
			t.Errorf("%s has no training-mode rationale", decision)
		}
	}
}

// --- conduct penalties ----------------------------------------------------

func TestConductWarningChangesNoScore(t *testing.T) {
	c := &clock{}
	setup := makeSetup()
	events := play(setup, nil, "AB", c)
	before := Project(setup, events)

	after := Project(setup, conduct(setup, events, SideA, ConductWarning, c))
	if after.CurrentGame.ScoreA != before.CurrentGame.ScoreA ||
		after.CurrentGame.ScoreB != before.CurrentGame.ScoreB {
		t.Fatal("a warning must not change the score")
	}
	if after.Server != before.Server {
		t.Fatal("a warning must not change the server")
	}
	if len(after.Rallies) != len(before.Rallies)+1 {
		t.Fatal("the warning is still on the record")
	}
}

func TestConductStrokeAwardsAPointToTheOpponent(t *testing.T) {
	c := &clock{}
	setup := makeSetup()
	state := Project(setup, conduct(setup, nil, SideA, ConductStroke, c))

	if state.CurrentGame.ScoreB != 1 || state.CurrentGame.ScoreA != 0 {
		t.Fatalf("want 0-1, got %d-%d", state.CurrentGame.ScoreA, state.CurrentGame.ScoreB)
	}
}

func TestConductGameAwardsTheGameToTheOpponent(t *testing.T) {
	c := &clock{}
	setup := makeSetup()
	events := play(setup, nil, "AAA", c) // 3-0 to A
	events = conduct(setup, events, SideA, ConductGame, c)

	state := Project(setup, events)
	if state.GamesWonB != 1 {
		t.Fatalf("gamesWonB: want 1, got %d", state.GamesWonB)
	}
	if state.Games[0].Winner == nil || *state.Games[0].Winner != SideB {
		t.Fatalf("game 1 winner: want B, got %s", sideName(state.Games[0].Winner))
	}
	// The points already played still stand on the record.
	if state.Games[0].ScoreA != 3 {
		t.Fatalf("points played should stand: want 3, got %d", state.Games[0].ScoreA)
	}
	if state.CurrentGame.GameNo != 2 {
		t.Fatalf("play should move to game 2, got %d", state.CurrentGame.GameNo)
	}
}

func TestConductMatchEndsTheMatchImmediately(t *testing.T) {
	c := &clock{}
	setup := makeSetup(bestOf(BestOfFive))
	state := Project(setup, conduct(setup, nil, SideA, ConductMatch, c))

	if !state.IsComplete {
		t.Fatal("a conduct match ends the match")
	}
	if state.Winner == nil || *state.Winner != SideB {
		t.Fatalf("winner: want B, got %s", sideName(state.Winner))
	}
}

func TestConductMatchLeavesWinnerHoldingAWinningGameCount(t *testing.T) {
	c := &clock{}
	setup := makeSetup(bestOf(BestOfFive))
	state := Project(setup, conduct(setup, nil, SideA, ConductMatch, c))

	// Stopping at the game in progress would leave "B won" with A ahead on
	// games. Every game still needed is awarded.
	if state.GamesWonB != GamesNeededToWin(BestOfFive) {
		t.Fatalf("gamesWonB: want %d, got %d", GamesNeededToWin(BestOfFive), state.GamesWonB)
	}
	if state.GamesWonB <= state.GamesWonA {
		t.Fatal("the winner must hold the higher game count")
	}
}

func TestConductMatchFromBehindStillAwardsEveryRemainingGame(t *testing.T) {
	c := &clock{}
	setup := makeSetup(bestOf(BestOfFive))

	// A leads two games to nil, then is defaulted out of the match.
	var events []Event
	events = play(setup, events, repeat("A", 11), c)
	events = play(setup, events, repeat("A", 11), c)
	events = conduct(setup, events, SideA, ConductMatch, c)

	state := Project(setup, events)
	if !state.IsComplete || state.Winner == nil || *state.Winner != SideB {
		t.Fatalf("want B to win, got %s", sideName(state.Winner))
	}
	if state.GamesWonB != 3 || state.GamesWonA != 2 {
		t.Fatalf("want games 2-3, got %d-%d", state.GamesWonA, state.GamesWonB)
	}
}

func TestConductGameCanDecideTheMatch(t *testing.T) {
	c := &clock{}
	setup := makeSetup(bestOf(BestOfThree))

	var events []Event
	events = play(setup, events, repeat("B", 11), c) // B one game up
	events = conduct(setup, events, SideA, ConductGame, c)

	state := Project(setup, events)
	if !state.IsComplete {
		t.Fatal("a conduct game that reaches the winning count ends the match")
	}
	if state.Winner == nil || *state.Winner != SideB {
		t.Fatalf("winner: want B, got %s", sideName(state.Winner))
	}
	if state.GamesWonB != 2 {
		t.Fatalf("gamesWonB: want 2, got %d", state.GamesWonB)
	}
}

func TestUndoUnwindsAConductMatchAward(t *testing.T) {
	c := &clock{}
	setup := makeSetup(bestOf(BestOfFive))
	events := play(setup, nil, "AA", c)
	events = conduct(setup, events, SideA, ConductMatch, c)
	if !Project(setup, events).IsComplete {
		t.Fatal("precondition: match complete")
	}

	undone := Project(setup, undo(events))
	if undone.IsComplete || undone.Winner != nil {
		t.Fatal("undo must unwind a conduct match award")
	}
	if undone.GamesWonB != 0 {
		t.Fatalf("gamesWonB: want 0, got %d", undone.GamesWonB)
	}
	if undone.CurrentGame.ScoreA != 2 {
		t.Fatalf("want the two rallies back at 2-0, got %d", undone.CurrentGame.ScoreA)
	}
}

func TestConductEntryIsNotCountedAsAPlayedRally(t *testing.T) {
	c := &clock{}
	setup := makeSetup()
	events := conduct(setup, nil, SideA, ConductWarning, c)

	state := Project(setup, events)
	points := 0
	for _, rally := range state.Rallies {
		if rally.IsPoint() {
			points++
		}
	}
	if points != 0 {
		t.Fatalf("a warning is not a played rally, got %d points", points)
	}
	if state.Rallies[0].Conduct == nil {
		t.Fatal("the conduct record must survive the projection")
	}
}

// --- setup validation -----------------------------------------------------

func TestSetupValidationRejectsImpossibleSetups(t *testing.T) {
	valid := makeSetup()
	if err := valid.Validate(); err != nil {
		t.Fatalf("a well-formed setup should validate: %v", err)
	}

	for name, mutate := range map[string]func(*Setup){
		"no match id":     func(s *Setup) { s.MatchID = "" },
		"bad mode":        func(s *Setup) { s.Mode = "shootout" },
		"best of four":    func(s *Setup) { s.BestOf = 4 },
		"bad first serve": func(s *Setup) { s.FirstServer = "C" },
		"bad box":         func(s *Setup) { s.FirstServiceBox = "M" },
		"no player name":  func(s *Setup) { s.PlayerB.FullName = "" },
		"no created at":   func(s *Setup) { s.CreatedAt = time.Time{} },
	} {
		t.Run(name, func(t *testing.T) {
			setup := makeSetup()
			mutate(&setup)
			if err := setup.Validate(); err == nil {
				t.Fatalf("%s should not validate", name)
			}
		})
	}
}
