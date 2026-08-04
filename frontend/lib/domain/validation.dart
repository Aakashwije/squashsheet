/// Tolerant decoding of stored match JSON.
///
/// Anything that fails a check decodes to `null` rather than throwing, so a
/// corrupt or half-written record can never take the app down on launch.
library;

import 'dart:convert';

import 'types.dart';

Map<String, Object?>? _asMap(Object? value) =>
    value is Map<String, Object?> ? value : null;

DateTime? _asDate(Object? value) =>
    value is String ? DateTime.tryParse(value) : null;

String? _asOptionalString(Object? value) => value is String ? value : null;

/// Fails when the key is present but is not a string, so a malformed record is
/// rejected rather than silently losing the field.
bool _optionalStringOk(Object? value) => value == null || value is String;

PlayerRef? playerFromJson(Object? value) {
  final map = _asMap(value);
  if (map == null) return null;

  final id = map['id'];
  final fullName = map['fullName'];
  if (id is! String || id.isEmpty) return null;
  if (fullName is! String || fullName.trim().isEmpty) return null;
  if (!_optionalStringOk(map['club']) || !_optionalStringOk(map['country'])) {
    return null;
  }

  return PlayerRef(
    id: id,
    fullName: fullName,
    club: _asOptionalString(map['club']),
    country: _asOptionalString(map['country']),
  );
}

MatchSetup? setupFromJson(Object? value) {
  final map = _asMap(value);
  if (map == null) return null;

  final matchId = map['matchId'];
  if (matchId is! String || matchId.isEmpty) return null;

  // Records written before match modes existed carry no 'mode' key and are
  // regular matches; a present-but-unknown mode is a corrupt record.
  final rawMode = map['mode'];
  final mode = rawMode == null ? MatchMode.regular : MatchMode.tryParse(rawMode);
  if (mode == null) return null;

  final createdAt = _asDate(map['createdAtIso']);
  final bestOf = BestOf.tryParse(map['bestOf']);
  final playerA = playerFromJson(map['playerA']);
  final playerB = playerFromJson(map['playerB']);
  final firstServer = Side.tryParse(map['firstServer']);
  final firstServiceBox = ServiceBox.tryParse(map['firstServiceBox']);

  if (createdAt == null ||
      bestOf == null ||
      playerA == null ||
      playerB == null ||
      firstServer == null ||
      firstServiceBox == null) {
    return null;
  }

  for (final key in const [
    'event',
    'division',
    'round',
    'court',
    'refereeName',
    'markerName',
  ]) {
    if (!_optionalStringOk(map[key])) return null;
  }

  return MatchSetup(
    matchId: matchId,
    createdAt: createdAt,
    mode: mode,
    bestOf: bestOf,
    playerA: playerA,
    playerB: playerB,
    firstServer: firstServer,
    firstServiceBox: firstServiceBox,
    event: _asOptionalString(map['event']),
    division: _asOptionalString(map['division']),
    round: _asOptionalString(map['round']),
    court: _asOptionalString(map['court']),
    refereeName: _asOptionalString(map['refereeName']),
    markerName: _asOptionalString(map['markerName']),
  );
}

AppealRecord? appealFromJson(Object? value) {
  final map = _asMap(value);
  if (map == null) return null;

  final by = Side.tryParse(map['by']);
  final decision = RefereeDecision.tryParse(map['decision']);
  if (by == null || decision == null) return null;

  final rawReason = map['reason'];
  final reason = rawReason == null ? null : AppealReason.tryParse(rawReason);
  if (rawReason != null && reason == null) return null;

  List<RefereeDecision>? votes;
  final rawVotes = map['votes'];
  if (rawVotes != null) {
    if (rawVotes is! List) return null;
    votes = [];
    for (final entry in rawVotes) {
      final vote = RefereeDecision.tryParse(entry);
      if (vote == null) return null;
      votes.add(vote);
    }
  }

  final rawReview = map['videoReview'];
  if (rawReview != null && rawReview is! bool) return null;

  return AppealRecord(
    by: by,
    decision: decision,
    reason: reason,
    votes: votes,
    videoReview: rawReview == true,
  );
}

ConductRecord? conductFromJson(Object? value) {
  final map = _asMap(value);
  if (map == null) return null;

  final against = Side.tryParse(map['against']);
  final penalty = ConductPenalty.tryParse(map['penalty']);
  if (against == null || penalty == null) return null;

  final rawReason = map['reason'];
  final reason = rawReason == null ? null : ConductReason.tryParse(rawReason);
  if (rawReason != null && reason == null) return null;

  return ConductRecord(against: against, penalty: penalty, reason: reason);
}

RallyEvent? rallyFromJson(Object? value) {
  final map = _asMap(value);
  if (map == null) return null;

  final servedFrom = ServiceBox.tryParse(map['servedFrom']);
  final at = _asDate(map['atIso']);
  if (servedFrom == null || at == null) return null;

  final rawAppeal = map['appeal'];
  final appeal = rawAppeal == null ? null : appealFromJson(rawAppeal);
  if (rawAppeal != null && appeal == null) return null;

  final rawConduct = map['conduct'];
  final conduct = rawConduct == null ? null : conductFromJson(rawConduct);
  if (rawConduct != null && conduct == null) return null;

  // A plain rally must name its winner; only an appeal or conduct entry may
  // legitimately score no point.
  final rawWinner = map['winner'];
  final winner = rawWinner == null ? null : Side.tryParse(rawWinner);
  if (rawWinner != null && winner == null) return null;
  if (winner == null && appeal == null && conduct == null) return null;

  return RallyEvent(
    winner: winner,
    servedFrom: servedFrom,
    at: at,
    appeal: appeal,
    conduct: conduct,
  );
}

MatchIncident? incidentFromJson(Object? value) {
  final map = _asMap(value);
  if (map == null) return null;

  final type = MatchIncidentType.tryParse(map['type']);
  final at = _asDate(map['atIso']);
  if (type == null || at == null) return null;
  if (!_optionalStringOk(map['note'])) return null;

  // `side` is optional, but a present-and-invalid side is a corrupt record.
  final rawSide = map['side'];
  final side = rawSide == null ? null : Side.tryParse(rawSide);
  if (rawSide != null && side == null) return null;

  return MatchIncident(
    type: type,
    side: side,
    at: at,
    note: _asOptionalString(map['note']),
  );
}

/// Decodes a whole match document, or `null` if any part of it is invalid.
Match? matchFromJson(Object? value) {
  final map = _asMap(value);
  if (map == null) return null;

  final setup = setupFromJson(map['setup']);
  if (setup == null) return null;

  final rawRallies = map['rallies'];
  if (rawRallies is! List) return null;

  final rallies = <RallyEvent>[];
  for (final entry in rawRallies) {
    final rally = rallyFromJson(entry);
    if (rally == null) return null;
    rallies.add(rally);
  }

  final rawIncidents = map['incidents'];
  final incidents = <MatchIncident>[];
  if (rawIncidents != null) {
    if (rawIncidents is! List) return null;
    for (final entry in rawIncidents) {
      final incident = incidentFromJson(entry);
      if (incident == null) return null;
      incidents.add(incident);
    }
  }

  return Match(setup: setup, rallies: rallies, incidents: incidents);
}

/// Decodes a match from its stored JSON string.
Match? parseMatchJson(String raw) {
  try {
    return matchFromJson(jsonDecode(raw));
  } on FormatException {
    return null;
  }
}
