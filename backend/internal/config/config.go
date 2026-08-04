// Package config loads runtime configuration from the environment.
//
// Configuration is environment-only: nothing is read from a committed file and
// no credential has a default. A missing required value fails startup loudly
// rather than booting into a half-configured state.
package config

import (
	"fmt"
	"log/slog"
	"os"
	"strconv"
	"strings"
	"time"
)

// Environment names the deployment. It gates the development-auth escape hatch.
type Environment string

const (
	EnvDevelopment Environment = "development"
	EnvStaging     Environment = "staging"
	EnvProduction  Environment = "production"
)

type Config struct {
	Env  Environment
	Addr string

	Mongo Mongo
	Auth  Auth
	CORS  CORS
	Log   Log
	Limit Limit

	ShutdownTimeout time.Duration
}

type Mongo struct {
	URI            string
	Database       string
	ConnectTimeout time.Duration
	QueryTimeout   time.Duration
}

type Auth struct {
	Issuer   string
	Audience string
	JWKSURL  string

	// JWKSCacheTTL bounds how long a fetched key set is reused before the
	// next verification refreshes it.
	JWKSCacheTTL time.Duration

	// DevMode accepts unsigned developer identities instead of verifying a
	// JWT. Load refuses to return a Config with this set outside development,
	// so it cannot be switched on in production by setting one variable.
	DevMode bool
}

type CORS struct {
	AllowedOrigins []string
	AllowedMethods []string
	AllowedHeaders []string
	MaxAge         time.Duration
}

type Log struct {
	Level  slog.Level
	Format string // "json" or "text"
}

type Limit struct {
	// MaxRequestBytes caps any request body before it is decoded.
	MaxRequestBytes int64
	// MaxSyncBatch caps events accepted in one sync call.
	MaxSyncBatch int
	// MaxPageSize caps a caller-supplied page size; DefaultPageSize applies
	// when none is given.
	MaxPageSize     int
	DefaultPageSize int
}

// Load reads configuration from the environment and validates it.
func Load() (Config, error) {
	env := Environment(getString("APP_ENV", string(EnvDevelopment)))
	switch env {
	case EnvDevelopment, EnvStaging, EnvProduction:
	default:
		return Config{}, fmt.Errorf("APP_ENV must be development, staging or production, got %q", env)
	}

	level, err := parseLevel(getString("LOG_LEVEL", "info"))
	if err != nil {
		return Config{}, err
	}

	format := strings.ToLower(getString("LOG_FORMAT", "json"))
	if format != "json" && format != "text" {
		return Config{}, fmt.Errorf("LOG_FORMAT must be json or text, got %q", format)
	}

	cfg := Config{
		Env:  env,
		Addr: getString("HTTP_ADDR", ":8080"),
		Mongo: Mongo{
			URI:            getString("MONGO_URI", ""),
			Database:       getString("MONGO_DATABASE", "squashsheet"),
			ConnectTimeout: getDuration("MONGO_CONNECT_TIMEOUT", 10*time.Second),
			QueryTimeout:   getDuration("MONGO_QUERY_TIMEOUT", 10*time.Second),
		},
		Auth: Auth{
			Issuer:       getString("JWT_ISSUER", ""),
			Audience:     getString("JWT_AUDIENCE", ""),
			JWKSURL:      getString("JWT_JWKS_URL", ""),
			JWKSCacheTTL: getDuration("JWT_JWKS_CACHE_TTL", 15*time.Minute),
			DevMode:      getBool("DEV_AUTH_ENABLED", false),
		},
		CORS: CORS{
			AllowedOrigins: getList("CORS_ALLOWED_ORIGINS", nil),
			AllowedMethods: getList("CORS_ALLOWED_METHODS", []string{
				"GET", "POST", "PATCH", "DELETE", "OPTIONS",
			}),
			AllowedHeaders: getList("CORS_ALLOWED_HEADERS", []string{
				"Authorization", "Content-Type", "X-Request-Id", "X-Club-Id",
			}),
			MaxAge: getDuration("CORS_MAX_AGE", 10*time.Minute),
		},
		Log: Log{Level: level, Format: format},
		Limit: Limit{
			MaxRequestBytes: int64(getInt("MAX_REQUEST_BYTES", 1<<20)),
			MaxSyncBatch:    getInt("MAX_SYNC_BATCH", 500),
			MaxPageSize:     getInt("MAX_PAGE_SIZE", 100),
			DefaultPageSize: getInt("DEFAULT_PAGE_SIZE", 25),
		},
		ShutdownTimeout: getDuration("SHUTDOWN_TIMEOUT", 15*time.Second),
	}

	if err := cfg.validate(); err != nil {
		return Config{}, err
	}
	return cfg, nil
}

