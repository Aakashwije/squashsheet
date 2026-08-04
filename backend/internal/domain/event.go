package domain

import (
	"fmt"
	"time"

	"github.com/Aakashwije/squashsheet/backend/internal/scoring"
)

// EventKind is the type of a cloud match-log entry.
//
// The device's local log (frontend/lib/domain/types.dart) has one entry type,
// RallyEvent, which carries an optional appeal or conduct record. The cloud log
// splits those into explicit kinds so the audit trail says what happened
// without the reader having to inspect which optional field is set, and adds
// two kinds the device does not need because it deletes instead:
//
//	rally    a played rally
//	appeal   an interference appeal and its decision
//	conduct  a conduct penalty
//	void     retracts an earlier scoring event (the device's undo)
//	restore  reinstates a voided event (the device's redo)
//
// See docs/undo-redo.md for the full mapping.
type EventKind string

const (
	KindRally   EventKind = "rally"
	KindAppeal  EventKind = "appeal"
	KindConduct EventKind = "conduct"
	KindVoid    EventKind = "void"
	KindRestore EventKind = "restore"
)

func (k EventKind) Valid() bool {
	switch k {
	case KindRally, KindAppeal, KindConduct, KindVoid, KindRestore:
		return true
	}
	return false
}

// IsScoring reports whether this kind contributes an entry to the projection.
// void and restore are audit controls: they change which scoring events count,
// but are never themselves projected.
func (k EventKind) IsScoring() bool {
	switch k {
	case KindRally, KindAppeal, KindConduct:
		return true
	}
	return false
}

// EventPayload carries the fields for every kind. Only the subset belonging to
// the event's kind may be set; ValidatePayload enforces that, so a rally can
// never smuggle in a conduct penalty.
type EventPayload struct {
	// rally, appeal, conduct
	ServedFrom scoring.ServiceBox `json:"servedFrom,omitempty" bson:"servedFrom,omitempty"`

	// rally
	Winner scoring.Side `json:"winner,omitempty" bson:"winner,omitempty"`

	// appeal
	By          scoring.Side       `json:"by,omitempty" bson:"by,omitempty"`
	Decision    scoring.Decision   `json:"decision,omitempty" bson:"decision,omitempty"`
	Votes       []scoring.Decision `json:"votes,omitempty" bson:"votes,omitempty"`
	VideoReview bool               `json:"videoReview,omitempty" bson:"videoReview,omitempty"`

	// conduct
	Against scoring.Side           `json:"against,omitempty" bson:"against,omitempty"`
	Penalty scoring.ConductPenalty `json:"penalty,omitempty" bson:"penalty,omitempty"`

	// appeal (AppealReason) or conduct (ConductReason)
	Reason string `json:"reason,omitempty" bson:"reason,omitempty"`

	// void, restore
	TargetEventID string `json:"targetEventId,omitempty" bson:"targetEventId,omitempty"`
}

// Event is one entry in the cloud match log. Events are append-only: nothing
// ever rewrites or removes one, which is what makes the log an audit trail
// rather than a mutable score.
type Event struct {
	ID             string    `json:"id" bson:"id"`
	Kind           EventKind `json:"kind" bson:"kind"`
	ActorID        string    `json:"actorId" bson:"actorId"`
	ClientID       string    `json:"clientId" bson:"clientId"`
	ClientSequence int64     `json:"clientSequence" bson:"clientSequence"`

	// OccurredAt is the client's timestamp, retained because it is when the
	// rally was actually played. ReceivedAt is stamped by the server and is the
	// only timestamp the server trusts for ordering across devices.
	OccurredAt time.Time `json:"occurredAt" bson:"occurredAt"`
	ReceivedAt time.Time `json:"receivedAt" bson:"receivedAt"`

	// Version is the server version this event was assigned when accepted.
	Version int64 `json:"version" bson:"version"`

	Payload EventPayload `json:"payload" bson:"payload"`
}

