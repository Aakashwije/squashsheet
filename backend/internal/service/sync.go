package service

import (
	"context"
	"fmt"
	"time"

	"github.com/Aakashwije/squashsheet/backend/internal/auth"
	"github.com/Aakashwije/squashsheet/backend/internal/domain"
	"github.com/Aakashwije/squashsheet/backend/internal/scoring"
)

// IncomingEvent is one event as submitted by a device.
//
// The server fills in actorId, receivedAt, and version; a client that sends
// them is ignored, because they are the fields that make the log an audit
// trail rather than a client assertion.
type IncomingEvent struct {
	ID             string
	Kind           domain.EventKind
	ClientSequence int64
	OccurredAt     time.Time
	Payload        domain.EventPayload
}

// SyncInput is one sync request.
type SyncInput struct {
	// BaseVersion is the server version the client believes it is up to date
	// with. It is the optimistic-concurrency token.
	BaseVersion int64

	// ClientID identifies the device, so a match can tell its own retries from
	// a second device scoring the same court.
	ClientID string

	Events []IncomingEvent
}

// RejectedEvent explains why one event did not make it onto the log.
type RejectedEvent struct {
	ID     string `json:"id"`
	Reason string `json:"reason"`
}

// SyncResult is the outcome of an accepted sync.
type SyncResult struct {
	MatchID                string            `json:"matchId"`
	ServerVersion          int64             `json:"serverVersion"`
	AcceptedEventIDs       []string          `json:"acceptedEventIds"`
	DuplicateEventIDs      []string          `json:"duplicateEventIds"`
	RejectedEvents         []RejectedEvent   `json:"rejectedEvents"`
	Projection             domain.Projection `json:"projection"`
	EventsSinceBaseVersion []domain.Event    `json:"eventsSinceBaseVersion"`
}

// ConflictError is a genuine competing write: the match moved on in a way this
// client's submission cannot simply be appended to.
//
// It carries everything the client needs to reconcile — the current version,
// the events it has not seen, and the authoritative projection — because the
// one thing the server must not do is quietly merge two live scoring
// sequences into one scorecard.
type ConflictError struct {
	ServerVersion          int64
	EventsSinceBaseVersion []domain.Event
	Projection             domain.Projection
	Message                string
}

func (e *ConflictError) Error() string { return e.Message }

// Sync appends a batch of events to a match and returns the re-derived
// projection.
//
// The contract:
//
//   - Event ids are idempotent. An event already on the log is reported as a
//     duplicate and never appended twice, so a retry after a dropped response
//     is safe.
//   - The batch is applied atomically to the match document, guarded by the
//     version it was validated against.
//   - Every event is validated against the projection as it stands at that
//     point in the batch, not against the state the client thought it had.
//   - A competing write is a 409 with the missing events, never a merge.
func (s *MatchService) Sync(
	ctx context.Context,
	identity auth.Identity,
	clubID, matchID string,
	input SyncInput,
) (SyncResult, error) {
	if _, err := requireWriter(identity, clubID); err != nil {
		return SyncResult{}, err
	}
	if err := s.validateSyncInput(input); err != nil {
		return SyncResult{}, err
	}

	match, err := s.Get(ctx, identity, clubID, matchID)
	if err != nil {
		return SyncResult{}, err
	}
	if match.Archived {
		return SyncResult{}, domain.Conflictf("match is archived and accepts no further events")
	}
	if input.BaseVersion > match.Version {
		return SyncResult{}, domain.Validationf(
			"baseVersion %d is ahead of the server version %d", input.BaseVersion, match.Version)
	}

	submitted := make(map[string]struct{}, len(input.Events))
	for _, event := range input.Events {
		submitted[event.ID] = struct{}{}
	}

	// Anything appended since the client's base version that this batch is not
	// itself re-sending is another writer. Re-sent events are a retry, and a
	// retry must not be reported as a conflict.
	for _, event := range match.EventsSince(input.BaseVersion) {
		if _, resent := submitted[event.ID]; !resent {
			return SyncResult{}, &ConflictError{
				ServerVersion:          match.Version,
				EventsSinceBaseVersion: match.EventsSince(input.BaseVersion),
				Projection:             match.Projection,
				Message: fmt.Sprintf(
					"the match moved to version %d while this client was at %d",
					match.Version, input.BaseVersion),
			}
		}
	}

	result := SyncResult{
		MatchID:           matchID,
		AcceptedEventIDs:  []string{},
		DuplicateEventIDs: []string{},
		RejectedEvents:    []RejectedEvent{},
	}

	working := append([]domain.Event(nil), match.Events...)
	state, err := domain.ProjectState(match.Setup, working)
	if err != nil {
		return SyncResult{}, domain.Internalf(err, "stored match could not be projected")
	}

	now := s.now()
	version := match.Version
	accepted := []domain.Event{}

	for index, incoming := range input.Events {
		if match.HasEvent(incoming.ID) {
			result.DuplicateEventIDs = append(result.DuplicateEventIDs, incoming.ID)
			continue
		}

		event := domain.Event{
			ID:             incoming.ID,
			Kind:           incoming.Kind,
			ActorID:        identity.UserID,
			ClientID:       input.ClientID,
			ClientSequence: incoming.ClientSequence,
			OccurredAt:     incoming.OccurredAt.UTC(),
			ReceivedAt:     now,
			Payload:        incoming.Payload,
		}

		if reason := validateAgainstState(&event, working, state); reason != "" {
			result.RejectedEvents = append(result.RejectedEvents, RejectedEvent{
				ID: incoming.ID, Reason: reason,
			})
			// Everything after this was composed against a state that will
			// never exist. Reporting them as rejected is honest; applying them
			// would silently reorder the match.
			for _, skipped := range input.Events[index+1:] {
				result.RejectedEvents = append(result.RejectedEvents, RejectedEvent{
					ID:     skipped.ID,
					Reason: "not applied: an earlier event in this batch was rejected",
				})
			}
			break
		}

		version++
		event.Version = version
		working = append(working, event)
		accepted = append(accepted, event)
		result.AcceptedEventIDs = append(result.AcceptedEventIDs, event.ID)

		if state, err = domain.ProjectState(match.Setup, working); err != nil {
			return SyncResult{}, domain.Internalf(err, "event %s produced an unprojectable log", event.ID)
		}
	}

	projection, err := domain.BuildProjection(match.Setup, working, match.Archived)
	if err != nil {
		return SyncResult{}, domain.Internalf(err, "could not rebuild the projection")
	}

	if len(accepted) > 0 {
		// Conditional on the version we validated against: if another writer
		// landed between the read and here, this matches nothing and we report
		// a conflict rather than appending onto a log we did not check.
		ok, err := s.matches.AppendEvents(
			ctx, clubID, matchID, match.Version, accepted, projection, version, now)
		if err != nil {
			return SyncResult{}, domain.Internalf(err, "could not append events")
		}
		if !ok {
			current, err := s.matches.Get(ctx, clubID, matchID)
			if err != nil {
				return SyncResult{}, domain.Internalf(err, "could not reload the match after a conflict")
			}
			return SyncResult{}, &ConflictError{
				ServerVersion:          current.Version,
				EventsSinceBaseVersion: current.EventsSince(input.BaseVersion),
				Projection:             current.Projection,
				Message:                "another device wrote to this match during the sync",
			}
		}
	}

	result.ServerVersion = version
	result.Projection = projection
	result.EventsSinceBaseVersion = eventsSince(working, input.BaseVersion)
	return result, nil
}

