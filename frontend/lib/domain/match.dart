/// Match construction, projection, and the two mutations the MVP needs:
/// award a rally and undo.
///
/// [projectMatch] is the only place scoring rules are applied. Screens read
/// derived state from it and never compute scores themselves.
library;

import 'referee.dart';
import 'rules.dart';
import 'types.dart';

Match createMatch({
  required String matchId,
  required DateTime createdAt,
  required BestOf bestOf,
  required PlayerRef playerA,
  required PlayerRef playerB,
  required Side firstServer,
  ServiceBox? firstServiceBox,
  MatchMode mode = MatchMode.regular,
  String? event,
  String? division,
  String? round,
  String? court,
  String? refereeName,
  String? markerName,
}) {
  return Match(
    setup: MatchSetup(
      matchId: matchId,
      createdAt: createdAt,
      mode: mode,
      event: event,
      division: division,
      round: round,
      court: court,
      refereeName: refereeName,
      markerName: markerName,
      bestOf: bestOf,
      playerA: playerA,
      playerB: playerB,
      firstServer: firstServer,
      firstServiceBox: firstServiceBox ?? defaultChoiceBox,
    ),
    rallies: const [],
  );
}

/// Accumulates one game while the log is replayed. Frozen into an immutable
/// [GameState] once the projection reaches the end of the log.
class _GameBuilder {
  _GameBuilder(this.gameNo, this.startingServer);

  final int gameNo;
  final Side startingServer;
  final List<RallyRecord> rallies = [];
  int scoreA = 0;
  int scoreB = 0;
  DateTime? startedAt;
  DateTime? endedAt;
  Side? winner;

  GameState build() => GameState(
        gameNo: gameNo,
        scoreA: scoreA,
        scoreB: scoreB,
        startingServer: startingServer,
        startedAt: startedAt,
        endedAt: endedAt,
        winner: winner,
        rallies: List.unmodifiable(rallies),
      );
}

