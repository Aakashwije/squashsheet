# Undo and redo: device log vs cloud log

The device deletes. The cloud does not. This document is the mapping between
the two, because it is the one place where the local model and the cloud model
deliberately differ.

## What the device does

`frontend/lib/domain/types.dart` stores a match as an immutable `MatchSetup`
plus an append-only `List<RallyEvent>`. Undo pops the last entry
(`undoLastRally`) and pushes it onto an in-memory redo stack; redo re-appends it
verbatim, keeping the original timestamp and service box (`appendRally`).

That is the right model on a device:

- Undo is a pop, so everything downstream — score, games won, server, service
  box, match completion — unwinds by re-running `projectMatch` over a shorter
  list. There is no separate unwind path to get wrong.
- The redo stack is deliberately **not** persisted. A redo stack that survived
  a restart would invite replaying rallies into a match whose context the
  marker has long since lost.

## What the cloud needs instead

The cloud log is the audit trail an official scorecard is generated from. If
undo deleted an event there, the record would no longer show that a rally was
scored and then retracted — only that it never happened. For a disputed match
that difference matters.

So the cloud log is strictly append-only, and undo is expressed as a new event:

| Device action | Cloud event | Payload |
| --- | --- | --- |
| score a rally | `rally` | `winner`, `servedFrom` |
| record an appeal | `appeal` | `by`, `decision`, `reason`, `votes`, `videoReview` |
| record a conduct penalty | `conduct` | `against`, `penalty`, `reason` |
| **undo** (pop the last entry) | `void` | `targetEventId` |
| **redo** (re-append verbatim) | `restore` | `targetEventId` |

## How a voided event stops counting

`domain.EffectiveEvents` makes one forward pass over the log:

- a `void` adds its target to the voided set,
- a `restore` removes it,
- `void` and `restore` are themselves never projected.

Whatever remains in the voided set at the end is excluded, and the surviving
scoring events are handed to `scoring.Project` — the same algorithm, in the
same order, as the device runs. Undoing three rallies and redoing two leaves
all five control events on the record while the projection sees only what is
genuinely in play.

Because the projection is recomputed from scratch every time, a void unwinds a
completed game or a completed match exactly the way the device's undo does. It
is the same code path, reading a shorter list.

## Why not just delete and re-append?

Three reasons, in order of weight:

1. **The audit trail is the product.** A retracted decision is part of what
   happened. `projection.stats.voidedEvents` counts them, so a scorecard can
   show that a correction was made.
2. **Deletion is not idempotent.** Sync retries. "Remove the last event" applied
   twice removes two events; "void event `X`" applied twice is rejected the
   second time, because `X` is already voided. Every cloud event carries a
   stable client-generated id, and that is what makes a dropped response safe
   to retry.
3. **Deletion is ambiguous across devices.** "Undo the last one" means different
   things to two devices holding different views of the log. `void` names its
   target, so it means the same thing to everyone.

## Rules the server enforces

At `POST /api/v1/matches/{matchId}/sync`, each event is validated against the
projection as it stands at that point in the batch:

- A `rally`, `appeal`, or `conduct` on a **completed** match is rejected. The
  device already refuses this (`awardRally` returns the match unchanged when
  `state.isComplete`); the server enforces it so a stale offline queue cannot
  add a rally to a finished scorecard.
- A `void` **is** allowed on a completed match. That is how a marker corrects a
  mistaken match point, and refusing it would make the deciding rally the one
  thing on the record that could never be fixed.
- `void` requires a target that exists, is a scoring event, and is not already
  voided.
- `restore` requires a target that exists, is a scoring event, and is currently
  voided.
- Neither `void` nor `restore` may carry scoring fields; `domain.Event.ValidatePayload`
  rejects a payload that mixes kinds.

## What the device sends

The Flutter sync layer (`frontend/lib/cloud/`) queues one cloud event per local
action:

- `MatchStore.awardRallyTo` → `rally`
- `MatchStore.recordAppealDecision` → `appeal`
- `MatchStore.recordConductPenalty` → `conduct`
- `MatchStore.undo` → `void` naming the event id of the entry it popped
- `MatchStore.redo` → `restore` naming the same event id

The device therefore only ever voids the entry it just popped — the last
effective event — which is exactly what its own undo does. The API is more
permissive and will void any named scoring event, so a tournament desk can
correct an earlier mistake; the full trail is retained either way.

The queue is persisted locally and keyed by event id, so an undo made in a
basement court with no signal reaches the cloud in the right order, once,
whenever the device next has a connection.
