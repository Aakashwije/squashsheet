package http

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"go.mongodb.org/mongo-driver/v2/bson"

	"github.com/Aakashwije/squashsheet/backend/internal/auth"
	"github.com/Aakashwije/squashsheet/backend/internal/config"
	"github.com/Aakashwije/squashsheet/backend/internal/domain"
	"github.com/Aakashwije/squashsheet/backend/internal/middleware"
	"github.com/Aakashwije/squashsheet/backend/internal/repository"
	"github.com/Aakashwije/squashsheet/backend/internal/scoring"
	"github.com/Aakashwije/squashsheet/backend/internal/service"
)

// These tests drive the real router, middleware, handlers, and services. Only
// MongoDB is replaced, so what they exercise is the wiring: status codes, the
// error envelope, authentication, and tenant scoping.

const (
	clubHome  = "11111111-1111-4111-8111-111111111111"
	clubRival = "22222222-2222-4222-8222-222222222222"
)

var testStart = time.Date(2026, 8, 4, 9, 0, 0, 0, time.UTC)

// --- in-memory stores -----------------------------------------------------

type memoryMatches struct {
	mu      sync.Mutex
	matches map[string]domain.Match
}

func scopedKey(clubID, id string) string { return clubID + "/" + id }

func (m *memoryMatches) Create(_ context.Context, match domain.Match) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if _, exists := m.matches[scopedKey(match.ClubID, match.ID)]; exists {
		return repository.ErrDuplicate
	}
	m.matches[scopedKey(match.ClubID, match.ID)] = match
	return nil
}

func (m *memoryMatches) Get(_ context.Context, clubID, matchID string) (domain.Match, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	match, ok := m.matches[scopedKey(clubID, matchID)]
	if !ok {
		return domain.Match{}, repository.ErrNotFound
	}
	return match, nil
}

func (m *memoryMatches) List(
	_ context.Context, clubID string, filter repository.MatchFilter,
	_ *repository.Cursor, limit int,
) (repository.Page[domain.Match], error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	items := []domain.Match{}
	for _, match := range m.matches {
		if match.ClubID != clubID {
			continue
		}
		if filter.Status != "" && match.Projection.Status != filter.Status {
			continue
		}
		items = append(items, match)
	}
	sort.Slice(items, func(i, j int) bool { return items[i].ID < items[j].ID })
	if len(items) > limit {
		items = items[:limit]
	}
	return repository.Page[domain.Match]{Items: items}, nil
}

func (m *memoryMatches) AppendEvents(
	_ context.Context, clubID, matchID string, expectedVersion int64,
	events []domain.Event, projection domain.Projection, newVersion int64, now time.Time,
) (bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	match, ok := m.matches[scopedKey(clubID, matchID)]
	if !ok || match.Version != expectedVersion {
		return false, nil
	}
	match.Events = append(append([]domain.Event(nil), match.Events...), events...)
	match.Projection = projection
	match.Version = newVersion
	match.UpdatedAt = now
	m.matches[scopedKey(clubID, matchID)] = match
	return true, nil
}

func (m *memoryMatches) SetArchived(
	_ context.Context, clubID, matchID string, expectedVersion int64,
	projection domain.Projection, now time.Time,
) (bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	match, ok := m.matches[scopedKey(clubID, matchID)]
	if !ok || match.Version != expectedVersion {
		return false, nil
	}
	match.Archived = true
	match.Projection = projection
	match.UpdatedAt = now
	m.matches[scopedKey(clubID, matchID)] = match
	return true, nil
}

func (m *memoryMatches) Statistics(
	_ context.Context, clubID string, _ repository.MatchFilter,
) (repository.Statistics, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	stats := repository.Statistics{
		Appeals: repository.DecisionCounts{ByType: map[string]int{}},
		Conduct: repository.PenaltyCounts{ByType: map[string]int{}},
	}
	for _, match := range m.matches {
		if match.ClubID == clubID {
			stats.Matches.Total++
			stats.Rallies.Points += match.Projection.Stats.PointCount
		}
	}
	return stats, nil
}

type memoryPlayers struct {
	mu      sync.Mutex
	players map[string]domain.Player
}

func (p *memoryPlayers) Create(_ context.Context, player domain.Player) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	for _, existing := range p.players {
		if existing.ClubID == player.ClubID && existing.NormalizedName == player.NormalizedName {
			return repository.ErrDuplicate
		}
	}
	p.players[scopedKey(player.ClubID, player.ID)] = player
	return nil
}

func (p *memoryPlayers) Get(_ context.Context, clubID, playerID string) (domain.Player, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	player, ok := p.players[scopedKey(clubID, playerID)]
	if !ok {
		return domain.Player{}, repository.ErrNotFound
	}
	return player, nil
}

func (p *memoryPlayers) List(
	_ context.Context, clubID, search string, _ *repository.Cursor, limit int,
) (repository.Page[domain.Player], error) {
	p.mu.Lock()
	defer p.mu.Unlock()

	items := []domain.Player{}
	normalised := domain.NormaliseName(search)
	for _, player := range p.players {
		if player.ClubID != clubID {
			continue
		}
		if normalised != "" && !strings.HasPrefix(player.NormalizedName, normalised) {
			continue
		}
		items = append(items, player)
	}
	sort.Slice(items, func(i, j int) bool { return items[i].FullName < items[j].FullName })
	if len(items) > limit {
		items = items[:limit]
	}
	return repository.Page[domain.Player]{Items: items}, nil
}