/// Replays the rally log to produce the full derived state of the match.
MatchState projectMatch(Match match) {
  final setup = match.setup;
  final target = gamesNeededToWin(setup.bestOf);

  var server = setup.firstServer;
  var serviceBox = setup.firstServiceBox;
  var boxChoiceOpen = true;
  var gamesWonA = 0;
  var gamesWonB = 0;
  Side? matchWinner;

  final games = <_GameBuilder>[_GameBuilder(1, server)];
  final flatRallies = <RallyRecord>[];

  // Shared game-end bookkeeping: used by normal completion at 11 (or two
  // clear at 10-10) and by a conduct-game award.
  void finishGame(_GameBuilder game, Side winnerOfGame, DateTime at) {
    game.winner = winnerOfGame;
    game.endedAt = at;

    if (winnerOfGame == Side.a) {
      gamesWonA += 1;
    } else {
      gamesWonB += 1;
    }

    if (gamesWonA >= target || gamesWonB >= target) {
      matchWinner = gamesWonA > gamesWonB ? Side.a : Side.b;
    } else {
      // Winner of the game serves first in the next one, from either box.
      server = winnerOfGame;
      boxChoiceOpen = true;
      serviceBox = defaultChoiceBox;
      games.add(_GameBuilder(game.gameNo + 1, server));
    }
  }

  for (final event in match.rallies) {
    // Defensive: a completed match accepts no further rallies.
    if (matchWinner != null) break;

    final game = games.last;
    final rallyServer = server;
    final pointTo = event.winner;
    final handOut = pointTo != null && pointTo != rallyServer;

    if (pointTo == Side.a) {
      game.scoreA += 1;
    } else if (pointTo == Side.b) {
      game.scoreB += 1;
    }

    final record = RallyRecord(
      gameNo: game.gameNo,
      rallyNo: game.rallies.length + 1,
      at: event.at,
      server: rallyServer,
      servedFrom: event.servedFrom,
      winner: pointTo,
      handOut: handOut,
      scoreA: game.scoreA,
      scoreB: game.scoreB,
      appeal: event.appeal,
      conduct: event.conduct,
    );
    game.rallies.add(record);
    flatRallies.add(record);

    game.startedAt ??= event.at;

    final penalty = event.conduct?.penalty;
    if (penalty == ConductPenalty.game || penalty == ConductPenalty.match) {
      // The game (or the whole match) is awarded outright to the offender's
      // opponent; the points already on the board stand as played.
      final awardedTo = otherSide(event.conduct!.against);

      // A conduct match awards every game still needed, not just the one in
      // progress. Stopping at the current game would leave a record whose
      // winner does not hold a winning game count — "B won 1-0" with the
      // games column showing A ahead.
      do {
        finishGame(games.last, awardedTo, event.at);
      } while (penalty == ConductPenalty.match && matchWinner == null);
      continue;
    }

    if (pointTo == null) {
      // A yes-let replay or a conduct warning: no score change and the serve
      // is unchanged. A let is replayed from the same box, so hold the box
      // the interrupted rally was served from.
      if (event.appeal?.decision == RefereeDecision.yesLet) {
        serviceBox = event.servedFrom;
      }
      continue;
    }

    if (handOut) {
      // Incoming server picks a box; hold the default until they do.
      server = pointTo;
      boxChoiceOpen = true;
      serviceBox = defaultChoiceBox;
    } else {
      // Server retained the serve, so the box alternates.
      boxChoiceOpen = false;
      serviceBox = otherBox(event.servedFrom);
    }

    if (isGameComplete(game.scoreA, game.scoreB)) {
      finishGame(game, gameWinner(game.scoreA, game.scoreB)!, event.at);
    }
  }

  final built = [for (final game in games) game.build()];

  return MatchState(
    setup: setup,
    games: List.unmodifiable(built),
    currentGame: built.last,
    gamesWonA: gamesWonA,
    gamesWonB: gamesWonB,
    server: server,
    serviceBox: serviceBox,
    boxChoiceOpen: boxChoiceOpen,
    winner: matchWinner,
    isComplete: matchWinner != null,
    startedAt: flatRallies.isEmpty ? null : flatRallies.first.at,
    endedAt: matchWinner != null && flatRallies.isNotEmpty
        ? flatRallies.last.at
        : null,
    rallies: List.unmodifiable(flatRallies),
  );
}

/// Appends a rally won by [winner]. A completed match is returned unchanged so
/// a stray tap on the scoring screen can never corrupt a finished record.
///
/// [servedFrom] defaults to the projected box, and [at] to the current time.
Match awardRally(
  Match match,
  Side winner, {
  ServiceBox? servedFrom,
  DateTime? at,
}) {
  final state = projectMatch(match);
  if (state.isComplete) return match;

  return match.copyWith(
    rallies: [
      ...match.rallies,
      RallyEvent(
        winner: winner,
        servedFrom: servedFrom ?? state.serviceBox,
        at: at ?? DateTime.now(),
      ),
    ],
  );
}

/// Appends a rally verbatim, preserving its original box and timestamp. Used by
/// redo, where re-deriving either value would rewrite history.
Match appendRally(Match match, RallyEvent rally) {
  if (projectMatch(match).isComplete) return match;
  return match.copyWith(rallies: [...match.rallies, rally]);
}

/// Records an interference appeal and its decision. A stroke awards the point
/// to the appealing player, a no let to their opponent, and a yes let replays
/// the rally with no score change — all derived by the projection from the
/// appended event.
Match recordAppeal(
  Match match, {
  required Side by,
  required RefereeDecision decision,
  AppealReason? reason,
  List<RefereeDecision>? votes,
  bool videoReview = false,
  ServiceBox? servedFrom,
  DateTime? at,
}) {
  final state = projectMatch(match);
  if (state.isComplete) return match;

  return match.copyWith(
    rallies: [
      ...match.rallies,
      RallyEvent(
        winner: decisionPointTo(by, decision),
        servedFrom: servedFrom ?? state.serviceBox,
        at: at ?? DateTime.now(),
        appeal: AppealRecord(
          by: by,
          decision: decision,
          reason: reason,
          votes: votes == null ? null : List.unmodifiable(votes),
          videoReview: videoReview,
        ),
      ),
    ],
  );
}

