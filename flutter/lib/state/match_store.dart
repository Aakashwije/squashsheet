/// Holds the match currently being scored, its redo stack, and the history of
/// completed matches — mirroring all of it to device storage.
///
/// All rules live in `domain/`; this layer only decides *when* a mutation
/// happens and keeps the result durable so backgrounding the app mid-match
/// never loses a rally.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../domain/match.dart';
import '../domain/types.dart';
import '../domain/validation.dart';
import 'match_history.dart';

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
    this.event,
    this.division,
    this.round,
    this.court,
    this.refereeName,
    this.markerName,
  });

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
    Uuid? uuid,
  })  : _preferences = preferences ?? SharedPreferencesAsync(),
        _uuid = uuid ?? const Uuid() {
    _history = historyStorage ??
        MatchHistoryStorage(preferences: _preferences);
  }

  final SharedPreferencesAsync _preferences;
  final Uuid _uuid;
  late final MatchHistoryStorage _history;

  Match? _match;
  MatchState? _state;
  List<Match> _historyEntries = const [];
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
      ]);

      _historyEntries = results[1] as List<Match>;

      final stored = results[0] as String?;
      if (stored != null && stored.isNotEmpty) {
        _setMatch(parseMatchJson(stored), clearRedo: true);
      }
    } catch (_) {
      // Unreadable storage starts the app empty rather than blocking launch.
    } finally {
      _isHydrated = true;
      _syncedCompletionKey = _completionKey;
      notifyListeners();
    }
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

  void startMatch(StartMatchInput input) {
    _commit(
      createMatch(
        matchId: _uuid.v4(),
        createdAt: DateTime.now(),
        bestOf: input.bestOf,
        playerA: input.playerA,
        playerB: input.playerB,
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
  }

  void awardRallyTo(Side winner, [ServiceBox? servedFrom]) {
    final match = _match;
    if (match == null) return;
    _commit(awardRally(match, winner, servedFrom: servedFrom), clearRedo: true);
  }

  void undo() {
    final match = _match;
    if (match == null || match.rallies.isEmpty) return;

    final removed = match.rallies.last;
    _setMatch(undoLastRally(match));
    _redoStack.add(removed);
    _persistCurrent();
    _syncHistoryIfCompletionChanged();
    notifyListeners();
  }

  void redo() {
    final match = _match;
    if (match == null || _redoStack.isEmpty) return;

    final restored = _redoStack.removeLast();
    _setMatch(appendRally(match, restored));
    _persistCurrent();
    _syncHistoryIfCompletionChanged();
    notifyListeners();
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

  void clearMatch() => _commit(null, clearRedo: true);

  Future<void> deleteFromHistory(String matchId) async {
    try {
      _historyEntries = await _history.remove(matchId);
      notifyListeners();
    } catch (_) {
      // Leaves the list as-is if the write fails.
    }
  }

  Future<void> clearHistory() async {
    try {
      _historyEntries = await _history.clear();
      notifyListeners();
    } catch (_) {
      // Leaves the list as-is if the write fails.
    }
  }
}
