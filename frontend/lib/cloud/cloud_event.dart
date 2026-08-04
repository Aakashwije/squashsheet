/// The cloud event envelope, and the mapping from a local log entry to it.
///
/// The device's log deletes on undo; the cloud log never does. A local undo
/// becomes a `void` event naming the entry it popped, and a redo becomes a
/// `restore`. See `backend/docs/undo-redo.md` for the full mapping and why
/// deletion would break sync idempotency.
library;

import '../domain/types.dart';

enum CloudEventKind {
  rally('rally'),
  appeal('appeal'),
  conduct('conduct'),
  void_('void'),
  restore('restore');

  const CloudEventKind(this.wire);

  final String wire;

  static CloudEventKind? tryParse(Object? value) {
    for (final kind in CloudEventKind.values) {
      if (kind.wire == value) return kind;
    }
    return null;
  }
}

/// One queued event, in the shape `POST /matches/{id}/sync` accepts.
///
/// [id] is generated once, when the marker acts, and never changes. That is
/// what makes a retry safe: the server recognises an event it already holds
/// and reports it as a duplicate instead of appending it twice.
class CloudEvent {
  const CloudEvent({
    required this.id,
    required this.kind,
    required this.clientSequence,
    required this.occurredAt,
    required this.payload,
  });

  final String id;
  final CloudEventKind kind;

  /// Monotonically increasing per device, so the server can reject a batch
  /// that arrived out of order.
  final int clientSequence;

  final DateTime occurredAt;
  final Map<String, Object?> payload;

  Map<String, Object?> toJson() => {
        'id': id,
        'kind': kind.wire,
        'clientSequence': clientSequence,
        'occurredAt': occurredAt.toUtc().toIso8601String(),
        'payload': payload,
      };

  static CloudEvent? fromJson(Object? value) {
    if (value is! Map<String, Object?>) return null;

    final id = value['id'];
    final kind = CloudEventKind.tryParse(value['kind']);
    final sequence = value['clientSequence'];
    final occurredAt = value['occurredAt'];
    final payload = value['payload'];

    if (id is! String || id.isEmpty) return null;
    if (kind == null) return null;
    if (sequence is! int) return null;
    if (occurredAt is! String) return null;
    if (payload is! Map<String, Object?>) return null;

    final parsedAt = DateTime.tryParse(occurredAt);
    if (parsedAt == null) return null;

    return CloudEvent(
      id: id,
      kind: kind,
      clientSequence: sequence,
      occurredAt: parsedAt,
      payload: Map<String, Object?>.from(payload),
    );
  }

  /// Builds the cloud event for a local log entry.
  ///
  /// The kind follows what the entry carries — the same three shapes the store
  /// appends — and the payload holds only the fields that kind allows, because
  /// the server rejects a payload that mixes kinds.
  factory CloudEvent.fromRally({
    required String id,
    required int clientSequence,
    required RallyEvent rally,
  }) {
    final appeal = rally.appeal;
    if (appeal != null) {
      return CloudEvent(
        id: id,
        kind: CloudEventKind.appeal,
        clientSequence: clientSequence,
        occurredAt: rally.at,
        payload: {
          'by': appeal.by.wire,
          'decision': appeal.decision.wire,
          'servedFrom': rally.servedFrom.wire,
          if (appeal.reason != null) 'reason': appeal.reason!.wire,
          if (appeal.votes != null)
            'votes': [for (final vote in appeal.votes!) vote.wire],
          if (appeal.videoReview) 'videoReview': true,
        },
      );
    }

    final conduct = rally.conduct;
    if (conduct != null) {
      return CloudEvent(
        id: id,
        kind: CloudEventKind.conduct,
        clientSequence: clientSequence,
        occurredAt: rally.at,
        payload: {
          'against': conduct.against.wire,
          'penalty': conduct.penalty.wire,
          'servedFrom': rally.servedFrom.wire,
          if (conduct.reason != null) 'reason': conduct.reason!.wire,
        },
      );
    }

    // A plain rally always names its winner; the store never appends one
    // without, and the server rejects it if it somehow arrives.
    return CloudEvent(
      id: id,
      kind: CloudEventKind.rally,
      clientSequence: clientSequence,
      occurredAt: rally.at,
      payload: {
        if (rally.winner != null) 'winner': rally.winner!.wire,
        'servedFrom': rally.servedFrom.wire,
      },
    );
  }

  /// Retracts an earlier scoring event. This is what a local undo becomes.
  factory CloudEvent.voidEvent({
    required String id,
    required int clientSequence,
    required String targetEventId,
    required DateTime occurredAt,
  }) =>
      CloudEvent(
        id: id,
        kind: CloudEventKind.void_,
        clientSequence: clientSequence,
        occurredAt: occurredAt,
        payload: {'targetEventId': targetEventId},
      );

  /// Reinstates a retracted event. This is what a local redo becomes.
  factory CloudEvent.restoreEvent({
    required String id,
    required int clientSequence,
    required String targetEventId,
    required DateTime occurredAt,
  }) =>
      CloudEvent(
        id: id,
        kind: CloudEventKind.restore,
        clientSequence: clientSequence,
        occurredAt: occurredAt,
        payload: {'targetEventId': targetEventId},
      );
}
