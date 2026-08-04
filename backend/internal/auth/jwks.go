package auth

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rsa"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"math/big"
	"net/http"
	"sync"
	"time"
)

// jwksResponse is the subset of RFC 7517 this service needs. Unknown key types
// and unknown fields are ignored rather than rejected, because an issuer may
// legitimately publish keys for algorithms we do not accept.
type jwksResponse struct {
	Keys []jwk `json:"keys"`
}

type jwk struct {
	Kty string `json:"kty"`
	Kid string `json:"kid"`
	Alg string `json:"alg"`
	Use string `json:"use"`

	// RSA
	N string `json:"n"`
	E string `json:"e"`

	// EC
	Crv string `json:"crv"`
	X   string `json:"x"`
	Y   string `json:"y"`
}

// JWKSCache fetches and caches an issuer's public keys.
//
// It is deliberately small: a keyed map behind a mutex with a TTL, plus a
// single-flight refresh when a token names a key we have not seen. A forced
// refresh is rate-limited so a stream of tokens carrying invented `kid` values
// cannot turn this service into a load generator against the issuer.
type JWKSCache struct {
	url    string
	ttl    time.Duration
	client *http.Client

	mu          sync.Mutex
	keys        map[string]any
	fetchedAt   time.Time
	lastAttempt time.Time
	inflight    chan struct{}
}

// minRefreshInterval bounds forced refreshes triggered by an unknown key id.
const minRefreshInterval = 30 * time.Second

func NewJWKSCache(url string, ttl time.Duration, client *http.Client) *JWKSCache {
	if client == nil {
		client = &http.Client{Timeout: 10 * time.Second}
	}
	if ttl <= 0 {
		ttl = 15 * time.Minute
	}
	return &JWKSCache{
		url:      url,
		ttl:      ttl,
		client:   client,
		keys:     map[string]any{},
		inflight: make(chan struct{}, 1),
	}
}

// Key returns the public key for a key id, refreshing the cache if the id is
// unknown or the cache has expired.
func (c *JWKSCache) Key(ctx context.Context, kid string) (any, error) {
	c.mu.Lock()
	key, found := c.keys[kid]
	fresh := time.Since(c.fetchedAt) < c.ttl
	canRefresh := time.Since(c.lastAttempt) >= minRefreshInterval
	c.mu.Unlock()

	if found && fresh {
		return key, nil
	}
	if !canRefresh {
		if found {
			// Stale but present, and we are not allowed to hammer the issuer.
			return key, nil
		}
		return nil, fmt.Errorf("no key %q and the key set was refreshed too recently", kid)
	}

	if err := c.refresh(ctx); err != nil {
		if found {
			// A transient issuer outage should not invalidate tokens we can
			// still verify with the key material already held.
			return key, nil
		}
		return nil, err
	}

	c.mu.Lock()
	key, found = c.keys[kid]
	c.mu.Unlock()
	if !found {
		return nil, fmt.Errorf("no key %q in the issuer key set", kid)
	}
	return key, nil
}

// refresh fetches the key set. Concurrent callers collapse onto one request.
func (c *JWKSCache) refresh(ctx context.Context) error {
	select {
	case c.inflight <- struct{}{}:
		defer func() { <-c.inflight }()
	case <-ctx.Done():
		return ctx.Err()
	}

	c.mu.Lock()
	if time.Since(c.fetchedAt) < c.ttl && len(c.keys) > 0 {
		// Another goroutine refreshed while we waited.
		c.mu.Unlock()
		return nil
	}
	c.lastAttempt = time.Now()
	c.mu.Unlock()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, c.url, nil)
	if err != nil {
		return fmt.Errorf("build jwks request: %w", err)
	}
	req.Header.Set("Accept", "application/json")

	resp, err := c.client.Do(req)
	if err != nil {
		return fmt.Errorf("fetch jwks: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("fetch jwks: unexpected status %d", resp.StatusCode)
	}

	// Bound the response so a hostile or misconfigured endpoint cannot exhaust
	// memory here.
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return fmt.Errorf("read jwks: %w", err)
	}

	var parsed jwksResponse
	if err := json.Unmarshal(body, &parsed); err != nil {
		return fmt.Errorf("decode jwks: %w", err)
	}

	keys := make(map[string]any, len(parsed.Keys))
	for _, entry := range parsed.Keys {
		if entry.Use != "" && entry.Use != "sig" {
			continue
		}
		key, err := entry.publicKey()
		if err != nil {
			// One unusable key must not discard the rest of the set.
			continue
		}
		keys[entry.Kid] = key
	}
	if len(keys) == 0 {
		return fmt.Errorf("jwks contained no usable signing keys")
	}

	c.mu.Lock()
	c.keys = keys
	c.fetchedAt = time.Now()
	c.mu.Unlock()
	return nil
}

func (j jwk) publicKey() (any, error) {
	switch j.Kty {
	case "RSA":
		n, err := decodeBigInt(j.N)
		if err != nil {
			return nil, fmt.Errorf("rsa modulus: %w", err)
		}
		e, err := decodeBigInt(j.E)
		if err != nil {
			return nil, fmt.Errorf("rsa exponent: %w", err)
		}
		if !e.IsInt64() || e.Int64() <= 0 || e.Int64() > 1<<31-1 {
			return nil, fmt.Errorf("rsa exponent out of range")
		}
		return &rsa.PublicKey{N: n, E: int(e.Int64())}, nil

	case "EC":
		var curve elliptic.Curve
		switch j.Crv {
		case "P-256":
			curve = elliptic.P256()
		case "P-384":
			curve = elliptic.P384()
		case "P-521":
			curve = elliptic.P521()
		default:
			return nil, fmt.Errorf("unsupported curve %q", j.Crv)
		}
		x, err := decodeBigInt(j.X)
		if err != nil {
			return nil, fmt.Errorf("ec x: %w", err)
		}
		y, err := decodeBigInt(j.Y)
		if err != nil {
			return nil, fmt.Errorf("ec y: %w", err)
		}
		if !curve.IsOnCurve(x, y) {
			return nil, fmt.Errorf("ec point is not on curve %q", j.Crv)
		}
		return &ecdsa.PublicKey{Curve: curve, X: x, Y: y}, nil
	}
	return nil, fmt.Errorf("unsupported key type %q", j.Kty)
}

func decodeBigInt(raw string) (*big.Int, error) {
	if raw == "" {
		return nil, fmt.Errorf("empty value")
	}
	bytes, err := base64.RawURLEncoding.DecodeString(raw)
	if err != nil {
		return nil, err
	}
	return new(big.Int).SetBytes(bytes), nil
}
