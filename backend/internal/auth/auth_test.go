package auth

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"encoding/base64"
	"encoding/json"
	"math/big"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"

	"github.com/Aakashwije/squashsheet/backend/internal/domain"
)

const (
	testIssuer   = "https://issuer.example.test/"
	testAudience = "squashsheet-api"
	testKeyID    = "key-1"
)

// jwksServer serves a key set for one RSA key and counts how often it is
// fetched, so the cache can be observed.
type jwksServer struct {
	key    *rsa.PrivateKey
	server *httptest.Server
	hits   atomic.Int32
}

func newJWKSServer(t *testing.T) *jwksServer {
	t.Helper()

	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}

	js := &jwksServer{key: key}
	js.server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		js.hits.Add(1)
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"keys": []map[string]string{{
				"kty": "RSA",
				"kid": testKeyID,
				"alg": "RS256",
				"use": "sig",
				"n":   base64.RawURLEncoding.EncodeToString(key.PublicKey.N.Bytes()),
				"e":   base64.RawURLEncoding.EncodeToString(big.NewInt(int64(key.PublicKey.E)).Bytes()),
			}},
		})
	}))
	t.Cleanup(js.server.Close)
	return js
}

func (j *jwksServer) verifier(t *testing.T) *JWTVerifier {
	t.Helper()
	return NewJWTVerifier(testIssuer, testAudience,
		NewJWKSCache(j.server.URL, time.Minute, j.server.Client()))
}

type tokenOption func(jwt.MapClaims)

func (j *jwksServer) sign(t *testing.T, method jwt.SigningMethod, kid string, opts ...tokenOption) string {
	t.Helper()

	claims := jwt.MapClaims{
		"sub":   "user-123",
		"iss":   testIssuer,
		"aud":   testAudience,
		"exp":   time.Now().Add(time.Hour).Unix(),
		"iat":   time.Now().Unix(),
		"email": "referee@example.test",
		"name":  "A Referee",
	}
	for _, opt := range opts {
		opt(claims)
	}

	token := jwt.NewWithClaims(method, claims)
	if kid != "" {
		token.Header["kid"] = kid
	}

	var (
		signed string
		err    error
	)
	switch method.(type) {
	case *jwt.SigningMethodHMAC:
		signed, err = token.SignedString([]byte("not-the-real-key"))
	default:
		signed, err = token.SignedString(j.key)
	}
	if err != nil {
		t.Fatal(err)
	}
	return signed
}

func TestJWTVerifierAcceptsAWellFormedToken(t *testing.T) {
	js := newJWKSServer(t)
	verifier := js.verifier(t)

	claims, err := verifier.Verify(context.Background(), js.sign(t, jwt.SigningMethodRS256, testKeyID))
	if err != nil {
		t.Fatalf("valid token rejected: %v", err)
	}

	if claims.Subject != "user-123" {
		t.Errorf("subject %q", claims.Subject)
	}
	if claims.Email != "referee@example.test" || claims.Name != "A Referee" {
		t.Errorf("profile claims not read: %+v", claims)
	}
	if claims.ExpiresAt.IsZero() {
		t.Error("expiry not read")
	}
}

