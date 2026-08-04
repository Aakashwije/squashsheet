// Package scoring is a Go port of the Flutter app's pure-Dart rules engine
// (frontend/lib/domain/{types,rules,referee,match}.dart).
//
// The port is deliberately literal. The server must never disagree with the
// device about a score, so this file mirrors the Dart type names, wire values,
// and control flow rather than reaching for a more idiomatic Go shape. Where a
// Dart construct has no direct Go equivalent the difference is commented.
//
// Nothing here touches MongoDB, HTTP, or the event envelope; it consumes a
// setup plus an ordered list of scoring events and returns derived state.
package scoring

import (
	"fmt"
	"time"
)

// Side identifies one of the two players. The wire values match Dart's
// `Side.wire` so stored JSON round-trips between client and server unchanged.
type Side string

const (
	SideA Side = "A"
	SideB Side = "B"
)

// Other returns the opposing side. Port of Dart `otherSide`.
func (s Side) Other() Side {
	if s == SideA {
		return SideB
	}
	return SideA
}

func (s Side) Valid() bool { return s == SideA || s == SideB }

// ParseSide mirrors Dart `Side.tryParse`: unknown input is not a side.
func ParseSide(v string) (Side, bool) {
	switch Side(v) {
	case SideA:
		return SideA, true
	case SideB:
		return SideB, true
	}
	return "", false
}

// ServiceBox is the box a serve is played from. L = left, R = right.
type ServiceBox string

const (
	BoxLeft  ServiceBox = "L"
	BoxRight ServiceBox = "R"
)

// DefaultChoiceBox is the box offered whenever the rules leave the choice open.
// Port of Dart `defaultChoiceBox` — a starting position, not a rule.
const DefaultChoiceBox = BoxRight

// Other returns the opposite box. Port of Dart `otherBox`.
func (b ServiceBox) Other() ServiceBox {
	if b == BoxLeft {
		return BoxRight
	}
	return BoxLeft
}

func (b ServiceBox) Valid() bool { return b == BoxLeft || b == BoxRight }

func ParseServiceBox(v string) (ServiceBox, bool) {
	switch ServiceBox(v) {
	case BoxLeft:
		return BoxLeft, true
	case BoxRight:
		return BoxRight, true
	}
	return "", false
}

// MatchMode is how the match is officiated.
type MatchMode string

const (
	ModeRegular     MatchMode = "regular"
	ModeEliteFinals MatchMode = "elite"
	ModeTraining    MatchMode = "training"
)

func (m MatchMode) Valid() bool {
	switch m {
	case ModeRegular, ModeEliteFinals, ModeTraining:
		return true
	}
	return false
}

// Decision is the outcome of an interference appeal, WSF Rule 8.
type Decision string

const (
	DecisionNoLet  Decision = "no-let"
	DecisionYesLet Decision = "yes-let"
	DecisionStroke Decision = "stroke"
)

func (d Decision) Valid() bool {
	switch d {
	case DecisionNoLet, DecisionYesLet, DecisionStroke:
		return true
	}
	return false
}

// Decisions lists the decisions in the same order as Dart's enum. Panel
// resolution scans them in this order, so the order is part of the behaviour.
var Decisions = []Decision{DecisionNoLet, DecisionYesLet, DecisionStroke}

// AppealReason is why the striker asked for a let.
type AppealReason string

const (
	ReasonAccess          AppealReason = "access"
	ReasonSwing           AppealReason = "swing"
	ReasonFrontWall       AppealReason = "front-wall"
	ReasonTurning         AppealReason = "turning"
	ReasonFurtherAttempt  AppealReason = "further-attempt"
	ReasonSafety          AppealReason = "safety"
	ReasonUnsighted       AppealReason = "unsighted"
	ReasonBallHitOpponent AppealReason = "ball-hit-opponent"
	ReasonOther           AppealReason = "other"
)

func (r AppealReason) Valid() bool {
	switch r {
	case ReasonAccess, ReasonSwing, ReasonFrontWall, ReasonTurning,
		ReasonFurtherAttempt, ReasonSafety, ReasonUnsighted,
		ReasonBallHitOpponent, ReasonOther:
		return true
	}
	return false
}

// ConductPenalty is an escalating conduct penalty, WSF Rule 15.
type ConductPenalty string

const (
	ConductWarning ConductPenalty = "warning"
	ConductStroke  ConductPenalty = "stroke"
	ConductGame    ConductPenalty = "game"
	ConductMatch   ConductPenalty = "match"
)

