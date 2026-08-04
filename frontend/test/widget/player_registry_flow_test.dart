/// The registry as the marker meets it: autocomplete at match setup, and the
/// merge control on the player directory.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:squashsheet/domain/types.dart';
import 'package:squashsheet/screens/new_match_screen.dart';
import 'package:squashsheet/screens/players_screen.dart';
import 'package:squashsheet/state/match_store.dart';
import 'package:squashsheet/theme/app_theme.dart';
import 'package:squashsheet/widgets/layout.dart';

/// Lets the store's real async work finish from inside a `testWidgets` body.
///
/// `testWidgets` runs in a fake-async zone, so a bare `Future.delayed` never
/// fires — the store's writes have to be driven through [WidgetTester.runAsync].
Future<void> _settle(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 10)),
  );
  await tester.pump();
}

StartMatchInput _setup(String nameA, String nameB) => StartMatchInput(
      bestOf: BestOf.three,
      playerA: PlayerRef(id: 'a', fullName: nameA),
      playerB: PlayerRef(id: 'b', fullName: nameB),
      firstServer: Side.a,
      firstServiceBox: ServiceBox.right,
    );

Future<void> _playOut(WidgetTester tester, MatchStore store, Side winner) async {
  for (var rally = 0; rally < 22; rally += 1) {
    store.awardRallyTo(winner);
  }
  await _settle(tester);
}

Widget _host(MatchStore store, Widget child) {
  return ChangeNotifierProvider<MatchStore>.value(
    value: store,
    child: MaterialApp(theme: buildTheme(Brightness.light), home: child),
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

  testWidgets('suggests a known player while typing', (tester) async {
    store.startMatch(_setup('Ali Farag', 'Nour ElSherbini'));
    await _playOut(tester, store, Side.a);

    await tester.pumpWidget(_host(store, const NewMatchScreen()));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'ali');
    await tester.pumpAndSettle();

    // The suggestion overlay offers the registered spelling.
    expect(find.text('Ali Farag'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('choosing a suggestion fills in their club and country',
      (tester) async {
    store.startMatch(
      StartMatchInput(
        bestOf: BestOf.three,
        playerA: const PlayerRef(
          id: 'a',
          fullName: 'Ali Farag',
          club: 'Wadi Degla',
          country: 'EGY',
        ),
        playerB: const PlayerRef(id: 'b', fullName: 'Nour ElSherbini'),
        firstServer: Side.a,
      ),
    );
    await _playOut(tester, store, Side.a);

    await tester.pumpWidget(_host(store, const NewMatchScreen()));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'ali');
    await tester.pumpAndSettle();

    await tester.tap(find.text('Ali Farag').last);
    await tester.pumpAndSettle();

    final club = tester.widget<TextField>(find.byType(TextField).at(1));
    final country = tester.widget<TextField>(find.byType(TextField).at(2));
    expect(club.controller!.text, 'Wadi Degla');
    expect(country.controller!.text, 'EGY');
    expect(tester.takeException(), isNull);
  });

  testWidgets('blocks starting a match with the same player on both sides',
      (tester) async {
    await tester.pumpWidget(_host(store, const NewMatchScreen()));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'Ali Farag');
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(3), 'ali  farag');
    await tester.pumpAndSettle();

    expect(find.text('Both players have the same name.'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('Start live scoring'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Start live scoring'));
    await tester.pumpAndSettle();

    expect(store.match, isNull, reason: 'the match must not start');
    expect(tester.takeException(), isNull);
  });

  testWidgets('merging two spellings combines them into one row',
      (tester) async {
    store.startMatch(_setup('Ali Farag', 'Nour ElSherbini'));
    await _playOut(tester, store, Side.a);
    store.startMatch(_setup('A. Farag', 'Amr Shabana'));
    await _playOut(tester, store, Side.b);

    await tester.pumpWidget(_host(store, const PlayersScreen()));
    await tester.pumpAndSettle();

    // Two rows for the same human, each showing a single match.
    expect(find.text('Ali Farag'), findsOneWidget);
    expect(find.text('A. Farag'), findsOneWidget);
    expect(store.players, hasLength(4));

    // Tap the merge control belonging to the duplicate's own row.
    await tester.tap(
      find.descendant(
        of: find.ancestor(
          of: find.text('A. Farag'),
          matching: find.byType(SurfaceCard),
        ),
        matching: find.text('Merge duplicate'),
      ),
    );
    await tester.pumpAndSettle();

    // Pick the surviving player from the dialog.
    expect(find.textContaining('Merge A. Farag into'), findsOneWidget);
    await tester.tap(find.textContaining('Ali Farag  ·').last);
    await tester.pumpAndSettle();

    // One row now, carrying both matches.
    expect(find.text('A. Farag'), findsNothing);
    expect(find.text('Ali Farag'), findsOneWidget);
    expect(store.players, hasLength(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('directory lists a registered player before they finish a match',
      (tester) async {
    store.startMatch(_setup('Ali Farag', 'Nour ElSherbini'));
    await _settle(tester);

    await tester.pumpWidget(_host(store, const PlayersScreen()));
    await tester.pumpAndSettle();

    // Registered at setup, no completed match yet.
    expect(find.text('Ali Farag'), findsOneWidget);
    expect(find.text('Nour ElSherbini'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
