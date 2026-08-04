import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:squashsheet/domain/match.dart';
import 'package:squashsheet/domain/types.dart';
import 'package:squashsheet/state/match_history.dart';

Match _matchAt(String matchId, DateTime playedAt) {
  final match = createMatch(
    matchId: matchId,
    createdAt: playedAt,
    bestOf: BestOf.three,
    playerA: const PlayerRef(id: 'a', fullName: 'Player A'),
    playerB: const PlayerRef(id: 'b', fullName: 'Player B'),
    firstServer: Side.a,
    firstServiceBox: ServiceBox.right,
  );

  return match.copyWith(
    rallies: [
      RallyEvent(
        winner: Side.a,
        servedFrom: ServiceBox.right,
        at: playedAt,
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MatchHistoryStorage storage;
  late SharedPreferencesAsync preferences;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    preferences = SharedPreferencesAsync();
    storage = MatchHistoryStorage(preferences: preferences);
  });

  group('match history storage', () {
    test('is empty before anything is stored', () async {
      expect(await storage.load(), isEmpty);
    });

    test('adds matches and returns them newest first', () async {
      await storage.upsert(_matchAt('older', DateTime.utc(2026, 7, 20, 10)));
      await storage.upsert(_matchAt('newer', DateTime.utc(2026, 7, 24, 10)));

      final history = await storage.load();
      expect(
        [for (final match in history) match.setup.matchId],
        ['newer', 'older'],
      );
    });

    test('replaces an existing entry rather than duplicating it', () async {
      final playedAt = DateTime.utc(2026, 7, 20, 10);
      await storage.upsert(_matchAt('same-id', playedAt));

      final corrected = _matchAt('same-id', playedAt).copyWith(
        rallies: [
          RallyEvent(
            winner: Side.a,
            servedFrom: ServiceBox.right,
            at: playedAt,
          ),
          RallyEvent(
            winner: Side.b,
            servedFrom: ServiceBox.left,
            at: DateTime.utc(2026, 7, 20, 10, 5),
          ),
        ],
      );
      await storage.upsert(corrected);

      final history = await storage.load();
      expect(history, hasLength(1));
      expect(history.first.rallies, hasLength(2));
    });

    test('removes a match by id', () async {
      await storage.upsert(_matchAt('keep', DateTime.utc(2026, 7, 20, 10)));
      await storage.upsert(_matchAt('drop', DateTime.utc(2026, 7, 21, 10)));

      final remaining = await storage.remove('drop');
      expect([for (final match in remaining) match.setup.matchId], ['keep']);
      expect(
        [for (final match in await storage.load()) match.setup.matchId],
        ['keep'],
      );
    });

    test('leaves storage untouched when removing an id that is not there',
        () async {
      await storage.upsert(_matchAt('keep', DateTime.utc(2026, 7, 20, 10)));
      final before = await preferences.getString(historyKey);

      await storage.remove('never-existed');

      expect(await preferences.getString(historyKey), before);
    });

    test('drops the oldest entries once the cap is reached', () async {
      final stored = [
        for (var index = 0; index < maxHistoryEntries + 5; index += 1)
          _matchAt(
            'match-$index',
            DateTime.utc(2026, 1, 1).add(Duration(days: index)),
          ),
      ];
      await preferences.setString(
        historyKey,
        jsonEncode([for (final match in stored) match.toJson()]),
      );

      final history = await storage.upsert(
        _matchAt('brand-new', DateTime.utc(2027, 1, 1, 10)),
      );

      expect(history, hasLength(maxHistoryEntries));
      expect(history.first.setup.matchId, 'brand-new');
      expect(
        history.any((match) => match.setup.matchId == 'match-0'),
        isFalse,
      );
    });

    test('recovers from a corrupt record instead of throwing', () async {
      await preferences.setString(historyKey, 'not json');
      expect(await storage.load(), isEmpty);
    });

    test('clears everything', () async {
      await storage.upsert(_matchAt('one', DateTime.utc(2026, 7, 20, 10)));
      expect(await storage.clear(), isEmpty);
      expect(await storage.load(), isEmpty);
    });
  });
}
