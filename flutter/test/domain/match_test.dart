import 'package:flutter_test/flutter_test.dart';
import 'package:squashsheet/domain/match.dart';
import 'package:squashsheet/domain/rules.dart';
import 'package:squashsheet/domain/types.dart';

final DateTime _origin = DateTime.utc(2026, 7, 26, 10);
int _clock = 0;

DateTime _nextAt() {
  _clock += 30000;
  return _origin.add(Duration(milliseconds: _clock));
}

Match _makeMatch({
  BestOf bestOf = BestOf.five,
  Side firstServer = Side.a,
  ServiceBox firstServiceBox = ServiceBox.right,
}) {
  return createMatch(
    matchId: 'test-match',
    createdAt: _origin,
    bestOf: bestOf,
    playerA: const PlayerRef(id: 'a', fullName: 'Player A'),
    playerB: const PlayerRef(id: 'b', fullName: 'Player B'),
    firstServer: firstServer,
    firstServiceBox: firstServiceBox,
  );
}

/// Plays a sequence of rally winners, e.g. `_play(match, 'AABAB')`.
Match _play(Match match, String winners, {ServiceBox? servedFrom}) {
  var next = match;
  for (final letter in winners.split('')) {
    next = awardRally(
      next,
      letter == 'A' ? Side.a : Side.b,
      servedFrom: servedFrom,
      at: _nextAt(),
    );
  }
  return next;
}

String _repeat(String letter, int times) => letter * times;

