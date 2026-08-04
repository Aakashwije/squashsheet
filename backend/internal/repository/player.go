package repository

import (
	"context"
	"errors"
	"fmt"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	"github.com/Aakashwije/squashsheet/backend/internal/domain"
)

// ErrDuplicate is returned when a unique index rejects a write.
var ErrDuplicate = errors.New("duplicate")

type PlayerRepo struct {
	col *mongo.Collection
}

func (r *PlayerRepo) Create(ctx context.Context, player domain.Player) error {
	if _, err := r.col.InsertOne(ctx, player); err != nil {
		if mongo.IsDuplicateKeyError(err) {
			return ErrDuplicate
		}
		return fmt.Errorf("insert player: %w", err)
	}
	return nil
}

func (r *PlayerRepo) Get(ctx context.Context, clubID, playerID string) (domain.Player, error) {
	var player domain.Player
	err := r.col.FindOne(ctx, bson.M{"_id": playerID, "clubId": clubID}).Decode(&player)
	if errors.Is(err, mongo.ErrNoDocuments) {
		return domain.Player{}, ErrNotFound
	}
	if err != nil {
		return domain.Player{}, fmt.Errorf("find player: %w", err)
	}
	return player, nil
}

func (r *PlayerRepo) List(
	ctx context.Context,
	clubID string,
	search string,
	cursor *Cursor,
	limit int,
) (Page[domain.Player], error) {
	filter := bson.M{"clubId": clubID}
	if normalised := domain.NormaliseName(search); normalised != "" {
		// Anchored prefix match on the normalised name, which the
		// (clubId, normalizedName) index can serve.
		filter["normalizedName"] = bson.M{
			"$regex":   "^" + regexEscape(normalised),
			"$options": "",
		}
	}
	return findPage(ctx, r.col, filter, cursor, limit,
		func(p domain.Player) time.Time { return p.UpdatedAt },
		func(p domain.Player) string { return p.ID },
	)
}

// ResolveByName finds the canonical player a typed spelling refers to.
//
// Resolution mirrors the device's registry: the normalised spelling first, then
// the alias list, and a record that has been merged away forwards to its
// survivor. A merged record is kept rather than deleted so ids already written
// into stored matches never dangle.
func (r *PlayerRepo) ResolveByName(ctx context.Context, clubID, name string) (domain.Player, error) {
	normalised := domain.NormaliseName(name)
	if normalised == "" {
		return domain.Player{}, ErrNotFound
	}

	filter := bson.M{
		"clubId": clubID,
		"$or": []bson.M{
			{"normalizedName": normalised},
			{"aliases": normalised},
		},
	}

	cur, err := r.col.Find(ctx, filter)
	if err != nil {
		return domain.Player{}, fmt.Errorf("resolve player: %w", err)
	}
	defer cur.Close(ctx)

	var candidates []domain.Player
	if err := cur.All(ctx, &candidates); err != nil {
		return domain.Player{}, fmt.Errorf("decode players: %w", err)
	}
	if len(candidates) == 0 {
		return domain.Player{}, ErrNotFound
	}

	// Prefer a live record; fall back to following a merge.
	for _, candidate := range candidates {
		if candidate.MergedInto == "" {
			return candidate, nil
		}
	}
	return r.follow(ctx, clubID, candidates[0])
}

// follow walks a merge chain to the surviving record. The hop limit stops a
// cycle created by a bad write from spinning here.
func (r *PlayerRepo) follow(ctx context.Context, clubID string, player domain.Player) (domain.Player, error) {
	seen := map[string]bool{player.ID: true}
	current := player
	for range 8 {
		if current.MergedInto == "" {
			return current, nil
		}
		if seen[current.MergedInto] {
			return domain.Player{}, fmt.Errorf("merge cycle at player %s", current.ID)
		}
		seen[current.MergedInto] = true

		next, err := r.Get(ctx, clubID, current.MergedInto)
		if err != nil {
			return domain.Player{}, err
		}
		current = next
	}
	return domain.Player{}, fmt.Errorf("merge chain too deep from player %s", player.ID)
}

// Update applies a patch, keeping the normalised name and alias list coherent.
func (r *PlayerRepo) Update(
	ctx context.Context,
	clubID, playerID string,
	set bson.M,
	addAliases []string,
	now time.Time,
) (domain.Player, error) {
	set["updatedAt"] = now

	update := bson.M{"$set": set}
	if len(addAliases) > 0 {
		update["$addToSet"] = bson.M{"aliases": bson.M{"$each": addAliases}}
	}

	result, err := r.col.UpdateOne(ctx, bson.M{"_id": playerID, "clubId": clubID}, update)
	if err != nil {
		if mongo.IsDuplicateKeyError(err) {
			return domain.Player{}, ErrDuplicate
		}
		return domain.Player{}, fmt.Errorf("update player: %w", err)
	}
	if result.MatchedCount == 0 {
		return domain.Player{}, ErrNotFound
	}
	return r.Get(ctx, clubID, playerID)
}

// Merge folds one player into another.
//
// No stored match is rewritten: the surviving record absorbs the aliases and
// the retired record is flagged, so a merge can never corrupt a scorecard. That
// is the same guarantee the device's registry makes.
//
// The two writes are applied in the order that keeps reads correct if the
// process dies between them — aliases move first, so the worst interrupted
// state is a live duplicate that still resolves to the survivor, never an
// unreachable player. Both operations are idempotent, so a retry is safe.
func (r *PlayerRepo) Merge(ctx context.Context, clubID, fromID, intoID string, now time.Time) error {
	if fromID == intoID {
		return fmt.Errorf("cannot merge a player into themselves")
	}

	from, err := r.Get(ctx, clubID, fromID)
	if err != nil {
		return err
	}
	into, err := r.Get(ctx, clubID, intoID)
	if err != nil {
		return err
	}

	aliases := append([]string{from.NormalizedName}, from.Aliases...)

	survivorSet := bson.M{"updatedAt": now}
	// Keep any detail the surviving record was missing.
	if into.Club == "" && from.Club != "" {
		survivorSet["club"] = from.Club
	}
	if into.Country == "" && from.Country != "" {
		survivorSet["country"] = from.Country
	}

	if _, err := r.col.UpdateOne(ctx,
		bson.M{"_id": intoID, "clubId": clubID},
		bson.M{
			"$set":      survivorSet,
			"$addToSet": bson.M{"aliases": bson.M{"$each": aliases}},
		},
	); err != nil {
		return fmt.Errorf("move aliases: %w", err)
	}

	if _, err := r.col.UpdateOne(ctx,
		bson.M{"_id": fromID, "clubId": clubID},
		bson.M{"$set": bson.M{"mergedInto": intoID, "updatedAt": now}},
	); err != nil {
		return fmt.Errorf("retire merged player: %w", err)
	}
	return nil
}

// regexEscape quotes the characters that would otherwise be regex syntax, so a
// search for "O'Brien (Jr.)" is a literal search.
func regexEscape(s string) string {
	const special = `\.+*?()|[]{}^$`
	out := make([]rune, 0, len(s))
	for _, r := range s {
		for _, bad := range special {
			if r == bad {
				out = append(out, '\\')
				break
			}
		}
		out = append(out, r)
	}
	return string(out)
}
