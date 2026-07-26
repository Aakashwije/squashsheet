/// The player registry.
///
/// A [PlayerRef] embedded in a match is a *record of what was typed* at the
/// time. A [Player] is the club's canonical record of a person. Matches keep
/// pointing at whatever they always pointed at; the registry decides which of
/// those refs mean the same human.
///
/// That indirection is deliberate: merging two duplicates rewrites nothing in
/// the stored match documents, so a merge can never corrupt a scorecard.
library;

import 'types.dart';

/// Collapses the spelling differences that would otherwise split one person
/// into several profiles — case, padding, and repeated inner spaces.
String normaliseName(String name) =>
    name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

class Player {
  const Player({
    required this.id,
    required this.fullName,
    required this.createdAt,
    this.club,
    this.country,
  });

  final String id;

  /// The spelling shown everywhere in the app.
  final String fullName;
  final String? club;
  final String? country;
  final DateTime createdAt;

  Player copyWith({String? fullName, String? club, String? country}) => Player(
        id: id,
        fullName: fullName ?? this.fullName,
        club: club ?? this.club,
        country: country ?? this.country,
        createdAt: createdAt,
      );

  /// The ref written into a new match, pinning it to this registry entry.
  PlayerRef toRef() =>
      PlayerRef(id: id, fullName: fullName, club: club, country: country);

  Map<String, Object?> toJson() => {
        'id': id,
        'fullName': fullName,
        if (club != null) 'club': club,
        if (country != null) 'country': country,
        'createdAtIso': createdAt.toIso8601String(),
      };