func (c Config) validate() error {
	if c.Mongo.URI == "" {
		return fmt.Errorf("MONGO_URI is required")
	}
	if c.Mongo.Database == "" {
		return fmt.Errorf("MONGO_DATABASE is required")
	}

	// The production guard. DEV_AUTH_ENABLED is not quietly ignored outside
	// development — startup fails, so a misconfigured deploy never serves
	// traffic with authentication switched off.
	if c.Auth.DevMode && c.Env != EnvDevelopment {
		return fmt.Errorf(
			"DEV_AUTH_ENABLED=true is only allowed when APP_ENV=development (got %q)", c.Env)
	}

	if !c.Auth.DevMode {
		missing := []string{}
		if c.Auth.Issuer == "" {
			missing = append(missing, "JWT_ISSUER")
		}
		if c.Auth.Audience == "" {
			missing = append(missing, "JWT_AUDIENCE")
		}
		if c.Auth.JWKSURL == "" {
			missing = append(missing, "JWT_JWKS_URL")
		}
		if len(missing) > 0 {
			return fmt.Errorf("%s required unless DEV_AUTH_ENABLED=true in development",
				strings.Join(missing, ", "))
		}
	}

	if c.Env == EnvProduction && len(c.CORS.AllowedOrigins) == 0 {
		return fmt.Errorf("CORS_ALLOWED_ORIGINS is required in production")
	}
	for _, origin := range c.CORS.AllowedOrigins {
		if origin == "*" && c.Env == EnvProduction {
			return fmt.Errorf(`CORS_ALLOWED_ORIGINS must not be "*" in production`)
		}
	}

	if c.Limit.MaxRequestBytes <= 0 {
		return fmt.Errorf("MAX_REQUEST_BYTES must be positive")
	}
	if c.Limit.MaxSyncBatch <= 0 {
		return fmt.Errorf("MAX_SYNC_BATCH must be positive")
	}
	if c.Limit.DefaultPageSize <= 0 || c.Limit.MaxPageSize <= 0 {
		return fmt.Errorf("page sizes must be positive")
	}
	if c.Limit.DefaultPageSize > c.Limit.MaxPageSize {
		return fmt.Errorf("DEFAULT_PAGE_SIZE must not exceed MAX_PAGE_SIZE")
	}
	return nil
}

// Redacted returns log-safe attributes. The Mongo URI carries credentials and
// is never logged, not even at debug level.
func (c Config) Redacted() []slog.Attr {
	return []slog.Attr{
		slog.String("env", string(c.Env)),
		slog.String("addr", c.Addr),
		slog.String("mongo_database", c.Mongo.Database),
		slog.Bool("dev_auth", c.Auth.DevMode),
		slog.Int("cors_origins", len(c.CORS.AllowedOrigins)),
		slog.Int64("max_request_bytes", c.Limit.MaxRequestBytes),
		slog.Int("max_sync_batch", c.Limit.MaxSyncBatch),
	}
}

func getString(key, fallback string) string {
	if v, ok := os.LookupEnv(key); ok && v != "" {
		return v
	}
	return fallback
}

func getBool(key string, fallback bool) bool {
	v, ok := os.LookupEnv(key)
	if !ok || v == "" {
		return fallback
	}
	parsed, err := strconv.ParseBool(v)
	if err != nil {
		return fallback
	}
	return parsed
}

func getInt(key string, fallback int) int {
	v, ok := os.LookupEnv(key)
	if !ok || v == "" {
		return fallback
	}
	parsed, err := strconv.Atoi(v)
	if err != nil {
		return fallback
	}
	return parsed
}

func getDuration(key string, fallback time.Duration) time.Duration {
	v, ok := os.LookupEnv(key)
	if !ok || v == "" {
		return fallback
	}
	parsed, err := time.ParseDuration(v)
	if err != nil {
		return fallback
	}
	return parsed
}

func getList(key string, fallback []string) []string {
	v, ok := os.LookupEnv(key)
	if !ok || strings.TrimSpace(v) == "" {
		return fallback
	}
	parts := strings.Split(v, ",")
	out := make([]string, 0, len(parts))
	for _, part := range parts {
		if trimmed := strings.TrimSpace(part); trimmed != "" {
			out = append(out, trimmed)
		}
	}
	return out
}

func parseLevel(raw string) (slog.Level, error) {
	switch strings.ToLower(raw) {
	case "debug":
		return slog.LevelDebug, nil
	case "info":
		return slog.LevelInfo, nil
	case "warn", "warning":
		return slog.LevelWarn, nil
	case "error":
		return slog.LevelError, nil
	}
	return 0, fmt.Errorf("LOG_LEVEL must be debug, info, warn or error, got %q", raw)
}
