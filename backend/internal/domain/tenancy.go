package domain

import (
	"strings"
	"time"
)

// Role is a member's authority inside one club. Roles are stored on the
// membership, never taken from a request body or a self-asserted token claim
// the issuer did not sign.
type Role string

const (
	RoleAdmin   Role = "admin"
	RoleReferee Role = "referee"
	RoleViewer  Role = "viewer"
)

func (r Role) Valid() bool {
	switch r {
	case RoleAdmin, RoleReferee, RoleViewer:
		return true
	}
	return false
}

// CanWrite reports whether the role may create or change records. Viewers are
// read-only; referees and admins write.
func (r Role) CanWrite() bool { return r == RoleAdmin || r == RoleReferee }

// CanAdminister reports whether the role may manage club members, merge
// players, or act on a match it did not create.
func (r Role) CanAdminister() bool { return r == RoleAdmin }

// Club is a tenant. Every tenant-owned document carries its clubId.
type Club struct {
	ID        string    `json:"id" bson:"_id"`
	Name      string    `json:"name" bson:"name"`
	CreatedAt time.Time `json:"createdAt" bson:"createdAt"`
	UpdatedAt time.Time `json:"updatedAt" bson:"updatedAt"`
}

// Membership binds an authenticated user to a club with a role.
type Membership struct {
	ID        string    `json:"id" bson:"_id"`
	ClubID    string    `json:"clubId" bson:"clubId"`
	UserID    string    `json:"userId" bson:"userId"`
	Role      Role      `json:"role" bson:"role"`
	CreatedAt time.Time `json:"createdAt" bson:"createdAt"`
	UpdatedAt time.Time `json:"updatedAt" bson:"updatedAt"`
}

// NormaliseName collapses the spelling differences that would otherwise split
// one person into several profiles — case, padding, and repeated inner spaces.
//
// Port of Dart `normaliseName` (frontend/lib/domain/player.dart). strings.Fields
// splits on runs of Unicode whitespace and drops leading and trailing runs,
// which is what the Dart trim-plus-`\s+`-collapse does.
func NormaliseName(name string) string {
	return strings.Join(strings.Fields(strings.ToLower(name)), " ")
}

// Player is the club's canonical record of a person.
//
// A PlayerRef inside a match is a record of what was typed at the time; this is
// who the club says that was. Aliases carry the indirection: merging two
// duplicates re-points aliases and rewrites no stored match, so a merge can
// never corrupt a scorecard.
type Player struct {
	ID     string `json:"id" bson:"_id"`
	ClubID string `json:"clubId" bson:"clubId"`

	FullName string `json:"fullName" bson:"fullName"`

	// NormalizedName is the unique key within a club. The unique index on
	// (clubId, normalizedName) is what stops two devices creating the same
	// person twice.
	NormalizedName string `json:"normalizedName" bson:"normalizedName"`

	Club    string `json:"club,omitempty" bson:"club,omitempty"`
	Country string `json:"country,omitempty" bson:"country,omitempty"`

	// Aliases are the normalised spellings that resolve to this player,
	// including every name folded in by a merge.
	Aliases []string `json:"aliases" bson:"aliases"`

	// MergedInto is set on a player that has been folded into another. The
	// record is kept rather than deleted so historic ids still resolve.
	MergedInto string `json:"mergedInto,omitempty" bson:"mergedInto,omitempty"`

	CreatedAt time.Time `json:"createdAt" bson:"createdAt"`
	UpdatedAt time.Time `json:"updatedAt" bson:"updatedAt"`
}

// Tournament groups matches for reporting.
type Tournament struct {
	ID     string `json:"id" bson:"_id"`
	ClubID string `json:"clubId" bson:"clubId"`

	Name      string     `json:"name" bson:"name"`
	Division  string     `json:"division,omitempty" bson:"division,omitempty"`
	Venue     string     `json:"venue,omitempty" bson:"venue,omitempty"`
	StartsAt  *time.Time `json:"startsAt,omitempty" bson:"startsAt,omitempty"`
	EndsAt    *time.Time `json:"endsAt,omitempty" bson:"endsAt,omitempty"`
	CreatedAt time.Time  `json:"createdAt" bson:"createdAt"`
	UpdatedAt time.Time  `json:"updatedAt" bson:"updatedAt"`
}
