/// Renders the real screens so layout and wiring errors surface here rather
/// than on a device.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:squashsheet/domain/types.dart';
import 'package:squashsheet/screens/dashboard_screen.dart';
import 'package:squashsheet/screens/new_match_screen.dart';
import 'package:squashsheet/screens/scoring_screen.dart';
import 'package:squashsheet/state/match_store.dart';
import 'package:squashsheet/theme/app_theme.dart';

const StartMatchInput _setup = StartMatchInput(
  bestOf: BestOf.three,
  playerA: PlayerRef(id: 'a', fullName: 'Ali Farag'),
  playerB: PlayerRef(id: 'b', fullName: 'Nour ElSherbini'),
  firstServer: Side.a,
  firstServiceBox: ServiceBox.right,
);

Widget _host(MatchStore store, Widget child) {
  return ChangeNotifierProvider<MatchStore>.value(
    value: store,
    child: MaterialApp(
      theme: buildTheme(Brightness.light),
      home: child,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MatchStore store;

  setUp(() async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    store = MatchStore(preferences: SharedPreferencesAsync());
    await store.hydrate();
  });

  testWidgets('dashboard renders its empty state', (tester) async {
    await tester.pumpWidget(_host(store, const DashboardScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Every rally. Officially recorded.'), findsOneWidget);

    // The empty-history card sits below the fold on the test viewport.
    await tester.scrollUntilVisible(
      find.text('No completed matches yet'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('No completed matches yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('new match screen renders and gates the start button',
      (tester) async {
    await tester.pumpWidget(_host(store, const NewMatchScreen()));
    await tester.pumpAndSettle();

    // Only one name filled in, so the match cannot start yet.
    await tester.enterText(find.byType(TextField).first, 'Ali Farag');
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Start live scoring'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Start live scoring'));
    await tester.pumpAndSettle();

    expect(store.match, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('scoring screen awards a rally when a panel is tapped',
      (tester) async {
    store.startMatch(_setup);
    await tester.pumpWidget(_host(store, const ScoringScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Ali Farag'), findsOneWidget);
    expect(
      find.text('Game 1 — Ali Farag to serve and choose a box'),
      findsOneWidget,
    );

    await tester.tap(find.text('Ali Farag'));
    await tester.pumpAndSettle();

    expect(store.state?.currentGame.scoreA, 1);
    // A retained the serve, so the box alternates to the left.
    expect(store.state?.serviceBox, ServiceBox.left);
    expect(
      find.text('Ali Farag to serve from the left box'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('scoring screen shows the result once the match is decided',
      (tester) async {
    store.startMatch(_setup);
    for (var rally = 0; rally < 22; rally += 1) {
      store.awardRallyTo(Side.a);
    }

    await tester.pumpWidget(_host(store, const ScoringScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Match complete'), findsOneWidget);
    expect(find.text('2-0 (11-0, 11-0)'), findsOneWidget);
    expect(find.text('New match'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('scoring screen fits a narrow phone and a landscape window',
      (tester) async {
    store.startMatch(_setup);
    store.awardRallyTo(Side.a);

    // Portrait phone, then a short landscape window — the case that used to
    // overflow the oversized score text.
    for (final size in const [Size(1080, 2400), Size(2400, 1080)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 3.0;

      await tester.pumpWidget(_host(store, const ScoringScreen()));
      await tester.pumpAndSettle();

      expect(
        tester.takeException(),
        isNull,
        reason: 'scoring screen overflowed at $size',
      );
    }

    addTearDown(tester.view.reset);
  });

  testWidgets('undo is disabled before a rally is scored', (tester) async {
    store.startMatch(_setup);
    await tester.pumpWidget(_host(store, const ScoringScreen()));
    await tester.pumpAndSettle();

    expect(store.canUndo, isFalse);

    await tester.tap(find.text('Nour ElSherbini'));
    await tester.pumpAndSettle();

    expect(store.canUndo, isTrue);
    expect(store.state?.currentGame.scoreB, 1);
    expect(tester.takeException(), isNull);
  });
}
