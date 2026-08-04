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

// ErrNotFound is returned when a document does not exist, or exists in another
// club. The two are deliberately indistinguishable to the caller: telling a
// stranger that a match id is real is itself a leak.
var ErrNotFound = errors.New("not found")

type MatchRepo struct {
	col *mongo.Collection
}

// MatchFilter narrows a club's match list.
type MatchFilter struct {
	TournamentID string
	PlayerID     string
	Status       domain.MatchStatus
	From         *time.Time
	To           *time.Time
}

func (f MatchFilter) toBSON(clubID string) bson.M {
	filter := bson.M{"clubId": clubID}

	if f.TournamentID != "" {
		filter["setup.tournamentId"] = f.TournamentID
	}
	if f.Status != "" {
		filter["projection.status"] = f.Status
	}
	if f.PlayerID != "" {
		// A player is either side of the match; the two per-side indexes cover
		// each branch of this $or.
		filter["$or"] = []bson.M{
			{"setup.playerA.id": f.PlayerID},
			{"setup.playerB.id": f.PlayerID},
		}
	}
	if f.From != nil || f.To != nil {
		window := bson.M{}
		if f.From != nil {
			window["$gte"] = *f.From
		}
		if f.To != nil {
			window["$lte"] = *f.To
		}
		filter["setup.createdAt"] = window
	}
	return filter
}

func (r *MatchRepo) Create(ctx context.Context, match domain.Match) error {
	if _, err := r.col.InsertOne(ctx, match); err != nil {
		if mongo.IsDuplicateKeyError(err) {
			return fmt.Errorf("match %s already exists: %w", match.ID, err)
		}
		return fmt.Errorf("insert match: %w", err)
	}
	return nil
}

// Get loads one match, scoped to its club.
func (r *MatchRepo) Get(ctx context.Context, clubID, matchID string) (domain.Match, error) {
	var match domain.Match
	err := r.col.FindOne(ctx, bson.M{"_id": matchID, "clubId": clubID}).Decode(&match)
	if errors.Is(err, mongo.ErrNoDocuments) {
		return domain.Match{}, ErrNotFound
	}
	if err != nil {
		return domain.Match{}, fmt.Errorf("find match: %w", err)
	}
	return match, nil
}

// List returns a page of matches, newest activity first.
func (r *MatchRepo) List(
	ctx context.Context,
	clubID string,
	filter MatchFilter,
	cursor *Cursor,
	limit int,
) (Page[domain.Match], error) {
	return findPage(ctx, r.col, filter.toBSON(clubID), cursor, limit,
		func(m domain.Match) time.Time { return m.UpdatedAt },
		func(m domain.Match) string { return m.ID },
	)
}

// AppendEvents atomically appends events and stores the re-derived projection,
// but only if the document is still at expectedVersion.
//
// This is the concurrency control for sync. Two devices scoring the same match
// cannot both win: the second update matches no document and the caller turns
// that into a 409 rather than interleaving two scoring sequences.
//
// Reported false means the version moved under us; err is reserved for real
// failures.
func (r *MatchRepo) AppendEvents(
	ctx context.Context,
	clubID, matchID string,
	expectedVersion int64,
	events []domain.Event,
	projection domain.Projection,
	newVersion int64,
	now time.Time,
) (bool, error) {
	result, err := r.col.UpdateOne(ctx,
		bson.M{"_id": matchID, "clubId": clubID, "version": expectedVersion},
		bson.M{
			"$push": bson.M{"events": bson.M{"$each": events}},
			"$set": bson.M{
				"version":    newVersion,
				"projection": projection,
				"updatedAt":  now,
			},
		},
	)
	if err != nil {
		return false, fmt.Errorf("append events: %w", err)
	}
	return result.MatchedCount > 0, nil
}

// SetArchived marks a match archived. There is no delete: an official match
// record is never removed through the public API, so archiving is the only
// retirement path.
func (r *MatchRepo) SetArchived(
	ctx context.Context,
	clubID, matchID string,
	expectedVersion int64,
	projection domain.Projection,
	now time.Time,
) (bool, error) {
	result, err := r.col.UpdateOne(ctx,
		bson.M{"_id": matchID, "clubId": clubID, "version": expectedVersion},
		bson.M{"$set": bson.M{
			"archived":   true,
			"projection": projection,
			"updatedAt":  now,
		}},
	)
	if err != nil {
		return false, fmt.Errorf("archive match: %w", err)
	}
	return result.MatchedCount > 0, nil
}

