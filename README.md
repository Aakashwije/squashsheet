# Squash Score Sheet

Professional match scoring for referees, clubs, and tournament desks. The match
record it keeps is the record the PDF scorecard is generated from, so it
captures more than the score: who served each rally, which box they served from,
and when.

The repository holds two applications:

```
frontend/    Flutter app — iOS, Android, macOS, and web from one codebase
backend/     Go + MongoDB API — optional cloud record and multi-device sync
```

The app is offline-first and stays that way. A referee scores a whole match with
no network, and the backend is something the record syncs *to* afterwards, never
something scoring waits on. A build with no backend configured behaves exactly
as the app always has.

## Running

### The app

The Flutter SDK is installed at `~/development/flutter` on this machine and is
not on `PATH` by default. Add it once:

```bash
export PATH="$HOME/development/flutter/bin:$PATH"
```

Then, from [`frontend/`](frontend/):

```bash
flutter pub get
flutter run          # pick a device when prompted
flutter test         # 192 tests
flutter analyze      # lints and type checks
flutter build web    # or ios / apk / macos
```

To point a build at a local backend:

```bash
flutter run \
  --dart-define=SQUASHSHEET_CLOUD_URL=http://localhost:8080 \
  --dart-define=SQUASHSHEET_CLUB_ID=11111111-1111-4111-8111-111111111111 \
  --dart-define=SQUASHSHEET_DEV_TOKEN=dev:referee-1
```

### The backend

Go is installed at `/usr/local/go` and is not on `PATH` by default; the
backend's `Makefile` prepends it. Docker is needed for MongoDB. From
[`backend/`](backend/):

```bash
make compose-up        # MongoDB on localhost:27017
cp .env.example .env
make dev               # API on http://localhost:8080
make seed-membership   # give the development user a club
make check             # gofmt, vet, test, test-race
```

[`backend/README.md`](backend/README.md) has the full guide, including running
in Docker, real OIDC configuration, and the fixture import/export.

## What is built

- New match: player names, best of 3 or 5, first server and their chosen box.
- Tournament metadata: event, division, round, court, clubs, countries, and match official.
- Three officiating modes — regular, elite finals, and training — chosen at setup.
- Live scoring: one tap per rally, point-a-rally to 11, win by two.
- Live elapsed timer, game clock, interval countdown, animated counters, haptic
  feedback, match log, and the match phase from warm-up through to complete.
- Appeals: pick the appealing player and a reason, then no let, yes let, or
  stroke — with the scoring impact applied by the rules engine.
- Elite finals: a private three-referee ballot where the device is handed
  around, the majority decides, and only the final decision is announced.
- Training mode: each decision shows its WSF Rule 8 rationale before it is
  applied, so markers can practise.
- Conduct penalties: warning, stroke, game, and match, with a reason, and
  double confirmation before a game or match is awarded.
- Automatic game and match detection, including the 10-10 tie-break.
- Undo and redo, to any depth, unwinding rallies, appeals, conduct penalties,
  completed games, and completed matches.
- Match history: completed matches are saved automatically, with a scorecard
  view showing the games table and the filterable match timeline.
- Offline throughout — the match in progress and the history both survive
  backgrounding and app restarts, and nothing about scoring needs a network.
- Optional cloud sync: a club backend that keeps the canonical record, re-derives
  every score server-side, and reconciles several devices without ever merging
  two scoring sequences behind an official's back.
- Operations dashboard, player directory, tournament records, and match statistics.
- Print-ready official PDF scorecards, plus JSON and CSV exports of the record.
- Keyboard shortcuts on tablet and desktop: `1` and `2` score, `A` appeals,
  `C` opens conduct, `U` undoes, `R` redoes.
- Runtime validation protects scoring from corrupt or incompatible stored records.
- Responsive light and OLED dark themes with accessible controls and live score announcements.

## Architecture

```
frontend/lib/domain/    pure Dart rules — no Flutter imports
                          rules       PAR-11 scoring and service
                          referee     Rule 8 decisions and the panel
frontend/lib/state/     match store and history storage
frontend/lib/cloud/     optional sync: queue, transport, conflict handling
frontend/lib/screens/   go_router screens
                          dashboard      operations dashboard
                          new_match      match setup
                          scoring        live match
                          history        list
                          scorecard      scorecard detail
                          players        player directory
                          tournaments    event summaries
                          statistics     match intelligence
frontend/lib/widgets/   shared UI
frontend/lib/theme/     palette, spacing, and text styles
frontend/lib/util/      formatting and the PDF scorecard

backend/internal/scoring/     the rules engine, ported from the Dart domain
backend/internal/domain/      aggregates, the cloud event log, typed errors
backend/internal/repository/  MongoDB queries, cursor pagination, aggregations
backend/internal/service/     sync, players, tournaments, statistics
backend/internal/http/        routing, decoding, the one error shape
backend/internal/auth/        JWT/JWKS verification, identity, roles
backend/migrations/           collection validators and indexes
```

