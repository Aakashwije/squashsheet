import 'package:flutter_test/flutter_test.dart';
import 'package:squashsheet/domain/match.dart';
import 'package:squashsheet/domain/referee.dart';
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
  MatchMode mode = MatchMode.regular,
}) {
  return createMatch(
    matchId: 'test-match',
    createdAt: _origin,
    bestOf: bestOf,
    mode: mode,
    playerA: const PlayerRef(id: 'a', fullName: 'Player A'),
    playerB: const PlayerRef(id: 'b', fullName: 'Player B'),
    firstServer: firstServer,
    firstServiceBox: ServiceBox.right,
  );
}

Match _play(Match match, String winners) {
  var next = match;
  for (final letter in winners.split('')) {
    next = awardRally(next, letter == 'A' ? Side.a : Side.b, at: _nextAt());
  }
  return next;
}

Match _appeal(
  Match match, {
  required Side by,
  required RefereeDecision decision,
  List<RefereeDecision>? votes,
}) {
  return recordAppeal(
    match,
    by: by,
    decision: decision,
    votes: votes,
    at: _nextAt(),
  );
}

const _noLet = RefereeDecision.noLet;
const _yesLet = RefereeDecision.yesLet;
const _stroke = RefereeDecision.stroke;

void main() {
  setUp(() => _clock = 0);

  group('three-referee panel', () {
    // The cases the tournament rules committee specified, verbatim.
    const cases = <(List<RefereeDecision>, RefereeDecision)>[
      ([_stroke, _stroke, _yesLet], _stroke),
      ([_noLet, _noLet, _stroke], _noLet),
      ([_yesLet, _yesLet, _noLet], _yesLet),
      ([_noLet, _yesLet, _stroke], _yesLet),
      ([_stroke, _noLet, _yesLet], _yesLet),
      ([_noLet, _stroke, _stroke], _stroke),
      ([_yesLet, _stroke, _yesLet], _yesLet),
    ];

    for (final (votes, expected) in cases) {
      final names = votes.map((vote) => vote.label).join(', ');
      test('$names resolves to ${expected.label}', () {
        expect(resolvePanelDecision(votes), expected);
      });
    }

    test('a unanimous panel returns that decision', () {
      for (final decision in RefereeDecision.values) {
        expect(resolvePanelDecision([decision, decision, decision]), decision);
      }
    });

    test('three different decisions always resolve to a yes let', () {
      // Every permutation of the three, not just the two listed above.
      const all = RefereeDecision.values;
      for (final first in all) {
        for (final second in all) {
          for (final third in all) {
            final votes = [first, second, third];
            if (votes.toSet().length != 3) continue;
            expect(
              resolvePanelDecision(votes),
              _yesLet,
              reason: votes.map((vote) => vote.label).join(', '),
            );
          }
        }
      }
    });

    test('a two-to-one majority wins regardless of vote order', () {
      expect(resolvePanelDecision([_stroke, _yesLet, _stroke]), _stroke);
      expect(resolvePanelDecision([_yesLet, _stroke, _stroke]), _stroke);
      expect(resolvePanelDecision([_stroke, _stroke, _yesLet]), _stroke);
    });
  });

  group('decision scoring impact', () {
    test('a stroke awards the point to the appealing player', () {
      final match = _appeal(_makeMatch(), by: Side.b, decision: _stroke);
      final state = projectMatch(match);

      expect(state.currentGame.scoreA, 0);
      expect(state.currentGame.scoreB, 1);
    });

    test('a no let awards the point to the opponent', () {
      final match = _appeal(_makeMatch(), by: Side.b, decision: _noLet);
      final state = projectMatch(match);

      expect(state.currentGame.scoreA, 1);
      expect(state.currentGame.scoreB, 0);
    });

    test('a yes let leaves the score untouched', () {
      final before = projectMatch(_play(_makeMatch(), 'AAB'));
      final after = projectMatch(
        _appeal(_play(_makeMatch(), 'AAB'), by: Side.a, decision: _yesLet),
      );

      expect(after.currentGame.scoreA, before.currentGame.scoreA);
      expect(after.currentGame.scoreB, before.currentGame.scoreB);
    });

    test('a yes let replays the rally with the same server and box', () {
      final played = _play(_makeMatch(), 'AA');
      final before = projectMatch(played);
      final after = projectMatch(
        _appeal(played, by: Side.b, decision: _yesLet),
      );

      expect(after.server, before.server);
      expect(after.serviceBox, before.serviceBox);
      expect(after.boxChoiceOpen, before.boxChoiceOpen);
    });

    test('a stroke to the receiver hands over the serve', () {
      // A serves; B appeals and is awarded a stroke, so B takes the serve.
      final state = projectMatch(
        _appeal(_makeMatch(), by: Side.b, decision: _stroke),
      );

      expect(state.server, Side.b);
      expect(state.boxChoiceOpen, isTrue);
    });

    test('a no let against the receiver keeps the serve with the server', () {
      final state = projectMatch(
        _appeal(_makeMatch(), by: Side.b, decision: _noLet),
      );

      expect(state.server, Side.a);
      expect(state.boxChoiceOpen, isFalse);
    });

    test('a decision can win a game and the match', () {
      // A serves out a 10-0 lead, then takes game ball on a stroke.
      var match = _play(_makeMatch(bestOf: BestOf.three), 'A' * 10);
      match = _appeal(match, by: Side.a, decision: _stroke);

      final state = projectMatch(match);
      expect(state.games.first.winner, Side.a);
      expect(state.gamesWonA, 1);
    });

    test('an appeal on a decided match is ignored', () {
      final decided = _play(_makeMatch(bestOf: BestOf.three), 'A' * 22);
      final after = _appeal(decided, by: Side.b, decision: _stroke);

      expect(after.rallies.length, decided.rallies.length);
    });
  });

  group('appeal record', () {
    test('keeps the appealing player, reason, and decision', () {
      final match = recordAppeal(
        _makeMatch(),
        by: Side.b,
        decision: _stroke,
        reason: AppealReason.swing,
        at: _nextAt(),
      );

      final appeal = projectMatch(match).rallies.single.appeal!;
      expect(appeal.by, Side.b);
      expect(appeal.decision, _stroke);
      expect(appeal.reason, AppealReason.swing);
    });

    test('stores the individual panel votes for the admin record', () {
      final votes = [_stroke, _yesLet, _stroke];
      final match = _appeal(
        _makeMatch(mode: MatchMode.eliteFinals),
        by: Side.a,
        decision: resolvePanelDecision(votes),
        votes: votes,
      );

      final appeal = projectMatch(match).rallies.single.appeal!;
      expect(appeal.votes, votes);
      expect(appeal.decision, _stroke);
    });

    test('an appeal entry is not counted as a played rally', () {
      final match = _appeal(_play(_makeMatch(), 'AB'), by: Side.a,
          decision: _yesLet);

      expect(summariseMatch(match).rallyCount, 2);
      expect(projectMatch(match).rallies.length, 3);
    });

    test('undo removes an appeal and its scoring impact', () {
      final before = _play(_makeMatch(), 'AAB');
      final after = undoLastRally(
        _appeal(before, by: Side.a, decision: _stroke),
      );

      final state = projectMatch(after);
      expect(state.currentGame.scoreA, projectMatch(before).currentGame.scoreA);
      expect(state.rallies.where((rally) => rally.appeal != null), isEmpty);
    });
  });

  group('conduct penalties', () {
    test('a warning changes no score', () {
      final match = recordConduct(
        _play(_makeMatch(), 'AB'),
        against: Side.a,
        penalty: ConductPenalty.warning,
        at: _nextAt(),
      );

      final state = projectMatch(match);
      expect(state.currentGame.scoreA, 1);
      expect(state.currentGame.scoreB, 1);
    });

    test('a conduct stroke awards a point to the opponent', () {
      final match = recordConduct(
        _makeMatch(),
        against: Side.a,
        penalty: ConductPenalty.stroke,
        reason: ConductReason.dissent,
        at: _nextAt(),
      );

      final state = projectMatch(match);
      expect(state.currentGame.scoreB, 1);
      expect(state.currentGame.scoreA, 0);
      expect(state.rallies.single.conduct!.reason, ConductReason.dissent);
    });

    test('a conduct game awards the game to the opponent', () {
      final match = recordConduct(
        _play(_makeMatch(), 'AAA'),
        against: Side.a,
        penalty: ConductPenalty.game,
        at: _nextAt(),
      );

      final state = projectMatch(match);
      expect(state.games.first.winner, Side.b);
      expect(state.gamesWonB, 1);
      // The points played still stand on the record.
      expect(state.games.first.scoreA, 3);
      expect(state.currentGame.gameNo, 2);
    });

    test('a conduct match ends the match immediately', () {
      final match = recordConduct(
        _play(_makeMatch(), 'AAA'),
        against: Side.a,
        penalty: ConductPenalty.match,
        at: _nextAt(),
      );

      final state = projectMatch(match);
      expect(state.isComplete, isTrue);
      expect(state.winner, Side.b);
    });

    test('a conduct match leaves the winner holding a winning game count', () {
      // A is a game up when they are thrown out; the record must not read
      // "B won 1-0" with the games column showing A ahead.
      var match = _play(_makeMatch(bestOf: BestOf.five), 'A' * 11);
      match = recordConduct(
        match,
        against: Side.a,
        penalty: ConductPenalty.match,
        at: _nextAt(),
      );

      final state = projectMatch(match);
      expect(state.winner, Side.b);
      expect(state.gamesWonB, gamesNeededToWin(BestOf.five));
      expect(state.gamesWonB, greaterThan(state.gamesWonA));
    });

    test('a conduct game can decide the match', () {
      var match = _makeMatch(bestOf: BestOf.three);
      match = _play(match, 'B' * 11); // B takes game 1.
      match = recordConduct(
        match,
        against: Side.a,
        penalty: ConductPenalty.game,
        at: _nextAt(),
      );

      final state = projectMatch(match);
      expect(state.isComplete, isTrue);
      expect(state.winner, Side.b);
      expect(state.gamesWonB, 2);
    });

    test('undo unwinds a conduct match award', () {
      final before = _play(_makeMatch(), 'AAA');
      final after = undoLastRally(
        recordConduct(
          before,
          against: Side.a,
          penalty: ConductPenalty.match,
          at: _nextAt(),
        ),
      );

      expect(projectMatch(after).isComplete, isFalse);
    });
  });

  group('decision helpers', () {
    test('point recipients follow the rules for each decision', () {
      expect(decisionPointTo(Side.a, _stroke), Side.a);
      expect(decisionPointTo(Side.a, _noLet), Side.b);
      expect(decisionPointTo(Side.a, _yesLet), isNull);
    });

    test('every decision has a referee-facing explanation', () {
      for (final decision in RefereeDecision.values) {
        expect(decisionExplanation(decision), isNotEmpty);
      }
    });

    test('a panel is three referees', () {
      expect(panelRoles, hasLength(3));
    });
  });
}
