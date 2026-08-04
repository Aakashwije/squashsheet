/// Queues local scoring actions for the cloud and drains the queue when there
/// is a connection.
///
/// Two rules shape everything here:
///
/// - **Local first.** Every method is called *after* the match store has
///   already committed and persisted the action. Sync never gates scoring, and
///   a device with no network behaves exactly as it did before this layer
///   existed.
/// - **Never resolve a disagreement silently.** When the server reports a
///   competing write or rejects an event, the queue stops and the problem is
///   surfaced. Official scoring data is not discarded or merged on a guess.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../domain/types.dart';
import 'cloud_client.dart';
import 'cloud_config.dart';
import 'cloud_event.dart';
import 'sync_queue.dart';

const String cloudClientIdKey = 'squashsheet:cloud-client-id:v1';

/// How a flush ended.
enum SyncOutcome {
  /// Nothing to do, or this build has no cloud configured.
  idle,

  /// Everything queued was accepted.
  synced,

  /// The server could not be reached. The queue is intact; try again later.
  offline,

  /// The server disagreed. The queue is intact and the match is blocked until
  /// a human resolves it.
  conflict,

  /// A transient failure. The queue is intact and will be retried.
  failed,
}

class SyncReport {
  const SyncReport({required this.outcome, this.message, this.pending = 0});

  final SyncOutcome outcome;
  final String? message;
  final int pending;

  bool get needsAttention => outcome == SyncOutcome.conflict;
}

/// Turns local match actions into cloud events and pushes them.
///
/// A [ChangeNotifier] so a status indicator can watch it later. There is no UI
/// for it yet, deliberately — this layer is the boundary a cloud UI and a
/// sign-in flow plug into, not the feature itself.
class CloudSyncService extends ChangeNotifier {
  CloudSyncService({
    required this.config,
    CloudClient? client,
    SyncQueueStorage? storage,
    SharedPreferencesAsync? preferences,
    Uuid? uuid,
  })  : _preferences = preferences ?? SharedPreferencesAsync(),
        _uuid = uuid ?? const Uuid() {
    _storage = storage ?? SyncQueueStorage(preferences: _preferences);
    _client = client ?? CloudClient(config: config);
  }

  final CloudConfig config;
  final SharedPreferencesAsync _preferences;
  final Uuid _uuid;
  late final SyncQueueStorage _storage;
  late final CloudClient _client;

  Map<String, MatchSyncState> _states = {};
  String? _clientId;
  bool _isHydrated = false;

  /// Serialises writes so a burst of rallies cannot interleave and leave a
  /// stale queue as the last one written — the same guard the match store uses.
  Future<void> _persistQueue = Future.value();

  bool get enabled => config.enabled;

  bool get isHydrated => _isHydrated;

  /// The stable identifier for this device, sent as `clientId`. It is what
  /// lets a match tell this device's retries from a second device scoring the
  /// same court.
  String? get clientId => _clientId;

  MatchSyncState? stateFor(String matchId) => _states[matchId];

  /// Matches with events still waiting to reach the cloud.
  List<MatchSyncState> get pendingMatches =>
      [for (final state in _states.values) if (state.hasPending) state];

  /// Matches the server disagreed with, waiting on a human.
  List<MatchSyncState> get conflictedMatches =>
      [for (final state in _states.values) if (state.isBlocked) state];

  /// Reads back the queue and the device id. Safe to call once, from startup.
  Future<void> hydrate() async {
    try {
      _states = await _storage.load();

      var id = await _preferences.getString(cloudClientIdKey);
      if (id == null || id.isEmpty) {
        id = _uuid.v4();
        await _preferences.setString(cloudClientIdKey, id);
      }
      _clientId = id;
    } catch (_) {
      // An unreadable queue starts empty rather than blocking launch.
      _states = {};
    } finally {
      _isHydrated = true;
      notifyListeners();
    }
  }

  // --- recording ----------------------------------------------------------

  /// Records a new match. Called after the store has persisted it.
  void onMatchStarted(Match match) {
    if (!enabled) return;
    _update(MatchSyncState(matchId: match.setup.matchId));
  }

  /// Records the entry the store has just appended — a rally, an appeal, or a
  /// conduct penalty.
  ///
  /// The last entry of the local log is read rather than passed in, so this
  /// cannot disagree with what was actually committed.
  void onEntryAppended(Match match) {
    if (!enabled) return;
    if (match.rallies.isEmpty) return;

    final state = _stateFor(match);
    final eventId = _uuid.v4();
    final event = CloudEvent.fromRally(
      id: eventId,
      clientSequence: state.nextSequence,
      rally: match.rallies.last,
    );

    _update(state.copyWith(
      eventIds: [...state.eventIds, eventId],
      pending: [...state.pending, event],
      nextSequence: state.nextSequence + 1,
      // Scoring anything new invalidates the redo stack, exactly as it does
      // locally, so the ids waiting to be restored go with it.
      undoneIds: const [],
    ));
  }