func (p *memoryPlayers) ResolveByName(_ context.Context, clubID, name string) (domain.Player, error) {
	p.mu.Lock()
	defer p.mu.Unlock()

	normalised := domain.NormaliseName(name)
	for _, player := range p.players {
		if player.ClubID != clubID || player.MergedInto != "" {
			continue
		}
		if player.NormalizedName == normalised {
			return player, nil
		}
	}
	return domain.Player{}, repository.ErrNotFound
}

func (p *memoryPlayers) Update(
	_ context.Context, clubID, playerID string, set bson.M, _ []string, now time.Time,
) (domain.Player, error) {
	p.mu.Lock()
	defer p.mu.Unlock()

	player, ok := p.players[scopedKey(clubID, playerID)]
	if !ok {
		return domain.Player{}, repository.ErrNotFound
	}
	if name, ok := set["fullName"].(string); ok {
		player.FullName = name
	}
	if name, ok := set["normalizedName"].(string); ok {
		player.NormalizedName = name
	}
	if country, ok := set["country"].(string); ok {
		player.Country = country
	}
	player.UpdatedAt = now
	p.players[scopedKey(clubID, playerID)] = player
	return player, nil
}

func (p *memoryPlayers) Merge(_ context.Context, clubID, fromID, intoID string, _ time.Time) error {
	p.mu.Lock()
	defer p.mu.Unlock()

	from, ok := p.players[scopedKey(clubID, fromID)]
	if !ok {
		return repository.ErrNotFound
	}
	if _, ok := p.players[scopedKey(clubID, intoID)]; !ok {
		return repository.ErrNotFound
	}
	from.MergedInto = intoID
	p.players[scopedKey(clubID, fromID)] = from
	return nil
}

type memoryTournaments struct {
	mu          sync.Mutex
	tournaments map[string]domain.Tournament
}

func (t *memoryTournaments) Create(_ context.Context, tournament domain.Tournament) error {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.tournaments[scopedKey(tournament.ClubID, tournament.ID)] = tournament
	return nil
}

func (t *memoryTournaments) Get(_ context.Context, clubID, id string) (domain.Tournament, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	tournament, ok := t.tournaments[scopedKey(clubID, id)]
	if !ok {
		return domain.Tournament{}, repository.ErrNotFound
	}
	return tournament, nil
}

func (t *memoryTournaments) List(
	_ context.Context, clubID string, _ *repository.Cursor, limit int,
) (repository.Page[domain.Tournament], error) {
	t.mu.Lock()
	defer t.mu.Unlock()

	items := []domain.Tournament{}
	for _, tournament := range t.tournaments {
		if tournament.ClubID == clubID {
			items = append(items, tournament)
		}
	}
	sort.Slice(items, func(i, j int) bool { return items[i].Name < items[j].Name })
	if len(items) > limit {
		items = items[:limit]
	}
	return repository.Page[domain.Tournament]{Items: items}, nil
}

func (t *memoryTournaments) Update(
	_ context.Context, clubID, id string, set bson.M, now time.Time,
) (domain.Tournament, error) {
	t.mu.Lock()
	defer t.mu.Unlock()

	tournament, ok := t.tournaments[scopedKey(clubID, id)]
	if !ok {
		return domain.Tournament{}, repository.ErrNotFound
	}
	if name, ok := set["name"].(string); ok {
		tournament.Name = name
	}
	tournament.UpdatedAt = now
	t.tournaments[scopedKey(clubID, id)] = tournament
	return tournament, nil
}

type memoryMemberships struct {
	byUser map[string][]domain.Membership
}

func (m *memoryMemberships) ListByUser(_ context.Context, userID string) ([]domain.Membership, error) {
	return m.byUser[userID], nil
}

type memoryClubs struct{ clubs map[string]domain.Club }

func (c *memoryClubs) Get(_ context.Context, clubID string) (domain.Club, error) {
	club, ok := c.clubs[clubID]
	if !ok {
		return domain.Club{}, repository.ErrNotFound
	}
	return club, nil
}

type okPinger struct{ err error }

func (p okPinger) Ping(context.Context) error { return p.err }

// --- test server ----------------------------------------------------------

type api struct {
	t       *testing.T
	handler http.Handler
	matches *memoryMatches
	pinger  *okPinger
}

