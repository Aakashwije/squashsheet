/// The per-match pending-sync queue, persisted on the device.
///
/// A referee scores in a basement court with no signal for an hour. Every
/// action is committed locally first and then queued here, so the queue is what
/// survives a backgrounded app, a restart, or a flat battery, and is drained
/// whenever a connection next appears.
///
/// Nothing in this file affects scoring. The local match record remains the
/// source of truth for what is on court.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'cloud_event.dart';

const String cloudSyncKey = 'squashsheet:cloud-sync:v1';

/// A conflict the server reported, held until a human resolves it.
///
/// When the server says another device wrote to this match, the queue stops
/// rather than pushing on: official scoring data is never silently discarded or
/// merged. The pending events stay exactly where they are.
class SyncConflict {
  const SyncConflict({
    required this.serverVersion,
    required this.message,
    required this.detectedAt,
  });

  final int serverVersion;
  final String message;
  final DateTime detectedAt;

  Map<String, Object?> toJson() => {
        'serverVersion': serverVersion,
        'message': message,
        'detectedAtIso': detectedAt.toIso8601String(),
      };

  static SyncConflict? fromJson(Object? value) {
    if (value is! Map<String, Object?>) return null;

    final version = value['serverVersion'];
    final message = value['message'];
    final detectedAt = value['detectedAtIso'];
    if (version is! int || message is! String || detectedAt is! String) {
      return null;
    }

    final parsed = DateTime.tryParse(detectedAt);
    if (parsed == null) return null;

    return SyncConflict(
      serverVersion: version,
      message: message,
      detectedAt: parsed,
    );
  }
}

/// Everything the sync layer knows about one match.
class MatchSyncState {
  const MatchSyncState({
    required this.matchId,
    this.baseVersion = 0,
    this.created = false,
    this.eventIds = const [],
    this.undoneIds = const [],
    this.pending = const [],
    this.nextSequence = 1,
    this.conflict,
  });

  final String matchId;

  /// The server version this device is known to be up to date with. Sent as
  /// `baseVersion`; the server compares it to decide retry versus conflict.
  final int baseVersion;

  /// True once the match exists server-side.
  final bool created;

  /// One cloud event id per entry in the local rally log, by position.
  ///
  /// The local [RallyEvent] carries no id — adding one would change the stored
  /// match format and every record already written. Holding the ids alongside
  /// keeps the local document untouched while still giving undo something
  /// stable to name.
  final List<String> eventIds;

  /// Ids of entries the marker has undone, mirroring the store's redo stack.
  /// A redo pops from here and emits a `restore` for the same id.
  final List<String> undoneIds;

  /// Events not yet accepted by the server, in the order they happened.
  final List<CloudEvent> pending;

  /// Next client sequence number. Monotonic per device and never reused.
  final int nextSequence;

  /// Set when the server reported a competing write. While this is set the
  /// match is not synced.
  final SyncConflict? conflict;

  bool get hasPending => pending.isNotEmpty;

  bool get isBlocked => conflict != null;

  MatchSyncState copyWith({
    int? baseVersion,
    bool? created,
    List<String>? eventIds,
    List<String>? undoneIds,
    List<CloudEvent>? pending,
    int? nextSequence,
    SyncConflict? conflict,
    bool clearConflict = false,
  }) {
    return MatchSyncState(
      matchId: matchId,
      baseVersion: baseVersion ?? this.baseVersion,
      created: created ?? this.created,
      eventIds: eventIds ?? this.eventIds,
      undoneIds: undoneIds ?? this.undoneIds,
      pending: pending ?? this.pending,
      nextSequence: nextSequence ?? this.nextSequence,
      conflict: clearConflict ? null : (conflict ?? this.conflict),
    );
  }

  Map<String, Object?> toJson() => {
        'matchId': matchId,
        'baseVersion': baseVersion,
        'created': created,
        'eventIds': eventIds,
        'undoneIds': undoneIds,
        'pending': [for (final event in pending) event.toJson()],
        'nextSequence': nextSequence,
        if (conflict != null) 'conflict': conflict!.toJson(),
      };

  static MatchSyncState? fromJson(Object? value) {
    if (value is! Map<String, Object?>) return null;

    final matchId = value['matchId'];
    if (matchId is! String || matchId.isEmpty) return null;

    List<String> strings(Object? raw) {
      if (raw is! List) return const [];
      return [for (final entry in raw) if (entry is String) entry];
    }

    final pending = <CloudEvent>[];
    final rawPending = value['pending'];
    if (rawPending is List) {
      for (final entry in rawPending) {
        final event = CloudEvent.fromJson(entry);
        // A queue entry that cannot be read is dropped rather than blocking
        // every later event behind it.
        if (event != null) pending.add(event);
      }
    }

    final baseVersion = value['baseVersion'];
    final nextSequence = value['nextSequence'];

    return MatchSyncState(
      matchId: matchId,
      baseVersion: baseVersion is int ? baseVersion : 0,
      created: value['created'] == true,
      eventIds: strings(value['eventIds']),
      undoneIds: strings(value['undoneIds']),
      pending: pending,
      nextSequence: nextSequence is int && nextSequence > 0 ? nextSequence : 1,
      conflict: SyncConflict.fromJson(value['conflict']),
    );
  }
}

/// Reads and writes the queue.
class SyncQueueStorage {
  SyncQueueStorage({SharedPreferencesAsync? preferences})
      : _preferences = preferences ?? SharedPreferencesAsync();

  final SharedPreferencesAsync _preferences;

  /// Loads every match's sync state, keyed by match id. Unreadable storage
  /// starts empty rather than blocking launch — the same rule the match store
  /// follows.
  Future<Map<String, MatchSyncState>> load() async {
    try {
      final raw = await _preferences.getString(cloudSyncKey);
      if (raw == null || raw.isEmpty) return {};

      final decoded = jsonDecode(raw);
      if (decoded is! List) return {};

      final states = <String, MatchSyncState>{};
      for (final entry in decoded) {
        final state = MatchSyncState.fromJson(entry);
        if (state != null) states[state.matchId] = state;
      }
      return states;
    } catch (_) {
      return {};
    }
  }

  Future<void> save(Map<String, MatchSyncState> states) async {
    final payload = jsonEncode([
      for (final state in states.values) state.toJson(),
    ]);
    await _preferences.setString(cloudSyncKey, payload);
  }

  Future<void> clear() => _preferences.remove(cloudSyncKey);
}