// ValidatePayload rejects a payload that does not match its kind. It does not
// check the event against match state — that is the service's job, because it
// needs the projection.
func (e Event) ValidatePayload() error {
	if e.ID == "" {
		return fmt.Errorf("event id is required")
	}
	if !e.Kind.Valid() {
		return fmt.Errorf("unknown event kind %q", e.Kind)
	}

	p := e.Payload
	switch e.Kind {
	case KindRally:
		if !p.Winner.Valid() {
			return fmt.Errorf("rally payload.winner must be A or B")
		}
		if p.ServedFrom != "" && !p.ServedFrom.Valid() {
			return fmt.Errorf("rally payload.servedFrom must be L or R")
		}
		if err := forbid("rally", forbidden{
			"by": string(p.By), "decision": string(p.Decision),
			"against": string(p.Against), "penalty": string(p.Penalty),
			"reason": p.Reason, "targetEventId": p.TargetEventID,
		}, len(p.Votes) > 0); err != nil {
			return err
		}

	case KindAppeal:
		if !p.By.Valid() {
			return fmt.Errorf("appeal payload.by must be A or B")
		}
		if !p.Decision.Valid() {
			return fmt.Errorf("appeal payload.decision must be no-let, yes-let or stroke")
		}
		if p.ServedFrom != "" && !p.ServedFrom.Valid() {
			return fmt.Errorf("appeal payload.servedFrom must be L or R")
		}
		if p.Reason != "" && !scoring.AppealReason(p.Reason).Valid() {
			return fmt.Errorf("appeal payload.reason %q is not an appeal reason", p.Reason)
		}
		if len(p.Votes) > 0 {
			// An elite-finals ballot is exactly three votes, and the decision
			// on the record must be the one the panel actually resolved to —
			// otherwise the announced result and the ballot could disagree.
			resolved, ok := scoring.ResolvePanelDecision(p.Votes)
			if !ok {
				return fmt.Errorf("appeal payload.votes must be %d valid decisions", len(scoring.PanelRoles))
			}
			if resolved != p.Decision {
				return fmt.Errorf(
					"appeal payload.decision %q does not match the panel resolution %q",
					p.Decision, resolved)
			}
		}
		if err := forbid("appeal", forbidden{
			"winner": string(p.Winner), "against": string(p.Against),
			"penalty": string(p.Penalty), "targetEventId": p.TargetEventID,
		}, false); err != nil {
			return err
		}

	case KindConduct:
		if !p.Against.Valid() {
			return fmt.Errorf("conduct payload.against must be A or B")
		}
		if !p.Penalty.Valid() {
			return fmt.Errorf("conduct payload.penalty must be warning, stroke, game or match")
		}
		if p.ServedFrom != "" && !p.ServedFrom.Valid() {
			return fmt.Errorf("conduct payload.servedFrom must be L or R")
		}
		if p.Reason != "" && !scoring.ConductReason(p.Reason).Valid() {
			return fmt.Errorf("conduct payload.reason %q is not a conduct reason", p.Reason)
		}
		if err := forbid("conduct", forbidden{
			"winner": string(p.Winner), "by": string(p.By),
			"decision": string(p.Decision), "targetEventId": p.TargetEventID,
		}, len(p.Votes) > 0); err != nil {
			return err
		}

	case KindVoid, KindRestore:
		if p.TargetEventID == "" {
			return fmt.Errorf("%s payload.targetEventId is required", e.Kind)
		}
		if err := forbid(string(e.Kind), forbidden{
			"winner": string(p.Winner), "by": string(p.By),
			"decision": string(p.Decision), "against": string(p.Against),
			"penalty": string(p.Penalty), "reason": p.Reason,
			"servedFrom": string(p.ServedFrom),
		}, len(p.Votes) > 0); err != nil {
			return err
		}
	}

	return nil
}

type forbidden map[string]string

func forbid(kind string, fields forbidden, votesSet bool) error {
	for name, value := range fields {
		if value != "" {
			return fmt.Errorf("%s payload must not set %q", kind, name)
		}
	}
	if votesSet {
		return fmt.Errorf("%s payload must not set \"votes\"", kind)
	}
	return nil
}

// EffectiveEvents returns the scoring events that currently count, with voids
// and restores applied.
//
// Resolution is a single forward pass: a void adds its target to the voided
// set, a restore removes it. Because both are themselves ordinary log entries,
// undoing three rallies and redoing two leaves all five control events on the
// record while the projection sees only what is genuinely in play.
func EffectiveEvents(events []Event) []Event {
	voided := make(map[string]struct{})
	for _, event := range events {
		switch event.Kind {
		case KindVoid:
			voided[event.Payload.TargetEventID] = struct{}{}
		case KindRestore:
			delete(voided, event.Payload.TargetEventID)
		}
	}

	out := make([]Event, 0, len(events))
	for _, event := range events {
		if !event.Kind.IsScoring() {
			continue
		}
		if _, gone := voided[event.ID]; gone {
			continue
		}
		out = append(out, event)
	}
	return out
}

// VoidedIDs returns the set of event ids currently retracted.
func VoidedIDs(events []Event) map[string]struct{} {
	voided := make(map[string]struct{})
	for _, event := range events {
		switch event.Kind {
		case KindVoid:
			voided[event.Payload.TargetEventID] = struct{}{}
		case KindRestore:
			delete(voided, event.Payload.TargetEventID)
		}
	}
	return voided
}

// ToScoringEvent converts one cloud event into the shape the rules engine
// consumes. It mirrors how the Dart store builds a RallyEvent for each action,
// so the same log produces the same score on both sides.
func ToScoringEvent(event Event) (scoring.Event, error) {
	p := event.Payload
	box := p.ServedFrom
	if !box.Valid() {
		return scoring.Event{}, fmt.Errorf("event %s has no service box", event.ID)
	}

	switch event.Kind {
	case KindRally:
		winner := p.Winner
		return scoring.Event{
			Winner:     &winner,
			ServedFrom: box,
			At:         event.OccurredAt,
		}, nil

	case KindAppeal:
		return scoring.AppealEvent(scoring.AppealRecord{
			By:          p.By,
			Decision:    p.Decision,
			Reason:      scoring.AppealReason(p.Reason),
			Votes:       p.Votes,
			VideoReview: p.VideoReview,
		}, box, event.OccurredAt), nil

	case KindConduct:
		return scoring.ConductEvent(scoring.ConductRecord{
			Against: p.Against,
			Penalty: p.Penalty,
			Reason:  scoring.ConductReason(p.Reason),
		}, box, event.OccurredAt), nil
	}

	return scoring.Event{}, fmt.Errorf("event kind %q is not a scoring event", event.Kind)
}

// ToScoringEvents converts an already-filtered slice of effective events.
func ToScoringEvents(events []Event) ([]scoring.Event, error) {
	out := make([]scoring.Event, 0, len(events))
	for _, event := range events {
		converted, err := ToScoringEvent(event)
		if err != nil {
			return nil, err
		}
		out = append(out, converted)
	}
	return out, nil
}