func newAPI(t *testing.T) *api {
	t.Helper()

	matches := &memoryMatches{matches: map[string]domain.Match{}}
	pinger := &okPinger{}

	memberships := &memoryMemberships{byUser: map[string][]domain.Membership{
		"referee-1": {{ClubID: clubHome, UserID: "referee-1", Role: domain.RoleReferee}},
		"admin-1":   {{ClubID: clubHome, UserID: "admin-1", Role: domain.RoleAdmin}},
		"viewer-1":  {{ClubID: clubHome, UserID: "viewer-1", Role: domain.RoleViewer}},
		"outsider":  {{ClubID: clubRival, UserID: "outsider", Role: domain.RoleAdmin}},
		"nobody":    {},
	}}

	services := service.NewWithStores(service.Stores{
		Matches:     matches,
		Players:     &memoryPlayers{players: map[string]domain.Player{}},
		Tournaments: &memoryTournaments{tournaments: map[string]domain.Tournament{}},
		Memberships: memberships,
		Clubs: &memoryClubs{clubs: map[string]domain.Club{
			clubHome:  {ID: clubHome, Name: "Alexandria SC"},
			clubRival: {ID: clubRival, Name: "Cairo SC"},
		}},
	}, service.Limits{MaxSyncBatch: 100, MaxPageSize: 100, DefaultPageSize: 25},
		func() time.Time { return testStart }, uuid.NewString)

	cfg := config.Config{
		Env:  config.EnvDevelopment,
		Addr: ":0",
		CORS: config.CORS{
			AllowedOrigins: []string{"https://desk.example.test"},
			AllowedMethods: []string{"GET", "POST", "PATCH", "OPTIONS"},
			AllowedHeaders: []string{"Authorization", "Content-Type", "X-Club-Id"},
			MaxAge:         10 * time.Minute,
		},
		Limit: config.Limit{MaxRequestBytes: 1 << 20, MaxSyncBatch: 100, MaxPageSize: 100, DefaultPageSize: 25},
		Mongo: config.Mongo{QueryTimeout: 2 * time.Second},
	}

	handler := NewRouter(RouterDeps{
		Config:   cfg,
		Logger:   slog.New(slog.NewTextHandler(io.Discard, nil)),
		Services: services,
		Verifier: auth.DevVerifier{},
		Pinger:   pinger,
	})

	return &api{t: t, handler: handler, matches: matches, pinger: pinger}
}

type response struct {
	status int
	body   []byte
	header http.Header
}

func (r response) decode(t *testing.T, into any) {
	t.Helper()
	if err := json.Unmarshal(r.body, into); err != nil {
		t.Fatalf("decode response %q: %v", r.body, err)
	}
}

func (r response) errorBody(t *testing.T) errorEnvelope {
	t.Helper()
	var envelope errorEnvelope
	r.decode(t, &envelope)
	return envelope
}

// do sends a request as the given user. user "" sends no Authorization header.
func (a *api) do(method, path, user string, body any, headers ...[2]string) response {
	a.t.Helper()

	var reader io.Reader
	if body != nil {
		encoded, err := json.Marshal(body)
		if err != nil {
			a.t.Fatal(err)
		}
		reader = bytes.NewReader(encoded)
	}

	req := httptest.NewRequest(method, path, reader)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if user != "" {
		req.Header.Set("Authorization", "Bearer dev:"+user)
		req.Header.Set(middleware.ClubHeader, clubHome)
	}
	for _, header := range headers {
		req.Header.Set(header[0], header[1])
	}

	recorder := httptest.NewRecorder()
	a.handler.ServeHTTP(recorder, req)
	result := recorder.Result()
	defer result.Body.Close()

	payload, _ := io.ReadAll(result.Body)
	return response{status: result.StatusCode, body: payload, header: result.Header}
}

// raw sends a request with a body that is not necessarily valid JSON.
func (a *api) raw(method, path, user, body, contentType string) response {
	a.t.Helper()

	req := httptest.NewRequest(method, path, strings.NewReader(body))
	if contentType != "" {
		req.Header.Set("Content-Type", contentType)
	}
	if user != "" {
		req.Header.Set("Authorization", "Bearer dev:"+user)
		req.Header.Set(middleware.ClubHeader, clubHome)
	}

	recorder := httptest.NewRecorder()
	a.handler.ServeHTTP(recorder, req)
	result := recorder.Result()
	defer result.Body.Close()

	payload, _ := io.ReadAll(result.Body)
	return response{status: result.StatusCode, body: payload, header: result.Header}
}

func newMatchBody() map[string]any {
	return map[string]any{
		"bestOf":          3,
		"playerA":         map[string]any{"id": "pa", "fullName": "Ali Farag"},
		"playerB":         map[string]any{"id": "pb", "fullName": "Diego Elias"},
		"firstServer":     "A",
		"firstServiceBox": "R",
		"createdAt":       testStart.Format(time.RFC3339),
	}
}

func (a *api) createMatch(user string) matchSummary {
	a.t.Helper()

	res := a.do(http.MethodPost, "/api/v1/matches", user, newMatchBody())
	if res.status != http.StatusCreated {
		a.t.Fatalf("create match: status %d body %s", res.status, res.body)
	}
	var match matchSummary
	res.decode(a.t, &match)
	return match
}

// --- platform -------------------------------------------------------------

func TestHealthAndReadinessNeedNoAuth(t *testing.T) {
	api := newAPI(t)

	health := api.do(http.MethodGet, "/healthz", "", nil)
	if health.status != http.StatusOK {
		t.Fatalf("healthz: %d", health.status)
	}

	ready := api.do(http.MethodGet, "/readyz", "", nil)
	if ready.status != http.StatusOK {
		t.Fatalf("readyz: %d", ready.status)
	}
}

