/// Holds the match currently being scored, its redo stack, and the history of
/// completed matches — mirroring all of it to device storage.
///
/// All rules live in `domain/`; this layer only decides *when* a mutation
/// happens and keeps the result durable so backgrounding the app mid-match
/// never loses a rally.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../cloud/sync_service.dart';
import '../domain/match.dart';
import '../domain/player.dart';
import '../domain/types.dart';
import '../domain/validation.dart';
import 'match_history.dart';
import 'player_directory_storage.dart';

const String currentMatchKey = 'squashsheet:current-match:v1';

/// The setup fields a caller supplies; `matchId` and `createdAt` are minted by
/// the store so screens never invent identity.
class StartMatchInput {
  const StartMatchInput({
    required this.bestOf,
    required this.playerA,
    required this.playerB,
    required this.firstServer,
    this.firstServiceBox,
    this.mode = MatchMode.regular,
    this.event,
    this.division,
    this.round,
    this.court,
    this.refereeName,
    this.markerName,
  });

  final MatchMode mode;
  final BestOf bestOf;
  final PlayerRef playerA;
  final PlayerRef playerB;
  final Side firstServer;
  final ServiceBox? firstServiceBox;
  final String? event;
  final String? division;
  final String? round;
  final String? court;
  final String? refereeName;
  final String? markerName;
}

class MatchStore extends ChangeNotifier {
  MatchStore({
    SharedPreferencesAsync? preferences,
    MatchHistoryStorage? historyStorage,
    PlayerDirectoryStorage? playerStorage,
    Uuid? uuid,
    this.cloud,
  })  : _preferences = preferences ?? SharedPreferencesAsync(),
        _uuid = uuid ?? const Uuid() {
    _history = historyStorage ??
        MatchHistoryStorage(preferences: _preferences);
    _playerStorage =
        playerStorage ?? PlayerDirectoryStorage(preferences: _preferences);
  }

  final SharedPreferencesAsync _preferences;
  final Uuid _uuid;

  /// Optional cloud mirror. Null in a local-only build, and every call through
  /// it happens *after* the local commit, so scoring never waits on a network
  /// and never depends on one.
  final CloudSyncService? cloud;
  late final MatchHistoryStorage _history;
  late final PlayerDirectoryStorage _playerStorage;

  Match? _match;
  MatchState? _state;
  List<Match> _historyEntries = const [];
  PlayerDirectory _directory = PlayerDirectory();
  bool _isHydrated = false;
  final List<RallyEvent> _redoStack = [];

  /// Serialises writes so a burst of rallies cannot interleave and leave a
  /// stale document as the last one written.
  Future<void> _persistQueue = Future.value();

  /// Tracks the last completion state synced to history, so the sync fires on
  /// transitions only — not on every rally.
  String? _syncedCompletionKey;

  Match? get match => _match;

  /// Derived state, recomputed whenever the rally log changes.
  MatchState? get state => _state;

  /// Completed matches, newest first.
  List<Match> get history => _historyEntries;

  /// The player registry: who the club knows about, and which spellings mean
  /// which person.
  PlayerDirectory get directory => _directory;

  List<Player> get players => _directory.players;

  /// False until stored data has been read back.
  bool get isHydrated => _isHydrated;

  bool get canUndo => (_match?.rallies.length ?? 0) > 0;

  bool get canRedo => _redoStack.isNotEmpty;

  /// Reads back the stored match and history. Safe to call once, from startup.
  Future<void> hydrate() async {
    try {
      final results = await Future.wait([
        _preferences.getString(currentMatchKey),
        _history.load(),
        _playerStorage.load(),
      ]);

      _historyEntries = results[1] as List<Match>;
      _directory = results[2] as PlayerDirectory;

      final stored = results[0] as String?;
      if (stored != null && stored.isNotEmpty) {
        _setMatch(parseMatchJson(stored), clearRedo: true);
      }

      await _backfillDirectory();
    } catch (_) {
      // Unreadable storage starts the app empty rather than blocking launch.
    } finally {
      _isHydrated = true;
      _syncedCompletionKey = _completionKey;
      notifyListeners();
    }
  }

