/// Drives the appeal and conduct flows through the real sheets, so the wiring
/// between the scoring screen, the decision UI, and the store is exercised the
/// way a referee would exercise it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:squashsheet/domain/types.dart';
import 'package:squashsheet/screens/scoring_screen.dart';
import 'package:squashsheet/state/match_store.dart';
import 'package:squashsheet/theme/app_theme.dart';

StartMatchInput _setup(MatchMode mode) => StartMatchInput(
      bestOf: BestOf.three,
      mode: mode,
      playerA: const PlayerRef(id: 'a', fullName: 'Ali Farag'),
      playerB: const PlayerRef(id: 'b', fullName: 'Nour ElSherbini'),
      firstServer: Side.a,
      firstServiceBox: ServiceBox.right,
    );

Widget _host(MatchStore store) {
  return ChangeNotifierProvider<MatchStore>.value(
    value: store,
    child: MaterialApp(
      theme: buildTheme(Brightness.light),
      home: const ScoringScreen(),
    ),
  );
}

/// Taps a widget that may be below the fold on the test viewport.
Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// Dismisses the decision announcement overlay.
Future<void> _continue(WidgetTester tester) async {
  await _tap(tester, find.text('Continue'));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MatchStore store;

  Future<void> start(MatchMode mode) async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    store = MatchStore(preferences: SharedPreferencesAsync());
    await store.hydrate();
    store.startMatch(_setup(mode));
  }

  group('regular mode', () {
    setUp(() => start(MatchMode.regular));

    testWidgets('a stroke awards the point to the appealing player',
        (tester) async {
      await tester.pumpWidget(_host(store));
      await tester.pumpAndSettle();

      await _tap(tester, find.text('Appeal · Let'));
      await _tap(tester, find.text('Nour ElSherbini').last);
      await _tap(tester, find.text('Referee decision'));
      await _tap(tester, find.text('Stroke'));

      expect(find.text('Stroke to Nour ElSherbini'), findsOneWidget);
      await _continue(tester);

      expect(store.state!.currentGame.scoreB, 1);
      expect(store.state!.currentGame.scoreA, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a no let awards the point to the opponent', (tester) async {
      await tester.pumpWidget(_host(store));
      await tester.pumpAndSettle();

      await _tap(tester, find.text('Appeal · Let'));
      await _tap(tester, find.text('Nour ElSherbini').last);
      await _tap(tester, find.text('Referee decision'));
      await _tap(tester, find.text('No let'));

      expect(find.text('No let'), findsWidgets);
      await _continue(tester);

      expect(store.state!.currentGame.scoreA, 1);
      expect(store.state!.currentGame.scoreB, 0);
    });

    testWidgets('a yes let leaves the score alone', (tester) async {
      await tester.pumpWidget(_host(store));
      await tester.pumpAndSettle();

      await _tap(tester, find.text('Appeal · Let'));
      await _tap(tester, find.text('Ali Farag').last);
      await _tap(tester, find.text('Referee decision'));
      await _tap(tester, find.text('Yes let'));
      await _continue(tester);

      expect(store.state!.currentGame.scoreA, 0);
      expect(store.state!.currentGame.scoreB, 0);
      expect(store.state!.rallies.single.appeal!.decision,
          RefereeDecision.yesLet);
    });

    testWidgets('the appeal can be cancelled without recording anything',
        (tester) async {
      await tester.pumpWidget(_host(store));
      await tester.pumpAndSettle();

      await _tap(tester, find.text('Appeal · Let'));
      await _tap(tester, find.text('Cancel'));

      expect(store.state!.rallies, isEmpty);
    });

    testWidgets('an appeal can be undone', (tester) async {
      await tester.pumpWidget(_host(store));
      await tester.pumpAndSettle();

      await _tap(tester, find.text('Appeal · Let'));
      await _tap(tester, find.text('Nour ElSherbini').last);
      await _tap(tester, find.text('Referee decision'));
      await _tap(tester, find.text('Stroke'));
      await _continue(tester);
      expect(store.state!.currentGame.scoreB, 1);

      await _tap(tester, find.text('Undo'));
      expect(store.state!.rallies, isEmpty);
      expect(store.state!.currentGame.scoreB, 0);
    });
  });

  group('elite finals mode', () {
    setUp(() => start(MatchMode.eliteFinals));

    /// Walks the private ballot, casting one vote per referee.
    Future<void> castVotes(
      WidgetTester tester,
      List<RefereeDecision> votes,
    ) async {
      for (final vote in votes) {
        await _tap(tester, find.textContaining('I am the'));
        await _tap(tester, find.text(vote.label));
        await _tap(tester, find.text('Submit decision'));
      }
    }

    testWidgets('a majority of strokes returns a stroke', (tester) async {
      await tester.pumpWidget(_host(store));
      await tester.pumpAndSettle();

      await _tap(tester, find.text('Appeal · Let'));
      await _tap(tester, find.text('Nour ElSherbini').last);
      await _tap(tester, find.text('Open referee ballot'));

      await castVotes(tester, const [
        RefereeDecision.stroke,
        RefereeDecision.stroke,
        RefereeDecision.yesLet,
      ]);

      expect(find.text('Stroke to Nour ElSherbini'), findsOneWidget);
      await _continue(tester);

      expect(store.state!.currentGame.scoreB, 1);
      // The individual votes are kept for the admin record only.
      expect(store.state!.rallies.single.appeal!.votes, const [
        RefereeDecision.stroke,
        RefereeDecision.stroke,
        RefereeDecision.yesLet,
      ]);
    });

    testWidgets('three different decisions resolve to a yes let',
        (tester) async {
      await tester.pumpWidget(_host(store));
      await tester.pumpAndSettle();

      await _tap(tester, find.text('Appeal · Let'));
      await _tap(tester, find.text('Ali Farag').last);
      await _tap(tester, find.text('Open referee ballot'));

      await castVotes(tester, const [
        RefereeDecision.noLet,
        RefereeDecision.yesLet,
        RefereeDecision.stroke,
      ]);

      expect(find.text('Yes let'), findsWidgets);
      await _continue(tester);

      expect(store.state!.currentGame.scoreA, 0);
      expect(store.state!.currentGame.scoreB, 0);
      expect(store.state!.rallies.single.appeal!.decision,
          RefereeDecision.yesLet);
    });

    testWidgets('a referee sees the role prompt, not the previous votes',
        (tester) async {
      await tester.pumpWidget(_host(store));
      await tester.pumpAndSettle();

      await _tap(tester, find.text('Appeal · Let'));
      await _tap(tester, find.text('Ali Farag').last);
      await _tap(tester, find.text('Open referee ballot'));

      expect(find.text('I am the Central Referee'), findsOneWidget);

      await _tap(tester, find.text('I am the Central Referee'));
      await _tap(tester, find.text('Stroke'));
      await _tap(tester, find.text('Submit decision'));

      // Handed on: the next referee gets their own hand-over screen, and the
      // first referee's choice is nowhere on it.
      expect(find.text('I am the Side Referee 1'), findsOneWidget);
      expect(find.text('Submitted'), findsOneWidget);
      expect(find.text('Submit decision'), findsNothing);
    });
  });

  group('training mode', () {
    setUp(() => start(MatchMode.training));

    testWidgets('shows the rule rationale before applying the decision',
        (tester) async {
      await tester.pumpWidget(_host(store));
      await tester.pumpAndSettle();

      await _tap(tester, find.text('Appeal · Let'));
      await _tap(tester, find.text('Ali Farag').last);
      await _tap(tester, find.text('Referee decision'));

      // Choosing shows the explanation; the score is untouched until applied.
      await _tap(tester, find.text('Stroke'));
      expect(find.textContaining('prevented the swing'), findsOneWidget);
      expect(store.state!.rallies, isEmpty);

      await _tap(tester, find.text('Apply stroke'));
      expect(store.state!.currentGame.scoreA, 1);
    });
  });

  group('stoppage timers', () {
    setUp(() => start(MatchMode.regular));

    testWidgets('starting an injury clock records the stoppage',
        (tester) async {
      await tester.pumpWidget(_host(store));
      await tester.pumpAndSettle();

      await _tap(tester, find.byIcon(Icons.timer_outlined));
      await _tap(tester, find.text('Injury'));

      // Picking a stoppage alone records nothing — the clock has to start.
      expect(store.match!.incidents, isEmpty);
      expect(find.text('03:00'), findsOneWidget);

      await _tap(tester, find.text('Ali Farag').last);
      await _tap(tester, find.text('Start'));

      expect(store.match!.incidents, hasLength(1));
      expect(store.match!.incidents.single.type, MatchIncidentType.injury);
      expect(store.match!.incidents.single.side, Side.a);
    });

    testWidgets('the clock counts down and is recorded only once',
        (tester) async {
      await tester.pumpWidget(_host(store));
      await tester.pumpAndSettle();

      await _tap(tester, find.byIcon(Icons.timer_outlined));
      await _tap(tester, find.text('Equipment change'));
      await _tap(tester, find.text('Start'));

      await tester.pump(const Duration(seconds: 3));
      expect(find.text('01:27'), findsOneWidget);

      // Pausing and resuming must not log a second stoppage.
      await _tap(tester, find.text('Pause'));
      await _tap(tester, find.text('Start'));
      expect(store.match!.incidents, hasLength(1));

      await _tap(tester, find.text('Done'));
    });

    testWidgets('a routine warm-up clock is not written to the record',
        (tester) async {
      await tester.pumpWidget(_host(store));
      await tester.pumpAndSettle();

      await _tap(tester, find.byIcon(Icons.timer_outlined));
      await _tap(tester, find.text('Warm-up'));
      await _tap(tester, find.text('Start'));

      expect(store.match!.incidents, isEmpty);
      await _tap(tester, find.text('Done'));
    });
  });

  group('layout', () {
    setUp(() => start(MatchMode.eliteFinals));

    // Portrait phone, landscape phone, and a tablet console. The sheets are
    // the tightest surfaces in the app — a full ballot has to fit above the
    // keyboard inset on the shortest viewport we support.
    const viewports = <(String, Size)>[
      ('narrow phone portrait', Size(360, 800)),
      ('phone landscape', Size(800, 360)),
      ('tablet', Size(1024, 1366)),
    ];

    for (final (name, size) in viewports) {
      testWidgets('the appeal flow fits a $name', (tester) async {
        tester.view.physicalSize = size * 3;
        tester.view.devicePixelRatio = 3;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(_host(store));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'scoring screen');

        await _tap(tester, find.text('Appeal · Let'));
        expect(tester.takeException(), isNull, reason: 'appeal request');

        await _tap(tester, find.text('Ali Farag').last);
        await _tap(tester, find.text('Open referee ballot'));
        await _tap(tester, find.text('I am the Central Referee'));
        expect(tester.takeException(), isNull, reason: 'referee ballot');

        await _tap(tester, find.text('Stroke'));
        await _tap(tester, find.text('Submit decision'));
        expect(tester.takeException(), isNull, reason: 'hand-over');
      });
    }

    testWidgets('the scoreboard survives a long player name', (tester) async {
      tester.view.physicalSize = const Size(360, 800) * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);

      store.startMatch(
        const StartMatchInput(
          bestOf: BestOf.five,
          playerA: PlayerRef(
            id: 'a',
            fullName: 'Mohamed Abouelghar-Rodriguez',
          ),
          playerB: PlayerRef(id: 'b', fullName: 'Nouran Gohar El-Tayeb'),
          firstServer: Side.a,
        ),
      );

      await tester.pumpWidget(_host(store));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('conduct penalties', () {
    setUp(() => start(MatchMode.regular));

    testWidgets('a conduct stroke awards a point to the opponent',
        (tester) async {
      await tester.pumpWidget(_host(store));
      await tester.pumpAndSettle();

      await _tap(tester, find.text('Conduct'));
      await _tap(tester, find.text('Ali Farag').last);
      await _tap(tester, find.text('Conduct stroke'));
      await _tap(tester, find.text('Record penalty'));
      await _continue(tester);

      expect(store.state!.currentGame.scoreB, 1);
      expect(store.state!.rallies.single.conduct!.penalty,
          ConductPenalty.stroke);
    });

    testWidgets('a conduct match asks for confirmation before ending the match',
        (tester) async {
      await tester.pumpWidget(_host(store));
      await tester.pumpAndSettle();

      await _tap(tester, find.text('Conduct'));
      await _tap(tester, find.text('Ali Farag').last);
      await _tap(tester, find.text('Conduct match'));
      await _tap(tester, find.text('Record penalty'));

      // Nothing is applied until the second confirmation.
      expect(store.state!.isComplete, isFalse);
      await _tap(tester, find.text('Confirm'));
      await _continue(tester);

      expect(store.state!.isComplete, isTrue);
      expect(store.state!.winner, Side.b);
    });
  });
}
