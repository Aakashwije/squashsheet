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

RallyEvent? rallyFromJson(Object? value) {
  final map = _asMap(value);
  if (map == null) return null;

  final winner = Side.tryParse(map['winner']);
  final servedFrom = ServiceBox.tryParse(map['servedFrom']);
  final at = _asDate(map['atIso']);
  if (winner == null || servedFrom == null || at == null) return null;

  return RallyEvent(winner: winner, servedFrom: servedFrom, at: at);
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
