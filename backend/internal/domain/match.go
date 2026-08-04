package domain

import (
	"time"

	"github.com/Aakashwije/squashsheet/backend/internal/scoring"
)

// MatchStatus is the lifecycle state of a stored match.
type MatchStatus string

const (
	StatusInProgress MatchStatus = "inProgress"
	StatusCompleted  MatchStatus = "completed"
	StatusArchived   MatchStatus = "archived"
)

func (s MatchStatus) Valid() bool {
	switch s {
	case StatusInProgress, StatusCompleted, StatusArchived:
		return true
	}
	return false
}

// GameScore is one game as it appears on the scorecard.
type GameScore struct {
	GameNo    int          `json:"gameNo" bson:"gameNo"`
	ScoreA    int          `json:"scoreA" bson:"scoreA"`
	ScoreB    int          `json:"scoreB" bson:"scoreB"`
	Winner    scoring.Side `json:"winner,omitempty" bson:"winner,omitempty"`
	IsTieBrk  bool         `json:"isTieBreak" bson:"isTieBreak"`
	StartedAt *time.Time   `json:"startedAt,omitempty" bson:"startedAt,omitempty"`
	EndedAt   *time.Time   `json:"endedAt,omitempty" bson:"endedAt,omitempty"`
}

// Score is the derived score, rebuilt server-side on every accepted event. A
// client-supplied score is never stored: see BuildProjection.
type Score struct {
	GamesWonA int         `json:"gamesWonA" bson:"gamesWonA"`
	GamesWonB int         `json:"gamesWonB" bson:"gamesWonB"`
	Games     []GameScore `json:"games" bson:"games"`

	// Summary is completed games as "11-9, 8-11, 11-4", from A's perspective.
	Summary string `json:"summary" bson:"summary"`

	CurrentGameNo int `json:"currentGameNo" bson:"currentGameNo"`
	CurrentScoreA int `json:"currentScoreA" bson:"currentScoreA"`
	CurrentScoreB int `json:"currentScoreB" bson:"currentScoreB"`

	Server        scoring.Side       `json:"server" bson:"server"`
	ServiceBox    scoring.ServiceBox `json:"serviceBox" bson:"serviceBox"`
	BoxChoiceOpen bool               `json:"boxChoiceOpen" bson:"boxChoiceOpen"`
}

// MatchStats are counters denormalised onto the document at write time.
//
// They exist so /statistics is an indexed $group over stored numbers rather
// than a replay of every event log in the club. Correct aggregations first; no
// separate analytics store until these stop being enough.
type MatchStats struct {
	// PointCount is entries that put a point on the board; EntryCount is every
	// effective log entry, including lets and warnings that scored nothing.
	PointCount int `json:"pointCount" bson:"pointCount"`
	EntryCount int `json:"entryCount" bson:"entryCount"`

	CompletedGames int `json:"completedGames" bson:"completedGames"`
	TieBreakGames  int `json:"tieBreakGames" bson:"tieBreakGames"`

	Appeals           int            `json:"appeals" bson:"appeals"`
	AppealsByDecision map[string]int `json:"appealsByDecision" bson:"appealsByDecision"`

	Conduct          int            `json:"conduct" bson:"conduct"`
	ConductByPenalty map[string]int `json:"conductByPenalty" bson:"conductByPenalty"`

	// VoidedEvents counts retracted scoring events still held on the record.
	VoidedEvents int `json:"voidedEvents" bson:"voidedEvents"`

	DurationSeconds int `json:"durationSeconds" bson:"durationSeconds"`
}

// Projection is the server's derived view of a match. It is rebuilt from the
// setup plus the ordered event log on every accepted batch and is never taken
// from the client.
type Projection struct {
	Status MatchStatus `json:"status" bson:"status"`
	Score  Score       `json:"score" bson:"score"`

	// WinnerID is the winning side's PlayerRef id, or empty while undecided.
	WinnerID   string       `json:"winnerId,omitempty" bson:"winnerId,omitempty"`
	WinnerSide scoring.Side `json:"winnerSide,omitempty" bson:"winnerSide,omitempty"`

	StartedAt   *time.Time `json:"startedAt,omitempty" bson:"startedAt,omitempty"`
	CompletedAt *time.Time `json:"completedAt,omitempty" bson:"completedAt,omitempty"`

	Stats MatchStats `json:"stats" bson:"stats"`
}

