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

// --- memberships ----------------------------------------------------------

type MembershipRepo struct {
	col *mongo.Collection
}

// ListByUser loads every club the caller belongs to. This runs once per
// authenticated request and is served by the by_user index.
func (r *MembershipRepo) ListByUser(ctx context.Context, userID string) ([]domain.Membership, error) {
	cur, err := r.col.Find(ctx, bson.M{"userId": userID})
	if err != nil {
		return nil, fmt.Errorf("find memberships: %w", err)
	}
	defer cur.Close(ctx)

	var memberships []domain.Membership
	if err := cur.All(ctx, &memberships); err != nil {
		return nil, fmt.Errorf("decode memberships: %w", err)
	}
	if memberships == nil {
		memberships = []domain.Membership{}
	}
	return memberships, nil
}

func (r *MembershipRepo) ListByClub(ctx context.Context, clubID string) ([]domain.Membership, error) {
	cur, err := r.col.Find(ctx, bson.M{"clubId": clubID})
	if err != nil {
		return nil, fmt.Errorf("find club members: %w", err)
	}
	defer cur.Close(ctx)

	var memberships []domain.Membership
	if err := cur.All(ctx, &memberships); err != nil {
		return nil, fmt.Errorf("decode club members: %w", err)
	}
	if memberships == nil {
		memberships = []domain.Membership{}
	}
	return memberships, nil
}

// Upsert creates or re-roles a membership. The unique (clubId, userId) index
// makes the identity of a membership the pair, not the generated id.
func (r *MembershipRepo) Upsert(ctx context.Context, membership domain.Membership) error {
	_, err := r.col.UpdateOne(ctx,
		bson.M{"clubId": membership.ClubID, "userId": membership.UserID},
		bson.M{
			"$set": bson.M{
				"role":      membership.Role,
				"updatedAt": membership.UpdatedAt,
			},
			"$setOnInsert": bson.M{
				"_id":       membership.ID,
				"clubId":    membership.ClubID,
				"userId":    membership.UserID,
				"createdAt": membership.CreatedAt,
			},
		},
		mongoUpsert(),
	)
	if err != nil {
		return fmt.Errorf("upsert membership: %w", err)
	}
	return nil
}

// --- clubs ----------------------------------------------------------------

type ClubRepo struct {
	col *mongo.Collection
}

func (r *ClubRepo) Get(ctx context.Context, clubID string) (domain.Club, error) {
	var club domain.Club
	err := r.col.FindOne(ctx, bson.M{"_id": clubID}).Decode(&club)
	if errors.Is(err, mongo.ErrNoDocuments) {
		return domain.Club{}, ErrNotFound
	}
	if err != nil {
		return domain.Club{}, fmt.Errorf("find club: %w", err)
	}
	return club, nil
}

func (r *ClubRepo) Create(ctx context.Context, club domain.Club) error {
	if _, err := r.col.InsertOne(ctx, club); err != nil {
		if mongo.IsDuplicateKeyError(err) {
			return ErrDuplicate
		}
		return fmt.Errorf("insert club: %w", err)
	}
	return nil
}

// --- tournaments ----------------------------------------------------------

type TournamentRepo struct {
	col *mongo.Collection
}

func (r *TournamentRepo) Create(ctx context.Context, tournament domain.Tournament) error {
	if _, err := r.col.InsertOne(ctx, tournament); err != nil {
		if mongo.IsDuplicateKeyError(err) {
			return ErrDuplicate
		}
		return fmt.Errorf("insert tournament: %w", err)
	}
	return nil
}

func (r *TournamentRepo) Get(ctx context.Context, clubID, id string) (domain.Tournament, error) {
	var tournament domain.Tournament
	err := r.col.FindOne(ctx, bson.M{"_id": id, "clubId": clubID}).Decode(&tournament)
	if errors.Is(err, mongo.ErrNoDocuments) {
		return domain.Tournament{}, ErrNotFound
	}
	if err != nil {
		return domain.Tournament{}, fmt.Errorf("find tournament: %w", err)
	}
	return tournament, nil
}

func (r *TournamentRepo) List(
	ctx context.Context,
	clubID string,
	cursor *Cursor,
	limit int,
) (Page[domain.Tournament], error) {
	return findPage(ctx, r.col, bson.M{"clubId": clubID}, cursor, limit,
		func(t domain.Tournament) time.Time { return t.UpdatedAt },
		func(t domain.Tournament) string { return t.ID },
	)
}

func (r *TournamentRepo) Update(
	ctx context.Context,
	clubID, id string,
	set bson.M,
	now time.Time,
) (domain.Tournament, error) {
	set["updatedAt"] = now

	result, err := r.col.UpdateOne(ctx,
		bson.M{"_id": id, "clubId": clubID},
		bson.M{"$set": set},
	)
	if err != nil {
		return domain.Tournament{}, fmt.Errorf("update tournament: %w", err)
	}
	if result.MatchedCount == 0 {
		return domain.Tournament{}, ErrNotFound
	}
	return r.Get(ctx, clubID, id)
}
