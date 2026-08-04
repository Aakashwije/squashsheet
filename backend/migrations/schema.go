// Package migrations applies MongoDB collection validators and indexes.
//
// This runs on every startup and is idempotent: collections are created if
// missing, validators are re-applied with collMod, and CreateMany on indexes is
// a no-op for indexes that already exist. There is no version table because
// there is nothing here that cannot safely be re-run.
//
// Validators are a backstop, not the primary defence — the service layer
// validates before writing. They exist so a document written by a future bug,
// a migration script, or a hand-edit in the shell still cannot be shaped wrong.
package migrations

import (
	"context"
	"errors"
	"fmt"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"
)

// Collection names. Every tenant-owned document carries clubId.
const (
	CollectionClubs       = "clubs"
	CollectionMemberships = "memberships"
	CollectionPlayers     = "players"
	CollectionTournaments = "tournaments"
	CollectionMatches     = "matches"
)

// mongoErrNamespaceExists is returned by createCollection when the collection
// is already there, which is the normal case on every startup after the first.
const mongoErrNamespaceExists = 48

// Apply creates collections, applies validators, and ensures indexes.
func Apply(ctx context.Context, db *mongo.Database) error {
	for _, c := range collections() {
		if err := applyCollection(ctx, db, c); err != nil {
			return fmt.Errorf("collection %s: %w", c.name, err)
		}
	}
	return nil
}

type collectionSpec struct {
	name      string
	validator bson.M
	indexes   []mongo.IndexModel
}

func applyCollection(ctx context.Context, db *mongo.Database, spec collectionSpec) error {
	err := db.CreateCollection(ctx, spec.name,
		options.CreateCollection().SetValidator(spec.validator).SetValidationLevel("moderate"))
	if err != nil {
		var cmdErr mongo.CommandError
		if !errors.As(err, &cmdErr) || cmdErr.Code != mongoErrNamespaceExists {
			return fmt.Errorf("create: %w", err)
		}
		// Already present: bring its validator up to date instead.
		result := db.RunCommand(ctx, bson.D{
			{Key: "collMod", Value: spec.name},
			{Key: "validator", Value: spec.validator},
			{Key: "validationLevel", Value: "moderate"},
		})
		if err := result.Err(); err != nil {
			return fmt.Errorf("collMod: %w", err)
		}
	}

	if len(spec.indexes) > 0 {
		if _, err := db.Collection(spec.name).Indexes().CreateMany(ctx, spec.indexes); err != nil {
			return fmt.Errorf("indexes: %w", err)
		}
	}
	return nil
}

func stringField() bson.M { return bson.M{"bsonType": "string"} }
func dateField() bson.M   { return bson.M{"bsonType": "date"} }

// intField accepts both int and long: the driver encodes small Go ints as
// int32, so pinning this to "long" would reject valid documents.
func intField() bson.M { return bson.M{"bsonType": []string{"int", "long"}} }