func TestReadinessFailsWhenTheDatabaseIsDown(t *testing.T) {
	api := newAPI(t)
	api.pinger.err = fmt.Errorf("no server reachable")

	res := api.do(http.MethodGet, "/readyz", "", nil)
	if res.status != http.StatusServiceUnavailable {
		t.Fatalf("readyz should fail closed, got %d", res.status)
	}
	if got := res.errorBody(t).Error.Code; got != domain.CodeUnavailable {
		t.Errorf("error code %q, want %q", got, domain.CodeUnavailable)
	}

	// Liveness is unaffected: the process is fine, its dependency is not.
	if health := api.do(http.MethodGet, "/healthz", "", nil); health.status != http.StatusOK {
		t.Errorf("healthz should still pass, got %d", health.status)
	}
}

func TestEveryResponseCarriesARequestID(t *testing.T) {
	api := newAPI(t)

	res := api.do(http.MethodGet, "/api/v1/me", "referee-1", nil)
	if res.header.Get(middleware.RequestIDHeader) == "" {
		t.Fatal("no request id header")
	}

	missing := api.do(http.MethodGet, "/api/v1/matches/nope", "referee-1", nil)
	if missing.errorBody(t).Error.RequestID == "" {
		t.Fatal("error body carries no request id")
	}
}

func TestSecurityHeadersAreSet(t *testing.T) {
	api := newAPI(t)
	res := api.do(http.MethodGet, "/healthz", "", nil)

	for header, want := range map[string]string{
		"X-Content-Type-Options": "nosniff",
		"X-Frame-Options":        "DENY",
		"Referrer-Policy":        "no-referrer",
	} {
		if got := res.header.Get(header); got != want {
			t.Errorf("%s = %q, want %q", header, got, want)
		}
	}
}

// --- authentication -------------------------------------------------------

func TestUnauthenticatedRequestsAreRejected(t *testing.T) {
	api := newAPI(t)

	for _, path := range []string{
		"/api/v1/me",
		"/api/v1/matches",
		"/api/v1/players",
		"/api/v1/tournaments",
		"/api/v1/statistics",
	} {
		res := api.do(http.MethodGet, path, "", nil)
		if res.status != http.StatusUnauthorized {
			t.Errorf("%s: status %d, want 401", path, res.status)
		}
		if got := res.errorBody(t).Error.Code; got != domain.CodeUnauthorized {
			t.Errorf("%s: code %q", path, got)
		}
	}
}

func TestMalformedAuthorizationHeaderIsRejected(t *testing.T) {
	api := newAPI(t)

	for _, header := range []string{"Basic abc", "Bearer", "dev:referee-1"} {
		req := httptest.NewRequest(http.MethodGet, "/api/v1/me", nil)
		req.Header.Set("Authorization", header)

		recorder := httptest.NewRecorder()
		api.handler.ServeHTTP(recorder, req)

		if recorder.Code != http.StatusUnauthorized {
			t.Errorf("%q: status %d, want 401", header, recorder.Code)
		}
	}
}

func TestMeReportsMembershipsAndRoles(t *testing.T) {
	api := newAPI(t)

	res := api.do(http.MethodGet, "/api/v1/me", "admin-1", nil)
	if res.status != http.StatusOK {
		t.Fatalf("status %d body %s", res.status, res.body)
	}

	var me service.Me
	res.decode(t, &me)
	if me.UserID != "admin-1" {
		t.Errorf("userId %q", me.UserID)
	}
	if len(me.Clubs) != 1 || me.Clubs[0].Role != domain.RoleAdmin {
		t.Fatalf("unexpected clubs: %+v", me.Clubs)
	}
	if me.Clubs[0].Name != "Alexandria SC" {
		t.Errorf("club name %q", me.Clubs[0].Name)
	}
}

func TestUserWithNoClubGetsAValidationError(t *testing.T) {
	api := newAPI(t)

	req := httptest.NewRequest(http.MethodGet, "/api/v1/matches", nil)
	req.Header.Set("Authorization", "Bearer dev:nobody")

	recorder := httptest.NewRecorder()
	api.handler.ServeHTTP(recorder, req)

	if recorder.Code != http.StatusBadRequest {
		t.Fatalf("status %d, want 400", recorder.Code)
	}
}

// --- matches --------------------------------------------------------------

func TestCreateAndReadAMatch(t *testing.T) {
	api := newAPI(t)
	match := api.createMatch("referee-1")

	if match.Version != 0 {
		t.Errorf("a new match is at version %d, want 0", match.Version)
	}
	if match.Projection.Status != domain.StatusInProgress {
		t.Errorf("status %q", match.Projection.Status)
	}
	if match.Projection.Score.Server != scoring.SideA {
		t.Errorf("server %q, want A", match.Projection.Score.Server)
	}

	res := api.do(http.MethodGet, "/api/v1/matches/"+match.ID, "referee-1", nil)
	if res.status != http.StatusOK {
		t.Fatalf("get: status %d body %s", res.status, res.body)
	}
	var full domain.Match
	res.decode(t, &full)
	if full.ID != match.ID || len(full.Events) != 0 {
		t.Fatalf("unexpected match: %+v", full)
	}
}

