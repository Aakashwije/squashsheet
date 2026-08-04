/// Persistence for the player registry.
///
/// Kept separate from match history so a registry write can never rewrite a
/// scorecard, and a corrupt registry can never take the match log with it.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/player.dart';

const String playerDirectoryKey = 'squashsheet:players:v1';

class PlayerDirectoryStorage {
  PlayerDirectoryStorage({SharedPreferencesAsync? preferences})
      : _preferences = preferences ?? SharedPreferencesAsync();

  final SharedPreferencesAsync _preferences;

  Future<PlayerDirectory> load() async {
    final raw = await _preferences.getString(playerDirectoryKey);
    if (raw == null || raw.isEmpty) return PlayerDirectory();

    try {
      return PlayerDirectory.fromJson(jsonDecode(raw));
    } on FormatException {
      // An unreadable registry starts empty; matches are unaffected because
      // resolution falls back to the recorded spelling.
      return PlayerDirectory();
    }
  }

  Future<void> save(PlayerDirectory directory) async {
    await _preferences.setString(
      playerDirectoryKey,
      jsonEncode(directory.toJson()),
    );
  }

  Future<void> clear() => _preferences.remove(playerDirectoryKey);
}
