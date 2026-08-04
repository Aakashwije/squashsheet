package http

import (
	"context"
	"net/http"
	"time"

	"github.com/go-chi/chi/v5"

	"github.com/Aakashwije/squashsheet/backend/internal/auth"
	"github.com/Aakashwije/squashsheet/backend/internal/domain"
	"github.com/Aakashwije/squashsheet/backend/internal/scoring"
	"github.com/Aakashwije/squashsheet/backend/internal/service"
)

// handlers holds everything the route table needs.
type handlers struct {
	services *service.Services
	render   errorRenderer
}

// identityOf reads the verified caller. Routes reaching a handler have already
// passed the auth middleware, so a miss here is a wiring bug, not a client
// error.
func (h handlers) identityOf(w http.ResponseWriter, r *http.Request) (auth.Identity, bool) {
	identity, ok := auth.IdentityFrom(r.Context())
	if !ok {
		h.render.render(w, r, domain.Internalf(nil, "handler ran without an identity"))
		return auth.Identity{}, false
	}
	return identity, true
}

// --- me -------------------------------------------------------------------

func (h handlers) me(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	me, err := h.services.Identity.Me(r.Context(), identity)
	if err != nil {
		h.render.render(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, me)
}

// --- players --------------------------------------------------------------

type playerPage struct {
	Items      []domain.Player `json:"items"`
	NextCursor string          `json:"nextCursor,omitempty"`
}

func (h handlers) listPlayers(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	limit, err := queryInt(r, "limit")
	if err != nil {
		h.render.render(w, r, err)
		return
	}

	page, err := h.services.Players.List(r.Context(), identity, identity.ActiveClubID,
		service.ListPlayersInput{
			Search: r.URL.Query().Get("search"),
			Cursor: r.URL.Query().Get("cursor"),
			Limit:  limit,
		})
	if err != nil {
		h.render.render(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, playerPage{Items: page.Items, NextCursor: page.NextCursor})
}

type createPlayerRequest struct {
	FullName string `json:"fullName"`
	Club     string `json:"club"`
	Country  string `json:"country"`
}

func (h handlers) createPlayer(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	var body createPlayerRequest
	if err := decodeJSON(r, &body); err != nil {
		h.render.render(w, r, err)
		return
	}

	player, created, err := h.services.Players.Create(r.Context(), identity, identity.ActiveClubID,
		service.CreatePlayerInput{
			FullName: body.FullName,
			Club:     body.Club,
			Country:  body.Country,
		})
	if err != nil {
		h.render.render(w, r, err)
		return
	}

	status := http.StatusOK
	if created {
		status = http.StatusCreated
	}
	writeJSON(w, status, player)
}

func (h handlers) getPlayer(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	player, err := h.services.Players.Get(r.Context(), identity,
		identity.ActiveClubID, chi.URLParam(r, "playerId"))
	if err != nil {
		h.render.render(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, player)
}

// patchPlayerRequest uses pointers so an absent field and an explicit empty
// string are different requests: one leaves the value alone, the other clears
// it.
type patchPlayerRequest struct {
	FullName *string `json:"fullName"`
	Club     *string `json:"club"`
	Country  *string `json:"country"`
}

func (h handlers) patchPlayer(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	var body patchPlayerRequest
	if err := decodeJSON(r, &body); err != nil {
		h.render.render(w, r, err)
		return
	}

	player, err := h.services.Players.Patch(r.Context(), identity,
		identity.ActiveClubID, chi.URLParam(r, "playerId"),
		service.PatchPlayerInput{
			FullName: body.FullName,
			Club:     body.Club,
			Country:  body.Country,
		})
	if err != nil {
		h.render.render(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, player)
}

type mergePlayerRequest struct {
	IntoPlayerID string `json:"intoPlayerId"`
}

func (h handlers) mergePlayer(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	var body mergePlayerRequest
	if err := decodeJSON(r, &body); err != nil {
		h.render.render(w, r, err)
		return
	}

	survivor, err := h.services.Players.Merge(r.Context(), identity, identity.ActiveClubID,
		chi.URLParam(r, "playerId"), body.IntoPlayerID)
	if err != nil {
		h.render.render(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, survivor)
}

// --- tournaments ----------------------------------------------------------

type tournamentPage struct {
	Items      []domain.Tournament `json:"items"`
	NextCursor string              `json:"nextCursor,omitempty"`
}

func (h handlers) listTournaments(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	limit, err := queryInt(r, "limit")
	if err != nil {
		h.render.render(w, r, err)
		return
	}

	page, err := h.services.Tournaments.List(r.Context(), identity, identity.ActiveClubID,
		r.URL.Query().Get("cursor"), limit)
	if err != nil {
		h.render.render(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, tournamentPage{Items: page.Items, NextCursor: page.NextCursor})
}

type tournamentRequest struct {
	ID       string     `json:"id"`
	Name     string     `json:"name"`
	Division string     `json:"division"`
	Venue    string     `json:"venue"`
	StartsAt *time.Time `json:"startsAt"`
	EndsAt   *time.Time `json:"endsAt"`
}

func (h handlers) createTournament(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	var body tournamentRequest
	if err := decodeJSON(r, &body); err != nil {
		h.render.render(w, r, err)
		return
	}

	tournament, err := h.services.Tournaments.Create(r.Context(), identity, identity.ActiveClubID,
		service.CreateTournamentInput{
			ID:       body.ID,
			Name:     body.Name,
			Division: body.Division,
			Venue:    body.Venue,
			StartsAt: body.StartsAt,
			EndsAt:   body.EndsAt,
		})
	if err != nil {
		h.render.render(w, r, err)
		return
	}
	writeJSON(w, http.StatusCreated, tournament)
}

func (h handlers) getTournament(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	tournament, err := h.services.Tournaments.Get(r.Context(), identity,
		identity.ActiveClubID, chi.URLParam(r, "tournamentId"))
	if err != nil {
		h.render.render(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, tournament)
}

type patchTournamentRequest struct {
	Name     *string    `json:"name"`
	Division *string    `json:"division"`
	Venue    *string    `json:"venue"`
	StartsAt *time.Time `json:"startsAt"`
	EndsAt   *time.Time `json:"endsAt"`
}

func (h handlers) patchTournament(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	var body patchTournamentRequest
	if err := decodeJSON(r, &body); err != nil {
		h.render.render(w, r, err)
		return
	}

	tournament, err := h.services.Tournaments.Patch(r.Context(), identity,
		identity.ActiveClubID, chi.URLParam(r, "tournamentId"),
		service.PatchTournamentInput{
			Name:     body.Name,
			Division: body.Division,
			Venue:    body.Venue,
			StartsAt: body.StartsAt,
			EndsAt:   body.EndsAt,
		})
	if err != nil {
		h.render.render(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, tournament)
}

// --- matches --------------------------------------------------------------

// matchSummary is a match without its event log.
//
// The list endpoint returns these because a page of 25 matches carrying their
// full logs would be megabytes of JSON to render a list of scores. The log is
// available from GET /matches/{id} and /matches/{id}/events.
type matchSummary struct {
	ID         string            `json:"id"`
	ClubID     string            `json:"clubId"`
	CreatedBy  string            `json:"createdBy"`
	Setup      scoring.Setup     `json:"setup"`
	Projection domain.Projection `json:"projection"`
	Version    int64             `json:"version"`
	Archived   bool              `json:"archived"`
	EventCount int               `json:"eventCount"`
	CreatedAt  time.Time         `json:"createdAt"`
	UpdatedAt  time.Time         `json:"updatedAt"`
}

func summarise(match domain.Match) matchSummary {
	return matchSummary{
		ID:         match.ID,
		ClubID:     match.ClubID,
		CreatedBy:  match.CreatedBy,
		Setup:      match.Setup,
		Projection: match.Projection,
		Version:    match.Version,
		Archived:   match.Archived,
		EventCount: len(match.Events),
		CreatedAt:  match.CreatedAt,
		UpdatedAt:  match.UpdatedAt,
	}
}

type matchPage struct {
	Items      []matchSummary `json:"items"`
	NextCursor string         `json:"nextCursor,omitempty"`
}

func (h handlers) listInputFrom(r *http.Request) (service.ListInput, error) {
	limit, err := queryInt(r, "limit")
	if err != nil {
		return service.ListInput{}, err
	}
	from, err := queryTime(r, "from")
	if err != nil {
		return service.ListInput{}, err
	}
	to, err := queryTime(r, "to")
	if err != nil {
		return service.ListInput{}, err
	}

	return service.ListInput{
		TournamentID: r.URL.Query().Get("tournamentId"),
		PlayerID:     r.URL.Query().Get("playerId"),
		Status:       domain.MatchStatus(r.URL.Query().Get("status")),
		From:         from,
		To:           to,
		Cursor:       r.URL.Query().Get("cursor"),
		Limit:        limit,
	}, nil
}

func (h handlers) listMatches(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	input, err := h.listInputFrom(r)
	if err != nil {
		h.render.render(w, r, err)
		return
	}

	page, err := h.services.Matches.List(r.Context(), identity, identity.ActiveClubID, input)
	if err != nil {
		h.render.render(w, r, err)
		return
	}

	items := make([]matchSummary, 0, len(page.Items))
	for _, match := range page.Items {
		items = append(items, summarise(match))
	}
	writeJSON(w, http.StatusOK, matchPage{Items: items, NextCursor: page.NextCursor})
}

type createMatchRequest struct {
	ID              string             `json:"id"`
	BestOf          int                `json:"bestOf"`
	Mode            scoring.MatchMode  `json:"mode"`
	PlayerA         scoring.PlayerRef  `json:"playerA"`
	PlayerB         scoring.PlayerRef  `json:"playerB"`
	FirstServer     scoring.Side       `json:"firstServer"`
	FirstServiceBox scoring.ServiceBox `json:"firstServiceBox"`
	TournamentID    string             `json:"tournamentId"`
	Event           string             `json:"event"`
	Division        string             `json:"division"`
	Round           string             `json:"round"`
	Court           string             `json:"court"`
	RefereeName     string             `json:"refereeName"`
	MarkerName      string             `json:"markerName"`
	CreatedAt       *time.Time         `json:"createdAt"`
}

func (h handlers) createMatch(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	var body createMatchRequest
	if err := decodeJSON(r, &body); err != nil {
		h.render.render(w, r, err)
		return
	}

	input := service.CreateMatchInput{
		ID:              body.ID,
		BestOf:          scoring.BestOf(body.BestOf),
		Mode:            body.Mode,
		PlayerA:         body.PlayerA,
		PlayerB:         body.PlayerB,
		FirstServer:     body.FirstServer,
		FirstServiceBox: body.FirstServiceBox,
		TournamentID:    body.TournamentID,
		Event:           body.Event,
		Division:        body.Division,
		Round:           body.Round,
		Court:           body.Court,
		RefereeName:     body.RefereeName,
		MarkerName:      body.MarkerName,
	}
	if body.CreatedAt != nil {
		input.CreatedAt = *body.CreatedAt
	}

	match, created, err := h.services.Matches.Create(r.Context(), identity, identity.ActiveClubID, input)
	if err != nil {
		h.render.render(w, r, err)
		return
	}

	status := http.StatusOK
	if created {
		status = http.StatusCreated
	}
	writeJSON(w, status, match)
}

func (h handlers) getMatch(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	match, err := h.services.Matches.Get(r.Context(), identity,
		identity.ActiveClubID, chi.URLParam(r, "matchId"))
	if err != nil {
		h.render.render(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, match)
}

type eventsResponse struct {
	MatchID       string         `json:"matchId"`
	ServerVersion int64          `json:"serverVersion"`
	Events        []domain.Event `json:"events"`
}

func (h handlers) matchEvents(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	afterVersion, err := queryInt64(r, "afterVersion")
	if err != nil {
		h.render.render(w, r, err)
		return
	}

	matchID := chi.URLParam(r, "matchId")
	events, version, err := h.services.Matches.Events(r.Context(), identity,
		identity.ActiveClubID, matchID, afterVersion)
	if err != nil {
		h.render.render(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, eventsResponse{
		MatchID:       matchID,
		ServerVersion: version,
		Events:        events,
	})
}

type syncEventRequest struct {
	ID             string              `json:"id"`
	Kind           domain.EventKind    `json:"kind"`
	ClientSequence int64               `json:"clientSequence"`
	OccurredAt     time.Time           `json:"occurredAt"`
	Payload        domain.EventPayload `json:"payload"`
}

type syncRequest struct {
	BaseVersion int64              `json:"baseVersion"`
	ClientID    string             `json:"clientId"`
	Events      []syncEventRequest `json:"events"`
}

func (h handlers) syncMatch(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	var body syncRequest
	if err := decodeJSON(r, &body); err != nil {
		h.render.render(w, r, err)
		return
	}

	events := make([]service.IncomingEvent, 0, len(body.Events))
	for _, event := range body.Events {
		events = append(events, service.IncomingEvent{
			ID:             event.ID,
			Kind:           event.Kind,
			ClientSequence: event.ClientSequence,
			OccurredAt:     event.OccurredAt,
			Payload:        event.Payload,
		})
	}

	result, err := h.services.Matches.Sync(r.Context(), identity, identity.ActiveClubID,
		chi.URLParam(r, "matchId"), service.SyncInput{
			BaseVersion: body.BaseVersion,
			ClientID:    body.ClientID,
			Events:      events,
		})
	if err != nil {
		h.render.render(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, result)
}

func (h handlers) archiveMatch(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	match, err := h.services.Matches.Archive(r.Context(), identity,
		identity.ActiveClubID, chi.URLParam(r, "matchId"))
	if err != nil {
		h.render.render(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, summarise(match))
}

// --- statistics -----------------------------------------------------------

func (h handlers) statistics(w http.ResponseWriter, r *http.Request) {
	identity, ok := h.identityOf(w, r)
	if !ok {
		return
	}

	input, err := h.listInputFrom(r)
	if err != nil {
		h.render.render(w, r, err)
		return
	}

	stats, err := h.services.Matches.Statistics(r.Context(), identity, identity.ActiveClubID, input)
	if err != nil {
		h.render.render(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, stats)
}

// --- platform -------------------------------------------------------------

// Pinger is the database health check the readiness probe uses.
type Pinger interface {
	Ping(ctx context.Context) error
}

type healthResponse struct {
	Status string `json:"status"`
}

func healthz(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, healthResponse{Status: "ok"})
}

// readyz reports whether this instance can serve traffic. It fails when
// MongoDB is unreachable, so an orchestrator takes the instance out of the
// pool instead of routing requests that are certain to fail.
func readyz(pinger Pinger, timeout time.Duration) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		ctx, cancel := context.WithTimeout(r.Context(), timeout)
		defer cancel()

		if err := pinger.Ping(ctx); err != nil {
			writeJSON(w, http.StatusServiceUnavailable, errorEnvelope{Error: errorBody{
				Code:      domain.CodeUnavailable,
				Message:   "database unavailable",
				RequestID: auth.RequestIDFrom(r.Context()),
			}})
			return
		}
		writeJSON(w, http.StatusOK, healthResponse{Status: "ready"})
	}
}
