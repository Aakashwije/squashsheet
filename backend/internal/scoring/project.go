package scoring

import (
	"fmt"
	"strings"
	"time"
)

// gameBuilder accumulates one game while the log is replayed. Frozen into an
// immutable GameState once the projection reaches the end of the log. Port of
// Dart `_GameBuilder`.
type gameBuilder struct {
	gameNo         int
	startingServer Side
	rallies        []RallyRecord
	scoreA         int
	scoreB         int
	startedAt      *time.Time
	endedAt        *time.Time
	winner         *Side
}

func (g *gameBuilder) build() GameState {
	rallies := g.rallies
	if rallies == nil {
		rallies = []RallyRecord{}
	}
	return GameState{
		GameNo:         g.gameNo,
		ScoreA:         g.scoreA,
		ScoreB:         g.scoreB,
		StartingServer: g.startingServer,
		StartedAt:      g.startedAt,
		EndedAt:        g.endedAt,
		Winner:         g.winner,
		Rallies:        rallies,
	}
}

// Project replays the event log to produce the full derived state of the match.
// Literal port of Dart `projectMatch` — the single place scoring rules are
// applied on the server.
//
// The caller is responsible for having already filtered out voided events; see
// EffectiveEvents in the cloud event layer.
func Project(setup Setup, events []Event) State {
	target := GamesNeededToWin(setup.BestOf)

	server := setup.FirstServer
	serviceBox := setup.FirstServiceBox
	boxChoiceOpen := true
	gamesWonA := 0
	gamesWonB := 0
	var matchWinner *Side

	games := []*gameBuilder{{gameNo: 1, startingServer: server}}
	flatRallies := []RallyRecord{}

	// Shared game-end bookkeeping: used by normal completion at 11 (or two
	// clear at 10-10) and by a conduct-game award.
	finishGame := func(game *gameBuilder, winnerOfGame Side, at time.Time) {
		w := winnerOfGame
		game.winner = &w
		endedAt := at
		game.endedAt = &endedAt

		if winnerOfGame == SideA {
			gamesWonA++
		} else {
			gamesWonB++
		}

		if gamesWonA >= target || gamesWonB >= target {
			decided := SideB
			if gamesWonA > gamesWonB {
				decided = SideA
			}
			matchWinner = &decided
		} else {
			// Winner of the game serves first in the next one, from either box.
			server = winnerOfGame
			boxChoiceOpen = true
			serviceBox = DefaultChoiceBox
			games = append(games, &gameBuilder{
				gameNo:         game.gameNo + 1,
				startingServer: server,
			})
		}
	}

	for _, event := range events {
		// Defensive: a completed match accepts no further rallies.
		if matchWinner != nil {
			break
		}

		game := games[len(games)-1]
		rallyServer := server
		pointTo := event.Winner
		handOut := pointTo != nil && *pointTo != rallyServer

		if pointTo != nil {
			if *pointTo == SideA {
				game.scoreA++
			} else {
				game.scoreB++
			}
		}

		record := RallyRecord{
			GameNo:     game.gameNo,
			RallyNo:    len(game.rallies) + 1,
			At:         event.At,
			Server:     rallyServer,
			ServedFrom: event.ServedFrom,
			Winner:     pointTo,
			HandOut:    handOut,
			ScoreA:     game.scoreA,
			ScoreB:     game.scoreB,
			Appeal:     event.Appeal,
			Conduct:    event.Conduct,
		}
		game.rallies = append(game.rallies, record)
		flatRallies = append(flatRallies, record)

		if game.startedAt == nil {
			startedAt := event.At
			game.startedAt = &startedAt
		}

		if event.Conduct != nil &&
			(event.Conduct.Penalty == ConductGame || event.Conduct.Penalty == ConductMatch) {
			// The game (or the whole match) is awarded outright to the
			// offender's opponent; the points already on the board stand as
			// played.
			awardedTo := event.Conduct.Against.Other()
			penalty := event.Conduct.Penalty

			// A conduct match awards every game still needed, not just the one
			// in progress. Stopping at the current game would leave a record
			// whose winner does not hold a winning game count — "B won 1-0"
			// with the games column showing A ahead.
			for {
				finishGame(games[len(games)-1], awardedTo, event.At)
				if penalty != ConductMatch || matchWinner != nil {
					break
				}
			}
			continue
		}

		if pointTo == nil {
			// A yes-let replay or a conduct warning: no score change and the
			// serve is unchanged. A let is replayed from the same box, so hold
			// the box the interrupted rally was served from.
			if event.Appeal != nil && event.Appeal.Decision == DecisionYesLet {
				serviceBox = event.ServedFrom
			}
			continue
		}

		if handOut {
			// Incoming server picks a box; hold the default until they do.
			server = *pointTo
			boxChoiceOpen = true
			serviceBox = DefaultChoiceBox
		} else {
			// Server retained the serve, so the box alternates.
			boxChoiceOpen = false
			serviceBox = event.ServedFrom.Other()
		}

		if IsGameComplete(game.scoreA, game.scoreB) {
			finishGame(game, *GameWinner(game.scoreA, game.scoreB), event.At)
		}
	}

	built := make([]GameState, 0, len(games))
	for _, g := range games {
		built = append(built, g.build())
	}

	var startedAt, endedAt *time.Time
	if len(flatRallies) > 0 {
		first := flatRallies[0].At
		startedAt = &first
		if matchWinner != nil {
			last := flatRallies[len(flatRallies)-1].At
			endedAt = &last
		}
	}

	return State{
		Setup:         setup,
		Games:         built,
		CurrentGame:   built[len(built)-1],
		GamesWonA:     gamesWonA,
		GamesWonB:     gamesWonB,
		Server:        server,
		ServiceBox:    serviceBox,
		BoxChoiceOpen: boxChoiceOpen,
		Winner:        matchWinner,
		IsComplete:    matchWinner != nil,
		StartedAt:     startedAt,
		EndedAt:       endedAt,
		Rallies:       flatRallies,
	}
}

// AppealEvent builds the log entry for an interference appeal. A stroke awards
// the point to the appealing player, a no let to their opponent, and a yes let
// replays the rally with no score change — all derived by Project from the
// appended event. Port of the event construction in Dart `recordAppeal`.
func AppealEvent(record AppealRecord, servedFrom ServiceBox, at time.Time) Event {
	return Event{
		Winner:     DecisionPointTo(record.By, record.Decision),
		ServedFrom: servedFrom,
		At:         at,
		Appeal:     &record,
	}
}

// ConductEvent builds the log entry for a conduct penalty. A warning changes
// nothing, a conduct stroke awards a point to the opponent, and a conduct game
// or match is applied at game level by Project. Port of the event construction
// in Dart `recordConduct`.
func ConductEvent(record ConductRecord, servedFrom ServiceBox, at time.Time) Event {
	var winner *Side
	if record.Penalty == ConductStroke {
		side := record.Against.Other()
		winner = &side
	}
	return Event{
		Winner:     winner,
		ServedFrom: servedFrom,
		At:         at,
		Conduct:    &record,
	}
}

// FormatGameSummary renders completed games as "11-9, 8-11, 11-4", from player
// A's perspective. Port of Dart `formatGameSummary`.
func FormatGameSummary(state State) string {
	completed := state.CompletedGames()
	parts := make([]string, 0, len(completed))
	for _, game := range completed {
		parts = append(parts, fmt.Sprintf("%d-%d", game.ScoreA, game.ScoreB))
	}
	return strings.Join(parts, ", ")
}
