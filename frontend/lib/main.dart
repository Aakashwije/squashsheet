import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'cloud/cloud_config.dart';
import 'cloud/sync_service.dart';
import 'screens/dashboard_screen.dart';
import 'screens/history_screen.dart';
import 'screens/new_match_screen.dart';
import 'screens/players_screen.dart';
import 'screens/scorecard_screen.dart';
import 'screens/scoring_screen.dart';
import 'screens/statistics_screen.dart';
import 'screens/tournaments_screen.dart';
import 'state/match_store.dart';
import 'theme/app_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // Cloud sync is opt-in per build, via --dart-define. With nothing defined
  // this is null and the app is exactly the local-only app it has always been:
  // no network calls, no queue, no behavioural difference to scoring.
  final config = CloudConfig.fromEnvironment();
  final cloud = config.enabled ? CloudSyncService(config: config) : null;
  if (cloud != null) unawaited(cloud.hydrate());

  final store = MatchStore(cloud: cloud);
  // Storage is read back before the first frame settles; screens show their
  // loading state until `isHydrated` flips.
  unawaited(store.hydrate());

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: store),
        if (cloud != null) ChangeNotifierProvider.value(value: cloud),
      ],
      child: const SquashSheetApp(),
    ),
  );
}

final GoRouter _router = GoRouter(
  routes: [
    GoRoute(
      path: '/',
      builder: (context, state) => const DashboardScreen(),
      routes: [
        GoRoute(
          path: 'new-match',
          builder: (context, state) => const NewMatchScreen(),
        ),
        GoRoute(
          // A custom transition means no iOS swipe-back, so a stray swipe
          // mid-rally cannot leave the scoring screen.
          path: 'scoring',
          pageBuilder: (context, state) => CustomTransitionPage(
            key: state.pageKey,
            child: const ScoringScreen(),
            transitionsBuilder: (context, animation, secondary, child) =>
                FadeTransition(opacity: animation, child: child),
          ),
        ),
        GoRoute(
          path: 'history',
          builder: (context, state) => const HistoryScreen(),
          routes: [
            GoRoute(
              path: ':matchId',
              builder: (context, state) => ScorecardScreen(
                matchId: state.pathParameters['matchId']!,
              ),
            ),
          ],
        ),
        GoRoute(
          path: 'players',
          builder: (context, state) => const PlayersScreen(),
        ),
        GoRoute(
          path: 'statistics',
          builder: (context, state) => const StatisticsScreen(),
        ),
        GoRoute(
          path: 'tournaments',
          builder: (context, state) => const TournamentsScreen(),
        ),
      ],
    ),
  ],
);

class SquashSheetApp extends StatelessWidget {
  const SquashSheetApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: 'Squash Score Sheet',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      routerConfig: _router,
    );
  }
}
