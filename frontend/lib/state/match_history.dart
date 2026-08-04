/// Completed matches, kept on the device.
///
/// Entries are stored as whole [Match] documents rather than a summary, so a
/// later scorecard renderer can re-derive everything — including the rally log
/// — from the same canonical record the live screen used.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/match.dart';
import '../domain/types.dart';
import '../domain/validation.dart';

const String historyKey = 'squashsheet:match-history:v1';

/// Oldest entries beyond this are dropped so storage stays bounded.
const int maxHistoryEntries = 200;

List<Match> _newestFirst(List<Match> matches) {
  final sorted = [...matches]
    ..sort((a, b) => lastActivity(b).compareTo(lastActivity(a)));
  return sorted;
}

class MatchHistoryStorage {
  MatchHistoryStorage({SharedPreferencesAsync? preferences})
      : _preferences = preferences ?? SharedPreferencesAsync();

  final SharedPreferencesAsync _preferences;

  Future<List<Match>> load() async {
    final raw = await _preferences.getString(historyKey);
    if (raw == null || raw.isEmpty) return [];

    try {
      final parsed = jsonDecode(raw);
      if (parsed is! List) return [];

      final matches = <Match>[];
      for (final entry in parsed) {
        final match = matchFromJson(entry);
        // Skip only the unreadable entries, so one bad record does not
        // discard the rest of the history.
        if (match != null) matches.add(match);
      }
      return _newestFirst(matches);
    } on FormatException {
      // A corrupt history should not take the app down with it.
      return [];
    }
  }

  Future<List<Match>> _save(List<Match> matches) async {
    final ordered = _newestFirst(matches);
    final capped = ordered.length > maxHistoryEntries
        ? ordered.sublist(0, maxHistoryEntries)
        : ordered;
    await _preferences.setString(
      historyKey,
      jsonEncode([for (final match in capped) match.toJson()]),
    );
    return capped;
  }

  /// Adds a match, replacing any earlier record of the same `matchId`.
  Future<List<Match>> upsert(Match match) async {
    final existing = await load();
    return _save([
      match,
      for (final entry in existing)
        if (entry.setup.matchId != match.setup.matchId) entry,
    ]);
  }

  Future<List<Match>> remove(String matchId) async {
    final existing = await load();
    if (!existing.any((entry) => entry.setup.matchId == matchId)) {
      return existing;
    }
    return _save([
      for (final entry in existing)
        if (entry.setup.matchId != matchId) entry,
    ]);
  }

  Future<List<Match>> clear() async {
    await _preferences.remove(historyKey);
    return [];
  }
}