func (p ConductPenalty) Valid() bool {
	switch p {
	case ConductWarning, ConductStroke, ConductGame, ConductMatch:
		return true
	}
	return false
}

// ConductReason is why the penalty was given.
type ConductReason string

const (
	ConductDissent         ConductReason = "dissent"
	ConductRacketAbuse     ConductReason = "racket-abuse"
	ConductPhysicalAbuse   ConductReason = "physical-abuse"
	ConductVerbalAbuse     ConductReason = "verbal-abuse"
	ConductDangerousPlay   ConductReason = "dangerous-play"
	ConductTimeWasting     ConductReason = "time-wasting"
	ConductCoaching        ConductReason = "coaching"
	ConductUnsportsmanlike ConductReason = "unsportsmanlike"
)

func (r ConductReason) Valid() bool {
	switch r {
	case ConductDissent, ConductRacketAbuse, ConductPhysicalAbuse,
		ConductVerbalAbuse, ConductDangerousPlay, ConductTimeWasting,
		ConductCoaching, ConductUnsportsmanlike:
		return true
	}
	return false
}

// BestOf is the total number of games in the match.
type BestOf int

const (
	BestOfThree BestOf = 3
	BestOfFive  BestOf = 5
)

func (b BestOf) Valid() bool { return b == BestOfThree || b == BestOfFive }

// PlayerRef is a record of what was typed at match creation, not a foreign key
// into the registry. Mirrors Dart `PlayerRef`; see the player-identity note in
// the root README.
type PlayerRef struct {
	ID       string `json:"id" bson:"id"`
	FullName string `json:"fullName" bson:"fullName"`
	Club     string `json:"club,omitempty" bson:"club,omitempty"`
	Country  string `json:"country,omitempty" bson:"country,omitempty"`
}

// Setup is fixed at match creation and never mutated once scoring starts.
// Mirrors Dart `MatchSetup`, with the cloud-only TournamentID added so matches
// can be grouped server-side.
type Setup struct {
	MatchID   string    `json:"matchId" bson:"matchId"`
	CreatedAt time.Time `json:"createdAtIso" bson:"createdAt"`

	Mode   MatchMode `json:"mode" bson:"mode"`
	BestOf BestOf    `json:"bestOf" bson:"bestOf"`

	PlayerA PlayerRef `json:"playerA" bson:"playerA"`
	PlayerB PlayerRef `json:"playerB" bson:"playerB"`

	FirstServer     Side       `json:"firstServer" bson:"firstServer"`
	FirstServiceBox ServiceBox `json:"firstServiceBox" bson:"firstServiceBox"`

	TournamentID string `json:"tournamentId,omitempty" bson:"tournamentId,omitempty"`
	Event        string `json:"event,omitempty" bson:"event,omitempty"`
	Division     string `json:"division,omitempty" bson:"division,omitempty"`
	Round        string `json:"round,omitempty" bson:"round,omitempty"`
	Court        string `json:"court,omitempty" bson:"court,omitempty"`
	RefereeName  string `json:"refereeName,omitempty" bson:"refereeName,omitempty"`
	MarkerName   string `json:"markerName,omitempty" bson:"markerName,omitempty"`
}

// Player returns the ref for a side. Port of Dart `MatchSetup.player`.
func (s Setup) Player(side Side) PlayerRef {
	if side == SideA {
		return s.PlayerA
	}
	return s.PlayerB
}

// Validate rejects a setup that could not have come from the app.
func (s Setup) Validate() error {
	if s.MatchID == "" {
		return fmt.Errorf("setup.matchId is required")
	}
	if !s.Mode.Valid() {
		return fmt.Errorf("setup.mode %q is not a match mode", s.Mode)
	}
	if !s.BestOf.Valid() {
		return fmt.Errorf("setup.bestOf must be 3 or 5, got %d", s.BestOf)
	}
	if !s.FirstServer.Valid() {
		return fmt.Errorf("setup.firstServer %q is not a side", s.FirstServer)
	}
	if !s.FirstServiceBox.Valid() {
		return fmt.Errorf("setup.firstServiceBox %q is not a service box", s.FirstServiceBox)
	}
	if s.PlayerA.FullName == "" || s.PlayerB.FullName == "" {
		return fmt.Errorf("both players need a fullName")
	}
	if s.CreatedAt.IsZero() {
		return fmt.Errorf("setup.createdAt is required")
	}
	return nil
}