  static Player? fromJson(Object? value) {
    if (value is! Map<String, Object?>) return null;

    final id = value['id'];
    final fullName = value['fullName'];
    final createdAt = value['createdAtIso'];
    if (id is! String || id.isEmpty) return null;
    if (fullName is! String || fullName.trim().isEmpty) return null;

    final club = value['club'];
    final country = value['country'];
    if (club != null && club is! String) return null;
    if (country != null && country is! String) return null;

    return Player(
      id: id,
      fullName: fullName,
      club: club as String?,
      country: country as String?,
      createdAt: createdAt is String
          ? DateTime.tryParse(createdAt) ?? DateTime.fromMillisecondsSinceEpoch(0)
          : DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

/// The registry: canonical players, plus the normalised spellings that resolve
/// to each of them.
class PlayerDirectory {
  PlayerDirectory({
    List<Player> players = const [],
    Map<String, String> aliases = const {},
  })  : _players = {for (final player in players) player.id: player},
        _aliases = {...aliases};

  final Map<String, Player> _players;

  /// Normalised name to player id. Every player's own name is an alias, so a
  /// match that predates the registry still resolves by what was typed.
  final Map<String, String> _aliases;

  List<Player> get players {
    final all = _players.values.toList()
      ..sort((a, b) => a.fullName.toLowerCase().compareTo(
            b.fullName.toLowerCase(),
          ));
    return List.unmodifiable(all);
  }

  Map<String, String> get aliases => Map.unmodifiable(_aliases);

  bool get isEmpty => _players.isEmpty;

  Player? byId(String id) => _players[id];

  /// Resolves a match's ref to a registry player: by pinned id first, then by
  /// the spelling that was recorded.
  Player? resolve(PlayerRef ref) {
    final pinned = _players[ref.id];
    if (pinned != null) return pinned;

    final aliasId = _aliases[normaliseName(ref.fullName)];
    return aliasId == null ? null : _players[aliasId];
  }

  /// A stable grouping key for a ref, whether or not it is registered.
  ///
  /// Unregistered refs fall back to their normalised name, which is exactly
  /// how profiles were grouped before the registry existed — so history that
  /// has never been touched groups the same way it always did.
  String keyFor(PlayerRef ref) =>
      resolve(ref)?.id ?? 'name:${normaliseName(ref.fullName)}';

  /// The name to display for a ref, preferring the registry's spelling.
  String displayName(PlayerRef ref) => resolve(ref)?.fullName ?? ref.fullName;

  /// Registry players whose name contains [query], best matches first.
  List<Player> search(String query, {int limit = 6}) {
    final needle = normaliseName(query);
    if (needle.isEmpty) return const [];

    final matches = <Player>[];
    for (final player in players) {
      final name = normaliseName(player.fullName);
      if (name.contains(needle)) matches.add(player);
    }

    // Prefix matches are what the marker is usually reaching for.
    matches.sort((a, b) {
      final aPrefix = normaliseName(a.fullName).startsWith(needle);
      final bPrefix = normaliseName(b.fullName).startsWith(needle);
      if (aPrefix != bPrefix) return aPrefix ? -1 : 1;
      return a.fullName.length.compareTo(b.fullName.length);
    });

    return matches.length <= limit ? matches : matches.sublist(0, limit);
  }

  PlayerDirectory _copy({
    Map<String, Player>? players,
    Map<String, String>? aliases,
  }) {
    return PlayerDirectory(
      players: (players ?? _players).values.toList(),
      aliases: aliases ?? _aliases,
    );
  }

  /// Finds the player this name already refers to, or `null`.
  Player? findByName(String name) {
    final id = _aliases[normaliseName(name)];
    return id == null ? null : _players[id];
  }

  /// Adds [player], claiming its name as an alias.
  PlayerDirectory add(Player player) {
    return _copy(
      players: {..._players, player.id: player},
      aliases: {..._aliases, normaliseName(player.fullName): player.id},
    );
  }

  /// Updates a player's details, keeping every alias pointing at them and
  /// claiming the new spelling if the name changed.
  PlayerDirectory update(Player player) {
    if (!_players.containsKey(player.id)) return this;
    return _copy(
      players: {..._players, player.id: player},
      aliases: {..._aliases, normaliseName(player.fullName): player.id},
    );
  }

  /// Folds [fromId] into [intoId]: every spelling that resolved to the first
  /// now resolves to the second, and the duplicate entry is dropped.
  ///
  /// No stored match is modified — resolution does the work at read time.
  PlayerDirectory merge({required String fromId, required String intoId}) {
    final from = _players[fromId];
    final into = _players[intoId];
    if (from == null || into == null || fromId == intoId) return this;

    final players = {..._players}..remove(fromId);
    final aliases = <String, String>{
      for (final entry in _aliases.entries)
        entry.key: entry.value == fromId ? intoId : entry.value,
      normaliseName(from.fullName): intoId,
    };

    // Keep any detail the surviving record was missing.
    players[intoId] = into.copyWith(
      club: into.club ?? from.club,
      country: into.country ?? from.country,
    );

    return _copy(players: players, aliases: aliases);
  }

  Map<String, Object?> toJson() => {
        'players': [for (final player in players) player.toJson()],
        'aliases': _aliases,
      };

  static PlayerDirectory fromJson(Object? value) {
    if (value is! Map<String, Object?>) return PlayerDirectory();

    final rawPlayers = value['players'];
    final players = <Player>[];
    if (rawPlayers is List) {
      for (final entry in rawPlayers) {
        final player = Player.fromJson(entry);
        // Skip unreadable entries rather than losing the whole registry.
        if (player != null) players.add(player);
      }
    }

    final known = {for (final player in players) player.id};
    final aliases = <String, String>{};
    final rawAliases = value['aliases'];
    if (rawAliases is Map) {
      for (final entry in rawAliases.entries) {
        final key = entry.key;
        final id = entry.value;
        if (key is String && id is String && known.contains(id)) {
          aliases[key] = id;
        }
      }
    }

    // A player's own name always resolves to them, even if the stored alias
    // map was truncated or hand-edited.
    for (final player in players) {
      aliases.putIfAbsent(normaliseName(player.fullName), () => player.id);
    }

    return PlayerDirectory(players: players, aliases: aliases);
  }
}