// Statistics is the club-scoped aggregate served by GET /statistics.
type Statistics struct {
	Matches    MatchCounts    `json:"matches"`
	Games      GameCounts     `json:"games"`
	Rallies    RallyCounts    `json:"rallies"`
	Durations  DurationCounts `json:"durations"`
	Appeals    DecisionCounts `json:"appeals"`
	Conduct    PenaltyCounts  `json:"conduct"`
	AuditVoids int            `json:"auditVoids"`
}

type MatchCounts struct {
	Total      int `json:"total"`
	Completed  int `json:"completed"`
	InProgress int `json:"inProgress"`
	Archived   int `json:"archived"`
}

type GameCounts struct {
	Completed int `json:"completed"`
	TieBreaks int `json:"tieBreaks"`
}

type RallyCounts struct {
	Points          int     `json:"points"`
	Entries         int     `json:"entries"`
	AveragePerMatch float64 `json:"averagePerMatch"`
	LongestMatch    int     `json:"longestMatch"`
}

type DurationCounts struct {
	AverageMinutes float64 `json:"averageMinutes"`
	LongestMinutes float64 `json:"longestMinutes"`
}

type DecisionCounts struct {
	Total  int            `json:"total"`
	ByType map[string]int `json:"byType"`
}

type PenaltyCounts struct {
	Total  int            `json:"total"`
	ByType map[string]int `json:"byType"`
}

// statsAggregate is the raw shape returned by the pipeline.
type statsAggregate struct {
	Total          int     `bson:"total"`
	Completed      int     `bson:"completed"`
	InProgress     int     `bson:"inProgress"`
	Archived       int     `bson:"archived"`
	CompletedGames int     `bson:"completedGames"`
	TieBreakGames  int     `bson:"tieBreakGames"`
	Points         int     `bson:"points"`
	Entries        int     `bson:"entries"`
	LongestMatch   int     `bson:"longestMatch"`
	Appeals        int     `bson:"appeals"`
	Conduct        int     `bson:"conduct"`
	VoidedEvents   int     `bson:"voidedEvents"`
	AvgDuration    float64 `bson:"avgDuration"`
	MaxDuration    float64 `bson:"maxDuration"`
}

