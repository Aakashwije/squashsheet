# SquashSheet backend.
#
# Go is installed at /usr/local/go on the development machine and is not on
# PATH by default; this prepends it so every target works either way.
export PATH := /usr/local/go/bin:$(PATH)

GO      ?= go
API     ?= http://localhost:8080
CLUB    ?= 11111111-1111-4111-8111-111111111111
USER    ?= referee-1
TOKEN   ?= dev:$(USER)
MONGO_TEST_URI ?= mongodb://localhost:27017

.DEFAULT_GOAL := help

.PHONY: help
help: ## List the available targets
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-20s\033[0m %s\n", $$1, $$2}'

# --- build and run --------------------------------------------------------

.PHONY: build
build: ## Compile the API into ./bin/api
	$(GO) build -trimpath -o bin/api ./cmd/api

.PHONY: run
run: ## Run the API from source (expects .env to be sourced or exported)
	$(GO) run ./cmd/api

.PHONY: dev
dev: ## Run the API against local MongoDB with development auth
	APP_ENV=development \
	MONGO_URI=$(MONGO_TEST_URI) \
	MONGO_DATABASE=squashsheet \
	DEV_AUTH_ENABLED=true \
	LOG_LEVEL=debug LOG_FORMAT=text \
	CORS_ALLOWED_ORIGINS=http://localhost:3000 \
	$(GO) run ./cmd/api

# --- quality gates --------------------------------------------------------

.PHONY: fmt
fmt: ## Rewrite source with gofmt
	gofmt -w .

.PHONY: fmt-check
fmt-check: ## Fail if anything is not gofmt-clean
	@unformatted=$$(gofmt -l .); \
	if [ -n "$$unformatted" ]; then \
		echo "not gofmt-clean:"; echo "$$unformatted"; exit 1; \
	fi

.PHONY: vet
vet: ## Run go vet
	$(GO) vet ./...

.PHONY: test
test: ## Run the unit tests (integration tests skip without MONGO_TEST_URI)
	$(GO) test ./...

.PHONY: test-race
test-race: ## Run the tests under the race detector
	$(GO) test -race ./...

.PHONY: test-integration
test-integration: ## Run every test, including the MongoDB integration tests
	MONGO_TEST_URI=$(MONGO_TEST_URI) $(GO) test ./... -count=1

.PHONY: cover
cover: ## Report test coverage
	$(GO) test ./... -coverprofile=coverage.out
	$(GO) tool cover -func=coverage.out | tail -1

.PHONY: check
check: fmt-check vet test test-race ## Everything CI runs

.PHONY: tidy
tidy: ## Tidy go.mod and go.sum
	$(GO) mod tidy

# --- docker ---------------------------------------------------------------

.PHONY: compose-up
compose-up: ## Start MongoDB
	docker compose up -d mongo

.PHONY: compose-down
compose-down: ## Stop MongoDB, keeping its volume
	docker compose down

.PHONY: compose-reset
compose-reset: ## Stop MongoDB and delete its data
	docker compose down -v

.PHONY: compose-api
compose-api: ## Run MongoDB and the API in Docker
	docker compose --profile api up --build

.PHONY: docker-build
docker-build: ## Build the API image
	docker build -t squashsheet-api:local .

# --- fixtures -------------------------------------------------------------
#
# These drive the running API with curl, using a development token. They need
# `make dev` (or `make compose-api`) in another terminal.

.PHONY: fixture-import
fixture-import: ## Create the fixture match and sync its events
	@echo "==> creating the match"
	@curl -sS -X POST $(API)/api/v1/matches \
		-H "Authorization: Bearer $(TOKEN)" \
		-H "X-Club-Id: $(CLUB)" \
		-H "Content-Type: application/json" \
		--data @docs/fixtures/create-match.json
	@echo "\n==> syncing the events"
	@curl -sS -X POST $(API)/api/v1/matches/$$(sed -n 's/.*"id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' docs/fixtures/create-match.json | head -1)/sync \
		-H "Authorization: Bearer $(TOKEN)" \
		-H "X-Club-Id: $(CLUB)" \
		-H "Content-Type: application/json" \
		--data @docs/fixtures/sync-events.json
	@echo

.PHONY: fixture-export
fixture-export: ## Print the fixture match as the server holds it
	@curl -sS $(API)/api/v1/matches/$$(sed -n 's/.*"id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' docs/fixtures/create-match.json | head -1) \
		-H "Authorization: Bearer $(TOKEN)" \
		-H "X-Club-Id: $(CLUB)"
	@echo

.PHONY: seed-membership
seed-membership: ## Give the development user an admin membership in $(CLUB)
	@docker compose exec -T mongo mongosh --quiet squashsheet --eval \
		'db.clubs.updateOne({_id:"$(CLUB)"},{$$setOnInsert:{name:"Development Club",createdAt:new Date(),updatedAt:new Date()}},{upsert:true}); \
		 db.memberships.updateOne({clubId:"$(CLUB)",userId:"$(USER)"},{$$set:{role:"admin",updatedAt:new Date()},$$setOnInsert:{_id:UUID().toString(),clubId:"$(CLUB)",userId:"$(USER)",createdAt:new Date()}},{upsert:true}); \
		 print("seeded $(USER) as admin of $(CLUB)")'
