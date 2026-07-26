# Squash Score Sheet

Professional match scoring for referees, clubs, and tournament desks, built with
Flutter + Dart. The match record it keeps is the record the PDF scorecard is
generated from, so it captures more than the score: who served each rally, which
box they served from, and when.

The app lives in [`flutter/`](flutter/). It runs on iOS, Android, macOS, and the
web from a single codebase.

## Running

The Flutter SDK is installed at `~/development/flutter` on this machine and is
not on `PATH` by default. Add it once:

```bash
export PATH="$HOME/development/flutter/bin:$PATH"
```

Then, from `flutter/`:

```bash
flutter pub get
flutter run          # pick a device when prompted
flutter test         # 109 tests
flutter analyze      # lints and type checks
flutter build web    # or ios / apk / macos
```

## What is built

- New match: player names, best of 3 or 5, first server and their chosen box.
- Tournament metadata: event, division, round, court, clubs, countries, and match official.
- Live scoring: one tap per rally, point-a-rally to 11, win by two.
- Live elapsed timer, animated counters, haptic feedback, recent rally feed, and game/match ball.
- Official decisions: timeout, let, no let, stroke, conduct warning, yellow card, and red card.
- Automatic game and match detection, including the 10-10 tie-break.
- Undo and redo, to any depth, unwinding completed games and completed matches.
- Match history: completed matches are saved automatically, with a scorecard
  view showing the games table and the full rally log.
- Offline throughout — the match in progress and the history both survive
  backgrounding and app restarts. Nothing leaves the device.
- Operations dashboard, player directory, tournament records, and match statistics.
- Print-ready official PDF scorecards with sharing support.
- Runtime validation protects scoring from corrupt or incompatible stored records.
- Responsive light and OLED dark themes with accessible controls and live score announcements.

## Architecture

```
flutter/lib/domain/    pure Dart rules — no Flutter imports
flutter/lib/state/     match store and history storage
flutter/lib/screens/   go_router screens
                         dashboard      operations dashboard
                         new_match      match setup
                         scoring        live match
                         history        list
                         scorecard      scorecard detail
                         players        player directory
                         tournaments    event summaries
                         statistics     match intelligence
flutter/lib/widgets/   shared UI
flutter/lib/theme/     palette, spacing, and text styles
flutter/lib/util/      formatting and the PDF scorecard
```

### The match is an event log

`Match` is an immutable `MatchSetup` plus an append-only list of rallies.
Scores, games won, current server, service box, and the per-rally history are
all derived by `projectMatch()`.

This keeps undo honest — it pops one rally and everything downstream unwinds —
and means the audit trail the official scorecard needs already exists rather
than having to be reconstructed. It also avoids snapshot-per-action state
history, which grows quadratically once snapshots contain their own history.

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
`Player` in the registry (`flutter/lib/domain/player.dart`) is the club's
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

### The scorecard PDF

The document is composed directly with the `pdf` package rather than rendered
from an HTML string, which keeps the layout under our control and needs no web
view. Roboto is bundled in `flutter/assets/fonts/` and embedded in the
document, so export works courtside with no network — the PDF standard fonts
cannot draw an en dash or an accented player name.

## Quality gates

```bash
cd flutter
flutter analyze
flutter test
flutter build web
```

`flutter test` covers four levels:

- `test/domain/` — the scoring engine: PAR-11, tie-breaks, service box
  alternation, hand-outs, game and match detection, undo, and summaries.
- `test/state/` — persistence and the store, against an in-memory
  `SharedPreferences`.
- `test/widget/` — the real screens, rendered. These check layout at a 360 pt
  phone width and in landscape, which is where the score panel and the history
  rows are tightest.
- `test/util/` — the PDF is generated and checked, including a match with no
  rallies and names outside Latin-1.