func TestSyncOverHTTPReturnsTheContractShape(t *testing.T) {
	api := newAPI(t)
	match := api.createMatch("referee-1")

	eventID := uuid.NewString()
	body := map[string]any{
		"baseVersion": 0,
		"clientId":    "device-1",
		"events": []map[string]any{{
			"id":             eventID,
			"kind":           "rally",
			"clientSequence": 1,
			"occurredAt":     testStart.Format(time.RFC3339),
			"payload":        map[string]any{"winner": "A"},
		}},
	}

	res := api.do(http.MethodPost, "/api/v1/matches/"+match.ID+"/sync", "referee-1", body)
	if res.status != http.StatusOK {
		t.Fatalf("sync: status %d body %s", res.status, res.body)
	}

	var result service.SyncResult
	res.decode(t, &result)

	if result.MatchID != match.ID {
		t.Errorf("matchId %q", result.MatchID)
	}
	if result.ServerVersion != 1 {
		t.Errorf("serverVersion %d, want 1", result.ServerVersion)
	}
	if len(result.AcceptedEventIDs) != 1 || result.AcceptedEventIDs[0] != eventID {
		t.Errorf("acceptedEventIds %v", result.AcceptedEventIDs)
	}
	if result.Projection.Score.CurrentScoreA != 1 {
		t.Errorf("projection score %d-%d",
			result.Projection.Score.CurrentScoreA, result.Projection.Score.CurrentScoreB)
	}
	if len(result.EventsSinceBaseVersion) != 1 {
		t.Errorf("eventsSinceBaseVersion has %d entries", len(result.EventsSinceBaseVersion))
	}

	// Every field in the documented response shape is present, including the
	// empty collections — a client should never have to distinguish absent
	// from empty.
	var envelope map[string]json.RawMessage
	res.decode(t, &envelope)
	for _, field := range []string{
		"matchId", "serverVersion", "acceptedEventIds", "duplicateEventIds",
		"rejectedEvents", "projection", "eventsSinceBaseVersion",
	} {
		if _, ok := envelope[field]; !ok {
			t.Errorf("response is missing %q", field)
		}
	}
}

func TestSyncConflictReturns409WithTheMissingEvents(t *testing.T) {
	api := newAPI(t)
	match := api.createMatch("referee-1")

	first := map[string]any{
		"baseVersion": 0,
		"clientId":    "device-1",
		"events": []map[string]any{{
			"id": uuid.NewString(), "kind": "rally", "clientSequence": 1,
			"occurredAt": testStart.Format(time.RFC3339),
			"payload":    map[string]any{"winner": "A"},
		}},
	}
	if res := api.do(http.MethodPost, "/api/v1/matches/"+match.ID+"/sync", "referee-1", first); res.status != http.StatusOK {
		t.Fatalf("first sync: %d %s", res.status, res.body)
	}

	// A second device, still at version 0, with a different rally.
	second := map[string]any{
		"baseVersion": 0,
		"clientId":    "device-2",
		"events": []map[string]any{{
			"id": uuid.NewString(), "kind": "rally", "clientSequence": 1,
			"occurredAt": testStart.Format(time.RFC3339),
			"payload":    map[string]any{"winner": "B"},
		}},
	}
	res := api.do(http.MethodPost, "/api/v1/matches/"+match.ID+"/sync", "admin-1", second)

	if res.status != http.StatusConflict {
		t.Fatalf("want 409, got %d body %s", res.status, res.body)
	}

	envelope := res.errorBody(t)
	if envelope.Error.Code != domain.CodeVersionConflict {
		t.Errorf("code %q, want %q", envelope.Error.Code, domain.CodeVersionConflict)
	}
	if envelope.ServerVersion == nil || *envelope.ServerVersion != 1 {
		t.Errorf("serverVersion %v, want 1", envelope.ServerVersion)
	}
	if len(envelope.EventsSinceBaseVersion) != 1 {
		t.Fatalf("want the 1 missing event, got %d", len(envelope.EventsSinceBaseVersion))
	}
	if envelope.Projection == nil || envelope.Projection.Score.CurrentScoreA != 1 {
		t.Error("the conflict should carry the authoritative projection")
	}
}

func TestMatchEventsEndpointHonoursAfterVersion(t *testing.T) {
	api := newAPI(t)
	match := api.createMatch("referee-1")

	body := map[string]any{
		"baseVersion": 0,
		"clientId":    "device-1",
		"events": []map[string]any{
			{
				"id": uuid.NewString(), "kind": "rally", "clientSequence": 1,
				"occurredAt": testStart.Format(time.RFC3339),
				"payload":    map[string]any{"winner": "A"},
			},
			{
				"id": uuid.NewString(), "kind": "rally", "clientSequence": 2,
				"occurredAt": testStart.Format(time.RFC3339),
				"payload":    map[string]any{"winner": "B"},
			},
		},
	}
	api.do(http.MethodPost, "/api/v1/matches/"+match.ID+"/sync", "referee-1", body)

	res := api.do(http.MethodGet, "/api/v1/matches/"+match.ID+"/events?afterVersion=1", "referee-1", nil)
	if res.status != http.StatusOK {
		t.Fatalf("status %d body %s", res.status, res.body)
	}

	var payload eventsResponse
	res.decode(t, &payload)
	if payload.ServerVersion != 2 {
		t.Errorf("serverVersion %d, want 2", payload.ServerVersion)
	}
	if len(payload.Events) != 1 || payload.Events[0].Version != 2 {
		t.Fatalf("want only the event at version 2, got %d", len(payload.Events))
	}
}