func collections() []collectionSpec {
	return []collectionSpec{
		{
			name: CollectionClubs,
			validator: bson.M{"$jsonSchema": bson.M{
				"bsonType": "object",
				"required": []string{"_id", "name", "createdAt", "updatedAt"},
				"properties": bson.M{
					"_id":       stringField(),
					"name":      bson.M{"bsonType": "string", "minLength": 1},
					"createdAt": dateField(),
					"updatedAt": dateField(),
				},
			}},
			indexes: []mongo.IndexModel{
				{Keys: bson.D{{Key: "name", Value: 1}}},
			},
		},

		{
			name: CollectionMemberships,
			validator: bson.M{"$jsonSchema": bson.M{
				"bsonType": "object",
				"required": []string{"_id", "clubId", "userId", "role", "createdAt", "updatedAt"},
				"properties": bson.M{
					"_id":    stringField(),
					"clubId": stringField(),
					"userId": stringField(),
					"role": bson.M{
						"bsonType": "string",
						"enum":     []string{"admin", "referee", "viewer"},
					},
					"createdAt": dateField(),
					"updatedAt": dateField(),
				},
			}},
			indexes: []mongo.IndexModel{
				{
					Keys:    bson.D{{Key: "clubId", Value: 1}, {Key: "userId", Value: 1}},
					Options: options.Index().SetUnique(true).SetName("club_user_unique"),
				},
				// Every authenticated request loads the caller's memberships.
				{Keys: bson.D{{Key: "userId", Value: 1}}, Options: options.Index().SetName("by_user")},
			},
		},

		{
			name: CollectionPlayers,
			validator: bson.M{"$jsonSchema": bson.M{
				"bsonType": "object",
				"required": []string{"_id", "clubId", "fullName", "normalizedName", "createdAt", "updatedAt"},
				"properties": bson.M{
					"_id":            stringField(),
					"clubId":         stringField(),
					"fullName":       bson.M{"bsonType": "string", "minLength": 1},
					"normalizedName": bson.M{"bsonType": "string", "minLength": 1},
					"club":           stringField(),
					"country":        stringField(),
					"mergedInto":     stringField(),
					"aliases":        bson.M{"bsonType": "array", "items": stringField()},
					"createdAt":      dateField(),
					"updatedAt":      dateField(),
				},
			}},
			indexes: []mongo.IndexModel{
				// The registry's uniqueness rule: one canonical spelling of a
				// name per club. This is what stops two devices registering the
				// same person twice.
				{
					Keys:    bson.D{{Key: "clubId", Value: 1}, {Key: "normalizedName", Value: 1}},
					Options: options.Index().SetUnique(true).SetName("club_normalized_name_unique"),
				},
				// Alias lookup resolves a typed name to a canonical player.
				{
					Keys:    bson.D{{Key: "clubId", Value: 1}, {Key: "aliases", Value: 1}},
					Options: options.Index().SetName("club_aliases"),
				},
				{
					Keys:    bson.D{{Key: "clubId", Value: 1}, {Key: "updatedAt", Value: -1}},
					Options: options.Index().SetName("club_updated"),
				},
			},
		},

		{
			name: CollectionTournaments,
			validator: bson.M{"$jsonSchema": bson.M{
				"bsonType": "object",
				"required": []string{"_id", "clubId", "name", "createdAt", "updatedAt"},
				"properties": bson.M{
					"_id":       stringField(),
					"clubId":    stringField(),
					"name":      bson.M{"bsonType": "string", "minLength": 1},
					"division":  stringField(),
					"venue":     stringField(),
					"startsAt":  dateField(),
					"endsAt":    dateField(),
					"createdAt": dateField(),
					"updatedAt": dateField(),
				},
			}},
			indexes: []mongo.IndexModel{
				{
					Keys:    bson.D{{Key: "clubId", Value: 1}, {Key: "updatedAt", Value: -1}},
					Options: options.Index().SetName("club_updated"),
				},
			},
		},

		{
			name: CollectionMatches,
			validator: bson.M{"$jsonSchema": bson.M{
				"bsonType": "object",
				"required": []string{
					"_id", "clubId", "createdBy", "setup", "events",
					"projection", "version", "createdAt", "updatedAt",
				},
				"properties": bson.M{
					"_id":       stringField(),
					"clubId":    stringField(),
					"createdBy": stringField(),
					"version":   intField(),
					"archived":  bson.M{"bsonType": "bool"},
					"createdAt": dateField(),
					"updatedAt": dateField(),
					"setup": bson.M{
						"bsonType": "object",
						"required": []string{
							"matchId", "bestOf", "playerA", "playerB",
							"firstServer", "firstServiceBox", "mode", "createdAt",
						},
						"properties": bson.M{
							"matchId": stringField(),
							"bestOf":  bson.M{"bsonType": []string{"int", "long"}, "enum": []any{3, 5}},
							"mode": bson.M{
								"bsonType": "string",
								"enum":     []string{"regular", "elite", "training"},
							},
							"firstServer":     bson.M{"bsonType": "string", "enum": []string{"A", "B"}},
							"firstServiceBox": bson.M{"bsonType": "string", "enum": []string{"L", "R"}},
							"tournamentId":    stringField(),
						},
					},
					"events": bson.M{
						"bsonType": "array",
						"items": bson.M{
							"bsonType": "object",
							"required": []string{"id", "kind", "occurredAt", "receivedAt", "version"},
							"properties": bson.M{
								"id": stringField(),
								"kind": bson.M{
									"bsonType": "string",
									"enum":     []string{"rally", "appeal", "conduct", "void", "restore"},
								},
								"actorId":        stringField(),
								"clientId":       stringField(),
								"clientSequence": intField(),
								"occurredAt":     dateField(),
								"receivedAt":     dateField(),
								"version":        intField(),
							},
						},
					},
					"projection": bson.M{
						"bsonType": "object",
						"required": []string{"status", "score"},
						"properties": bson.M{
							"status": bson.M{
								"bsonType": "string",
								"enum":     []string{"inProgress", "completed", "archived"},
							},
							"winnerId":    stringField(),
							"completedAt": dateField(),
						},
					},
				},
			}},
			indexes: []mongo.IndexModel{
				// Required by the spec: the club match list, newest first.
				{
					Keys:    bson.D{{Key: "clubId", Value: 1}, {Key: "updatedAt", Value: -1}},
					Options: options.Index().SetName("club_updated"),
				},
				// Status filters and the completed-match reports.
				{
					Keys: bson.D{
						{Key: "clubId", Value: 1},
						{Key: "projection.status", Value: 1},
						{Key: "projection.completedAt", Value: -1},
					},
					Options: options.Index().SetName("club_status_completed"),
				},
				// Tournament pages.
				{
					Keys: bson.D{
						{Key: "clubId", Value: 1},
						{Key: "setup.tournamentId", Value: 1},
						{Key: "updatedAt", Value: -1},
					},
					Options: options.Index().SetName("club_tournament_updated"),
				},
				// Status-filtered listing keyed on the pagination sort, so the
				// common list query is covered end to end.
				{
					Keys: bson.D{
						{Key: "clubId", Value: 1},
						{Key: "projection.status", Value: 1},
						{Key: "updatedAt", Value: -1},
					},
					Options: options.Index().SetName("club_status_updated"),
				},
				// "Matches this player appeared in" hits one of these two.
				{
					Keys: bson.D{
						{Key: "clubId", Value: 1},
						{Key: "setup.playerA.id", Value: 1},
						{Key: "updatedAt", Value: -1},
					},
					Options: options.Index().SetName("club_playerA_updated"),
				},
				{
					Keys: bson.D{
						{Key: "clubId", Value: 1},
						{Key: "setup.playerB.id", Value: 1},
						{Key: "updatedAt", Value: -1},
					},
					Options: options.Index().SetName("club_playerB_updated"),
				},
			},
		},
	}
}