  /// Gives every player already in history a registry entry, so a directory
  /// that has never been used still lists everyone the club has played.
  ///
  /// Grouping is by normalised name — the same rule profiles already used —
  /// so this changes who appears, not how they are grouped.
  Future<void> _backfillDirectory() async {
    var directory = _directory;
    var added = false;

    for (final match in _historyEntries) {
      for (final ref in [match.setup.playerA, match.setup.playerB]) {
        if (directory.resolve(ref) != null) continue;
        directory = directory.add(
          Player(
            id: _uuid.v4(),
            fullName: ref.fullName.trim(),
            club: ref.club,
            country: ref.country,
            createdAt: match.setup.createdAt,
          ),
        );
        added = true;
      }
    }

    if (!added) return;
    _directory = directory;
    await _playerStorage.save(directory);
  }

  String? get _completionKey {
    final match = _match;
    if (match == null) return null;
    return '${match.setup.matchId}:${_state?.isComplete ?? false}';
  }

  void _setMatch(Match? match, {bool clearRedo = false}) {
    _match = match;
    _state = match == null ? null : projectMatch(match);
    if (clearRedo) _redoStack.clear();
  }

  /// Applies a mutation, then persists and republishes the result.
  void _commit(Match? match, {bool clearRedo = false}) {
    _setMatch(match, clearRedo: clearRedo);
    _persistCurrent();
    _syncHistoryIfCompletionChanged();
    notifyListeners();
  }

  void _persistCurrent() {
    // Writing before hydration completes would erase a match still being read.
    if (!_isHydrated) return;

    final match = _match;
    final payload = match == null ? null : jsonEncode(match.toJson());

    _persistQueue = _persistQueue.then((_) async {
      if (payload == null) {
        await _preferences.remove(currentMatchKey);
      } else {
        await _preferences.setString(currentMatchKey, payload);
      }
    }).catchError((_) {});
  }

  /// Fires only when a match finishes or is unwound past its deciding rally,
  /// so history holds completed matches and nothing else.
  void _syncHistoryIfCompletionChanged() {
    if (!_isHydrated) return;

    final key = _completionKey;
    if (key == null || key == _syncedCompletionKey) return;
    _syncedCompletionKey = key;

    final match = _match;
    if (match == null) return;
    final isComplete = _state?.isComplete ?? false;

    final pending = isComplete
        ? _history.upsert(match)
        : _history.remove(match.setup.matchId);

    pending.then((entries) {
      _historyEntries = entries;
      notifyListeners();
    }).catchError((_) {});
  }

  /// Returns the registry entry for [ref], creating one if the name is new.
  ///
  /// Called for both players at match start, so a match can never record a
  /// player the directory does not know about.
  Player _registerOrResolve(PlayerRef ref) {
    final existing = _directory.resolve(ref);
    if (existing != null) {
      // Fill in club or country if this is the first time they were given.
      if ((existing.club == null && ref.club != null) ||
          (existing.country == null && ref.country != null)) {
        final updated = existing.copyWith(
          club: existing.club ?? ref.club,
          country: existing.country ?? ref.country,
        );
        _directory = _directory.update(updated);
        return updated;
      }
      return existing;
    }

    final created = Player(
      id: _uuid.v4(),
      fullName: ref.fullName.trim(),
      club: ref.club,
      country: ref.country,
      createdAt: DateTime.now(),
    );
    _directory = _directory.add(created);
    return created;
  }

  void startMatch(StartMatchInput input) {
    final playerA = _registerOrResolve(input.playerA);
    final playerB = _registerOrResolve(input.playerB);
    unawaited(_playerStorage.save(_directory));

    _commit(
      createMatch(
        matchId: _uuid.v4(),
        createdAt: DateTime.now(),
        mode: input.mode,
        bestOf: input.bestOf,
        playerA: playerA.toRef(),
        playerB: playerB.toRef(),
        firstServer: input.firstServer,
        firstServiceBox: input.firstServiceBox,
        event: input.event,
        division: input.division,
        round: input.round,
        court: input.court,
        refereeName: input.refereeName,
        markerName: input.markerName,
      ),
      clearRedo: true,
    );

    final started = _match;
    if (started != null) cloud?.onMatchStarted(started);
  }

  void awardRallyTo(Side winner, [ServiceBox? servedFrom]) {
    final match = _match;
    if (match == null) return;

    final before = match.rallies.length;
    _commit(awardRally(match, winner, servedFrom: servedFrom), clearRedo: true);
    _cloudDidAppend(before);
  }

  void undo() {
    final match = _match;
    if (match == null || match.rallies.isEmpty) return;

    final removed = match.rallies.last;
    _setMatch(undoLastRally(match));
    _redoStack.add(removed);
    _persistCurrent();
    _syncHistoryIfCompletionChanged();

    // The cloud log is append-only, so an undo there is a `void` naming the
    // entry just popped. See backend/docs/undo-redo.md.
    cloud?.onUndone(match);
    notifyListeners();
  }