// Statistics aggregates a club's matches.
//
// Everything summed here was denormalised onto projection.stats when the match
// was written, so this is an indexed $match followed by one $group — no event
// logs are replayed and no second analytics store is involved.
func (r *MatchRepo) Statistics(
	ctx context.Context,
	clubID string,
	filter MatchFilter,
) (Statistics, error) {
	match := filter.toBSON(clubID)

	pipeline := mongo.Pipeline{
		{{Key: "$match", Value: match}},
		{{Key: "$group", Value: bson.M{
			"_id":   nil,
			"total": bson.M{"$sum": 1},
			"completed": bson.M{"$sum": bson.M{
				"$cond": []any{bson.M{"$eq": []any{"$projection.status", domain.StatusCompleted}}, 1, 0},
			}},
			"inProgress": bson.M{"$sum": bson.M{
				"$cond": []any{bson.M{"$eq": []any{"$projection.status", domain.StatusInProgress}}, 1, 0},
			}},
			"archived": bson.M{"$sum": bson.M{
				"$cond": []any{bson.M{"$eq": []any{"$projection.status", domain.StatusArchived}}, 1, 0},
			}},
			"completedGames": bson.M{"$sum": "$projection.stats.completedGames"},
			"tieBreakGames":  bson.M{"$sum": "$projection.stats.tieBreakGames"},
			"points":         bson.M{"$sum": "$projection.stats.pointCount"},
			"entries":        bson.M{"$sum": "$projection.stats.entryCount"},
			"longestMatch":   bson.M{"$max": "$projection.stats.pointCount"},
			"appeals":        bson.M{"$sum": "$projection.stats.appeals"},
			"conduct":        bson.M{"$sum": "$projection.stats.conduct"},
			"voidedEvents":   bson.M{"$sum": "$projection.stats.voidedEvents"},
			// Only completed matches have a meaningful duration; an unfinished
			// match would drag the average towards zero.
			"avgDuration": bson.M{"$avg": bson.M{
				"$cond": []any{
					bson.M{"$gt": []any{"$projection.stats.durationSeconds", 0}},
					"$projection.stats.durationSeconds",
					nil,
				},
			}},
			"maxDuration": bson.M{"$max": "$projection.stats.durationSeconds"},
		}}},
	}

	cur, err := r.col.Aggregate(ctx, pipeline)
	if err != nil {
		return Statistics{}, fmt.Errorf("aggregate statistics: %w", err)
	}
	defer cur.Close(ctx)

	var rows []statsAggregate
	if err := cur.All(ctx, &rows); err != nil {
		return Statistics{}, fmt.Errorf("decode statistics: %w", err)
	}

	stats := Statistics{
		Appeals: DecisionCounts{ByType: map[string]int{}},
		Conduct: PenaltyCounts{ByType: map[string]int{}},
	}
	if len(rows) == 0 {
		// A club with no matches is not an error; it has zero of everything.
		return stats, nil
	}

	row := rows[0]
	stats.Matches = MatchCounts{
		Total:      row.Total,
		Completed:  row.Completed,
		InProgress: row.InProgress,
		Archived:   row.Archived,
	}
	stats.Games = GameCounts{Completed: row.CompletedGames, TieBreaks: row.TieBreakGames}
	stats.Rallies = RallyCounts{
		Points:       row.Points,
		Entries:      row.Entries,
		LongestMatch: row.LongestMatch,
	}
	if row.Total > 0 {
		stats.Rallies.AveragePerMatch = float64(row.Points) / float64(row.Total)
	}
	stats.Durations = DurationCounts{
		AverageMinutes: row.AvgDuration / 60,
		LongestMinutes: row.MaxDuration / 60,
	}
	stats.Appeals.Total = row.Appeals
	stats.Conduct.Total = row.Conduct
	stats.AuditVoids = row.VoidedEvents

	byType, err := r.breakdown(ctx, match)
	if err != nil {
		return Statistics{}, err
	}
	stats.Appeals.ByType = byType.appeals
	stats.Conduct.ByType = byType.conduct
	return stats, nil
}

type breakdownResult struct {
	appeals map[string]int
	conduct map[string]int
}

// breakdown counts appeals by decision and conduct by penalty.
//
// These live in sub-documents keyed by decision, so they need $objectToArray
// to sum rather than a plain $sum; keeping them in a second pipeline leaves the
// main aggregation a simple covered $group.
func (r *MatchRepo) breakdown(ctx context.Context, match bson.M) (breakdownResult, error) {
	out := breakdownResult{appeals: map[string]int{}, conduct: map[string]int{}}

	for _, spec := range []struct {
		field string
		into  map[string]int
	}{
		{"$projection.stats.appealsByDecision", out.appeals},
		{"$projection.stats.conductByPenalty", out.conduct},
	} {
		pipeline := mongo.Pipeline{
			{{Key: "$match", Value: match}},
			{{Key: "$project", Value: bson.M{
				"pairs": bson.M{"$objectToArray": bson.M{"$ifNull": []any{spec.field, bson.M{}}}},
			}}},
			{{Key: "$unwind", Value: "$pairs"}},
			{{Key: "$group", Value: bson.M{
				"_id":   "$pairs.k",
				"count": bson.M{"$sum": "$pairs.v"},
			}}},
		}

		cur, err := r.col.Aggregate(ctx, pipeline)
		if err != nil {
			return breakdownResult{}, fmt.Errorf("aggregate breakdown: %w", err)
		}

		var rows []struct {
			Key   string `bson:"_id"`
			Count int    `bson:"count"`
		}
		if err := cur.All(ctx, &rows); err != nil {
			cur.Close(ctx)
			return breakdownResult{}, fmt.Errorf("decode breakdown: %w", err)
		}
		cur.Close(ctx)

		for _, row := range rows {
			spec.into[row.Key] = row.Count
		}
	}
	return out, nil
}
