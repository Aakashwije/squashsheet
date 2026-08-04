package config

import (
	"strings"
	"testing"
	"time"
)

// baseEnv is a minimal valid production-style environment.
func baseEnv() map[string]string {
	return map[string]string{
		"APP_ENV":              "production",
		"MONGO_URI":            "mongodb://mongo:27017",
		"JWT_ISSUER":           "https://issuer.example.test/",
		"JWT_AUDIENCE":         "squashsheet-api",
		"JWT_JWKS_URL":         "https://issuer.example.test/.well-known/jwks.json",
		"CORS_ALLOWED_ORIGINS": "https://desk.example.test",
		"DEV_AUTH_ENABLED":     "",
	}
}

func loadWith(t *testing.T, env map[string]string) (Config, error) {
	t.Helper()
	for key, value := range env {
		if value == "" {
			t.Setenv(key, "")
			continue
		}
		t.Setenv(key, value)
	}
	return Load()
}

func TestLoadAcceptsAValidProductionEnvironment(t *testing.T) {
	cfg, err := loadWith(t, baseEnv())
	if err != nil {
		t.Fatalf("valid config rejected: %v", err)
	}
	if cfg.Env != EnvProduction {
		t.Errorf("env %q", cfg.Env)
	}
	if cfg.Auth.DevMode {
		t.Error("dev auth must default to off")
	}
	if cfg.Limit.MaxSyncBatch <= 0 || cfg.Limit.DefaultPageSize <= 0 {
		t.Error("limits should have sane defaults")
	}
}

// TestDevAuthCannotBeEnabledOutsideDevelopment is the guard that keeps the
// unsigned-token escape hatch out of production. Startup must fail rather than
// quietly ignore the flag, so a misconfigured deploy never serves traffic with
// authentication switched off.
func TestDevAuthCannotBeEnabledOutsideDevelopment(t *testing.T) {
	for _, env := range []string{"production", "staging"} {
		t.Run(env, func(t *testing.T) {
			values := baseEnv()
			values["APP_ENV"] = env
			values["DEV_AUTH_ENABLED"] = "true"

			_, err := loadWith(t, values)
			if err == nil {
				t.Fatal("dev auth was accepted outside development")
			}
			if !strings.Contains(err.Error(), "DEV_AUTH_ENABLED") {
				t.Errorf("unhelpful error: %v", err)
			}
		})
	}
}

func TestDevAuthIsAllowedInDevelopmentWithoutJWTSettings(t *testing.T) {
	cfg, err := loadWith(t, map[string]string{
		"APP_ENV":              "development",
		"MONGO_URI":            "mongodb://localhost:27017",
		"DEV_AUTH_ENABLED":     "true",
		"JWT_ISSUER":           "",
		"JWT_AUDIENCE":         "",
		"JWT_JWKS_URL":         "",
		"CORS_ALLOWED_ORIGINS": "",
	})
	if err != nil {
		t.Fatalf("development config rejected: %v", err)
	}
	if !cfg.Auth.DevMode {
		t.Fatal("dev auth should be on")
	}
}

func TestJWTSettingsAreRequiredWhenDevAuthIsOff(t *testing.T) {
	for _, missing := range []string{"JWT_ISSUER", "JWT_AUDIENCE", "JWT_JWKS_URL"} {
		t.Run(missing, func(t *testing.T) {
			values := baseEnv()
			values[missing] = ""

			_, err := loadWith(t, values)
			if err == nil {
				t.Fatalf("config without %s was accepted", missing)
			}
			if !strings.Contains(err.Error(), missing) {
				t.Errorf("error should name %s: %v", missing, err)
			}
		})
	}
}

func TestMongoURIIsRequired(t *testing.T) {
	values := baseEnv()
	values["MONGO_URI"] = ""

	if _, err := loadWith(t, values); err == nil {
		t.Fatal("config without MONGO_URI was accepted")
	}
}

func TestProductionRequiresAnExplicitCORSAllowList(t *testing.T) {
	values := baseEnv()
	values["CORS_ALLOWED_ORIGINS"] = ""
	if _, err := loadWith(t, values); err == nil {
		t.Fatal("production without a CORS allow-list was accepted")
	}

	values["CORS_ALLOWED_ORIGINS"] = "*"
	if _, err := loadWith(t, values); err == nil {
		t.Fatal(`production with CORS "*" was accepted`)
	}
}

func TestInvalidEnumsAreRejected(t *testing.T) {
	for key, value := range map[string]string{
		"APP_ENV":    "prod",
		"LOG_LEVEL":  "chatty",
		"LOG_FORMAT": "xml",
	} {
		t.Run(key, func(t *testing.T) {
			values := baseEnv()
			values[key] = value
			if _, err := loadWith(t, values); err == nil {
				t.Fatalf("%s=%q was accepted", key, value)
			}
		})
	}
}

func TestPageSizeRelationshipIsChecked(t *testing.T) {
	values := baseEnv()
	values["DEFAULT_PAGE_SIZE"] = "500"
	values["MAX_PAGE_SIZE"] = "100"

	if _, err := loadWith(t, values); err == nil {
		t.Fatal("a default page size above the maximum was accepted")
	}
}

func TestDurationsAndListsParse(t *testing.T) {
	values := baseEnv()
	values["MONGO_CONNECT_TIMEOUT"] = "3s"
	values["CORS_ALLOWED_ORIGINS"] = "https://a.example.test, https://b.example.test ,"

	cfg, err := loadWith(t, values)
	if err != nil {
		t.Fatal(err)
	}
	if cfg.Mongo.ConnectTimeout != 3*time.Second {
		t.Errorf("connect timeout %v", cfg.Mongo.ConnectTimeout)
	}
	if len(cfg.CORS.AllowedOrigins) != 2 {
		t.Fatalf("origins %v", cfg.CORS.AllowedOrigins)
	}
}

// TestRedactedNeverCarriesTheMongoURI keeps database credentials out of logs:
// the URI embeds a username and password.
func TestRedactedNeverCarriesTheMongoURI(t *testing.T) {
	values := baseEnv()
	values["MONGO_URI"] = "mongodb://admin:hunter2@mongo:27017/squashsheet"

	cfg, err := loadWith(t, values)
	if err != nil {
		t.Fatal(err)
	}

	for _, attr := range cfg.Redacted() {
		rendered := attr.Value.String()
		if strings.Contains(rendered, "hunter2") || strings.Contains(rendered, "mongodb://") {
			t.Fatalf("attr %s leaks the connection string: %s", attr.Key, rendered)
		}
	}
}