func TestJWTVerifierRejectsBadTokens(t *testing.T) {
	js := newJWKSServer(t)
	verifier := js.verifier(t)

	cases := map[string]string{
		"wrong issuer": js.sign(t, jwt.SigningMethodRS256, testKeyID, func(c jwt.MapClaims) {
			c["iss"] = "https://attacker.example.test/"
		}),
		"wrong audience": js.sign(t, jwt.SigningMethodRS256, testKeyID, func(c jwt.MapClaims) {
			c["aud"] = "some-other-api"
		}),
		"expired": js.sign(t, jwt.SigningMethodRS256, testKeyID, func(c jwt.MapClaims) {
			c["exp"] = time.Now().Add(-time.Hour).Unix()
		}),
		"no expiry": js.sign(t, jwt.SigningMethodRS256, testKeyID, func(c jwt.MapClaims) {
			delete(c, "exp")
		}),
		"no subject": js.sign(t, jwt.SigningMethodRS256, testKeyID, func(c jwt.MapClaims) {
			delete(c, "sub")
		}),
		"no kid header": js.sign(t, jwt.SigningMethodRS256, ""),
		"unknown kid":   js.sign(t, jwt.SigningMethodRS256, "key-does-not-exist"),
		"not a jwt":     "clearly.not.a.token",
		"empty":         "",
	}

	for name, token := range cases {
		t.Run(name, func(t *testing.T) {
			if _, err := verifier.Verify(context.Background(), token); err == nil {
				t.Fatalf("%s was accepted", name)
			}
		})
	}
}

// TestJWTVerifierRejectsAlgorithmConfusion guards the classic attack: signing
// with HMAC using the published public key as the shared secret. Only the
// asymmetric algorithms are in the allow-list, so the token never reaches
// signature checking.
func TestJWTVerifierRejectsAlgorithmConfusion(t *testing.T) {
	js := newJWKSServer(t)
	verifier := js.verifier(t)

	hmacToken := js.sign(t, jwt.SigningMethodHS256, testKeyID)
	if _, err := verifier.Verify(context.Background(), hmacToken); err == nil {
		t.Fatal("an HMAC-signed token was accepted")
	}

	noneToken := "eyJhbGciOiJub25lIiwia2lkIjoia2V5LTEifQ." +
		base64.RawURLEncoding.EncodeToString([]byte(`{"sub":"user-123"}`)) + "."
	if _, err := verifier.Verify(context.Background(), noneToken); err == nil {
		t.Fatal(`an "alg":"none" token was accepted`)
	}
}

func TestJWKSCacheReusesFetchedKeys(t *testing.T) {
	js := newJWKSServer(t)
	verifier := js.verifier(t)

	for range 5 {
		if _, err := verifier.Verify(context.Background(),
			js.sign(t, jwt.SigningMethodRS256, testKeyID)); err != nil {
			t.Fatal(err)
		}
	}

	if hits := js.hits.Load(); hits != 1 {
		t.Fatalf("the key set was fetched %d times, want 1", hits)
	}
}

// TestJWKSCacheRateLimitsForcedRefreshes: a stream of tokens naming invented
// key ids must not turn this service into a load generator against the issuer.
func TestJWKSCacheRateLimitsForcedRefreshes(t *testing.T) {
	js := newJWKSServer(t)
	verifier := js.verifier(t)

	for range 10 {
		_, _ = verifier.Verify(context.Background(), js.sign(t, jwt.SigningMethodRS256, "made-up-kid"))
	}

	if hits := js.hits.Load(); hits > 2 {
		t.Fatalf("unknown key ids caused %d fetches; the refresh limit is not working", hits)
	}
}

func TestJWKSCacheSurvivesAnIssuerOutage(t *testing.T) {
	js := newJWKSServer(t)
	cache := NewJWKSCache(js.server.URL, time.Millisecond, js.server.Client())
	verifier := NewJWTVerifier(testIssuer, testAudience, cache)

	token := js.sign(t, jwt.SigningMethodRS256, testKeyID)
	if _, err := verifier.Verify(context.Background(), token); err != nil {
		t.Fatal(err)
	}

	// The issuer goes away after we already hold its key. A short-lived
	// outage must not invalidate tokens we can still verify.
	js.server.Close()
	time.Sleep(5 * time.Millisecond)

	if _, err := verifier.Verify(context.Background(), token); err != nil {
		t.Fatalf("a cached key should still verify during an outage: %v", err)
	}
}

