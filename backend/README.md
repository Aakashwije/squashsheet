# SquashSheet backend

Go + MongoDB API for the SquashSheet scoring app. The device stays the source of
truth while a match is played — a referee scores with no network and syncs
afterwards — and this service holds the canonical record, re-deriving every
score from the event log rather than trusting a client's arithmetic.

Module path: `github.com/Aakashwije/squashsheet/backend`, taken from the git
remote.

## Requirements

- Go 1.26 or newer. On this machine Go is at `/usr/local/go/bin` and is not on
  `PATH`; the `Makefile` prepends it, so `make` targets work either way.
  For bare `go` commands: `export PATH="/usr/local/go/bin:$PATH"`.
- Docker, for local MongoDB. Everything except the repository integration tests
  runs without it.

## Quick start

```bash
cd backend

# 1. Start MongoDB (localhost:27017, data in a named volume)
make compose-up

# 2. Configure
cp .env.example .env        # then edit if you need to; the defaults work locally

# 3. Run the API with development auth against local MongoDB
make dev                    # http://localhost:8080

# 4. Give the development user a club membership
make seed-membership
```

`make dev` sets the environment inline, so it does not read `.env`. To run with
your own file instead:

```bash
set -a && . ./.env && set +a
make run
```

Collection validators and indexes are applied at startup on every boot. There is
no separate migration step to remember.

## Calling the API in development

With `APP_ENV=development` and `DEV_AUTH_ENABLED=true`, the API accepts an
unsigned developer identity. `config.Load` **fails startup** if that flag is set
in any other environment, so it cannot be switched on in production by setting
one variable.

```bash
API=http://localhost:8080
CLUB=11111111-1111-4111-8111-111111111111
AUTH="Authorization: Bearer dev:referee-1"

# Unauthenticated probes
curl -s $API/healthz
curl -s $API/readyz

# Who am I, and which clubs am I in?
curl -s $API/api/v1/me -H "$AUTH"

# Club-scoped reads. X-Club-Id can be omitted if you belong to exactly one club.
curl -s "$API/api/v1/matches?limit=5" -H "$AUTH" -H "X-Club-Id: $CLUB"
curl -s "$API/api/v1/players?search=ali" -H "$AUTH" -H "X-Club-Id: $CLUB"
curl -s "$API/api/v1/statistics" -H "$AUTH" -H "X-Club-Id: $CLUB"
```

The token format is `dev:<userId>` or `dev:<userId>:<email>`. `make seed-membership`
creates the club and makes `referee-1` an admin of it; pass `USER=` and `CLUB=`
to seed someone else.

For real authentication, set `JWT_ISSUER`, `JWT_AUDIENCE`, and `JWT_JWKS_URL`
and leave `DEV_AUTH_ENABLED` unset. Access tokens are verified against the
issuer's published keys; no password is ever stored here.

## Importing and exporting a test match fixture

With the API running:

```bash
# Creates the fixture match, then syncs a batch of events through it:
# two rallies, a stroke on appeal, a conduct warning, and a rally that is
# voided and then restored — the full undo/redo round trip.
make fixture-import

# Print the match back as the server holds it, with its derived projection
# and full event log.
make fixture-export
```

The fixtures are plain JSON in [`docs/fixtures/`](docs/fixtures/) and use fixed
UUIDs, so re-running `fixture-import` is idempotent: the match already exists
and every event id is already on the log, so the second run reports duplicates
and changes nothing. That is the same property a device relies on when it
retries after a dropped response.

To drive them by hand:

```bash
curl -s -X POST $API/api/v1/matches \
  -H "$AUTH" -H "X-Club-Id: $CLUB" -H 'Content-Type: application/json' \
  --data @docs/fixtures/create-match.json

curl -s -X POST $API/api/v1/matches/aaaaaaaa-0000-4000-8000-000000000001/sync \
  -H "$AUTH" -H "X-Club-Id: $CLUB" -H 'Content-Type: application/json' \
  --data @docs/fixtures/sync-events.json
```

## Tests

```bash
make test              # unit tests; integration tests skip without MongoDB
make test-race         # under the race detector
make test-integration  # everything, including the MongoDB integration tests
make check             # gofmt check, vet, test, test-race — what CI runs
make cover             # coverage summary
```

The repository integration tests need a real MongoDB and are **skipped** unless
`MONGO_TEST_URI` is set — they cover the unique indexes, the version-guarded
conditional update, keyset pagination, and the statistics aggregation, none of
which an in-memory fake can stand in for. A skipped run says so rather than
passing quietly:

```bash
make compose-up
make test-integration   # sets MONGO_TEST_URI=mongodb://localhost:27017
```

Each integration test uses its own throwaway database and drops it afterwards.

## Running in Docker

```bash
make docker-build                       # multi-stage build; runs vet and tests inside
docker run --rm -p 8080:8080 \
  -e APP_ENV=development \
  -e MONGO_URI=mongodb://host.docker.internal:27017 \
  -e DEV_AUTH_ENABLED=true \
  -e CORS_ALLOWED_ORIGINS=http://localhost:3000 \
  squashsheet-api:local

# Or bring up MongoDB and the API together:
make compose-api
```

The runtime image is distroless, non-root, and has no shell — there is nothing
for an attacker who reaches the container to run. `go vet` and `go test` run
inside the build, so an image that exists is an image whose tests passed.