  /// Records an undo. Locally the entry is popped; in the cloud it becomes a
  /// `void` naming the entry that was removed.
  void onUndone(Match match) {
    if (!enabled) return;

    final state = _stateFor(match);
    if (state.eventIds.isEmpty) return;

    final targetId = state.eventIds.last;
    final eventId = _uuid.v4();

    _update(state.copyWith(
      eventIds: state.eventIds.sublist(0, state.eventIds.length - 1),
      undoneIds: [...state.undoneIds, targetId],
      pending: [
        ...state.pending,
        CloudEvent.voidEvent(
          id: eventId,
          clientSequence: state.nextSequence,
          targetEventId: targetId,
          occurredAt: DateTime.now(),
        ),
      ],
      nextSequence: state.nextSequence + 1,
    ));
  }

  /// Records a redo, as a `restore` for the id the undo voided.
  void onRedone(Match match) {
    if (!enabled) return;

    final state = _stateFor(match);
    if (state.undoneIds.isEmpty) return;

    final targetId = state.undoneIds.last;
    final eventId = _uuid.v4();

    _update(state.copyWith(
      eventIds: [...state.eventIds, targetId],
      undoneIds: state.undoneIds.sublist(0, state.undoneIds.length - 1),
      pending: [
        ...state.pending,
        CloudEvent.restoreEvent(
          id: eventId,
          clientSequence: state.nextSequence,
          targetEventId: targetId,
          occurredAt: DateTime.now(),
        ),
      ],
      nextSequence: state.nextSequence + 1,
    ));
  }

  MatchSyncState _stateFor(Match match) =>
      _states[match.setup.matchId] ??
      MatchSyncState(matchId: match.setup.matchId);

  void _update(MatchSyncState state) {
    _states = {..._states, state.matchId: state};
    _persist();
    notifyListeners();
  }

  void _persist() {
    final snapshot = Map<String, MatchSyncState>.from(_states);
    _persistQueue = _persistQueue
        .then((_) => _storage.save(snapshot))
        .catchError((_) {});
  }

  // --- flushing -----------------------------------------------------------

  /// Pushes queued work for one match, or for every match when [matchId] is
  /// null. Safe to call at any time; a failure leaves the queue intact.
  Future<SyncReport> flush({String? matchId, Match? match}) async {
    if (!enabled) return const SyncReport(outcome: SyncOutcome.idle);
    if (!_isHydrated) await hydrate();

    final targets = matchId == null
        ? _states.keys.toList()
        : [if (_states.containsKey(matchId)) matchId];

    var outcome = SyncOutcome.idle;
    String? message;
    var pending = 0;

    for (final id in targets) {
      final report = await _flushOne(id, match);
      pending += report.pending;

      // Report the most serious outcome across the batch.
      if (report.outcome.index > outcome.index) {
        outcome = report.outcome;
        message = report.message;
      }
    }

    return SyncReport(outcome: outcome, message: message, pending: pending);
  }

  Future<SyncReport> _flushOne(String matchId, Match? match) async {
    final existing = _states[matchId];
    if (existing == null) return const SyncReport(outcome: SyncOutcome.idle);

    // Bound to a non-nullable local so the reassignment below keeps its type
    // through the try block.
    var state = existing;

    // A conflicted match is left exactly as it is until someone resolves it.
    if (state.isBlocked) {
      return SyncReport(
        outcome: SyncOutcome.conflict,
        message: state.conflict!.message,
        pending: state.pending.length,
      );
    }

    try {
      if (!state.created) {
        if (match == null || match.setup.matchId != matchId) {
          // The setup is needed to create the match and has not been handed
          // in; try again when the caller passes the match.
          return SyncReport(
            outcome: SyncOutcome.idle,
            pending: state.pending.length,
          );
        }

        final response = await _client.createMatch(
          matchId: matchId,
          setup: cloudSetupPayload(match.setup),
        );
        if (!response.isSuccess) {
          return _handleFailure(state, response);
        }
        state = state.copyWith(created: true);
        _update(state);
      }

      if (state.pending.isEmpty) {
        return const SyncReport(outcome: SyncOutcome.synced);
      }

      final response = await _client.sync(
        matchId: matchId,
        baseVersion: state.baseVersion,
        clientId: _clientId ?? 'unknown-device',
        events: state.pending,
      );

      if (response.isSuccess) {
        return _applySyncResult(state, response);
      }
      return _handleFailure(state, response);
    } on CloudUnreachable {
      // The normal courtside case. Everything stays queued.
      return SyncReport(
        outcome: SyncOutcome.offline,
        pending: state.pending.length,
      );
    }
  }

