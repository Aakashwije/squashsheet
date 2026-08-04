/// WSF point-a-rally (PAR) scoring rules.
///
/// - Games are played to 11. At 10-10 play continues until a player leads by 2.
/// - Every rally scores a point, whoever won it.
/// - A match is best of 3 or best of 5.
///
/// Service, per WSF Rule 4:
/// - At the start of a game, and after every hand-out, the incoming server may
///   serve from either box.
/// - While the server keeps winning rallies they must alternate boxes.
/// - The winner of a game serves first in the next game.
library;

import 'types.dart';

const int pointsToWinGame = 11;
const int minWinningMargin = 2;

/// Box offered by default whenever the choice is open. The rules give the
/// server a free choice, so this is only a starting position — the scoring
/// screen always shows the box and lets the marker flip it before the rally.
const ServiceBox defaultChoiceBox = ServiceBox.right;

Side otherSide(Side side) => side == Side.a ? Side.b : Side.a;

ServiceBox otherBox(ServiceBox box) =>
    box == ServiceBox.left ? ServiceBox.right : ServiceBox.left;

/// Games one player must win to take the match.
int gamesNeededToWin(BestOf bestOf) => bestOf == BestOf.three ? 2 : 3;

bool isGameComplete(int scoreA, int scoreB) =>
    (scoreA >= pointsToWinGame || scoreB >= pointsToWinGame) &&
    (scoreA - scoreB).abs() >= minWinningMargin;

Side? gameWinner(int scoreA, int scoreB) {
  if (!isGameComplete(scoreA, scoreB)) return null;
  return scoreA > scoreB ? Side.a : Side.b;
}

/// True when [side] wins the game by winning the next rally.
bool isGameBall(int scoreA, int scoreB, Side side) {
  if (isGameComplete(scoreA, scoreB)) return false;
  final own = side == Side.a ? scoreA : scoreB;
  final opponent = side == Side.a ? scoreB : scoreA;
  return isGameComplete(own + 1, opponent) && own + 1 > opponent;
}

/// True when the score is 10-10 or beyond, so the game needs a two-point lead.
bool isTieBreak(int scoreA, int scoreB) =>
    scoreA >= pointsToWinGame - 1 && scoreB >= pointsToWinGame - 1;