// AppealRecord is an interference appeal and how it was decided.
//
// Votes holds the three individual panel votes in elite finals mode. They are
// part of the admin record only — the announcement shows just Decision.
type AppealRecord struct {
	By          Side         `json:"by" bson:"by"`
	Decision    Decision     `json:"decision" bson:"decision"`
	Reason      AppealReason `json:"reason,omitempty" bson:"reason,omitempty"`
	Votes       []Decision   `json:"votes,omitempty" bson:"votes,omitempty"`
	VideoReview bool         `json:"videoReview,omitempty" bson:"videoReview,omitempty"`
}

// ConductRecord is a conduct penalty against a player.
type ConductRecord struct {
	Against Side           `json:"against" bson:"against"`
	Penalty ConductPenalty `json:"penalty" bson:"penalty"`
	Reason  ConductReason  `json:"reason,omitempty" bson:"reason,omitempty"`
}

// Event is one entry in the match log, in the shape the projection consumes.
// Port of Dart `RallyEvent`.
//
// ServedFrom is recorded rather than derived because after a hand-out the
// incoming server *chooses* the box — that choice is an input to the
// projection, not an output of it.
//
// Winner is the point recipient and is nil for entries that score no point: a
// yes-let replay, a conduct warning, or a conduct game/match award (which the
// projection applies at game level instead).
type Event struct {
	Winner     *Side
	ServedFrom ServiceBox
	At         time.Time
	Appeal     *AppealRecord
	Conduct    *ConductRecord
}

// RallyRecord is a log entry with its derived context, as it appears on the
// scorecard. Port of Dart `RallyRecord`.
type RallyRecord struct {
	GameNo     int        `json:"gameNo"`
	RallyNo    int        `json:"rallyNo"`
	At         time.Time  `json:"at"`
	Server     Side       `json:"server"`
	ServedFrom ServiceBox `json:"servedFrom"`
	Winner     *Side      `json:"winner,omitempty"`
	HandOut    bool       `json:"handOut"`
	ScoreA     int        `json:"scoreA"`
	ScoreB     int        `json:"scoreB"`

	Appeal  *AppealRecord  `json:"appeal,omitempty"`
	Conduct *ConductRecord `json:"conduct,omitempty"`
}

// IsPoint reports whether this entry put a point on the board.
func (r RallyRecord) IsPoint() bool { return r.Winner != nil }

// GameState is one game of the match. Port of Dart `GameState`.
type GameState struct {
	GameNo         int           `json:"gameNo"`
	ScoreA         int           `json:"scoreA"`
	ScoreB         int           `json:"scoreB"`
	StartingServer Side          `json:"startingServer"`
	StartedAt      *time.Time    `json:"startedAt,omitempty"`
	EndedAt        *time.Time    `json:"endedAt,omitempty"`
	Winner         *Side         `json:"winner,omitempty"`
	Rallies        []RallyRecord `json:"rallies"`
}

// State is everything derived from a setup plus its event log. Port of Dart
// `MatchState`.
type State struct {
	Setup       Setup       `json:"setup"`
	Games       []GameState `json:"games"`
	CurrentGame GameState   `json:"currentGame"`
	GamesWonA   int         `json:"gamesWonA"`
	GamesWonB   int         `json:"gamesWonB"`

	// Server is the player due to serve the next rally.
	Server Side `json:"server"`
	// ServiceBox is the box the next serve is due to be played from.
	ServiceBox ServiceBox `json:"serviceBox"`
	// BoxChoiceOpen is true when the incoming server may pick either box
	// (start of a game, or after a hand-out). ServiceBox holds the default
	// until they choose.
	BoxChoiceOpen bool `json:"boxChoiceOpen"`

	Winner     *Side      `json:"winner,omitempty"`
	IsComplete bool       `json:"isComplete"`
	StartedAt  *time.Time `json:"startedAt,omitempty"`
	EndedAt    *time.Time `json:"endedAt,omitempty"`

	// Rallies is the flat rally history across all games, in play order.
	Rallies []RallyRecord `json:"rallies"`
}

// CompletedGames returns the games that have been won, in play order. Port of
// Dart `MatchState.completedGames`.
func (s State) CompletedGames() []GameState {
	out := make([]GameState, 0, len(s.Games))
	for _, g := range s.Games {
		if g.Winner != nil {
			out = append(out, g)
		}
	}
	return out
}