  SyncReport _applySyncResult(MatchSyncState state, CloudResponse response) {
    final accepted = _stringList(response.body['acceptedEventIds']);
    final duplicates = _stringList(response.body['duplicateEventIds']);
    final rejected = response.body['rejectedEvents'];

    // Accepted and duplicate both mean "the server holds it now". Treating a
    // duplicate as done is what makes a retry after a dropped response
    // converge instead of looping.
    final settled = {...accepted, ...duplicates};
    final remaining = [
      for (final event in state.pending)
        if (!settled.contains(event.id)) event,
    ];

    var next = state.copyWith(
      baseVersion: response.serverVersion ?? state.baseVersion,
      pending: remaining,
    );

    if (rejected is List && rejected.isNotEmpty) {
      // The server could not apply these against its own projection. That is a
      // real disagreement about the record, so it stops the queue and asks for
      // a human rather than dropping a referee's decision.
      final reasons = [
        for (final entry in rejected)
          if (entry is Map<String, Object?> && entry['reason'] is String)
            entry['reason'] as String,
      ];
      next = next.copyWith(
        conflict: SyncConflict(
          serverVersion: response.serverVersion ?? state.baseVersion,
          message: 'The server rejected ${rejected.length} event(s): '
              '${reasons.isEmpty ? 'no reason given' : reasons.first}',
          detectedAt: DateTime.now(),
        ),
      );
      _update(next);
      return SyncReport(
        outcome: SyncOutcome.conflict,
        message: next.conflict!.message,
        pending: next.pending.length,
      );
    }

    _update(next);
    return SyncReport(
      outcome: SyncOutcome.synced,
      pending: next.pending.length,
    );
  }

  SyncReport _handleFailure(MatchSyncState state, CloudResponse response) {
    if (response.isConflict) {
      final next = state.copyWith(
        conflict: SyncConflict(
          serverVersion: response.serverVersion ?? state.baseVersion,
          message: response.errorMessage,
          detectedAt: DateTime.now(),
        ),
      );
      _update(next);
      return SyncReport(
        outcome: SyncOutcome.conflict,
        message: response.errorMessage,
        pending: next.pending.length,
      );
    }

    // 4xx will not fix itself, but the queue is still not thrown away: the
    // events are the referee's record of the match, and losing them silently
    // is worse than carrying them until someone looks.
    return SyncReport(
      outcome: SyncOutcome.failed,
      message: response.errorMessage,
      pending: state.pending.length,
    );
  }

  // --- conflict resolution ------------------------------------------------

  /// Clears a conflict, accepting the server's version as the base and
  /// discarding this device's queued events for that match.
  ///
  /// This is destructive, which is why nothing calls it automatically. It is
  /// the seam a future "the desk already has this match — discard my copy?"
  /// prompt would call once an official has decided.
  Future<void> discardLocalQueue(String matchId, {required int serverVersion}) async {
    final state = _states[matchId];
    if (state == null) return;

    _update(state.copyWith(
      pending: const [],
      baseVersion: serverVersion,
      clearConflict: true,
    ));
  }

  /// Clears a conflict and retries from the server's version, keeping the
  /// queued events. Use when the conflict was transient — the other writer was
  /// this same device, for instance.
  Future<void> retryFromServerVersion(String matchId, {required int serverVersion}) async {
    final state = _states[matchId];
    if (state == null) return;

    _update(state.copyWith(baseVersion: serverVersion, clearConflict: true));
  }

  /// Forgets a match's queue entirely. Called when the local record is deleted.
  Future<void> forget(String matchId) async {
    if (!_states.containsKey(matchId)) return;

    final next = Map<String, MatchSyncState>.from(_states)..remove(matchId);
    _states = next;
    _persist();
    notifyListeners();
  }

  Future<void> clear() async {
    _states = {};
    notifyListeners();
    try {
      await _storage.clear();
    } catch (_) {
      // Memory is authoritative until the next successful write.
    }
  }

  static List<String> _stringList(Object? value) {
    if (value is! List) return const [];
    return [for (final entry in value) if (entry is String) entry];
  }
}

/// Maps a local [MatchSetup] onto the create-match request body.
///
/// The field names differ from the stored JSON on purpose — the API rejects
/// unknown fields, and the stored document carries `matchId` and
/// `createdAtIso`, which the request expresses as `id` and `createdAt`.
Map<String, Object?> cloudSetupPayload(MatchSetup setup) => {
      'bestOf': setup.bestOf.games,
      'mode': setup.mode.wire,
      'playerA': setup.playerA.toJson(),
      'playerB': setup.playerB.toJson(),
      'firstServer': setup.firstServer.wire,
      'firstServiceBox': setup.firstServiceBox.wire,
      'createdAt': setup.createdAt.toUtc().toIso8601String(),
      if (setup.event != null) 'event': setup.event,
      if (setup.division != null) 'division': setup.division,
      if (setup.round != null) 'round': setup.round,
      if (setup.court != null) 'court': setup.court,
      if (setup.refereeName != null) 'refereeName': setup.refereeName,
      if (setup.markerName != null) 'markerName': setup.markerName,
    };