  void redo() {
    final match = _match;
    if (match == null || _redoStack.isEmpty) return;

    final restored = _redoStack.removeLast();
    final before = match.rallies.length;
    _setMatch(appendRally(match, restored));
    _persistCurrent();
    _syncHistoryIfCompletionChanged();

    // appendRally is a no-op on a decided match; only mirror a real re-append.
    if ((_match?.rallies.length ?? 0) > before) cloud?.onRedone(match);
    notifyListeners();
  }

  /// Records an appeal and its final decision. The scoring impact — stroke,
  /// no let, or a yes-let replay — is applied by the projection. Like a rally,
  /// this invalidates anything on the redo stack.
  void recordAppealDecision({
    required Side by,
    required RefereeDecision decision,
    AppealReason? reason,
    List<RefereeDecision>? votes,
    bool videoReview = false,
    ServiceBox? servedFrom,
  }) {
    final match = _match;
    if (match == null) return;

    final before = match.rallies.length;
    _commit(
      recordAppeal(
        match,
        by: by,
        decision: decision,
        reason: reason,
        votes: votes,
        videoReview: videoReview,
        servedFrom: servedFrom,
      ),
      clearRedo: true,
    );
    _cloudDidAppend(before);
  }

  /// Records a conduct penalty, applying its scoring impact through the
  /// projection — up to awarding the game or the match.
  void recordConductPenalty({
    required Side against,
    required ConductPenalty penalty,
    ConductReason? reason,
  }) {
    final match = _match;
    if (match == null) return;

    final before = match.rallies.length;
    _commit(
      recordConduct(match, against: against, penalty: penalty, reason: reason),
      clearRedo: true,
    );
    _cloudDidAppend(before);
  }

  void recordIncident(MatchIncidentType type, {Side? side, String? note}) {
    final match = _match;
    if (match == null) return;

    _commit(
      match.copyWith(
        incidents: [
          ...match.incidents,
          MatchIncident(
            type: type,
            side: side,
            at: DateTime.now(),
            note: note,
          ),
        ],
      ),
    );
  }

  /// Tells the cloud layer that a log entry was appended.
  ///
  /// The rally count is compared rather than trusted, because several
  /// mutations return the match unchanged — a rally awarded after match point,
  /// for instance — and queueing an event for something that did not happen
  /// would put the two logs permanently out of step.
  void _cloudDidAppend(int ralliesBefore) {
    final cloud = this.cloud;
    final match = _match;
    if (cloud == null || match == null) return;
    if (match.rallies.length <= ralliesBefore) return;
    cloud.onEntryAppended(match);
  }

  void clearMatch() => _commit(null, clearRedo: true);

  Future<void> deleteFromHistory(String matchId) async {
    try {
      _historyEntries = await _history.remove(matchId);
      await cloud?.forget(matchId);
      notifyListeners();
    } catch (_) {
      // Leaves the list as-is if the write fails.
    }
  }

  /// Folds one player into another. Every match that named the duplicate now
  /// resolves to the surviving player; no stored match is rewritten.
  Future<void> mergePlayers({
    required String fromId,
    required String intoId,
  }) async {
    final merged = _directory.merge(fromId: fromId, intoId: intoId);
    if (identical(merged, _directory)) return;

    _directory = merged;
    notifyListeners();
    try {
      await _playerStorage.save(merged);
    } catch (_) {
      // The in-memory registry stays merged; the next write will retry.
    }
  }

  /// Renames a player. The previous spelling keeps resolving to them, so the
  /// matches they already played still find their profile.
  Future<void> renamePlayer(String id, String fullName) async {
    final player = _directory.byId(id);
    final trimmed = fullName.trim();
    if (player == null || trimmed.isEmpty) return;

    _directory = _directory.update(player.copyWith(fullName: trimmed));
    notifyListeners();
    try {
      await _playerStorage.save(_directory);
    } catch (_) {
      // As above — memory is authoritative until the next successful write.
    }
  }

  /// Clears completed matches and the player registry together.
  ///
  /// The registry is built from those matches, so leaving it behind would keep
  /// suggesting players the user believes they have just deleted.
  Future<void> clearHistory() async {
    try {
      _historyEntries = await _history.clear();
      await _playerStorage.clear();
      _directory = PlayerDirectory();
      notifyListeners();
    } catch (_) {
      // Leaves the list as-is if the write fails.
    }
  }
}