func TestJWKSRejectsAnEmptyOrUnusableKeySet(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(`{"keys":[{"kty":"OKP","kid":"x","crv":"Ed25519"}]}`))
	}))
	defer server.Close()

	cache := NewJWKSCache(server.URL, time.Minute, server.Client())
	if _, err := cache.Key(context.Background(), "x"); err == nil {
		t.Fatal("an unusable key set was accepted")
	}
}

// --- bearer tokens --------------------------------------------------------

func TestBearerTokenExtraction(t *testing.T) {
	cases := map[string]struct {
		header  string
		want    string
		wantErr bool
	}{
		"standard":         {header: "Bearer abc123", want: "abc123"},
		"lowercase scheme": {header: "bearer abc123", want: "abc123"},
		"extra spacing":    {header: "Bearer   abc123  ", want: "abc123"},
		"missing":          {header: "", wantErr: true},
		"wrong scheme":     {header: "Basic abc123", wantErr: true},
		"scheme only":      {header: "Bearer", wantErr: true},
		"empty token":      {header: "Bearer  ", wantErr: true},
	}

	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodGet, "/", nil)
			if tc.header != "" {
				req.Header.Set("Authorization", tc.header)
			}

			got, err := BearerToken(req)
			if tc.wantErr {
				if err == nil {
					t.Fatalf("want an error, got %q", got)
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			if got != tc.want {
				t.Errorf("got %q, want %q", got, tc.want)
			}
		})
	}
}

func TestDevVerifier(t *testing.T) {
	verifier := DevVerifier{}

	claims, err := verifier.Verify(context.Background(), "dev:referee-1:referee@example.test")
	if err != nil {
		t.Fatal(err)
	}
	if claims.Subject != "referee-1" || claims.Email != "referee@example.test" {
		t.Fatalf("unexpected claims: %+v", claims)
	}

	for _, bad := range []string{"", "referee-1", "dev:", "Bearer dev:x"} {
		if _, err := verifier.Verify(context.Background(), bad); err == nil {
			t.Errorf("%q was accepted", bad)
		}
	}
}

// --- identity -------------------------------------------------------------

func TestIdentityRoleResolution(t *testing.T) {
	identity := Identity{
		UserID:       "u1",
		ActiveClubID: "club-a",
		Memberships: []domain.Membership{
			{ClubID: "club-a", UserID: "u1", Role: domain.RoleAdmin},
			{ClubID: "club-b", UserID: "u1", Role: domain.RoleViewer},
		},
	}

	if role, ok := identity.RoleIn("club-b"); !ok || role != domain.RoleViewer {
		t.Errorf("club-b role %q (ok=%v)", role, ok)
	}
	if _, ok := identity.RoleIn("club-c"); ok {
		t.Error("a club the caller is not in must not resolve")
	}
	if !identity.IsMemberOf("club-a") || identity.IsMemberOf("club-c") {
		t.Error("IsMemberOf is wrong")
	}
	if role, ok := identity.ActiveRole(); !ok || role != domain.RoleAdmin {
		t.Errorf("active role %q (ok=%v)", role, ok)
	}
	if len(identity.ClubIDs()) != 2 {
		t.Errorf("club ids %v", identity.ClubIDs())
	}

	none := Identity{UserID: "u2"}
	if _, ok := none.ActiveRole(); ok {
		t.Error("no active club should mean no active role")
	}
}

func TestContextRoundTrip(t *testing.T) {
	ctx := WithIdentity(context.Background(), Identity{UserID: "u1"})
	ctx = WithRequestID(ctx, "req-1")

	identity, ok := IdentityFrom(ctx)
	if !ok || identity.UserID != "u1" {
		t.Fatalf("identity did not round-trip: %+v (ok=%v)", identity, ok)
	}
	if RequestIDFrom(ctx) != "req-1" {
		t.Error("request id did not round-trip")
	}

	if _, ok := IdentityFrom(context.Background()); ok {
		t.Error("an empty context must not yield an identity")
	}
	if RequestIDFrom(context.Background()) != "" {
		t.Error("an empty context must not yield a request id")
	}
}
