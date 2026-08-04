package scoring

// Interference decisions (WSF Rule 8) and the three-referee panel used in elite
// finals. Port of frontend/lib/domain/referee.dart.
//
// Pure logic: the scoring impact of a decision lives in project.go, and this
// file knows nothing about how the score is kept.

// PanelRoles are the officials on an elite finals panel, in submission order.
var PanelRoles = []string{
	"Central Referee",
	"Side Referee 1",
	"Side Referee 2",
}

// ResolvePanelDecision resolves a three-referee panel. Any decision chosen by a
// majority is final; when all three referees choose differently the appeal is
// resolved as a yes let and the rally is replayed, because a replayed rally
// takes nothing away from either player.
//
// The Dart original asserts the vote count; Go returns ok=false instead so a
// malformed ballot arriving over the wire is rejected rather than panicking.
func ResolvePanelDecision(votes []Decision) (Decision, bool) {
	if len(votes) != len(PanelRoles) {
		return "", false
	}
	for _, vote := range votes {
		if !vote.Valid() {
			return "", false
		}
	}
	for _, candidate := range Decisions {
		count := 0
		for _, vote := range votes {
			if vote == candidate {
				count++
			}
		}
		if count > len(PanelRoles)/2 {
			return candidate, true
		}
	}
	return DecisionYesLet, true
}

// DecisionPointTo returns who the decision awards the point to, for an appeal
// raised by `by` — nil for a yes let, where the rally is replayed instead.
func DecisionPointTo(by Side, decision Decision) *Side {
	switch decision {
	case DecisionStroke:
		side := by
		return &side
	case DecisionNoLet:
		side := by.Other()
		return &side
	default: // DecisionYesLet
		return nil
	}
}

// DecisionExplanation is the short referee-facing rationale for each decision,
// per WSF Rule 8. Shown in training mode after a decision, never during live
// elite scoring. The strings are byte-identical to the Dart originals so the
// two clients cannot drift.
func DecisionExplanation(decision Decision) string {
	switch decision {
	case DecisionNoLet:
		return "There was no interference or it was minimal, or the striker did not " +
			"make every effort to get to and play the ball, or could not have " +
			"made a good return."
	case DecisionYesLet:
		return "Interference occurred, the opponent made every effort to avoid it, " +
			"and the striker could have made a good return. The rally is " +
			"replayed."
	case DecisionStroke:
		return "The opponent prevented the swing, the access, or a direct shot to " +
			"the front wall, or did not make every effort to avoid the " +
			"interference — or the striker would have made a winning return."
	}
	return ""
}