## Configuration

Environment only. Nothing is read from a committed file, no credential has a
default, and a missing required value fails startup rather than booting into a
half-configured state. See [`.env.example`](.env.example) for the full list with
notes.

The values worth knowing:

| Variable | Notes |
| --- | --- |
| `APP_ENV` | `development`, `staging`, `production` |
| `MONGO_URI` | Required. Carries credentials — never logged, not even at debug |
| `DEV_AUTH_ENABLED` | Startup **fails** unless `APP_ENV=development` |
| `JWT_ISSUER` / `JWT_AUDIENCE` / `JWT_JWKS_URL` | Required unless dev auth is on |
| `CORS_ALLOWED_ORIGINS` | Exact origins. Required in production, where `*` is refused |
| `MAX_REQUEST_BYTES` | Bodies are capped before decoding (default 1 MiB) |
| `MAX_SYNC_BATCH` | Events per sync call (default 500) |

## Layout

```
cmd/api/            process wiring: config, Mongo, router, graceful shutdown
internal/scoring/   the rules engine, ported from the Dart domain
internal/domain/    aggregates, the cloud event log, typed errors
internal/repository/ MongoDB queries, cursor pagination, aggregations
internal/service/   application logic: sync, players, tournaments, statistics
internal/http/      routing, request decoding, response rendering
internal/auth/      JWT/JWKS verification, identity, roles
internal/middleware/ request ids, logging, recovery, CORS, body limits
migrations/         collection validators and indexes, applied at startup
docs/               OpenAPI spec, the undo/redo mapping, fixtures
```

Two rules run through all of it:

- **Identity and tenancy come from the token and the stored membership.** A
  `userId`, `clubId`, or `role` in a request body is data, not authority.
- **Derived state is derived.** A projection is always rebuilt from the setup
  and the event log. A client-supplied score is ignored.

## The scoring engine

[`internal/scoring`](internal/scoring/) is a deliberately literal port of
`frontend/lib/domain/{types,rules,referee,match}.dart` — same type names, same
wire values, same control flow. The server must never disagree with the device
about a score, so idiomatic Go took second place to a line-by-line
correspondence.

The tests in [`scoring_test.go`](internal/scoring/scoring_test.go) are ported
case-for-case from `frontend/test/domain/`: PAR-11, the 10-10 tie-break, service
box alternation and free choice, hand-outs, best-of-3 and best-of-5 completion,
appeals and Rule 8 outcomes, the three-referee panel across all 27 vote
combinations, training-mode rationale, and conduct penalties up to a game or
match award. If a rule changes on the device, the matching case here fails.

## The match document

One MongoDB document per match. A best-of-five is on the order of a hundred
events and tens of kilobytes, far below the 16 MiB limit, so the whole log lives
in the aggregate:

```jsonc
{
  "_id": "uuid",
  "clubId": "uuid",
  "createdBy": "user-id",
  "setup":      { /* immutable; no endpoint changes it */ },
  "events":     [ /* append-only */ ],
  "projection": { /* rebuilt server-side on every accepted batch */ },
  "version": 42,                      // +1 per accepted event
  "archived": false
}
```

`version` is both the audit counter and the optimistic-concurrency token: every
write is a conditional update keyed on it.

Statistics counters are denormalised onto `projection.stats` at write time, so
`GET /statistics` is an indexed match plus one group rather than a replay of
every event log in the club. Correct, indexed aggregations first — no Redis and
no second analytics store until these stop being enough.

## Sync

`POST /api/v1/matches/{matchId}/sync` is the offline-first entry point. The
contract, in the order it matters:

- **Idempotent.** Event ids are client-generated and stable. An event already on
  the log is reported in `duplicateEventIds` and never appended twice, so
  retrying after a dropped response is safe. A partially applied batch resumes
  without duplicating.
- **Atomic per match.** Accepted events land in one conditional update, guarded
  by the version they were validated against.
- **Validated against the server's projection.** Each event is checked against
  the score as it stands at that point in the batch. When one is rejected the
  valid prefix still commits, and the rejected event plus everything after it is
  reported in `rejectedEvents` — those were composed against a state that will
  never exist.
- **Never merged.** A genuine competing write returns `409` with the current
  version, the events this client has not seen, and the authoritative
  projection. Two live scoring sequences are never silently interleaved into one
  scorecard.

A retry is distinguished from a conflict by event id: if everything appended
since the client's `baseVersion` is exactly what this batch is re-sending, it is
a retry and it proceeds.

## Undo, redo, and the audit trail

The device deletes on undo; the cloud log never does. Undo becomes a `void`
event naming its target, redo becomes a `restore`, and the projection is
recomputed with the voided set excluded. A retracted rally stays on the record,
which is the point — for a disputed match, "scored and then retracted" and
"never happened" are different facts.

The full mapping, including why deletion would break idempotency, is in
[`docs/undo-redo.md`](docs/undo-redo.md).

## API reference

[`docs/openapi.yaml`](docs/openapi.yaml) is the OpenAPI 3 spec: every endpoint,
schema, and error code. To read it rendered:

```bash
npx @redocly/cli preview-docs docs/openapi.yaml
```

There is deliberately **no delete endpoint for a match.** An official record is
never removed through the public API; `POST /matches/{matchId}/archive` retires
it and the event log stays intact underneath.