func TestArchiveMatch(t *testing.T) {
	api := newAPI(t)
	match := api.createMatch("referee-1")

	res := api.do(http.MethodPost, "/api/v1/matches/"+match.ID+"/archive", "referee-1", nil)
	if res.status != http.StatusOK {
		t.Fatalf("status %d body %s", res.status, res.body)
	}

	var archived matchSummary
	res.decode(t, &archived)
	if !archived.Archived || archived.Projection.Status != domain.StatusArchived {
		t.Fatalf("match not archived: %+v", archived)
	}
}

func TestThereIsNoDeleteEndpointForAMatch(t *testing.T) {
	api := newAPI(t)
	match := api.createMatch("referee-1")

	res := api.do(http.MethodDelete, "/api/v1/matches/"+match.ID, "referee-1", nil)
	if res.status != http.StatusMethodNotAllowed && res.status != http.StatusNotFound {
		t.Fatalf("an official record must not be deletable, got %d", res.status)
	}

	if _, err := api.matches.Get(context.Background(), clubHome, match.ID); err != nil {
		t.Fatal("the match was removed")
	}
}

func TestListReturnsSummariesWithoutTheEventLog(t *testing.T) {
	api := newAPI(t)
	match := api.createMatch("referee-1")

	body := map[string]any{
		"baseVersion": 0, "clientId": "device-1",
		"events": []map[string]any{{
			"id": uuid.NewString(), "kind": "rally", "clientSequence": 1,
			"occurredAt": testStart.Format(time.RFC3339),
			"payload":    map[string]any{"winner": "A"},
		}},
	}
	api.do(http.MethodPost, "/api/v1/matches/"+match.ID+"/sync", "referee-1", body)

	res := api.do(http.MethodGet, "/api/v1/matches", "referee-1", nil)
	if res.status != http.StatusOK {
		t.Fatalf("status %d", res.status)
	}

	var page struct {
		Items []map[string]json.RawMessage `json:"items"`
	}
	res.decode(t, &page)
	if len(page.Items) != 1 {
		t.Fatalf("want 1 match, got %d", len(page.Items))
	}
	if _, present := page.Items[0]["events"]; present {
		t.Error("the list must not carry full event logs")
	}
	if _, present := page.Items[0]["eventCount"]; !present {
		t.Error("the list should report an event count")
	}
}

// --- tenant isolation over HTTP -------------------------------------------

func TestAnotherClubGetsNotFoundNotForbidden(t *testing.T) {
	api := newAPI(t)
	match := api.createMatch("referee-1")

	// The outsider is an admin — of a different club — and names the owning
	// club explicitly in the header.
	req := httptest.NewRequest(http.MethodGet, "/api/v1/matches/"+match.ID, nil)
	req.Header.Set("Authorization", "Bearer dev:outsider")
	req.Header.Set(middleware.ClubHeader, clubHome)

	recorder := httptest.NewRecorder()
	api.handler.ServeHTTP(recorder, req)

	if recorder.Code != http.StatusNotFound {
		t.Fatalf("status %d, want 404 (not 403, which would confirm the match exists)", recorder.Code)
	}
}

func TestViewerCannotWriteOverHTTP(t *testing.T) {
	api := newAPI(t)
	match := api.createMatch("referee-1")

	res := api.do(http.MethodPost, "/api/v1/matches", "viewer-1", newMatchBody())
	if res.status != http.StatusForbidden {
		t.Errorf("create as viewer: status %d, want 403", res.status)
	}

	sync := api.do(http.MethodPost, "/api/v1/matches/"+match.ID+"/sync", "viewer-1", map[string]any{
		"baseVersion": 0, "clientId": "device-v",
		"events": []map[string]any{{
			"id": uuid.NewString(), "kind": "rally", "clientSequence": 1,
			"occurredAt": testStart.Format(time.RFC3339),
			"payload":    map[string]any{"winner": "A"},
		}},
	})
	if sync.status != http.StatusForbidden {
		t.Errorf("sync as viewer: status %d, want 403", sync.status)
	}

	read := api.do(http.MethodGet, "/api/v1/matches/"+match.ID, "viewer-1", nil)
	if read.status != http.StatusOK {
		t.Errorf("a viewer should still read: status %d", read.status)
	}
}

// --- request validation ---------------------------------------------------

