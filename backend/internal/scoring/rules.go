package scoring

// WSF point-a-rally (PAR) scoring rules. Port of frontend/lib/domain/rules.dart.
//
//   - Games are played to 11. At 10-10 play continues until a player leads by 2.
//   - Every rally scores a point, whoever won it.
//   - A match is best of 3 or best of 5.
//
// Service, per WSF Rule 4:
//   - At the start of a game, and after every hand-out, the incoming server may
//     serve from either box.
//   - While the server keeps winning rallies they must alternate boxes.
//   - The winner of a game serves first in the next game.

const (
	PointsToWinGame  = 11
	MinWinningMargin = 2
)

// GamesNeededToWin is the number of games one player must win to take the
// match. Port of Dart `gamesNeededToWin`.
func GamesNeededToWin(bestOf BestOf) int {
	if bestOf == BestOfThree {
		return 2
	}
	return 3
}

func abs(v int) int {
	if v < 0 {
		return -v
	}
	return v
}

// IsGameComplete reports whether a game score is final.
func IsGameComplete(scoreA, scoreB int) bool {
	return (scoreA >= PointsToWinGame || scoreB >= PointsToWinGame) &&
		abs(scoreA-scoreB) >= MinWinningMargin
}

// GameWinner returns the winner of a completed game, or nil while it is live.
func GameWinner(scoreA, scoreB int) *Side {
	if !IsGameComplete(scoreA, scoreB) {
		return nil
	}
	winner := SideB
	if scoreA > scoreB {
		winner = SideA
	}
	return &winner
}

// IsGameBall reports whether side wins the game by winning the next rally.
func IsGameBall(scoreA, scoreB int, side Side) bool {
	if IsGameComplete(scoreA, scoreB) {
		return false
	}
	own, opponent := scoreA, scoreB
	if side == SideB {
		own, opponent = scoreB, scoreA
	}
	return IsGameComplete(own+1, opponent) && own+1 > opponent
}

// IsTieBreak reports whether the score is 10-10 or beyond, so the game needs a
// two-point lead.
func IsTieBreak(scoreA, scoreB int) bool {
	return scoreA >= PointsToWinGame-1 && scoreB >= PointsToWinGame-1
}

// IsMatchBall reports whether side wins the whole match by winning the next
// rally. Port of Dart `isMatchBall`.
func IsMatchBall(state State, side Side) bool {
	if state.IsComplete {
		return false
	}
	gamesWon := state.GamesWonA
	if side == SideB {
		gamesWon = state.GamesWonB
	}
	if gamesWon+1 < GamesNeededToWin(state.Setup.BestOf) {
		return false
	}
	return IsGameBall(state.CurrentGame.ScoreA, state.CurrentGame.ScoreB, side)
}
