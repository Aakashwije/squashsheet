/// Renders the reporting screens against a populated history, so layout
/// errors on real data surface here rather than on a device.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:squashsheet/domain/types.dart';
import 'package:squashsheet/screens/history_screen.dart';
import 'package:squashsheet/screens/players_screen.dart';
import 'package:squashsheet/screens/scorecard_screen.dart';
import 'package:squashsheet/screens/statistics_screen.dart';
import 'package:squashsheet/screens/tournaments_screen.dart';
import 'package:squashsheet/state/match_store.dart';
import 'package:squashsheet/theme/app_theme.dart';

const StartMatchInput _setup = StartMatchInput(
  bestOf: BestOf.three,
  playerA: PlayerRef(
    id: 'a',
    fullName: 'Ali Farag',
    club: 'Wadi Degla',
    country: 'EGY',
  ),
  playerB: PlayerRef(id: 'b', fullName: 'Nour ElSherbini'),
  firstServer: Side.a,
  firstServiceBox: ServiceBox.right,
  event: 'British Open',
  division: 'Mens',
  round: 'Final',
  court: '1',
  refereeName: 'R. Referee',
);

Widget _host(MatchStore store, Widget child) {
  return ChangeNotifierProvider<MatchStore>.value(
    value: store,
    child: MaterialApp(theme: buildTheme(Brightness.light), home: child),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MatchStore store;

  /// A store holding one completed match, with an incident on the record.
  setUp(() async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    store = MatchStore(preferences: SharedPreferencesAsync());
    await store.hydrate();

    store.startMatch(_setup);
    store.recordIncident(MatchIncidentType.conductWarning, side: Side.b);
    for (var rally = 0; rally < 22; rally += 1) {
      store.awardRallyTo(Side.a);
    }
    await Future<void>.delayed(Duration.zero);
  });

  testWidgets('history lists the completed match', (tester) async {
    await tester.pumpWidget(_host(store, const HistoryScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Ali Farag v Nour ElSherbini'), findsOneWidget);
    expect(find.text('Ali Farag won 2-0'), findsOneWidget);
    expect(find.text('22 rallies'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('scorecard renders the full rally log', (tester) async {
    final matchId = store.history.first.setup.matchId;
    await tester.pumpWidget(_host(store, ScorecardScreen(matchId: matchId)));
    await tester.pumpAndSettle();

    expect(find.text('Match timeline'), findsOneWidget);
    expect(find.text('Best of 3'), findsOneWidget);
    expect(find.text('CONDUCT WARNING'), findsOneWidget);

    // Every rally row is reachable by scrolling to the end of the log.
    await tester.scrollUntilVisible(
      find.text('Delete scorecard'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('scorecard reports a missing match', (tester) async {
    await tester.pumpWidget(
      _host(store, const ScorecardScreen(matchId: 'does-not-exist')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Scorecard not found'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('players screen derives profiles from history', (tester) async {
    await tester.pumpWidget(_host(store, const PlayersScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Ali Farag'), findsOneWidget);
    expect(find.text('EGY · Wadi Degla'), findsOneWidget);
    expect(find.text('Independent player'), findsOneWidget);
    // Winner shows a 100% rate, loser 0%.
    expect(find.text('100%'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('statistics screen renders the rally chart', (tester) async {
    await tester.pumpWidget(_host(store, const StatisticsScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Match intelligence'), findsOneWidget);
    expect(find.text('Rallies per match'), findsOneWidget);
    expect(find.text('22'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tournaments screen groups by event', (tester) async {
    await tester.pumpWidget(_host(store, const TournamentsScreen()));
    await tester.pumpAndSettle();

    expect(find.text('British Open'), findsOneWidget);
    expect(find.text('OFFICIAL'), findsOneWidget);
    expect(find.text('Ali Farag'), findsOneWidget);
    expect(find.text('1 wins'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dense screens fit a narrow phone without overflowing',
      (tester) async {
    // A 360x800 logical viewport — a common Android phone, and the tightest
    // layout the player and scorecard rows have to survive.
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    final matchId = store.history.first.setup.matchId;

    for (final screen in <Widget>[
      const PlayersScreen(),
      const HistoryScreen(),
      const TournamentsScreen(),
      const StatisticsScreen(),
      ScorecardScreen(matchId: matchId),
    ]) {
      await tester.pumpWidget(_host(store, screen));
      await tester.pumpAndSettle();
      expect(
        tester.takeException(),
        isNull,
        reason: '${screen.runtimeType} overflowed at 360px wide',
      );
    }
  });

  testWidgets('empty states render when history is cleared', (tester) async {
    await store.clearHistory();

    await tester.pumpWidget(_host(store, const PlayersScreen()));
    await tester.pumpAndSettle();
    expect(find.text('No player records yet'), findsOneWidget);

    await tester.pumpWidget(_host(store, const TournamentsScreen()));
    await tester.pumpAndSettle();
    expect(find.text('No tournament records yet'), findsOneWidget);

    await tester.pumpWidget(_host(store, const HistoryScreen()));
    await tester.pumpAndSettle();
    expect(find.text('No completed matches yet'), findsOneWidget);

    expect(tester.takeException(), isNull);
  });
}