func TestMalformedRequestsGetTheStandardErrorShape(t *testing.T) {
	api := newAPI(t)

	cases := map[string]struct {
		body        string
		contentType string
		wantCode    domain.ErrorCode
	}{
		"invalid json": {
			body: `{"bestOf": `, contentType: "application/json",
			wantCode: domain.CodeValidation,
		},
		"unknown field": {
			body:        `{"bestOf": 3, "playerA": {"id":"a","fullName":"A"}, "playerB": {"id":"b","fullName":"B"}, "firstServer": "A", "sudddenDeath": true}`,
			contentType: "application/json",
			wantCode:    domain.CodeValidation,
		},
		"wrong type": {
			body:        `{"bestOf": "three"}`,
			contentType: "application/json",
			wantCode:    domain.CodeValidation,
		},
		"wrong content type": {
			body: `{"bestOf": 3}`, contentType: "text/plain",
			wantCode: domain.CodeValidation,
		},
		"two json documents": {
			body:        `{"bestOf":3,"playerA":{"id":"a","fullName":"A"},"playerB":{"id":"b","fullName":"B"},"firstServer":"A"}{"bestOf":5}`,
			contentType: "application/json",
			wantCode:    domain.CodeValidation,
		},
	}

	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			res := api.raw(http.MethodPost, "/api/v1/matches", "referee-1", tc.body, tc.contentType)
			if res.status != http.StatusBadRequest {
				t.Fatalf("status %d, want 400 (body %s)", res.status, res.body)
			}

			envelope := res.errorBody(t)
			if envelope.Error.Code != tc.wantCode {
				t.Errorf("code %q, want %q", envelope.Error.Code, tc.wantCode)
			}
			if envelope.Error.Message == "" {
				t.Error("an error must carry a message")
			}
			if envelope.Error.RequestID == "" {
				t.Error("an error must carry a request id")
			}
		})
	}
}

func TestInvalidSetupIsAValidationError(t *testing.T) {
	api := newAPI(t)

	body := newMatchBody()
	body["bestOf"] = 4

	res := api.do(http.MethodPost, "/api/v1/matches", "referee-1", body)
	if res.status != http.StatusBadRequest {
		t.Fatalf("status %d, want 400", res.status)
	}
	if got := res.errorBody(t).Error.Code; got != domain.CodeValidation {
		t.Errorf("code %q", got)
	}
}

func TestBadQueryParametersAreRejected(t *testing.T) {
	api := newAPI(t)

	for _, path := range []string{
		"/api/v1/matches?limit=lots",
		"/api/v1/matches?status=finished",
		"/api/v1/matches?from=yesterday",
		"/api/v1/matches?cursor=not-a-valid-cursor",
	} {
		res := api.do(http.MethodGet, path, "referee-1", nil)
		if res.status != http.StatusBadRequest {
			t.Errorf("%s: status %d, want 400", path, res.status)
		}
	}
}

func TestUnknownEndpointAndMethod(t *testing.T) {
	api := newAPI(t)

	missing := api.do(http.MethodGet, "/api/v1/nope", "referee-1", nil)
	if missing.status != http.StatusNotFound {
		t.Errorf("unknown path: %d", missing.status)
	}
	if got := missing.errorBody(t).Error.Code; got != domain.CodeNotFound {
		t.Errorf("code %q", got)
	}

	wrongMethod := api.do(http.MethodDelete, "/api/v1/players", "referee-1", nil)
	if wrongMethod.status != http.StatusMethodNotAllowed {
		t.Errorf("wrong method: %d", wrongMethod.status)
	}
}

func TestOversizedBodyIsRejected(t *testing.T) {
	api := newAPI(t)

	// One byte over the configured 1 MiB limit.
	huge := `{"event":"` + strings.Repeat("x", (1<<20)+1) + `"}`
	res := api.raw(http.MethodPost, "/api/v1/matches", "referee-1", huge, "application/json")

	if res.status != http.StatusRequestEntityTooLarge && res.status != http.StatusBadRequest {
		t.Fatalf("status %d, want 413 or 400", res.status)
	}
}

// --- players and tournaments over HTTP ------------------------------------

func TestPlayerLifecycleOverHTTP(t *testing.T) {
	api := newAPI(t)

	created := api.do(http.MethodPost, "/api/v1/players", "referee-1",
		map[string]any{"fullName": "Ali Farag", "country": "EGY"})
	if created.status != http.StatusCreated {
		t.Fatalf("create: %d %s", created.status, created.body)
	}
	var player domain.Player
	created.decode(t, &player)

	// The same name again is the same person, and reports 200 rather than 201.
	again := api.do(http.MethodPost, "/api/v1/players", "referee-1",
		map[string]any{"fullName": "  ali  farag "})
	if again.status != http.StatusOK {
		t.Fatalf("re-register: status %d, want 200", again.status)
	}

	renamed := api.do(http.MethodPatch, "/api/v1/players/"+player.ID, "referee-1",
		map[string]any{"fullName": "Ali H. Farag"})
	if renamed.status != http.StatusOK {
		t.Fatalf("patch: %d %s", renamed.status, renamed.body)
	}

	list := api.do(http.MethodGet, "/api/v1/players?search=ali", "referee-1", nil)
	if list.status != http.StatusOK {
		t.Fatalf("list: %d", list.status)
	}

	missing := api.do(http.MethodGet, "/api/v1/players/"+uuid.NewString(), "referee-1", nil)
	if missing.status != http.StatusNotFound {
		t.Errorf("unknown player: %d, want 404", missing.status)
	}
}

