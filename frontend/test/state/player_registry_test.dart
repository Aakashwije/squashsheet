/// The registry as the store exposes it, including the bug it exists to fix:
/// two spellings of one person splitting their record in half.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:squashsheet/domain/match.dart';
import 'package:squashsheet/domain/types.dart';
import 'package:squashsheet/state/match_store.dart';

Future<void> _settle() => Future<void>.delayed(Duration.zero);

StartMatchInput _setup(String nameA, String nameB, {String? clubA}) {
  return StartMatchInput(
    bestOf: BestOf.three,
    playerA: PlayerRef(id: 'ignored-a', fullName: nameA, club: clubA),
    playerB: PlayerRef(id: 'ignored-b', fullName: nameB),
    firstServer: Side.a,
    firstServiceBox: ServiceBox.right,
  );
}

/// Best of 3: 22 rallies to one side settles it.
Future<void> _playOut(MatchStore store, Side winner) async {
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

  Future<MatchStore> newStore() async {
    final store = MatchStore(preferences: preferences);
    await store.hydrate();
    return store;
  }

  group('registration', () {
    test('a new match registers both players with stable ids', () async {
      final store = await newStore();

      store.startMatch(_setup('Ali Farag', 'Nour ElSherbini'));
      await _settle();

      expect(store.players, hasLength(2));
      expect(
        store.match!.setup.playerA.id,
        store.directory.findByName('Ali Farag')!.id,
      );
    });

    test('the same player across two matches keeps one id', () async {
      final store = await newStore();

      store.startMatch(_setup('Ali Farag', 'Nour ElSherbini'));
      final firstId = store.match!.setup.playerA.id;
      await _playOut(store, Side.a);

      store.startMatch(_setup('Ali Farag', 'Amr Shabana'));
      await _settle();

      expect(store.match!.setup.playerA.id, firstId);
      expect(store.players, hasLength(3));
    });

    test('a differently-spelled name resolves to the same player', () async {
      final store = await newStore();

      store.startMatch(_setup('Ali Farag', 'Nour ElSherbini'));
      final firstId = store.match!.setup.playerA.id;
      await _playOut(store, Side.a);

      // Typed in a hurry the second time.
      store.startMatch(_setup('  ali  farag ', 'Amr Shabana'));
      await _settle();

      expect(store.match!.setup.playerA.id, firstId);
      // The registry keeps the original spelling for display.
      expect(store.directory.byId(firstId)!.fullName, 'Ali Farag');
    });

    test('club and country fill in the first time they are given', () async {
      final store = await newStore();

      store.startMatch(_setup('Ali Farag', 'Nour ElSherbini'));
      await _playOut(store, Side.a);
      expect(store.directory.findByName('Ali Farag')!.club, isNull);

      store.startMatch(_setup('Ali Farag', 'Amr Shabana', clubA: 'Wadi Degla'));
      await _settle();

      expect(store.directory.findByName('Ali Farag')!.club, 'Wadi Degla');
    });

    test('the registry survives a restart', () async {
      final first = await newStore();
      first.startMatch(_setup('Ali Farag', 'Nour ElSherbini'));
      await _playOut(first, Side.a);
      final id = first.directory.findByName('Ali Farag')!.id;
      first.dispose();

      final second = await newStore();
      expect(second.players, hasLength(2));
      expect(second.directory.findByName('Ali Farag')!.id, id);
    });
  });

  group('backfill', () {
    test('players already in history get registry entries on first run',
        () async {
      // Build history with a store, then wipe only the registry to simulate
      // history that predates it.
      final seed = await newStore();
      seed.startMatch(_setup('Ali Farag', 'Nour ElSherbini'));
      await _playOut(seed, Side.a);
      seed.dispose();
      await preferences.remove('squashsheet:players:v1');

      final store = await newStore();

      expect(store.players, hasLength(2));
      expect(store.directory.findByName('Ali Farag'), isNotNull);
      expect(store.directory.findByName('Nour ElSherbini'), isNotNull);
    });

    test('backfill does not duplicate on a second launch', () async {
      final seed = await newStore();
      seed.startMatch(_setup('Ali Farag', 'Nour ElSherbini'));
      await _playOut(seed, Side.a);
      seed.dispose();

      final second = await newStore();
      second.dispose();
      final third = await newStore();

      expect(third.players, hasLength(2));
    });
  });

  group('merge fixes a split record', () {
    /// The bug: one person entered two ways has their record cut in half, and
    /// their win rate is wrong on both halves.
    Future<MatchStore> storeWithSplitRecord() async {
      final store = await newStore();

      // "Ali Farag" wins one.
      store.startMatch(_setup('Ali Farag', 'Nour ElSherbini'));
      await _playOut(store, Side.a);

      // "A. Farag" — same human, typed differently — loses one.
      store.startMatch(_setup('A. Farag', 'Amr Shabana'));
      await _playOut(store, Side.b);

      return store;
    }

    test('starts split across two profiles', () async {
      final store = await storeWithSplitRecord();

      expect(store.directory.findByName('Ali Farag'), isNotNull);
      expect(store.directory.findByName('A. Farag'), isNotNull);
      expect(
        store.directory.findByName('Ali Farag')!.id,
        isNot(store.directory.findByName('A. Farag')!.id),
      );
      expect(store.history, hasLength(2));
    });

    test('merging combines the record and corrects the win rate', () async {
      final store = await storeWithSplitRecord();
      final keep = store.directory.findByName('Ali Farag')!.id;
      final duplicate = store.directory.findByName('A. Farag')!.id;

      await store.mergePlayers(fromId: duplicate, intoId: keep);

      // Both matches now resolve to the one player.
      var matches = 0;
      var wins = 0;
      for (final match in store.history) {
        final state = projectMatch(match);
        for (final side in Side.values) {
          if (store.directory.keyFor(state.setup.player(side)) != keep) {
            continue;
          }
          matches += 1;
          if (state.winner == side) wins += 1;
        }
      }

      expect(matches, 2, reason: 'both matches belong to one player');
      expect(wins, 1);
      // Before the merge each half showed 100% or 0%; together it is 50%.
      expect((wins / matches * 100).round(), 50);
    });

    test('merging rewrites no stored match', () async {
      final store = await storeWithSplitRecord();
      final before = [
        for (final match in store.history) match.toJson().toString(),
      ];

      await store.mergePlayers(
        fromId: store.directory.findByName('A. Farag')!.id,
        intoId: store.directory.findByName('Ali Farag')!.id,
      );

      final after = [
        for (final match in store.history) match.toJson().toString(),
      ];
      expect(after, before, reason: 'scorecards must be untouched by a merge');
    });

    test('the merge survives a restart', () async {
      final store = await storeWithSplitRecord();
      final keep = store.directory.findByName('Ali Farag')!.id;
      await store.mergePlayers(
        fromId: store.directory.findByName('A. Farag')!.id,
        intoId: keep,
      );
      store.dispose();

      final restarted = await newStore();

      expect(restarted.players, hasLength(3));
      expect(restarted.directory.resolve(
        const PlayerRef(id: 'x', fullName: 'A. Farag'),
      )?.id, keep);
    });

    test('a merged-away spelling reused later resolves to the survivor',
        () async {
      final store = await storeWithSplitRecord();
      final keep = store.directory.findByName('Ali Farag')!.id;
      await store.mergePlayers(
        fromId: store.directory.findByName('A. Farag')!.id,
        intoId: keep,
      );

      // The marker types the old spelling again on a new match.
      store.startMatch(_setup('A. Farag', 'Amr Shabana'));
      await _settle();

      expect(store.match!.setup.playerA.id, keep);
      expect(store.match!.setup.playerA.fullName, 'Ali Farag');
    });
  });

  group('rename', () {
    test('keeps past matches attached to the player', () async {
      final store = await newStore();
      store.startMatch(_setup('Ali Farag', 'Nour ElSherbini'));
      await _playOut(store, Side.a);

      final id = store.directory.findByName('Ali Farag')!.id;
      await store.renamePlayer(id, 'Ali Farag Sr');

      final played = store.history.first.setup.playerA;
      expect(store.directory.resolve(played)?.id, id);
      expect(store.directory.byId(id)!.fullName, 'Ali Farag Sr');
    });
  });
}