/// Records a conduct penalty. A warning changes nothing, a conduct stroke
/// awards a point to the opponent, and a conduct game or match awards the
/// game or match outright.
Match recordConduct(
  Match match, {
  required Side against,
  required ConductPenalty penalty,
  ConductReason? reason,
  DateTime? at,
}) {
  final state = projectMatch(match);
  if (state.isComplete) return match;

  return match.copyWith(
    rallies: [
      ...match.rallies,
      RallyEvent(
        winner: penalty == ConductPenalty.stroke ? otherSide(against) : null,
        servedFrom: state.serviceBox,
        at: at ?? DateTime.now(),
        conduct: ConductRecord(against: against, penalty: penalty, reason: reason),
      ),
    ],
  );
}

bool canUndo(Match match) => match.rallies.isNotEmpty;

/// Removes the last rally. Games and match completion unwind automatically.
Match undoLastRally(Match match) {
  if (!canUndo(match)) return match;
  return match.copyWith(
    rallies: match.rallies.sublist(0, match.rallies.length - 1),
  );
}

RallyEvent? lastRally(Match match) =>
    match.rallies.isEmpty ? null : match.rallies.last;

/// When the match record was last added to — the deciding rally for a finished
/// match. Used to order history without projecting every stored match.
DateTime lastActivity(Match match) =>
    lastRally(match)?.at ?? match.setup.createdAt;

PlayerRef playerFor(MatchSetup setup, Side side) => setup.player(side);

/// True when [side] wins the whole match by winning the next rally.
bool isMatchBall(MatchState state, Side side) {
  if (state.isComplete) return false;
  final gamesWon = side == Side.a ? state.gamesWonA : state.gamesWonB;
  if (gamesWon + 1 < gamesNeededToWin(state.setup.bestOf)) return false;
  return isGameBall(state.currentGame.scoreA, state.currentGame.scoreB, side);
}

/// Completed games as `"11-9, 8-11, 11-4"`, from player A's perspective.
String formatGameSummary(MatchState state) => state.completedGames
    .map((game) => '${game.scoreA}-${game.scoreB}')
    .join(', ');

/// Flattens a match into the fields a list row or scorecard header needs.
class MatchSummary {
  const MatchSummary({
    required this.matchId,
    required this.playedAt,
    required this.bestOf,
    required this.playerAName,
    required this.playerBName,
    required this.gamesWonA,
    required this.gamesWonB,
    required this.gameScores,
    required this.rallyCount,
    required this.isComplete,
    this.winnerName,
    this.startedAt,
    this.endedAt,
  });

  final String matchId;
  final DateTime playedAt;
  final BestOf bestOf;
  final String playerAName;
  final String playerBName;
  final String? winnerName;
  final int gamesWonA;
  final int gamesWonB;
  final String gameScores;
  final int rallyCount;
  final bool isComplete;
  final DateTime? startedAt;
  final DateTime? endedAt;
}

MatchSummary summariseMatch(Match match) {
  final state = projectMatch(match);
  final winner =
      state.winner == null ? null : playerFor(state.setup, state.winner!);

  return MatchSummary(
    matchId: state.setup.matchId,
    playedAt: lastActivity(match),
    bestOf: state.setup.bestOf,
    playerAName: state.setup.playerA.fullName,
    playerBName: state.setup.playerB.fullName,
    winnerName: winner?.fullName,
    gamesWonA: state.gamesWonA,
    gamesWonB: state.gamesWonB,
    gameScores: formatGameSummary(state),
    rallyCount: state.rallies.where((rally) => rally.isPoint).length,
    isComplete: state.isComplete,
    startedAt: state.startedAt,
    endedAt: state.endedAt,
  );
}
