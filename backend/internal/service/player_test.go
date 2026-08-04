package service

import (
	"context"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/Aakashwije/squashsheet/backend/internal/auth"
	"github.com/Aakashwije/squashsheet/backend/internal/domain"
)

func newPlayerService() (*PlayerService, *fakePlayerStore) {
	store := newFakePlayerStore()
	tick := 0
	return &PlayerService{
		players: store,
		limits:  Limits{MaxPageSize: 100, DefaultPageSize: 25},
		now:     func() time.Time { tick++; return testStart.Add(time.Duration(tick) * time.Second) },
		newID:   uuid.NewString,
	}, store
}

func TestRegisteringTheSameNameTwiceReturnsOnePlayer(t *testing.T) {
	service, _ := newPlayerService()
	referee := refereeOf(clubHome)
	ctx := context.Background()

	first, created, err := service.Create(ctx, referee, clubHome, CreatePlayerInput{FullName: "Ali Farag"})
	if err != nil || !created {
		t.Fatalf("first create: %v (created=%v)", err, created)
	}

	// The spellings the device's normaliser folds together: case, padding, and
	// repeated inner spaces.
	for _, spelling := range []string{"ali farag", "  Ali Farag  ", "Ali  Farag"} {
		again, created, err := service.Create(ctx, referee, clubHome, CreatePlayerInput{FullName: spelling})
		if err != nil {
			t.Fatalf("%q: %v", spelling, err)
		}
		if created {
			t.Errorf("%q created a second player", spelling)
		}
		if again.ID != first.ID {
			t.Errorf("%q resolved to %s, want %s", spelling, again.ID, first.ID)
		}
	}
}

func TestRegisteringFillsInDetailsTheRegistryWasMissing(t *testing.T) {
	service, _ := newPlayerService()
	referee := refereeOf(clubHome)
	ctx := context.Background()

	first, _, err := service.Create(ctx, referee, clubHome, CreatePlayerInput{FullName: "Nour El Sherbini"})
	if err != nil {
		t.Fatal(err)
	}
	if first.Country != "" {
		t.Fatal("precondition: no country yet")
	}

	filled, _, err := service.Create(ctx, referee, clubHome, CreatePlayerInput{
		FullName: "Nour El Sherbini",
		Country:  "EGY",
	})
	if err != nil {
		t.Fatal(err)
	}
	if filled.Country != "EGY" {
		t.Errorf("country is %q, want EGY", filled.Country)
	}
	if filled.ID != first.ID {
		t.Error("filling in a detail must not create a new player")
	}
}

func TestRenamingKeepsTheOldSpellingResolving(t *testing.T) {
	service, _ := newPlayerService()
	referee := refereeOf(clubHome)
	ctx := context.Background()

	player, _, err := service.Create(ctx, referee, clubHome, CreatePlayerInput{FullName: "Mohamed Elshorbagy"})
	if err != nil {
		t.Fatal(err)
	}

	newName := "Mohamed ElShorbagy"
	renamed, err := service.Patch(ctx, referee, clubHome, player.ID, PatchPlayerInput{FullName: &newName})
	if err != nil {
		t.Fatal(err)
	}
	if renamed.FullName != newName {
		t.Errorf("name is %q, want %q", renamed.FullName, newName)
	}

	// A match recorded under the old spelling must still find them.
	resolved, _, err := service.Create(ctx, referee, clubHome, CreatePlayerInput{FullName: "Mohamed Elshorbagy"})
	if err != nil {
		t.Fatal(err)
	}
	if resolved.ID != player.ID {
		t.Fatal("the previous spelling stopped resolving after a rename")
	}
}

func TestMergeRepointsAliasesAndIsAdminOnly(t *testing.T) {
	service, store := newPlayerService()
	ctx := context.Background()
	referee := refereeOf(clubHome)
	admin := identity("admin-1", clubHome, domain.RoleAdmin)

	duplicate, _, err := service.Create(ctx, referee, clubHome, CreatePlayerInput{
		FullName: "M. Elshorbagy", Country: "EGY",
	})
	if err != nil {
		t.Fatal(err)
	}
	survivor, _, err := service.Create(ctx, referee, clubHome, CreatePlayerInput{FullName: "Mohamed Elshorbagy"})
	if err != nil {
		t.Fatal(err)
	}

	if _, err := service.Merge(ctx, referee, clubHome, duplicate.ID, survivor.ID); err == nil {
		t.Fatal("a referee must not merge players")
	}

	merged, err := service.Merge(ctx, admin, clubHome, duplicate.ID, survivor.ID)
	if err != nil {
		t.Fatal(err)
	}

	// The duplicate's spelling now resolves to the survivor.
	resolved, _, err := service.Create(ctx, referee, clubHome, CreatePlayerInput{FullName: "M. Elshorbagy"})
	if err != nil {
		t.Fatal(err)
	}
	if resolved.ID != survivor.ID {
		t.Errorf("the merged spelling resolves to %s, want %s", resolved.ID, survivor.ID)
	}

	// The survivor picked up the detail it was missing.
	if merged.Country != "EGY" {
		t.Errorf("survivor country is %q, want EGY", merged.Country)
	}

	// The retired record is kept, not deleted, so ids already written into
	// stored matches still resolve.
	retired, err := store.Get(ctx, clubHome, duplicate.ID)
	if err != nil {
		t.Fatalf("the merged-away player was deleted: %v", err)
	}
	if retired.MergedInto != survivor.ID {
		t.Errorf("mergedInto is %q, want %s", retired.MergedInto, survivor.ID)
	}
}