func TestMergeIsAdminOnlyOverHTTP(t *testing.T) {
	api := newAPI(t)

	first := api.do(http.MethodPost, "/api/v1/players", "referee-1", map[string]any{"fullName": "M. Elshorbagy"})
	second := api.do(http.MethodPost, "/api/v1/players", "referee-1", map[string]any{"fullName": "Mohamed Elshorbagy"})

	var from, into domain.Player
	first.decode(t, &from)
	second.decode(t, &into)

	asReferee := api.do(http.MethodPost, "/api/v1/players/"+from.ID+"/merge", "referee-1",
		map[string]any{"intoPlayerId": into.ID})
	if asReferee.status != http.StatusForbidden {
		t.Errorf("merge as referee: %d, want 403", asReferee.status)
	}

	asAdmin := api.do(http.MethodPost, "/api/v1/players/"+from.ID+"/merge", "admin-1",
		map[string]any{"intoPlayerId": into.ID})
	if asAdmin.status != http.StatusOK {
		t.Errorf("merge as admin: %d %s", asAdmin.status, asAdmin.body)
	}
}

func TestTournamentLifecycleOverHTTP(t *testing.T) {
	api := newAPI(t)

	created := api.do(http.MethodPost, "/api/v1/tournaments", "referee-1",
		map[string]any{"name": "Club Championship", "division": "Men's A"})
	if created.status != http.StatusCreated {
		t.Fatalf("create: %d %s", created.status, created.body)
	}
	var tournament domain.Tournament
	created.decode(t, &tournament)

	got := api.do(http.MethodGet, "/api/v1/tournaments/"+tournament.ID, "referee-1", nil)
	if got.status != http.StatusOK {
		t.Fatalf("get: %d", got.status)
	}

	patched := api.do(http.MethodPatch, "/api/v1/tournaments/"+tournament.ID, "referee-1",
		map[string]any{"name": "Club Championship 2026"})
	if patched.status != http.StatusOK {
		t.Fatalf("patch: %d %s", patched.status, patched.body)
	}

	nameless := api.do(http.MethodPost, "/api/v1/tournaments", "referee-1", map[string]any{"name": "  "})
	if nameless.status != http.StatusBadRequest {
		t.Errorf("a nameless tournament: %d, want 400", nameless.status)
	}
}

func TestStatisticsIsClubScoped(t *testing.T) {
	api := newAPI(t)
	api.createMatch("referee-1")

	res := api.do(http.MethodGet, "/api/v1/statistics", "referee-1", nil)
	if res.status != http.StatusOK {
		t.Fatalf("status %d body %s", res.status, res.body)
	}

	var stats repository.Statistics
	res.decode(t, &stats)
	if stats.Matches.Total != 1 {
		t.Errorf("total %d, want 1", stats.Matches.Total)
	}

	// The rival club sees none of it.
	req := httptest.NewRequest(http.MethodGet, "/api/v1/statistics", nil)
	req.Header.Set("Authorization", "Bearer dev:outsider")
	req.Header.Set(middleware.ClubHeader, clubRival)

	recorder := httptest.NewRecorder()
	api.handler.ServeHTTP(recorder, req)

	var rivalStats repository.Statistics
	if err := json.Unmarshal(recorder.Body.Bytes(), &rivalStats); err != nil {
		t.Fatal(err)
	}
	if rivalStats.Matches.Total != 0 {
		t.Errorf("another club sees %d matches", rivalStats.Matches.Total)
	}
}

// --- CORS -----------------------------------------------------------------

func TestCORSAllowsOnlyConfiguredOrigins(t *testing.T) {
	api := newAPI(t)

	allowed := api.do(http.MethodGet, "/healthz", "", nil,
		[2]string{"Origin", "https://desk.example.test"})
	if got := allowed.header.Get("Access-Control-Allow-Origin"); got != "https://desk.example.test" {
		t.Errorf("allowed origin header %q", got)
	}

	denied := api.do(http.MethodGet, "/healthz", "", nil,
		[2]string{"Origin", "https://evil.example.test"})
	if got := denied.header.Get("Access-Control-Allow-Origin"); got != "" {
		t.Errorf("an unlisted origin was allowed: %q", got)
	}
}

func TestPreflightSucceedsWithoutAuthentication(t *testing.T) {
	api := newAPI(t)

	req := httptest.NewRequest(http.MethodOptions, "/api/v1/matches", nil)
	req.Header.Set("Origin", "https://desk.example.test")
	req.Header.Set("Access-Control-Request-Method", "POST")
	req.Header.Set("Access-Control-Request-Headers", "authorization,content-type")

	recorder := httptest.NewRecorder()
	api.handler.ServeHTTP(recorder, req)

	// A preflight carries no Authorization header, so it must not 401.
	if recorder.Code != http.StatusNoContent {
		t.Fatalf("preflight status %d, want 204", recorder.Code)
	}
	if recorder.Header().Get("Access-Control-Allow-Methods") == "" {
		t.Error("preflight did not advertise allowed methods")
	}
}
