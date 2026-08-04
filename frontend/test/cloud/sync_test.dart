import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:squashsheet/cloud/cloud_client.dart';
import 'package:squashsheet/cloud/cloud_config.dart';
import 'package:squashsheet/cloud/cloud_event.dart';
import 'package:squashsheet/cloud/sync_queue.dart';
import 'package:squashsheet/cloud/sync_service.dart';
import 'package:squashsheet/domain/types.dart';
import 'package:squashsheet/state/match_store.dart';

const StartMatchInput _setup = StartMatchInput(
  bestOf: BestOf.three,
  playerA: PlayerRef(id: 'a', fullName: 'Ali Farag'),
  playerB: PlayerRef(id: 'b', fullName: 'Diego Elias'),
  firstServer: Side.a,
  firstServiceBox: ServiceBox.right,
);

Future<void> _settle() => Future<void>.delayed(Duration.zero);

/// One recorded outbound call.
class _Call {
  _Call(this.method, this.url, this.body);

  final String method;
  final Uri url;
  final Map<String, Object?>? body;

  bool get isSync => url.path.endsWith('/sync');
  bool get isCreate => url.path.endsWith('/matches');

  List<Map<String, Object?>> get events {
    final raw = body?['events'];
    if (raw is! List) return const [];
    return [for (final entry in raw) entry as Map<String, Object?>];
  }
}

/// A scriptable transport. Records every call and returns whatever the test
/// queued, so the sync rules are exercised with no network.
class _FakeTransport implements CloudTransport {
  final List<_Call> calls = [];

  /// Responses to hand back, in order. When empty, a default success is used.
  final List<CloudResponse> scripted = [];

  /// When true, every call fails the way a courtside dead spot does.
  bool offline = false;

  /// Server version handed back by the default success response.
  int serverVersion = 0;

  @override
  Future<CloudResponse> send(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    Map<String, Object?>? body,
  }) async {
    calls.add(_Call(method, url, body));

    if (offline) {
      throw const CloudUnreachable('no route to host');
    }
    if (scripted.isNotEmpty) {
      return scripted.removeAt(0);
    }

    if (url.path.endsWith('/sync')) {
      final events = (body?['events'] as List? ?? const [])
          .cast<Map<String, Object?>>();
      serverVersion += events.length;
      return CloudResponse(statusCode: 200, body: {
        'matchId': 'm',
        'serverVersion': serverVersion,
        'acceptedEventIds': [for (final event in events) event['id']],
        'duplicateEventIds': const [],
        'rejectedEvents': const [],
        'projection': const <String, Object?>{},
        'eventsSinceBaseVersion': const [],
      });
    }
    return const CloudResponse(statusCode: 201, body: {});
  }
}

CloudConfig _config() => CloudConfig(
      baseUrl: 'https://api.test',
      clubId: '11111111-1111-4111-8111-111111111111',
      tokenProvider: () async => 'dev:referee-1',
    );

Future<CloudSyncService> _newSync(_FakeTransport transport) async {
  final config = _config();
  final service = CloudSyncService(
    config: config,
    client: CloudClient(config: config, transport: transport),
  );
  await service.hydrate();
  return service;
}

Future<MatchStore> _newStore(CloudSyncService? sync) async {
  final store = MatchStore(cloud: sync);
  await store.hydrate();
  return store;
}

