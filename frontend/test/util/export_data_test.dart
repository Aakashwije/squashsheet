import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:squashsheet/domain/match.dart';
import 'package:squashsheet/domain/types.dart';
import 'package:squashsheet/domain/validation.dart';
import 'package:squashsheet/util/export_data.dart';

final DateTime _origin = DateTime.utc(2026, 7, 26, 10);
int _clock = 0;

DateTime _nextAt() {
  _clock += 30000;
  return _origin.add(Duration(milliseconds: _clock));
}

Match _matchWithDecisions() {
  var match = createMatch(
    matchId: 'export-match',
    createdAt: _origin,
    bestOf: BestOf.three,
    mode: MatchMode.eliteFinals,
    playerA: const PlayerRef(id: 'a', fullName: 'Ali Farag'),
    playerB: const PlayerRef(id: 'b', fullName: 'Nour ElSherbini'),
    firstServer: Side.a,
    firstServiceBox: ServiceBox.right,
  );

  match = awardRally(match, Side.a, at: _nextAt());
  match = recordAppeal(
    match,
    by: Side.b,
    decision: RefereeDecision.stroke,
    reason: AppealReason.swing,
    votes: const [
      RefereeDecision.stroke,
      RefereeDecision.stroke,
      RefereeDecision.yesLet,
    ],
    at: _nextAt(),
  );
  match = recordConduct(
    match,
    against: Side.a,
    penalty: ConductPenalty.warning,
    reason: ConductReason.dissent,
    at: _nextAt(),
  );
  return awardRally(match, Side.b, at: _nextAt());
}

void main() {
  setUp(() => _clock = 0);

  group('JSON export', () {
    test('round-trips a match with appeals and conduct penalties', () {
      final match = _matchWithDecisions();
      final restored = parseMatchJson(matchToJson(match))!;

      expect(restored.setup.mode, MatchMode.eliteFinals);
      expect(restored.rallies.length, match.rallies.length);

      final appeal = restored.rallies[1].appeal!;
      expect(appeal.by, Side.b);
      expect(appeal.decision, RefereeDecision.stroke);
      expect(appeal.reason, AppealReason.swing);
      expect(appeal.votes, hasLength(3));

      final conduct = restored.rallies[2].conduct!;
      expect(conduct.against, Side.a);
      expect(conduct.penalty, ConductPenalty.warning);
      expect(conduct.reason, ConductReason.dissent);
    });

    test('projects to the same score after a round trip', () {
      final match = _matchWithDecisions();
      final before = projectMatch(match);
      final after = projectMatch(parseMatchJson(matchToJson(match))!);

      expect(after.currentGame.scoreA, before.currentGame.scoreA);
      expect(after.currentGame.scoreB, before.currentGame.scoreB);
      expect(after.server, before.server);
    });

    test('a record written before match modes existed reads as regular', () {
      final json = jsonDecode(matchToJson(_matchWithDecisions()))
          as Map<String, Object?>;
      (json['setup']! as Map<String, Object?>).remove('mode');

      expect(matchFromJson(json)!.setup.mode, MatchMode.regular);
    });

    test('a rally with no winner and no decision is rejected as corrupt', () {
      final json = jsonDecode(matchToJson(_matchWithDecisions()))
          as Map<String, Object?>;
      final rallies = json['rallies']! as List<Object?>;
      (rallies.first! as Map<String, Object?>).remove('winner');

      expect(matchFromJson(json), isNull);
    });

    test('an unknown decision value is rejected rather than dropped', () {
      final json = jsonDecode(matchToJson(_matchWithDecisions()))
          as Map<String, Object?>;
      final rallies = json['rallies']! as List<Object?>;
      final appeal =
          (rallies[1]! as Map<String, Object?>)['appeal']! as Map<String, Object?>;
      appeal['decision'] = 'maybe-let';

      expect(matchFromJson(json), isNull);
    });
  });

  group('CSV export', () {
    test('writes one row per log entry, plus a header', () {
      final match = _matchWithDecisions();
      final lines = matchToCsv(match).split('\n');

      expect(lines.first, startsWith('game,rally,timestamp'));
      expect(lines.length, match.rallies.length + 1);
    });

    test('carries the decision and its reason', () {
      final rows = matchToCsv(_matchWithDecisions()).split('\n');

      expect(rows[2], contains('Stroke'));
      expect(rows[2], contains('Swing interference'));
      expect(rows[3], contains('Conduct warning'));
      expect(rows[3], contains('Dissent'));
    });

    test('records the running score alongside every entry', () {
      final rows = matchToCsv(_matchWithDecisions()).split('\n');

      // Rally 1 to A, then a stroke to B, a warning, then a rally to B.
      expect(rows[1].split(',').sublist(6, 8), ['1', '0']);
      expect(rows[2].split(',').sublist(6, 8), ['1', '1']);
      expect(rows[3].split(',').sublist(6, 8), ['1', '1']);
      expect(rows[4].split(',').sublist(6, 8), ['1', '2']);
    });

    test('quotes a name containing a comma, and doubles a quote', () {
      Match matchNamed(String name) => awardRally(
            createMatch(
              matchId: 'quoting-match',
              createdAt: _origin,
              bestOf: BestOf.three,
              playerA: PlayerRef(id: 'a', fullName: name),
              playerB: const PlayerRef(id: 'b', fullName: 'Player B'),
              firstServer: Side.a,
            ),
            Side.a,
            at: _nextAt(),
          );

      expect(matchToCsv(matchNamed('Farag, Ali')), contains('"Farag, Ali"'));
      expect(matchToCsv(matchNamed('Ali "Bomb" Farag')),
          contains('"Ali ""Bomb"" Farag"'));
    });
  });
}
