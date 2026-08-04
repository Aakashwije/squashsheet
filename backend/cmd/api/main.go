// Command api serves the SquashSheet cloud API.
//
// Startup order is deliberate: configuration is validated before anything is
// dialled, MongoDB is connected and migrated before the listener opens, and the
// process exits non-zero on any of it. A process that is listening is a process
// that can serve.
package main

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/Aakashwije/squashsheet/backend/internal/auth"
	"github.com/Aakashwije/squashsheet/backend/internal/config"
	apihttp "github.com/Aakashwije/squashsheet/backend/internal/http"
	"github.com/Aakashwije/squashsheet/backend/internal/repository"
	"github.com/Aakashwije/squashsheet/backend/internal/service"
)

func main() {
	if err := run(); err != nil {
		// The logger may not exist yet if configuration failed.
		slog.Error("startup failed", slog.String("error", err.Error()))
		os.Exit(1)
	}
}

func run() error {
	cfg, err := config.Load()
	if err != nil {
		return err
	}

	logger := newLogger(cfg.Log)
	slog.SetDefault(logger)
	logger.LogAttrs(context.Background(), slog.LevelInfo, "starting", cfg.Redacted()...)

	if cfg.Auth.DevMode {
		logger.Warn("development authentication is enabled; tokens are NOT verified")
	}

	// Signal handling is installed before the first blocking call so a
	// container that is told to stop while dialling MongoDB still stops.
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	store, err := repository.Connect(ctx, cfg.Mongo)
	if err != nil {
		return err
	}
	defer func() {
		shutdownCtx, cancel := context.WithTimeout(context.Background(), cfg.ShutdownTimeout)
		defer cancel()
		if err := store.Close(shutdownCtx); err != nil {
			logger.Error("mongo disconnect failed", slog.String("error", err.Error()))
		}
	}()

	migrateCtx, cancelMigrate := context.WithTimeout(ctx, time.Minute)
	defer cancelMigrate()
	if err := store.Migrate(migrateCtx); err != nil {
		return err
	}
	logger.Info("collection validators and indexes applied")

	services := service.New(store, service.Limits{
		MaxSyncBatch:    cfg.Limit.MaxSyncBatch,
		MaxPageSize:     cfg.Limit.MaxPageSize,
		DefaultPageSize: cfg.Limit.DefaultPageSize,
	}, nil, nil)

	verifier := newVerifier(cfg)

	router := apihttp.NewRouter(apihttp.RouterDeps{
		Config:   cfg,
		Logger:   logger,
		Services: services,
		Verifier: verifier,
		Pinger:   store,
	})
	server := apihttp.NewServer(cfg, router)

	// The listener runs in its own goroutine so main can wait on either a
	// signal or a server failure, whichever comes first.
	serverFailed := make(chan error, 1)
	go func() {
		logger.Info("listening", slog.String("addr", cfg.Addr))
		if err := server.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			serverFailed <- err
			return
		}
		serverFailed <- nil
	}()

	select {
	case err := <-serverFailed:
		return err
	case <-ctx.Done():
		logger.Info("shutdown signal received")
	}

	// Graceful shutdown: stop accepting, let in-flight requests finish, then
	// the deferred Mongo disconnect runs.
	shutdownCtx, cancel := context.WithTimeout(context.Background(), cfg.ShutdownTimeout)
	defer cancel()

	if err := server.Shutdown(shutdownCtx); err != nil {
		logger.Error("graceful shutdown failed", slog.String("error", err.Error()))
		return err
	}
	logger.Info("stopped cleanly")
	return nil
}

func newLogger(cfg config.Log) *slog.Logger {
	opts := &slog.HandlerOptions{Level: cfg.Level}
	if cfg.Format == "text" {
		return slog.New(slog.NewTextHandler(os.Stdout, opts))
	}
	return slog.New(slog.NewJSONHandler(os.Stdout, opts))
}

func newVerifier(cfg config.Config) auth.Verifier {
	if cfg.Auth.DevMode {
		return auth.DevVerifier{}
	}
	keys := auth.NewJWKSCache(cfg.Auth.JWKSURL, cfg.Auth.JWKSCacheTTL, &http.Client{
		Timeout: 10 * time.Second,
	})
	return auth.NewJWTVerifier(cfg.Auth.Issuer, cfg.Auth.Audience, keys)
}