### The match is an event log

`Match` is an immutable `MatchSetup` plus an append-only list of rallies.
Scores, games won, current server, service box, and the per-rally history are
all derived by `projectMatch()`.

This keeps undo honest — it pops one entry and everything downstream unwinds —
and means the audit trail the official scorecard needs already exists rather
than having to be reconstructed. It also avoids snapshot-per-action state
history, which grows quadratically once snapshots contain their own history.

Appeals and conduct penalties are entries in that same log rather than a
parallel list, because both can move the score. A rally entry carries an
optional `winner` — null for a yes-let replay or a conduct warning, which
score nothing — so a stroke, a no let, and a played rally all reach the score
through one code path, and undo unwinds a decision exactly the way it unwinds
a rally.

### Interference decisions

`domain/referee.dart` holds Rule 8 and nothing else: which player a decision
awards the point to, the panel resolution, and the short rationale shown in
training mode. It knows nothing about scoring, and `match.dart` knows nothing
about how a decision was arrived at — it is handed the outcome.

That split is what makes the three-referee panel testable in isolation. The
panel resolves by majority; three different answers resolve to a yes let,
which is the conservative outcome because a replayed rally takes nothing away
from either player.

In elite finals mode each referee votes behind a hand-over screen and the
individual votes are stored on the appeal record but never announced — the
announcement shows the final decision alone, as it is called on court.

### Service box handling

WSF Rule 4 gives the incoming server a free choice of box at the start of a
game and after every hand-out; while a server keeps winning rallies they must
alternate boxes. The engine enforces the alternation and leaves the choice
open otherwise, which is why `servedFrom` is recorded on each rally rather than
derived — the choice is an input, not an output.

When the choice is open the scoring screen defaults to the right box and
enables the L/R control so the marker can change it before the rally. When the
box is mandated by the rules the control is disabled.

### Redo

Undo pops a rally onto a redo stack; redo re-appends it verbatim, keeping the
original timestamp and service box rather than re-deriving either. Scoring any
new rally clears the stack.

The stack is deliberately **not** persisted. A redo stack that survives a
restart invites replaying rallies into a match whose context the marker has
long since lost.

### History

Completed matches are stored under `squashsheet:match-history:v1` as whole
`Match` documents, not summaries, so the PDF renderer can later re-derive
everything from the same canonical record the live screen used. Entries are
capped at 200, newest first.

The store writes to history when a match completes and removes it again if the
deciding rally is undone, so history contains completed matches and nothing
else.

### Player identity

A `PlayerRef` inside a match is a record of *what was typed at the time*. A
`Player` in the registry (`frontend/lib/domain/player.dart`) is the club's
canonical record of a person. Resolution goes: pinned registry id, then the
normalised spelling, then nothing.

That indirection is the point. Merging two duplicates rewrites **no stored
match** — it only re-points the aliases, so a merge can never corrupt a
scorecard. Normalising folds case, padding, and repeated inner spaces, so
`"Ali Farag"`, `"ali farag"`, and `"Ali  Farag"` were never separate people to
begin with.

Match setup autocompletes from the registry; picking a suggestion pins the
match to that player and fills in their club and country. Anything typed fresh
is registered on the spot, and history that predates the registry is backfilled
on first launch by the same normalised-name rule profiles already used — so
grouping does not change, only what the directory knows about.

Two genuinely different people who share a name are distinguishable going
forward, because picking each from autocomplete pins a different id. In history
written before the registry existed they are indistinguishable, and merging is
the wrong tool there — that limit is inherent to names as identity.

The backend keeps the same model, with a unique index on
`(clubId, normalizedName)` so two devices registering the same person converge
on one record instead of racing to create duplicates.

### Conduct penalties

A conduct warning scores nothing, a conduct stroke scores a point, and a
conduct game or match awards the game or match outright. All four are the same
kind of log entry; the projection reads the penalty and applies it at the
right level, which is why a conduct game can end the match when it takes a
player to their winning game count.