// Match is the stored aggregate: one MongoDB document per match.
//
// A best-of-five squash match is on the order of a hundred events and tens of
// kilobytes, so the whole log lives in the document and stays far below the
// 16 MiB limit.
type Match struct {
	ID        string `json:"id" bson:"_id"`
	ClubID    string `json:"clubId" bson:"clubId"`
	CreatedBy string `json:"createdBy" bson:"createdBy"`

	Setup      scoring.Setup `json:"setup" bson:"setup"`
	Events     []Event       `json:"events" bson:"events"`
	Projection Projection    `json:"projection" bson:"projection"`

	// Version is a monotonically increasing server counter, incremented once
	// per accepted event. Conditional updates key off it, so it is also the
	// optimistic-concurrency token.
	Version int64 `json:"version" bson:"version"`

	Archived  bool      `json:"archived" bson:"archived"`
	CreatedAt time.Time `json:"createdAt" bson:"createdAt"`
	UpdatedAt time.Time `json:"updatedAt" bson:"updatedAt"`
}

// EventsSince returns events assigned a version greater than v, in order.
func (m Match) EventsSince(v int64) []Event {
	out := make([]Event, 0, len(m.Events))
	for _, event := range m.Events {
		if event.Version > v {
			out = append(out, event)
		}
	}
	return out
}

// HasEvent reports whether an event id is already on the log. This is what
// makes sync idempotent: a retried event is recognised, not appended twice.
func (m Match) HasEvent(id string) bool {
	for _, event := range m.Events {
		if event.ID == id {
			return true
		}
	}
	return false
}

// BuildProjection re-derives the projection from the setup and the full event
// log. This is the only way a Projection is ever produced on the server.
//
// archived is carried in rather than inferred, because archiving is an
// administrative state that does not follow from the score.
func BuildProjection(setup scoring.Setup, events []Event, archived bool) (Projection, error) {
	effective := EffectiveEvents(events)
	scoringEvents, err := ToScoringEvents(effective)
	if err != nil {
		return Projection{}, err
	}

	state := scoring.Project(setup, scoringEvents)

	games := make([]GameScore, 0, len(state.Games))
	tieBreaks := 0
	completedGames := 0
	for _, game := range state.Games {
		tieBreak := scoring.IsTieBreak(game.ScoreA, game.ScoreB)
		if tieBreak {
			tieBreaks++
		}
		var winner scoring.Side
		if game.Winner != nil {
			winner = *game.Winner
			completedGames++
		}
		games = append(games, GameScore{
			GameNo:    game.GameNo,
			ScoreA:    game.ScoreA,
			ScoreB:    game.ScoreB,
			Winner:    winner,
			IsTieBrk:  tieBreak,
			StartedAt: game.StartedAt,
			EndedAt:   game.EndedAt,
		})
	}

	stats := MatchStats{
		CompletedGames:    completedGames,
		TieBreakGames:     tieBreaks,
		EntryCount:        len(state.Rallies),
		AppealsByDecision: map[string]int{},
		ConductByPenalty:  map[string]int{},
	}
	for _, rally := range state.Rallies {
		if rally.IsPoint() {
			stats.PointCount++
		}
		if rally.Appeal != nil {
			stats.Appeals++
			stats.AppealsByDecision[string(rally.Appeal.Decision)]++
		}
		if rally.Conduct != nil {
			stats.Conduct++
			stats.ConductByPenalty[string(rally.Conduct.Penalty)]++
		}
	}

	voided := VoidedIDs(events)
	for _, event := range events {
		if !event.Kind.IsScoring() {
			continue
		}
		if _, gone := voided[event.ID]; gone {
			stats.VoidedEvents++
		}
	}

	if state.StartedAt != nil && state.EndedAt != nil {
		stats.DurationSeconds = int(state.EndedAt.Sub(*state.StartedAt).Seconds())
	}

	status := StatusInProgress
	if state.IsComplete {
		status = StatusCompleted
	}
	if archived {
		status = StatusArchived
	}

	projection := Projection{
		Status: status,
		Score: Score{
			GamesWonA:     state.GamesWonA,
			GamesWonB:     state.GamesWonB,
			Games:         games,
			Summary:       scoring.FormatGameSummary(state),
			CurrentGameNo: state.CurrentGame.GameNo,
			CurrentScoreA: state.CurrentGame.ScoreA,
			CurrentScoreB: state.CurrentGame.ScoreB,
			Server:        state.Server,
			ServiceBox:    state.ServiceBox,
			BoxChoiceOpen: state.BoxChoiceOpen,
		},
		StartedAt: state.StartedAt,
		Stats:     stats,
	}

	if state.Winner != nil {
		projection.WinnerSide = *state.Winner
		projection.WinnerID = setup.Player(*state.Winner).ID
		projection.CompletedAt = state.EndedAt
	}

	return projection, nil
}

// ProjectState re-derives the full rules-engine state, for callers that need
// the rally-by-rally record rather than the stored summary.
func ProjectState(setup scoring.Setup, events []Event) (scoring.State, error) {
	scoringEvents, err := ToScoringEvents(EffectiveEvents(events))
	if err != nil {
		return scoring.State{}, err
	}
	return scoring.Project(setup, scoringEvents), nil
}