void main() {
  setUp(() => _clock = 0);

  group('PAR-11 scoring', () {
    test('scores a point to whoever wins the rally, server or receiver', () {
      final state = projectMatch(_play(_makeMatch(), 'ABB'));

      expect(state.currentGame.scoreA, 1);
      expect(state.currentGame.scoreB, 2);
    });

    test('ends a game at 11 when the margin is two or more', () {
      final state = projectMatch(_play(_makeMatch(), '${_repeat('A', 11)}BB'));

      expect(state.games[0].winner, Side.a);
      expect(state.games[0].scoreA, 11);
      // Rallies after the game are counted in game 2, not game 1.
      expect(state.games[0].scoreB, 0);
      expect(state.games[1].scoreB, 2);
    });

    test('does not end a game at 11-10 and requires a two-point lead', () {
      // 10-10, then A takes an 11-10 lead.
      final atTenAll = _play(_makeMatch(), 'ABABABABABABABABABAB');
      final gameState = projectMatch(atTenAll).currentGame;
      expect(gameState.scoreA, 10);
      expect(gameState.scoreB, 10);
      expect(isTieBreak(gameState.scoreA, gameState.scoreB), isTrue);

      final elevenTen = projectMatch(_play(atTenAll, 'A'));
      expect(elevenTen.currentGame.winner, isNull);
      expect(elevenTen.games, hasLength(1));

      final twelveTen = projectMatch(_play(atTenAll, 'AA'));
      expect(twelveTen.games[0].winner, Side.a);
      expect(twelveTen.games[0].scoreA, 12);
      expect(twelveTen.games[0].scoreB, 10);
    });

    test('reports game ball only when the next rally would win the game', () {
      final atTenNine = projectMatch(_play(_makeMatch(), 'ABABABABABABABABABA'));
      expect(atTenNine.currentGame.scoreA, 10);
      expect(atTenNine.currentGame.scoreB, 9);
      expect(isGameBall(10, 9, Side.a), isTrue);
      expect(isGameBall(10, 9, Side.b), isFalse);
      expect(isGameBall(10, 10, Side.a), isFalse);
      expect(isGameBall(11, 10, Side.a), isTrue);
    });
  });

  group('service and service box', () {
    test('alternates boxes while the server keeps winning', () {
      final match = _makeMatch(
        firstServer: Side.a,
        firstServiceBox: ServiceBox.right,
      );

      final afterOne = projectMatch(_play(match, 'A'));
      expect(afterOne.server, Side.a);
      expect(afterOne.serviceBox, ServiceBox.left);
      expect(afterOne.boxChoiceOpen, isFalse);

      final afterTwo = projectMatch(_play(match, 'AA'));
      expect(afterTwo.serviceBox, ServiceBox.right);
    });

    test('hands the serve over and reopens the box choice on a hand-out', () {
      final state = projectMatch(_play(_makeMatch(firstServer: Side.a), 'B'));

      expect(state.server, Side.b);
      expect(state.boxChoiceOpen, isTrue);
      expect(state.serviceBox, ServiceBox.right);
    });

    test('records the box each rally was actually served from', () {
      var match = _makeMatch(
        firstServer: Side.a,
        firstServiceBox: ServiceBox.right,
      );
      // Served from R, A retains.
      match = awardRally(match, Side.a, at: _nextAt());
      // Must be L, hand-out to B.
      match = awardRally(match, Side.b, at: _nextAt());
      // B chose L.
      match = awardRally(
        match,
        Side.b,
        servedFrom: ServiceBox.left,
        at: _nextAt(),
      );

      final rallies = projectMatch(match).rallies;
      expect(
        [for (final rally in rallies) rally.servedFrom],
        [ServiceBox.right, ServiceBox.left, ServiceBox.left],
      );
      expect(
        [for (final rally in rallies) rally.server],
        [Side.a, Side.a, Side.b],
      );
      expect(
        [for (final rally in rallies) rally.handOut],
        [false, true, false],
      );
    });

    test('gives the first serve of the next game to the winner of the previous',
        () {
      final state = projectMatch(
        _play(_makeMatch(firstServer: Side.a), _repeat('B', 11)),
      );

      expect(state.games[0].winner, Side.b);
      expect(state.currentGame.gameNo, 2);
      expect(state.currentGame.startingServer, Side.b);
      expect(state.server, Side.b);
      expect(state.boxChoiceOpen, isTrue);
    });
  });

  group('automatic game and match detection', () {
    for (final (bestOf, gamesNeeded) in [
      (BestOf.three, 2),
      (BestOf.five, 3),
    ]) {
      test(
        'completes a best-of-${bestOf.games} match after $gamesNeeded games',
        () {
          var match = _makeMatch(bestOf: bestOf);

          for (var game = 0; game < gamesNeeded; game += 1) {
            match = _play(match, _repeat('A', 11));
          }

          final state = projectMatch(match);
          expect(state.isComplete, isTrue);
          expect(state.winner, Side.a);
          expect(state.gamesWonA, gamesNeeded);
          expect(state.games, hasLength(gamesNeeded));
        },
      );
    }

    test('does not complete a best-of-5 match before three games are won', () {
      var match = _makeMatch(bestOf: BestOf.five);
      match = _play(match, _repeat('A', 11));
      match = _play(match, _repeat('B', 11));
      match = _play(match, _repeat('A', 11));

      final state = projectMatch(match);
      expect(state.isComplete, isFalse);
      expect(state.gamesWonA, 2);
      expect(state.gamesWonB, 1);
      expect(state.currentGame.gameNo, 4);
    });

    test('ignores rallies awarded after the match is decided', () {
      var match = _makeMatch(bestOf: BestOf.three);
      match = _play(match, _repeat('A', 11));
      match = _play(match, _repeat('A', 11));

      expect(projectMatch(match).isComplete, isTrue);

      final afterStrayTaps = awardRally(match, Side.b, at: _nextAt());
      expect(afterStrayTaps.rallies, hasLength(match.rallies.length));
      expect(projectMatch(afterStrayTaps).gamesWonB, 0);
    });

    test('reports match ball only on the deciding game point', () {
      var match = _makeMatch(bestOf: BestOf.three);
      match = _play(match, _repeat('A', 11));

      final oneGameUp = projectMatch(_play(match, _repeat('A', 10)));
      expect(oneGameUp.currentGame.scoreA, 10);
      expect(isMatchBall(oneGameUp, Side.a), isTrue);
      expect(isMatchBall(oneGameUp, Side.b), isFalse);

      final levelMatch = projectMatch(
        _play(_makeMatch(bestOf: BestOf.three), _repeat('A', 10)),
      );
      expect(isGameBall(10, 0, Side.a), isTrue);
      expect(isMatchBall(levelMatch, Side.a), isFalse);
    });

    test('stamps match start and end from the first and deciding rallies', () {
      var match = _makeMatch(bestOf: BestOf.three);
      match = _play(match, _repeat('A', 11));
      final midMatch = projectMatch(match);
      expect(midMatch.startedAt, match.rallies.first.at);
      expect(midMatch.endedAt, isNull);

      match = _play(match, _repeat('A', 11));
      final finished = projectMatch(match);
      expect(finished.endedAt, match.rallies.last.at);
      expect(finished.games[0].endedAt, match.rallies[10].at);
    });
  });

  group('undo', () {
    test('removes only the last rally', () {
      final match = _play(_makeMatch(), 'AAB');
      final undone = projectMatch(undoLastRally(match));

      expect(undone.currentGame.scoreA, 2);
      expect(undone.currentGame.scoreB, 0);
      expect(undone.rallies, hasLength(2));
    });

    test('restores the server and service box that were in force', () {
      final match = _makeMatch(
        firstServer: Side.a,
        firstServiceBox: ServiceBox.right,
      );
      final beforeHandOut = projectMatch(_play(match, 'A'));
      final afterHandOut = _play(match, 'AB');

      final restored = projectMatch(undoLastRally(afterHandOut));
      expect(restored.server, beforeHandOut.server);
      expect(restored.serviceBox, beforeHandOut.serviceBox);
      expect(restored.boxChoiceOpen, beforeHandOut.boxChoiceOpen);
    });

    test('unwinds a completed game, including the games-won tally', () {
      final match = _play(_makeMatch(), _repeat('A', 11));
      expect(projectMatch(match).gamesWonA, 1);

      final undone = projectMatch(undoLastRally(match));
      expect(undone.gamesWonA, 0);
      expect(undone.games, hasLength(1));
      expect(undone.currentGame.gameNo, 1);
      expect(undone.currentGame.scoreA, 10);
      expect(undone.currentGame.winner, isNull);
    });

    test('unwinds a completed match', () {
      var match = _makeMatch(bestOf: BestOf.three);
      match = _play(match, _repeat('A', 11));
      match = _play(match, _repeat('A', 11));
      expect(projectMatch(match).isComplete, isTrue);

      final undone = projectMatch(undoLastRally(match));
      expect(undone.isComplete, isFalse);
      expect(undone.winner, isNull);
      expect(undone.endedAt, isNull);
      expect(undone.currentGame.scoreA, 10);
    });

    test('is a no-op on an unstarted match', () {
      final match = _makeMatch();
      expect(undoLastRally(match).rallies, isEmpty);
    });

    test('does not mutate the match it is given', () {
      final match = _play(_makeMatch(), 'AAB');
      final snapshot = match.toJson().toString();

      undoLastRally(match);
      awardRally(match, Side.a, at: _nextAt());
      projectMatch(match);

      expect(match.toJson().toString(), snapshot);
    });
  });

  group('rally history', () {
    test('numbers rallies from one within each game', () {
      var match = _makeMatch();
      match = _play(match, _repeat('A', 11));
      match = _play(match, 'BB');

      final state = projectMatch(match);
      expect(
        [for (final rally in state.games[0].rallies) rally.rallyNo],
        [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11],
      );
      expect(
        [for (final rally in state.games[1].rallies) rally.rallyNo],
        [1, 2],
      );
      expect(state.rallies, hasLength(13));
    });

    test('records the running score after each rally', () {
      final state = projectMatch(_play(_makeMatch(), 'ABBA'));

      expect(
        [for (final rally in state.rallies) '${rally.scoreA}-${rally.scoreB}'],
        ['1-0', '1-1', '1-2', '2-2'],
      );
    });

    test('re-appends an undone rally verbatim', () {
      final match = _play(_makeMatch(), 'AB');
      final removed = lastRally(match)!;
      final undone = undoLastRally(match);

      final redone = appendRally(undone, removed);
      expect(
        [for (final rally in redone.rallies) rally.toJson()],
        [for (final rally in match.rallies) rally.toJson()],
      );
      expect(projectMatch(redone).rallies[1].servedFrom, removed.servedFrom);
    });

    test('will not append to a decided match', () {
      var match = _makeMatch(bestOf: BestOf.three);
      match = _play(match, _repeat('A', 11));
      match = _play(match, _repeat('A', 11));

      final unchanged = appendRally(
        match,
        RallyEvent(
          winner: Side.b,
          servedFrom: ServiceBox.right,
          at: _nextAt(),
        ),
      );
      expect(unchanged.rallies, hasLength(match.rallies.length));
    });

    test('summarises completed games only', () {
      var match = _makeMatch();
      match = _play(match, _repeat('A', 11));
      match = _play(match, _repeat('B', 11));
      match = _play(match, 'AA');

      expect(formatGameSummary(projectMatch(match)), '11-0, 0-11');
    });
  });

  group('summaries', () {
    test('flattens a decided match into scorecard fields', () {
      var match = _makeMatch(bestOf: BestOf.three);
      match = _play(match, _repeat('A', 11));
      match = _play(match, _repeat('B', 11));
      match = _play(match, _repeat('A', 11));

      final summary = summariseMatch(match);
      expect(summary.isComplete, isTrue);
      expect(summary.winnerName, 'Player A');
      expect(summary.gamesWonA, 2);
      expect(summary.gamesWonB, 1);
      expect(summary.gameScores, '11-0, 0-11, 11-0');
      expect(summary.rallyCount, 33);
      expect(summary.playedAt, lastRally(match)!.at);
    });

    test('falls back to the creation time for a match with no rallies', () {
      final match = _makeMatch();
      expect(lastActivity(match), match.setup.createdAt);
      expect(summariseMatch(match).winnerName, isNull);
    });
  });
}