func TestMergeRejectsSelfMerge(t *testing.T) {
	service, _ := newPlayerService()
	ctx := context.Background()
	admin := identity("admin-1", clubHome, domain.RoleAdmin)

	player, _, err := service.Create(ctx, refereeOf(clubHome), clubHome, CreatePlayerInput{FullName: "Ali Farag"})
	if err != nil {
		t.Fatal(err)
	}

	if _, err := service.Merge(ctx, admin, clubHome, player.ID, player.ID); err == nil {
		t.Fatal("merging a player into themselves must be rejected")
	}
}

func TestPlayersAreScopedToTheirClub(t *testing.T) {
	service, _ := newPlayerService()
	ctx := context.Background()

	homePlayer, _, err := service.Create(ctx, refereeOf(clubHome), clubHome, CreatePlayerInput{FullName: "Ali Farag"})
	if err != nil {
		t.Fatal(err)
	}

	outsider := refereeOf(clubRival)
	if _, err := service.Get(ctx, outsider, clubRival, homePlayer.ID); err == nil {
		t.Fatal("a player must not be readable from another club")
	}

	// The same name in a different club is a different person.
	rivalPlayer, created, err := service.Create(ctx, outsider, clubRival, CreatePlayerInput{FullName: "Ali Farag"})
	if err != nil {
		t.Fatal(err)
	}
	if !created {
		t.Fatal("the same name in another club should be a new player")
	}
	if rivalPlayer.ID == homePlayer.ID {
		t.Fatal("two clubs shared one player record")
	}
}

func TestRenamingOntoAnExistingNameIsAConflict(t *testing.T) {
	service, _ := newPlayerService()
	ctx := context.Background()
	referee := refereeOf(clubHome)

	first, _, err := service.Create(ctx, referee, clubHome, CreatePlayerInput{FullName: "Ali Farag"})
	if err != nil {
		t.Fatal(err)
	}
	if _, _, err := service.Create(ctx, referee, clubHome, CreatePlayerInput{FullName: "Diego Elias"}); err != nil {
		t.Fatal(err)
	}

	taken := "Diego Elias"
	_, err = service.Patch(ctx, referee, clubHome, first.ID, PatchPlayerInput{FullName: &taken})
	appErr, ok := domain.AsError(err)
	if !ok || appErr.Code != domain.CodeConflict {
		t.Fatalf("want a conflict, got %v", err)
	}
}

func TestSearchIsScopedAndPrefixed(t *testing.T) {
	service, _ := newPlayerService()
	ctx := context.Background()
	referee := refereeOf(clubHome)

	for _, name := range []string{"Ali Farag", "Alison Waters", "Diego Elias"} {
		if _, _, err := service.Create(ctx, referee, clubHome, CreatePlayerInput{FullName: name}); err != nil {
			t.Fatal(err)
		}
	}

	page, err := service.List(ctx, referee, clubHome, ListPlayersInput{Search: "ali"})
	if err != nil {
		t.Fatal(err)
	}
	if len(page.Items) != 2 {
		t.Fatalf("want 2 matches for %q, got %d", "ali", len(page.Items))
	}
}

func TestIdentityMeResolvesClubNames(t *testing.T) {
	service := &IdentityService{
		members: &fakeMembershipStore{},
		clubs: &fakeClubStore{clubs: map[string]domain.Club{
			clubHome: {ID: clubHome, Name: "Alexandria SC"},
		}},
	}

	me, err := service.Me(context.Background(), auth.Identity{
		UserID:       "u1",
		Email:        "referee@example.test",
		ActiveClubID: clubHome,
		Memberships: []domain.Membership{
			{ClubID: clubHome, UserID: "u1", Role: domain.RoleAdmin},
			// A membership pointing at a club that no longer exists still
			// describes the caller's access.
			{ClubID: clubRival, UserID: "u1", Role: domain.RoleViewer},
		},
	})
	if err != nil {
		t.Fatal(err)
	}

	if len(me.Clubs) != 2 {
		t.Fatalf("want 2 clubs, got %d", len(me.Clubs))
	}
	if me.Clubs[0].Name != "Alexandria SC" || me.Clubs[0].Role != domain.RoleAdmin {
		t.Errorf("unexpected first club: %+v", me.Clubs[0])
	}
	if me.Clubs[1].Name != "" || me.Clubs[1].Role != domain.RoleViewer {
		t.Errorf("unexpected second club: %+v", me.Clubs[1])
	}
}
