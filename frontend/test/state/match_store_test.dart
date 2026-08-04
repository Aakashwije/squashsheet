import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:squashsheet/domain/match.dart';
import 'package:squashsheet/domain/types.dart';
import 'package:squashsheet/state/match_store.dart';

const StartMatchInput _setup = StartMatchInput(
  bestOf: BestOf.three,
  playerA: PlayerRef(id: 'a', fullName: 'Ali Farag'),
  playerB: PlayerRef(id: 'b', fullName: 'Nour ElSherbini'),
  firstServer: Side.a,
  firstServiceBox: ServiceBox.right,
);

/// Lets the store's queued writes and history syncs settle.
Future<void> _settle() => Future<void>.delayed(Duration.zero);

/// Best of 3: two straight games settles it.
Future<void> _playOutMatch(MatchStore store, Side winner) async {
  for (var rally = 0; rally < 22; rally += 1) {
    store.awardRallyTo(winner);
  }
  await _settle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferencesAsync preferences;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    preferences = SharedPreferencesAsync();
  });

  Future<MatchStore> renderStore() async {
    final store = MatchStore(preferences: preferences);
    await store.hydrate();
    return store;
  }

  group('MatchStore', () {
    test('starts with no match once hydration finds nothing stored', () async {
      final store = await renderStore();

      expect(store.match, isNull);
      expect(store.state, isNull);
      expect(store.isHydrated, isTrue);
    });

    test('starts a match and derives state from it', () async {
      final store = await renderStore();

      store.startMatch(_setup);

      expect(store.state?.setup.playerA.fullName, 'Ali Farag');
      expect(store.state?.setup.matchId, isNotEmpty);
      expect(store.state?.server, Side.a);
      expect(store.state?.serviceBox, ServiceBox.right);
    });

    test('awards rallies and undoes them', () async {
      final store = await renderStore();

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      store.awardRallyTo(Side.b);

      expect(store.state?.currentGame.scoreA, 1);
      expect(store.state?.currentGame.scoreB, 1);
      expect(store.state?.server, Side.b);

      store.undo();

      expect(store.state?.currentGame.scoreB, 0);
      expect(store.state?.server, Side.a);
    });

    test('does not lose rapid rallies scored back to back', () async {
      final store = await renderStore();

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      store.awardRallyTo(Side.b);
      store.awardRallyTo(Side.a);

      expect(store.match?.rallies, hasLength(3));
      expect(store.state?.currentGame.scoreA, 2);
      expect(store.state?.currentGame.scoreB, 1);
    });

    test('records the box a rally was served from', () async {
      final store = await renderStore();

      store.startMatch(_setup);
      store.awardRallyTo(Side.b, ServiceBox.left);

      expect(store.state?.rallies.first.servedFrom, ServiceBox.left);
    });

    test('persists the match so it survives a restart', () async {
      final store = await renderStore();

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      await _settle();

      final stored = await preferences.getString(currentMatchKey);
      expect(stored, isNotNull);
      expect(
        (jsonDecode(stored!) as Map<String, Object?>)['rallies'],
        hasLength(1),
      );
    });

    test('restores a match in progress on mount', () async {
      final stored = createMatch(
        matchId: 'stored-match',
        createdAt: DateTime.utc(2026, 7, 26, 10),
        bestOf: BestOf.three,
        playerA: const PlayerRef(id: 'a', fullName: 'Ali Farag'),
        playerB: const PlayerRef(id: 'b', fullName: 'Nour ElSherbini'),
        firstServer: Side.a,
        firstServiceBox: ServiceBox.right,
      ).copyWith(
        rallies: [
          RallyEvent(
            winner: Side.a,
            servedFrom: ServiceBox.right,
            at: DateTime.utc(2026, 7, 26, 10, 1),
          ),
        ],
      );
      await preferences.setString(
        currentMatchKey,
        jsonEncode(stored.toJson()),
      );

      final store = await renderStore();

      expect(store.state?.setup.matchId, 'stored-match');
      expect(store.state?.currentGame.scoreA, 1);
    });

    test('ignores a structurally invalid stored match', () async {
      await preferences.setString(
        currentMatchKey,
        jsonEncode({
          'setup': {'matchId': 'broken'},
        }),
      );

      final store = await renderStore();

      expect(store.match, isNull);
      expect(store.state, isNull);
    });

    test('clears the stored match when discarded', () async {
      final store = await renderStore();

      store.startMatch(_setup);
      await _settle();
      store.clearMatch();
      await _settle();

      expect(store.match, isNull);
      expect(await preferences.getString(currentMatchKey), isNull);
    });
  });

  group('redo', () {
    test('is unavailable until something has been undone', () async {
      final store = await renderStore();

      store.startMatch(_setup);
      expect(store.canUndo, isFalse);
      expect(store.canRedo, isFalse);

      store.awardRallyTo(Side.a);
      expect(store.canUndo, isTrue);
      expect(store.canRedo, isFalse);

      store.undo();
      expect(store.canRedo, isTrue);
    });

    test('restores the rally exactly as it was scored', () async {
      final store = await renderStore();

      store.startMatch(_setup);
      store.awardRallyTo(Side.b, ServiceBox.left);

      final original = store.match!.rallies.first.toJson();

      store.undo();
      expect(store.match?.rallies, isEmpty);

      store.redo();
      expect(store.match!.rallies.first.toJson(), original);
      expect(store.canRedo, isFalse);
    });

    test('redoes multiple rallies in the order they were played', () async {
      final store = await renderStore();

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      store.awardRallyTo(Side.b);
      store.awardRallyTo(Side.b);

      store.undo();
      store.undo();
      expect(store.state?.currentGame.scoreA, 1);
      expect(store.state?.currentGame.scoreB, 0);

      store.redo();
      expect(store.state?.currentGame.scoreB, 1);

      store.redo();
      expect(store.state?.currentGame.scoreB, 2);
      expect(store.canRedo, isFalse);
    });

    test('drops the redo stack once a new rally is scored', () async {
      final store = await renderStore();

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      store.undo();
      expect(store.canRedo, isTrue);

      store.awardRallyTo(Side.b);
      expect(store.canRedo, isFalse);
      expect(store.state?.currentGame.scoreB, 1);
    });

    test('drops the redo stack when a new match starts', () async {
      final store = await renderStore();

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      store.undo();

      store.startMatch(_setup);
      expect(store.canRedo, isFalse);
    });
  });

  group('history', () {
    test('saves a match to history when it is decided', () async {
      final store = await renderStore();

      store.startMatch(_setup);
      expect(store.history, isEmpty);

      await _playOutMatch(store, Side.a);
      expect(store.state?.isComplete, isTrue);

      expect(store.history, hasLength(1));
      expect(store.history.first.setup.matchId, store.match?.setup.matchId);
      expect(store.history.first.rallies, hasLength(22));
    });

    test('takes a match back out of history when the deciding rally is undone',
        () async {
      final store = await renderStore();

      store.startMatch(_setup);
      await _playOutMatch(store, Side.a);
      expect(store.history, hasLength(1));

      store.undo();
      await _settle();
      expect(store.state?.isComplete, isFalse);

      expect(store.history, isEmpty);
    });

    test('keeps a completed match in history after a new one is started',
        () async {
      final store = await renderStore();

      store.startMatch(_setup);
      await _playOutMatch(store, Side.a);
      expect(store.history, hasLength(1));

      store.startMatch(_setup);
      store.awardRallyTo(Side.b);
      await _settle();

      expect(store.history, hasLength(1));
    });

    test('restores history on mount and deletes on request', () async {
      final first = await renderStore();
      first.startMatch(_setup);
      await _playOutMatch(first, Side.a);
      expect(first.history, hasLength(1));
      final storedId = first.history.first.setup.matchId;
      first.dispose();

      final store = await renderStore();
      expect(store.history, hasLength(1));

      await store.deleteFromHistory(storedId);
      expect(store.history, isEmpty);
    });
  });
}
