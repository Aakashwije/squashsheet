import 'package:flutter_test/flutter_test.dart';
import 'package:squashsheet/domain/match.dart';
import 'package:squashsheet/domain/types.dart';
import 'package:squashsheet/util/scorecard_export.dart';

Match _decidedMatch() {
  var match = createMatch(
    matchId: 'export-test',
    createdAt: DateTime.utc(2026, 7, 26, 10),
    bestOf: BestOf.three,
    playerA: const PlayerRef(
      id: 'a',
      fullName: 'Ali Farag',
      club: 'Wadi Degla',
      country: 'EGY',
    ),
    playerB: const PlayerRef(id: 'b', fullName: 'Nour ElSherbini'),
    firstServer: Side.a,
    firstServiceBox: ServiceBox.right,
    event: 'British Open',
    division: 'Mens',
    round: 'Final',
    court: '1',
    refereeName: 'R. Referee',
  );

  var at = DateTime.utc(2026, 7, 26, 10);
  for (var rally = 0; rally < 22; rally += 1) {
    at = at.add(const Duration(seconds: 45));
    match = awardRally(match, Side.a, at: at);
  }

  return match.copyWith(
    incidents: [
      MatchIncident(
        type: MatchIncidentType.conductWarning,
        side: Side.b,
        at: DateTime.utc(2026, 7, 26, 10, 5),
        note: 'Racket abuse',
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('builds a saveable PDF without needing the network', () async {
    final document = await buildScorecardDocument(_decidedMatch());
    final bytes = await document.save();

    // A real multi-page document, not an empty stub.
    expect(bytes.length, greaterThan(2000));
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  });

  test('renders a match that is still in progress', () async {
    var match = createMatch(
      matchId: 'in-progress',
      createdAt: DateTime.utc(2026, 7, 26, 10),
      bestOf: BestOf.five,
      playerA: const PlayerRef(id: 'a', fullName: 'Player A'),
      playerB: const PlayerRef(id: 'b', fullName: 'Player B'),
      firstServer: Side.a,
    );
    match = awardRally(match, Side.a, at: DateTime.utc(2026, 7, 26, 10, 1));

    final bytes = await (await buildScorecardDocument(match)).save();
    expect(bytes.length, greaterThan(1000));
  });

  test('renders a match with no rallies at all', () async {
    final match = createMatch(
      matchId: 'empty',
      createdAt: DateTime.utc(2026, 7, 26, 10),
      bestOf: BestOf.three,
      playerA: const PlayerRef(id: 'a', fullName: 'Player A'),
      playerB: const PlayerRef(id: 'b', fullName: 'Player B'),
      firstServer: Side.a,
    );

    final bytes = await (await buildScorecardDocument(match)).save();
    expect(bytes.length, greaterThan(1000));
  });

  test('renders names outside Latin-1 without throwing', () async {
    var match = createMatch(
      matchId: 'unicode',
      createdAt: DateTime.utc(2026, 7, 26, 10),
      bestOf: BestOf.three,
      playerA: const PlayerRef(id: 'a', fullName: 'Grégory Gaultier'),
      playerB: const PlayerRef(id: 'b', fullName: 'Mohamed ElShorbagy'),
      firstServer: Side.a,
    );
    match = awardRally(match, Side.a, at: DateTime.utc(2026, 7, 26, 10, 1));

    final bytes = await (await buildScorecardDocument(match)).save();
    expect(bytes.length, greaterThan(1000));
  });
}
