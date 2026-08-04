// Package auth verifies caller identity.
//
// Identity comes from a signed token and nothing else. A userId, clubId, or
// role in a request body is data, not authority: the service layer takes the
// user from Claims and the role from the stored membership, so a caller cannot
// promote themselves by editing JSON.
package auth

import (
	"context"
	"fmt"
	"net/http"
	"strings"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

// Claims is the verified subset of a token this service acts on.
type Claims struct {
	// Subject is the stable user identifier from the issuer. It is the only
	// identity the rest of the service trusts.
	Subject string
	Email   string
	Name    string

	Issuer    string
	Audience  []string
	ExpiresAt time.Time
}

// Verifier turns a bearer token into verified claims.
type Verifier interface {
	Verify(ctx context.Context, token string) (Claims, error)
}

// ErrNoToken is returned when a request carries no bearer token.
var ErrNoToken = fmt.Errorf("no bearer token")

// BearerToken extracts a bearer token from an Authorization header.
func BearerToken(r *http.Request) (string, error) {
	header := r.Header.Get("Authorization")
	if header == "" {
		return "", ErrNoToken
	}
	scheme, token, found := strings.Cut(header, " ")
	if !found || !strings.EqualFold(scheme, "bearer") || strings.TrimSpace(token) == "" {
		return "", fmt.Errorf("malformed Authorization header")
	}
	return strings.TrimSpace(token), nil
}

// signingAlgorithms are the only algorithms accepted. "none" and the HMAC
// family are excluded: an attacker who can read the public key set must not be
// able to forge a token by signing with it symmetrically.
var signingAlgorithms = []string{
	"RS256", "RS384", "RS512",
	"ES256", "ES384", "ES512",
	"PS256", "PS384", "PS512",
}

// JWTVerifier validates OIDC access tokens against an issuer's JWKS.
type JWTVerifier struct {
	issuer   string
	audience string
	keys     *JWKSCache
}

func NewJWTVerifier(issuer, audience string, keys *JWKSCache) *JWTVerifier {
	return &JWTVerifier{issuer: issuer, audience: audience, keys: keys}
}

func (v *JWTVerifier) Verify(ctx context.Context, raw string) (Claims, error) {
	keyFunc := func(token *jwt.Token) (any, error) {
		kid, _ := token.Header["kid"].(string)
		if kid == "" {
			return nil, fmt.Errorf("token has no kid header")
		}
		return v.keys.Key(ctx, kid)
	}

	parsed, err := jwt.Parse(raw, keyFunc,
		jwt.WithValidMethods(signingAlgorithms),
		jwt.WithIssuer(v.issuer),
		jwt.WithAudience(v.audience),
		jwt.WithExpirationRequired(),
	)
	if err != nil {
		return Claims{}, fmt.Errorf("token rejected: %w", err)
	}
	if !parsed.Valid {
		return Claims{}, fmt.Errorf("token rejected")
	}

	mapClaims, ok := parsed.Claims.(jwt.MapClaims)
	if !ok {
		return Claims{}, fmt.Errorf("unexpected claims shape")
	}

	subject, _ := mapClaims["sub"].(string)
	if subject == "" {
		return Claims{}, fmt.Errorf("token has no subject")
	}

	claims := Claims{Subject: subject, Issuer: v.issuer}
	if email, ok := mapClaims["email"].(string); ok {
		claims.Email = email
	}
	if name, ok := mapClaims["name"].(string); ok {
		claims.Name = name
	}
	if exp, err := mapClaims.GetExpirationTime(); err == nil && exp != nil {
		claims.ExpiresAt = exp.Time
	}
	claims.Audience = []string{v.audience}
	return claims, nil
}

// DevVerifier accepts an unsigned developer identity so the API can be driven
// locally without standing up an identity provider.
//
// It is constructed only when config.Auth.DevMode is set, and config.Load
// refuses to produce that outside APP_ENV=development. Token format:
//
//	Authorization: Bearer dev:<userId>
//	Authorization: Bearer dev:<userId>:<email>
type DevVerifier struct{}

const devTokenPrefix = "dev:"

func (DevVerifier) Verify(_ context.Context, raw string) (Claims, error) {
	if !strings.HasPrefix(raw, devTokenPrefix) {
		return Claims{}, fmt.Errorf(`development tokens must look like "dev:<userId>"`)
	}
	parts := strings.Split(strings.TrimPrefix(raw, devTokenPrefix), ":")
	subject := strings.TrimSpace(parts[0])
	if subject == "" {
		return Claims{}, fmt.Errorf("development token has no user id")
	}

	claims := Claims{
		Subject:   subject,
		Issuer:    "dev",
		Audience:  []string{"dev"},
		ExpiresAt: time.Now().Add(time.Hour),
	}
	if len(parts) > 1 && parts[1] != "" {
		claims.Email = parts[1]
	}
	return claims, nil
}