The points already played still stand on the record when a game is awarded —
the game is decided by the penalty, but the scorecard should still show what
was on the board when it happened.

Awarding a game or the match asks for a second confirmation. Both are
announced to the whole court and are the hardest thing in the app to walk
back, so the flow makes the official say it twice.

### Player colours

The two players are emerald and sky, not two greens. The pair has to be told
apart instantly from the referee's chair, and green against blue is the one
split that survives every form of colour blindness — where green against amber
or red does not.

### The scorecard PDF

The document is composed directly with the `pdf` package rather than rendered
from an HTML string, which keeps the layout under our control and needs no web
view. Roboto is bundled in `frontend/assets/fonts/` and embedded in the
document, so export works courtside with no network — the PDF standard fonts
cannot draw an en dash or an accented player name.

## The backend

### One rules engine, written twice

`backend/internal/scoring` is a deliberately literal port of
`frontend/lib/domain/{types,rules,referee,match}.dart` — same type names, same
wire values, same control flow. The server must never disagree with the device
about a score, so idiomatic Go took second place to a line-by-line
correspondence, and the Go tests are ported case-for-case from
`frontend/test/domain/`. If a rule changes on one side, the matching case fails
on the other.

The alternative — trusting the client's score — was rejected because the
scorecard is an official record. The server rebuilds the projection from the
setup and the event log on every accepted batch and ignores any score a client
sends.

### The cloud log never deletes

The device pops an entry on undo. The cloud log cannot, because a retracted
rally is part of what happened: for a disputed match, "scored and then
retracted" and "never happened" are different facts.

So undo becomes a `void` event naming its target, redo becomes a `restore`, and
the projection is recomputed with the voided set excluded. Deletion would also
break sync: "remove the last event" applied twice removes two, whereas "void
event X" applied twice is simply rejected the second time. The full mapping is
in [`backend/docs/undo-redo.md`](backend/docs/undo-redo.md).

### Sync is idempotent, atomic, and never silently merged

Every event carries a stable client-generated id, so a retry after a dropped
response is recognised as a duplicate rather than appended twice. A batch lands
in one conditional update guarded by the version it was validated against.

When two devices genuinely disagree — a second device scored the same court —
the server returns `409` with its current version and the events the client has
not seen, and the device stops and surfaces it. Interleaving two live scoring
sequences into one scorecard behind an official's back is the one thing this
system must not do.

### Tenancy

Every tenant-owned document carries a `clubId`, and every club-scoped query
takes it as an argument. Identity comes from the verified token's subject and
roles come from the stored membership, so a `userId` or `role` in a request body
is data, not authority. A caller naming a club they are not a member of gets
`404`, not `403` — confirming that a match exists is itself a leak.

## Quality gates

```bash
# App
cd frontend
flutter analyze
flutter test
flutter build web

# Backend
cd backend
make check              # gofmt -l, go vet, go test, go test -race
make test-integration   # adds the MongoDB tests (needs `make compose-up`)
```

`flutter test` covers five levels:

- `test/domain/` — the scoring engine: PAR-11, tie-breaks, service box
  alternation, hand-outs, game and match detection, undo, and summaries. Also
  the referee module: the panel resolution against every three-vote
  combination, the scoring impact of each decision, and conduct penalties up
  to a game or match award.
- `test/state/` — persistence and the store, against an in-memory
  `SharedPreferences`.
- `test/cloud/` — the sync layer against a scripted transport: that scoring
  works with no cloud at all, that the queue survives a restart, that a retry
  after a dropped response does not duplicate an event, that undo queues a
  `void` and redo a `restore`, and that a `409` blocks the match instead of
  discarding a referee's work.
- `test/widget/` — the real screens, rendered. These check layout at a 360 pt
  phone width and in landscape, which is where the score panel and the history
  rows are tightest, and drive the appeal and conduct flows end to end —
  including a full three-referee ballot.
- `test/util/` — the PDF is generated and checked, including a match with no
  rallies and names outside Latin-1; and the JSON and CSV exports are checked
  for round-trip fidelity, including rejection of corrupt decision records.

`go test ./...` covers the ported scoring rules, the sync contract
(idempotency, version conflicts, tenant isolation, void auditing), the HTTP
surface end to end, JWT and JWKS verification including algorithm confusion, and
the configuration guards. The MongoDB integration tests — unique indexes, the
version-guarded update, keyset pagination, the statistics pipeline — skip with a
printed explanation unless `MONGO_TEST_URI` is set.