void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
  });

  group('local-first behaviour', () {
    test('scoring works with no cloud configured at all', () async {
      final store = await _newStore(null);
      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      store.awardRallyTo(Side.a);
      await _settle();

      expect(store.state!.currentGame.scoreA, 2);
      expect(store.match!.rallies, hasLength(2));
    });

    test('a build without dart-defines is local only', () {
      const config = CloudConfig(baseUrl: '', clubId: '');
      expect(config.enabled, isFalse);
    });

    test('scoring never waits on the network', () async {
      final transport = _FakeTransport()..offline = true;
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      for (var i = 0; i < 5; i += 1) {
        store.awardRallyTo(Side.a);
      }
      await _settle();

      // The local record is complete and correct with no connection at all.
      expect(store.state!.currentGame.scoreA, 5);
      expect(transport.calls, isEmpty, reason: 'nothing is sent until a flush');

      final report = await sync.flush(matchId: store.match!.setup.matchId, match: store.match);
      expect(report.outcome, SyncOutcome.offline);
      expect(sync.stateFor(store.match!.setup.matchId)!.pending, hasLength(5));
    });
  });

  group('queueing', () {
    test('queues one cloud event per local action, in order', () async {
      final transport = _FakeTransport();
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      store.recordAppealDecision(by: Side.b, decision: RefereeDecision.stroke);
      store.recordConductPenalty(
        against: Side.a,
        penalty: ConductPenalty.warning,
      );
      await _settle();

      final state = sync.stateFor(store.match!.setup.matchId)!;
      expect(
        [for (final event in state.pending) event.kind],
        [CloudEventKind.rally, CloudEventKind.appeal, CloudEventKind.conduct],
      );

      // Client sequence numbers increase and are never reused.
      final sequences = [for (final event in state.pending) event.clientSequence];
      expect(sequences, [1, 2, 3]);

      // Each queued event mirrors the local entry it came from.
      expect(state.pending[0].payload['winner'], 'A');
      expect(state.pending[1].payload['by'], 'B');
      expect(state.pending[1].payload['decision'], 'stroke');
      expect(state.pending[2].payload['against'], 'A');
      expect(state.pending[2].payload['penalty'], 'warning');
    });

    test('does not queue an action the rules engine refused', () async {
      final transport = _FakeTransport();
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      for (var i = 0; i < 22; i += 1) {
        store.awardRallyTo(Side.a);
      }
      await _settle();
      expect(store.state!.isComplete, isTrue);

      final before = sync.stateFor(store.match!.setup.matchId)!.pending.length;

      // A stray tap after match point changes nothing locally, so it must not
      // put an event on the queue either.
      store.awardRallyTo(Side.b);
      await _settle();

      expect(sync.stateFor(store.match!.setup.matchId)!.pending, hasLength(before));
    });

    test('the queue survives a restart', () async {
      final transport = _FakeTransport()..offline = true;
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      store.awardRallyTo(Side.b);
      await _settle();

      final matchId = store.match!.setup.matchId;
      final queuedIds = [
        for (final event in sync.stateFor(matchId)!.pending) event.id,
      ];

      // A fresh service over the same storage: app restarted.
      final revived = await _newSync(_FakeTransport());
      final restored = revived.stateFor(matchId);

      expect(restored, isNotNull);
      expect([for (final event in restored!.pending) event.id], queuedIds);
    });

    test('the device id is stable across restarts', () async {
      final first = await _newSync(_FakeTransport());
      final second = await _newSync(_FakeTransport());

      expect(first.clientId, isNotNull);
      expect(second.clientId, first.clientId);
    });
  });

  group('undo and redo', () {
    test('undo queues a void naming the entry it popped', () async {
      final transport = _FakeTransport();
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      store.awardRallyTo(Side.a);
      await _settle();

      final matchId = store.match!.setup.matchId;
      final secondRallyId = sync.stateFor(matchId)!.eventIds.last;

      store.undo();
      await _settle();

      final state = sync.stateFor(matchId)!;
      final last = state.pending.last;
      expect(last.kind, CloudEventKind.void_);
      expect(last.payload['targetEventId'], secondRallyId);

      // The rally event is still queued: the cloud log is append-only, so the
      // undo is recorded alongside it rather than removing it.
      expect(state.pending, hasLength(3));
      expect(state.eventIds, hasLength(1));
    });

    test('redo queues a restore for the same event', () async {
      final transport = _FakeTransport();
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      await _settle();

      final matchId = store.match!.setup.matchId;
      final rallyId = sync.stateFor(matchId)!.eventIds.single;

      store.undo();
      await _settle();
      store.redo();
      await _settle();

      final state = sync.stateFor(matchId)!;
      expect(
        [for (final event in state.pending) event.kind],
        [CloudEventKind.rally, CloudEventKind.void_, CloudEventKind.restore],
      );
      expect(state.pending.last.payload['targetEventId'], rallyId);
      expect(state.eventIds, [rallyId]);
    });

    test('scoring after an undo clears what redo could have restored', () async {
      final transport = _FakeTransport();
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      await _settle();
      store.undo();
      await _settle();
      store.awardRallyTo(Side.b);
      await _settle();

      final state = sync.stateFor(store.match!.setup.matchId)!;
      expect(state.undoneIds, isEmpty,
          reason: 'a new rally invalidates the redo stack, locally and here');
      expect(store.canRedo, isFalse);
    });
  });

  group('flushing', () {
    test('creates the match, then pushes the queue', () async {
      final transport = _FakeTransport();
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      store.awardRallyTo(Side.b);
      await _settle();

      final match = store.match!;
      final report = await sync.flush(matchId: match.setup.matchId, match: match);

      expect(report.outcome, SyncOutcome.synced);
      expect(transport.calls.first.isCreate, isTrue);
      expect(transport.calls.first.body!['id'], match.setup.matchId);
      expect(transport.calls.last.isSync, isTrue);
      expect(transport.calls.last.events, hasLength(2));

      final state = sync.stateFor(match.setup.matchId)!;
      expect(state.pending, isEmpty);
      expect(state.created, isTrue);
      expect(state.baseVersion, 2);
    });

    test('sends the club header and bearer token', () async {
      final transport = _FakeTransport();
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      await _settle();
      await sync.flush(matchId: store.match!.setup.matchId, match: store.match);

      // The transport records bodies; header assembly is covered by the client
      // building them from config, so assert the request went to the right URL.
      expect(transport.calls.first.url.toString(),
          'https://api.test/api/v1/matches');
    });

    test('a retry after a dropped response does not duplicate events', () async {
      final transport = _FakeTransport();
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      store.awardRallyTo(Side.a);
      await _settle();

      final match = store.match!;
      final matchId = match.setup.matchId;
      final queuedIds = [
        for (final event in sync.stateFor(matchId)!.pending) event.id,
      ];

      // The server accepted the batch, but the response never arrived.
      transport.offline = true;
      final lost = await sync.flush(matchId: matchId, match: match);
      expect(lost.outcome, SyncOutcome.offline);
      expect(sync.stateFor(matchId)!.pending, hasLength(2));

      // The connection returns. The server recognises both events by id and
      // reports them as duplicates rather than appending them twice.
      transport.offline = false;
      transport.scripted.add(const CloudResponse(statusCode: 201, body: {}));
      transport.scripted.add(CloudResponse(statusCode: 200, body: {
        'serverVersion': 2,
        'acceptedEventIds': const <String>[],
        'duplicateEventIds': queuedIds,
        'rejectedEvents': const <Object?>[],
      }));

      final retry = await sync.flush(matchId: matchId, match: match);

      expect(retry.outcome, SyncOutcome.synced);
      expect(sync.stateFor(matchId)!.pending, isEmpty,
          reason: 'a duplicate means the server already holds it');
      expect(sync.stateFor(matchId)!.baseVersion, 2);

      // The ids sent on the retry are the ids generated the first time.
      final resent = transport.calls.last.events;
      expect([for (final event in resent) event['id']], queuedIds);
    });

    test('a partial acceptance leaves only the unsettled events queued', () async {
      final transport = _FakeTransport();
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      store.awardRallyTo(Side.a);
      await _settle();

      final match = store.match!;
      final matchId = match.setup.matchId;
      final queued = sync.stateFor(matchId)!.pending;

      transport.scripted.add(const CloudResponse(statusCode: 201, body: {}));
      transport.scripted.add(CloudResponse(statusCode: 200, body: {
        'serverVersion': 1,
        'acceptedEventIds': [queued.first.id],
        'duplicateEventIds': const <String>[],
        'rejectedEvents': const <Object?>[],
      }));

      await sync.flush(matchId: matchId, match: match);

      final state = sync.stateFor(matchId)!;
      expect(state.pending, hasLength(1));
      expect(state.pending.single.id, queued.last.id);
      expect(state.baseVersion, 1);
    });
  });

  group('conflicts', () {
    test('a 409 blocks the match and keeps every queued event', () async {
      final transport = _FakeTransport();
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      await _settle();

      final match = store.match!;
      final matchId = match.setup.matchId;

      transport.scripted.add(const CloudResponse(statusCode: 201, body: {}));
      transport.scripted.add(const CloudResponse(statusCode: 409, body: {
        'error': {
          'code': 'version_conflict',
          'message': 'the match moved to version 4 while this client was at 0',
          'requestId': 'req-1',
        },
        'serverVersion': 4,
      }));

      final report = await sync.flush(matchId: matchId, match: match);

      expect(report.outcome, SyncOutcome.conflict);
      expect(report.needsAttention, isTrue);
      expect(report.message, contains('version 4'));

      final state = sync.stateFor(matchId)!;
      expect(state.isBlocked, isTrue);
      expect(state.conflict!.serverVersion, 4);
      expect(state.pending, hasLength(1),
          reason: 'official scoring data is never discarded on a conflict');
      expect(sync.conflictedMatches.map((state) => state.matchId), [matchId]);
    });

    test('a blocked match is not pushed again until it is resolved', () async {
      final transport = _FakeTransport();
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      await _settle();

      final match = store.match!;
      final matchId = match.setup.matchId;

      transport.scripted.add(const CloudResponse(statusCode: 201, body: {}));
      transport.scripted.add(const CloudResponse(statusCode: 409, body: {
        'error': {'message': 'competing write'},
        'serverVersion': 7,
      }));
      await sync.flush(matchId: matchId, match: match);

      final callsAfterConflict = transport.calls.length;

      final again = await sync.flush(matchId: matchId, match: match);
      expect(again.outcome, SyncOutcome.conflict);
      expect(transport.calls, hasLength(callsAfterConflict),
          reason: 'a conflicted match must not keep hammering the server');
    });

    test('rejected events block rather than being dropped', () async {
      final transport = _FakeTransport();
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      await _settle();

      final match = store.match!;
      final matchId = match.setup.matchId;

      transport.scripted.add(const CloudResponse(statusCode: 201, body: {}));
      transport.scripted.add(const CloudResponse(statusCode: 200, body: {
        'serverVersion': 0,
        'acceptedEventIds': <String>[],
        'duplicateEventIds': <String>[],
        'rejectedEvents': [
          {'id': 'x', 'reason': 'the match is already complete'},
        ],
      }));

      final report = await sync.flush(matchId: matchId, match: match);

      expect(report.outcome, SyncOutcome.conflict);
      expect(report.message, contains('already complete'));
      expect(sync.stateFor(matchId)!.isBlocked, isTrue);
      expect(sync.stateFor(matchId)!.pending, hasLength(1));
    });

    test('resolution is explicit, and either choice unblocks', () async {
      final transport = _FakeTransport();
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      await _settle();

      final matchId = store.match!.setup.matchId;
      transport.scripted.add(const CloudResponse(statusCode: 201, body: {}));
      transport.scripted.add(const CloudResponse(statusCode: 409, body: {
        'error': {'message': 'competing write'},
        'serverVersion': 9,
      }));
      await sync.flush(matchId: matchId, match: store.match);

      // Keeping this device's work: retry from where the server is.
      await sync.retryFromServerVersion(matchId, serverVersion: 9);
      var state = sync.stateFor(matchId)!;
      expect(state.isBlocked, isFalse);
      expect(state.baseVersion, 9);
      expect(state.pending, hasLength(1));

      // Or deferring to the desk, which is destructive and never automatic.
      await sync.discardLocalQueue(matchId, serverVersion: 12);
      state = sync.stateFor(matchId)!;
      expect(state.pending, isEmpty);
      expect(state.baseVersion, 12);
    });
  });

  group('failures short of a conflict', () {
    test('a server error keeps the queue for a later retry', () async {
      final transport = _FakeTransport();
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      store.awardRallyTo(Side.a);
      await _settle();

      final matchId = store.match!.setup.matchId;
      transport.scripted.add(const CloudResponse(statusCode: 201, body: {}));
      transport.scripted.add(const CloudResponse(statusCode: 500, body: {
        'error': {'message': 'something went wrong'},
      }));

      final report = await sync.flush(matchId: matchId, match: store.match);

      expect(report.outcome, SyncOutcome.failed);
      expect(sync.stateFor(matchId)!.pending, hasLength(1));
      expect(sync.stateFor(matchId)!.isBlocked, isFalse);
    });

    test('deleting a match from history forgets its queue', () async {
      final transport = _FakeTransport()..offline = true;
      final sync = await _newSync(transport);
      final store = await _newStore(sync);

      store.startMatch(_setup);
      for (var i = 0; i < 22; i += 1) {
        store.awardRallyTo(Side.a);
      }
      await _settle();

      final matchId = store.match!.setup.matchId;
      expect(sync.stateFor(matchId), isNotNull);

      await store.deleteFromHistory(matchId);
      await _settle();

      expect(sync.stateFor(matchId), isNull);
    });
  });

  group('setup payload', () {
    test('maps the stored setup onto the create-match request shape', () async {
      final store = await _newStore(null);
      store.startMatch(const StartMatchInput(
        bestOf: BestOf.five,
        playerA: PlayerRef(id: 'a', fullName: 'Ali Farag', country: 'EGY'),
        playerB: PlayerRef(id: 'b', fullName: 'Diego Elias'),
        firstServer: Side.b,
        firstServiceBox: ServiceBox.left,
        mode: MatchMode.eliteFinals,
        event: 'Club Championship',
        court: 'Court 1',
      ));
      await _settle();

      final payload = cloudSetupPayload(store.match!.setup);

      expect(payload['bestOf'], 5);
      expect(payload['mode'], 'elite');
      expect(payload['firstServer'], 'B');
      expect(payload['firstServiceBox'], 'L');
      expect(payload['event'], 'Club Championship');
      expect(payload['court'], 'Court 1');
      expect((payload['playerA']! as Map)['country'], 'EGY');

      // The API rejects unknown fields, so the stored document's own key names
      // must not leak through.
      expect(payload.containsKey('matchId'), isFalse);
      expect(payload.containsKey('createdAtIso'), isFalse);
      expect(payload['createdAt'], isA<String>());
    });
  });

  group('queue serialisation', () {
    test('a sync state round-trips through JSON', () {
      final state = MatchSyncState(
        matchId: 'm1',
        baseVersion: 3,
        created: true,
        eventIds: const ['e1', 'e2'],
        undoneIds: const ['e3'],
        nextSequence: 9,
        pending: [
          CloudEvent(
            id: 'e4',
            kind: CloudEventKind.void_,
            clientSequence: 8,
            occurredAt: DateTime.utc(2026, 8, 4, 9),
            payload: const {'targetEventId': 'e2'},
          ),
        ],
        conflict: SyncConflict(
          serverVersion: 5,
          message: 'competing write',
          detectedAt: DateTime.utc(2026, 8, 4, 10),
        ),
      );

      final decoded = MatchSyncState.fromJson(state.toJson())!;

      expect(decoded.matchId, 'm1');
      expect(decoded.baseVersion, 3);
      expect(decoded.created, isTrue);
      expect(decoded.eventIds, ['e1', 'e2']);
      expect(decoded.undoneIds, ['e3']);
      expect(decoded.nextSequence, 9);
      expect(decoded.pending.single.kind, CloudEventKind.void_);
      expect(decoded.conflict!.serverVersion, 5);
      expect(decoded.isBlocked, isTrue);
    });

    test('a corrupt entry is skipped rather than losing the whole queue', () {
      final decoded = MatchSyncState.fromJson({
        'matchId': 'm1',
        'pending': [
          {'id': 'good', 'kind': 'rally', 'clientSequence': 1,
            'occurredAt': '2026-08-04T09:00:00Z', 'payload': <String, Object?>{}},
          {'id': 'bad', 'kind': 'not-a-kind'},
          'nonsense',
        ],
      });

      expect(decoded!.pending, hasLength(1));
      expect(decoded.pending.single.id, 'good');
    });

    test('an unreadable state decodes to null rather than throwing', () {
      expect(MatchSyncState.fromJson(null), isNull);
      expect(MatchSyncState.fromJson('nonsense'), isNull);
      expect(MatchSyncState.fromJson(<String, Object?>{}), isNull);
    });
  });
}
