// Package repository is the MongoDB persistence layer.
//
// It uses the official driver directly — no ODM. Queries are written where they
// run so the index that serves each one is obvious, and every tenant-owned
// query takes clubId as an argument rather than reading it from ambient state.
package repository

import (
	"context"
	"encoding/base64"
	"fmt"
	"strconv"
	"strings"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"
	"go.mongodb.org/mongo-driver/v2/mongo/readpref"

	"github.com/Aakashwije/squashsheet/backend/internal/config"
	"github.com/Aakashwije/squashsheet/backend/migrations"
)

// Store owns the MongoDB client and hands out the typed repositories.
type Store struct {
	client   *mongo.Client
	db       *mongo.Database
	timeout  time.Duration
	Matches  *MatchRepo
	Players  *PlayerRepo
	Tourneys *TournamentRepo
	Members  *MembershipRepo
	Clubs    *ClubRepo
}

// Connect dials MongoDB and verifies the connection before returning, so a
// process that starts is a process that can serve.
func Connect(ctx context.Context, cfg config.Mongo) (*Store, error) {
	opts := options.Client().
		ApplyURI(cfg.URI).
		SetConnectTimeout(cfg.ConnectTimeout).
		SetServerSelectionTimeout(cfg.ConnectTimeout).
		SetTimeout(cfg.QueryTimeout)

	client, err := mongo.Connect(opts)
	if err != nil {
		return nil, fmt.Errorf("connect mongo: %w", err)
	}

	pingCtx, cancel := context.WithTimeout(ctx, cfg.ConnectTimeout)
	defer cancel()
	if err := client.Ping(pingCtx, readpref.Primary()); err != nil {
		// Do not leak a half-open client if the first ping fails.
		_ = client.Disconnect(context.Background())
		return nil, fmt.Errorf("ping mongo: %w", err)
	}

	db := client.Database(cfg.Database)
	store := &Store{client: client, db: db, timeout: cfg.QueryTimeout}
	store.Matches = &MatchRepo{col: db.Collection(migrations.CollectionMatches)}
	store.Players = &PlayerRepo{col: db.Collection(migrations.CollectionPlayers)}
	store.Tourneys = &TournamentRepo{col: db.Collection(migrations.CollectionTournaments)}
	store.Members = &MembershipRepo{col: db.Collection(migrations.CollectionMemberships)}
	store.Clubs = &ClubRepo{col: db.Collection(migrations.CollectionClubs)}
	return store, nil
}

// Migrate applies collection validators and indexes.
func (s *Store) Migrate(ctx context.Context) error {
	return migrations.Apply(ctx, s.db)
}

// Ping is the readiness probe's database check.
func (s *Store) Ping(ctx context.Context) error {
	return s.client.Ping(ctx, readpref.Primary())
}

// Close disconnects the client, draining in-flight operations.
func (s *Store) Close(ctx context.Context) error {
	return s.client.Disconnect(ctx)
}

// Database exposes the handle for integration tests.
func (s *Store) Database() *mongo.Database { return s.db }

// --- cursor pagination ----------------------------------------------------

// Page is one page of results plus the cursor that continues it.
type Page[T any] struct {
	Items      []T
	NextCursor string
}

// Cursor is a position in a list sorted by (updatedAt desc, _id desc).
//
// Keyset pagination rather than skip/limit: a tournament desk paging through
// matches while new rallies land would see duplicates and gaps with an offset,
// and skip degrades as the collection grows.
type Cursor struct {
	UpdatedAt time.Time
	ID        string
}

// EncodeCursor renders a cursor as an opaque token.
//
// The timestamp is carried as Unix milliseconds because that is exactly what
// MongoDB stores; encoding nanoseconds would produce a cursor that never
// matches the value it came from.
func EncodeCursor(updatedAt time.Time, id string) string {
	raw := strconv.FormatInt(updatedAt.UnixMilli(), 10) + "|" + id
	return base64.RawURLEncoding.EncodeToString([]byte(raw))
}

func DecodeCursor(token string) (Cursor, error) {
	decoded, err := base64.RawURLEncoding.DecodeString(token)
	if err != nil {
		return Cursor{}, fmt.Errorf("cursor is not valid base64url")
	}
	millis, id, found := strings.Cut(string(decoded), "|")
	if !found || id == "" {
		return Cursor{}, fmt.Errorf("cursor is malformed")
	}
	parsed, err := strconv.ParseInt(millis, 10, 64)
	if err != nil {
		return Cursor{}, fmt.Errorf("cursor timestamp is malformed")
	}
	return Cursor{UpdatedAt: time.UnixMilli(parsed).UTC(), ID: id}, nil
}

// applyCursor narrows a filter to documents strictly after the cursor, in the
// (updatedAt desc, _id desc) ordering.
//
// The two clauses are combined under $and rather than by setting "$or" on the
// caller's filter, because a filter may already carry its own $or — the player
// filter matches either side of the match — and a second one would silently
// overwrite it.
func applyCursor(filter bson.M, cursor *Cursor) bson.M {
	if cursor == nil {
		return filter
	}
	after := bson.M{"$or": []bson.M{
		{"updatedAt": bson.M{"$lt": cursor.UpdatedAt}},
		{"updatedAt": cursor.UpdatedAt, "_id": bson.M{"$lt": cursor.ID}},
	}}
	return bson.M{"$and": []bson.M{filter, after}}
}

// pageSort is the ordering every paginated list uses; it must match the
// compound indexes and applyCursor.
var pageSort = bson.D{{Key: "updatedAt", Value: -1}, {Key: "_id", Value: -1}}

func mongoUpsert() *options.UpdateOneOptionsBuilder {
	return options.UpdateOne().SetUpsert(true)
}

// findPage runs a paginated query. It fetches one extra document to decide
// whether another page exists without a second round trip.
func findPage[T any](
	ctx context.Context,
	col *mongo.Collection,
	filter bson.M,
	cursor *Cursor,
	limit int,
	updatedAtOf func(T) time.Time,
	idOf func(T) string,
) (Page[T], error) {
	opts := options.Find().SetSort(pageSort).SetLimit(int64(limit) + 1)

	cur, err := col.Find(ctx, applyCursor(filter, cursor), opts)
	if err != nil {
		return Page[T]{}, fmt.Errorf("find: %w", err)
	}
	defer cur.Close(ctx)

	var items []T
	if err := cur.All(ctx, &items); err != nil {
		return Page[T]{}, fmt.Errorf("decode: %w", err)
	}

	page := Page[T]{Items: items}
	if len(items) > limit {
		page.Items = items[:limit]
		last := page.Items[len(page.Items)-1]
		page.NextCursor = EncodeCursor(updatedAtOf(last), idOf(last))
	}
	if page.Items == nil {
		page.Items = []T{}
	}
	return page, nil
}
