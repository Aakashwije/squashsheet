import 'package:flutter_test/flutter_test.dart';
import 'package:squashsheet/domain/player.dart';
import 'package:squashsheet/domain/types.dart';

Player _player(String id, String name, {String? club, String? country}) =>
    Player(
      id: id,
      fullName: name,
      club: club,
      country: country,
      createdAt: DateTime.utc(2026, 1, 1),
    );

PlayerRef _ref(String id, String name) => PlayerRef(id: id, fullName: name);

void main() {
  group('name normalisation', () {
    test('folds case, padding, and repeated inner spaces', () {
      expect(normaliseName('Ali Farag'), 'ali farag');
      expect(normaliseName('  ali farag  '), 'ali farag');
      expect(normaliseName('Ali  Farag'), 'ali farag');
      expect(normaliseName('ALI FARAG'), 'ali farag');
    });

    test('keeps genuinely different names apart', () {
      expect(normaliseName('Ali Farag') == normaliseName('Amr Farag'), isFalse);
    });
  });

  group('resolution', () {
    test('resolves by pinned id first', () {
      final directory = PlayerDirectory().add(_player('p1', 'Ali Farag'));

      // Even if the recorded spelling differs, the id wins.
      expect(directory.resolve(_ref('p1', 'A. Farag'))?.id, 'p1');
    });

    test('falls back to the recorded spelling for legacy refs', () {
      final directory = PlayerDirectory().add(_player('p1', 'Ali Farag'));

      // A match written before the registry existed has a random id.
      expect(directory.resolve(_ref('random-uuid', 'ali farag'))?.id, 'p1');
    });

    test('returns null for someone the registry has never seen', () {
      final directory = PlayerDirectory().add(_player('p1', 'Ali Farag'));
      expect(directory.resolve(_ref('x', 'Nour ElSherbini')), isNull);
    });

    test('groups unregistered refs by normalised name, as before', () {
      final directory = PlayerDirectory();
      expect(
        directory.keyFor(_ref('id-1', 'Ali Farag')),
        directory.keyFor(_ref('id-2', 'ali  farag')),
      );
    });
  });

  group('merge', () {
    test('folds one player into another and keeps both spellings resolving',
        () {
      var directory = PlayerDirectory()
          .add(_player('p1', 'Ali Farag'))
          .add(_player('p2', 'A. Farag'));

      directory = directory.merge(fromId: 'p2', intoId: 'p1');

      expect(directory.players, hasLength(1));
      expect(directory.players.single.id, 'p1');
      // Both original spellings now land on the survivor.
      expect(directory.resolve(_ref('x', 'Ali Farag'))?.id, 'p1');
      expect(directory.resolve(_ref('x', 'A. Farag'))?.id, 'p1');
      // A ref pinned to the removed id still resolves, via its spelling.
      expect(directory.resolve(_ref('p2', 'A. Farag'))?.id, 'p1');
    });

    test('keeps detail the surviving record was missing', () {
      var directory = PlayerDirectory()
          .add(_player('p1', 'Ali Farag'))
          .add(_player('p2', 'A. Farag', club: 'Wadi Degla', country: 'EGY'));

      directory = directory.merge(fromId: 'p2', intoId: 'p1');

      expect(directory.byId('p1')?.club, 'Wadi Degla');
      expect(directory.byId('p1')?.country, 'EGY');
    });

    test('does not overwrite detail the survivor already had', () {
      var directory = PlayerDirectory()
          .add(_player('p1', 'Ali Farag', club: 'Heliopolis'))
          .add(_player('p2', 'A. Farag', club: 'Wadi Degla'));

      directory = directory.merge(fromId: 'p2', intoId: 'p1');
      expect(directory.byId('p1')?.club, 'Heliopolis');
    });

    test('chained merges all resolve to the final survivor', () {
      var directory = PlayerDirectory()
          .add(_player('p1', 'Ali Farag'))
          .add(_player('p2', 'A. Farag'))
          .add(_player('p3', 'Farag, Ali'));

      directory = directory.merge(fromId: 'p3', intoId: 'p2');
      directory = directory.merge(fromId: 'p2', intoId: 'p1');

      expect(directory.players, hasLength(1));
      for (final spelling in ['Ali Farag', 'A. Farag', 'Farag, Ali']) {
        expect(directory.resolve(_ref('x', spelling))?.id, 'p1',
            reason: '$spelling should resolve to p1');
      }
    });

    test('is a no-op for unknown or identical ids', () {
      final directory = PlayerDirectory().add(_player('p1', 'Ali Farag'));

      expect(directory.merge(fromId: 'p1', intoId: 'p1').players, hasLength(1));
      expect(directory.merge(fromId: 'nope', intoId: 'p1').players,
          hasLength(1));
      expect(directory.merge(fromId: 'p1', intoId: 'nope').players,
          hasLength(1));
    });
  });

  group('rename', () {
    test('keeps the old spelling resolving to the renamed player', () {
      var directory = PlayerDirectory().add(_player('p1', 'Ali Farag'));

      directory = directory.update(
        directory.byId('p1')!.copyWith(fullName: 'Ali Farag (Sr)'),
      );

      expect(directory.byId('p1')?.fullName, 'Ali Farag (Sr)');
      // Matches already played recorded the old name.
      expect(directory.resolve(_ref('x', 'Ali Farag'))?.id, 'p1');
      expect(directory.resolve(_ref('x', 'Ali Farag (Sr)'))?.id, 'p1');
    });
  });

  group('search', () {
    final directory = PlayerDirectory()
        .add(_player('p1', 'Ali Farag'))
        .add(_player('p2', 'Amr Shabana'))
        .add(_player('p3', 'Nour ElSherbini'));

    test('is case and padding insensitive', () {
      expect(directory.search('  ALI ').single.id, 'p1');
    });

    test('matches inside the name, not just the start', () {
      expect(directory.search('shabana').single.id, 'p2');
    });

    test('ranks prefix matches first', () {
      final results = directory.search('a');
      expect(results.first.fullName.toLowerCase().startsWith('a'), isTrue);
    });

    test('returns nothing for an empty query', () {
      expect(directory.search('   '), isEmpty);
    });
  });

  group('round trip', () {
    test('survives encoding and decoding, merges included', () {
      var directory = PlayerDirectory()
          .add(_player('p1', 'Ali Farag', club: 'Wadi Degla'))
          .add(_player('p2', 'A. Farag'));
      directory = directory.merge(fromId: 'p2', intoId: 'p1');

      final restored = PlayerDirectory.fromJson(directory.toJson());

      expect(restored.players, hasLength(1));
      expect(restored.byId('p1')?.club, 'Wadi Degla');
      expect(restored.resolve(_ref('x', 'A. Farag'))?.id, 'p1');
    });

    test('drops aliases pointing at players that no longer exist', () {
      final restored = PlayerDirectory.fromJson({
        'players': [_player('p1', 'Ali Farag').toJson()],
        'aliases': {'ali farag': 'p1', 'ghost': 'deleted-id'},
      });

      expect(restored.resolve(_ref('x', 'Ali Farag'))?.id, 'p1');
      expect(restored.aliases.containsKey('ghost'), isFalse);
    });

    test('recovers a player whose own alias was missing', () {
      final restored = PlayerDirectory.fromJson({
        'players': [_player('p1', 'Ali Farag').toJson()],
        'aliases': const <String, String>{},
      });

      expect(restored.resolve(_ref('x', 'Ali Farag'))?.id, 'p1');
    });

    test('an unreadable payload yields an empty registry, not a throw', () {
      expect(PlayerDirectory.fromJson('nonsense').isEmpty, isTrue);
      expect(PlayerDirectory.fromJson(null).isEmpty, isTrue);
    });
  });
}
