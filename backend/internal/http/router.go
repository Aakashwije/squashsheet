package http

import (
	"log/slog"
	"net/http"
	"time"

	"github.com/go-chi/chi/v5"

	"github.com/Aakashwije/squashsheet/backend/internal/auth"
	"github.com/Aakashwije/squashsheet/backend/internal/config"
	"github.com/Aakashwije/squashsheet/backend/internal/domain"
	"github.com/Aakashwije/squashsheet/backend/internal/middleware"
	"github.com/Aakashwije/squashsheet/backend/internal/service"
)

// RouterDeps is everything the route table needs from the process.
type RouterDeps struct {
	Config   config.Config
	Logger   *slog.Logger
	Services *service.Services
	Verifier auth.Verifier
	Pinger   Pinger
}

// NewRouter builds the HTTP route table.
//
// Middleware order matters and is deliberate:
//
//	RequestID      first, so everything downstream can log a correlation id
//	SecureHeaders  set before any handler can write a response
//	CORS           answers preflights before auth, since a preflight carries
//	               no Authorization header and must not 401
//	Logger         wraps the handlers it reports on
//	Recoverer      inside the logger, so a panic is still logged as a request
//	BodyLimit      before any decoder sees a body
func NewRouter(deps RouterDeps) http.Handler {
	renderer := errorRenderer{logger: deps.Logger}
	h := handlers{services: deps.Services, render: renderer}

	r := chi.NewRouter()

	r.Use(middleware.RequestID)
	r.Use(middleware.SecureHeaders)
	r.Use(middleware.CORS(deps.Config.CORS))
	r.Use(middleware.Logger(deps.Logger))
	r.Use(middleware.Recoverer(deps.Logger, renderer.render))
	r.Use(middleware.BodyLimit(deps.Config.Limit.MaxRequestBytes))

	r.NotFound(func(w http.ResponseWriter, r *http.Request) {
		renderer.render(w, r, domain.NotFoundf("no such endpoint"))
	})
	r.MethodNotAllowed(func(w http.ResponseWriter, r *http.Request) {
		renderer.render(w, r, &domain.Error{
			Code:    domain.CodeValidation,
			Status:  http.StatusMethodNotAllowed,
			Message: "method not allowed for this endpoint",
		})
	})

	// Probes are unauthenticated: an orchestrator has no credentials, and
	// neither reveals anything about the data.
	r.Get("/healthz", healthz)
	r.Get("/readyz", readyz(deps.Pinger, deps.Config.Mongo.QueryTimeout))

	r.Route("/api/v1", func(r chi.Router) {
		r.Use(middleware.Authenticate(
			deps.Verifier, deps.Services.Identity, deps.Logger, renderer.render))

		r.Get("/me", h.me)
		r.Get("/statistics", h.statistics)

		r.Route("/players", func(r chi.Router) {
			r.Get("/", h.listPlayers)
			r.Post("/", h.createPlayer)
			r.Get("/{playerId}", h.getPlayer)
			r.Patch("/{playerId}", h.patchPlayer)
			r.Post("/{playerId}/merge", h.mergePlayer)
		})

		r.Route("/tournaments", func(r chi.Router) {
			r.Get("/", h.listTournaments)
			r.Post("/", h.createTournament)
			r.Get("/{tournamentId}", h.getTournament)
			r.Patch("/{tournamentId}", h.patchTournament)
		})

		r.Route("/matches", func(r chi.Router) {
			r.Get("/", h.listMatches)
			r.Post("/", h.createMatch)
			r.Get("/{matchId}", h.getMatch)
			r.Get("/{matchId}/events", h.matchEvents)
			r.Post("/{matchId}/sync", h.syncMatch)
			r.Post("/{matchId}/archive", h.archiveMatch)
		})
	})

	return r
}

// NewServer wraps a handler in a server with timeouts set.
//
// ReadHeaderTimeout in particular is what stops a slow-header client holding a
// connection open indefinitely.
func NewServer(cfg config.Config, handler http.Handler) *http.Server {
	return &http.Server{
		Addr:              cfg.Addr,
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      60 * time.Second,
		IdleTimeout:       120 * time.Second,
	}
}