func (s *MatchService) validateSyncInput(input SyncInput) error {
	if input.BaseVersion < 0 {
		return domain.Validationf("baseVersion must not be negative")
	}
	if input.ClientID == "" {
		return domain.Validationf("clientId is required")
	}
	if len(input.Events) > s.limits.MaxSyncBatch {
		return domain.Validationf(
			"a sync batch is limited to %d events, got %d", s.limits.MaxSyncBatch, len(input.Events))
	}

	seen := make(map[string]struct{}, len(input.Events))
	var previousSequence int64 = -1
	for _, event := range input.Events {
		if !validUUID(event.ID) {
			return domain.Validationf("event id %q must be a UUID", event.ID)
		}
		if _, duplicate := seen[event.ID]; duplicate {
			return domain.Validationf("event id %s appears twice in the same batch", event.ID)
		}
		seen[event.ID] = struct{}{}

		if event.ClientSequence < 0 {
			return domain.Validationf("clientSequence must not be negative")
		}
		if event.ClientSequence <= previousSequence {
			return domain.Validationf(
				"clientSequence must increase within a batch: %d followed %d",
				event.ClientSequence, previousSequence)
		}
		previousSequence = event.ClientSequence

		if event.OccurredAt.IsZero() {
			return domain.Validationf("event %s has no occurredAt", event.ID)
		}
	}
	return nil
}

// validateAgainstState checks one event against the match as it stands, and
// fills in the service box when the client left it to the server. It returns a
// human-readable reason, or "" when the event is acceptable.
func validateAgainstState(
	event *domain.Event,
	log []domain.Event,
	state scoring.State,
) string {
	if err := event.ValidatePayload(); err != nil {
		return err.Error()
	}

	switch {
	case event.Kind.IsScoring():
		// The device stops scoring a decided match; the server enforces it, so
		// a stale queue cannot add a rally to a finished scorecard.
		if state.IsComplete {
			return "the match is already complete"
		}
		if event.Payload.ServedFrom == "" {
			// The box is the server's to default, exactly as the device
			// defaults it from its own projection.
			event.Payload.ServedFrom = state.ServiceBox
		}

	case event.Kind == domain.KindVoid:
		target, found := findEvent(log, event.Payload.TargetEventID)
		if !found {
			return fmt.Sprintf("no event %s on this match to void", event.Payload.TargetEventID)
		}
		if !target.Kind.IsScoring() {
			return "only a scoring event can be voided"
		}
		if _, alreadyVoided := domain.VoidedIDs(log)[target.ID]; alreadyVoided {
			return fmt.Sprintf("event %s is already voided", target.ID)
		}

	case event.Kind == domain.KindRestore:
		target, found := findEvent(log, event.Payload.TargetEventID)
		if !found {
			return fmt.Sprintf("no event %s on this match to restore", event.Payload.TargetEventID)
		}
		if !target.Kind.IsScoring() {
			return "only a scoring event can be restored"
		}
		if _, voided := domain.VoidedIDs(log)[target.ID]; !voided {
			return fmt.Sprintf("event %s is not voided", target.ID)
		}
	}

	return ""
}

func findEvent(log []domain.Event, id string) (domain.Event, bool) {
	for _, event := range log {
		if event.ID == id {
			return event, true
		}
	}
	return domain.Event{}, false
}

func eventsSince(log []domain.Event, version int64) []domain.Event {
	out := make([]domain.Event, 0, len(log))
	for _, event := range log {
		if event.Version > version {
			out = append(out, event)
		}
	}
	return out
}
