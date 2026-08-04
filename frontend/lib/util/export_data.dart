/// Plain-data exports of the match record: the canonical JSON document and a
/// spreadsheet-friendly CSV of the timeline. Both are built from the same
/// projection the scorecard uses, so every export tells the same story.
library;

import 'dart:convert';

import '../domain/match.dart';
import '../domain/types.dart';

/// The stored match document, pretty-printed.
String matchToJson(Match match) =>
    const JsonEncoder.withIndent('  ').convert(match.toJson());

String _csvCell(String? value) {
  if (value == null || value.isEmpty) return '';
  if (value.contains(RegExp(r'[",\n]'))) {
    return '"${value.replaceAll('"', '""')}"';
  }
  return value;
}

/// One row per log entry — rallies, appeals, and conduct penalties — with the
/// score after each.
String matchToCsv(Match match) {
  final state = projectMatch(match);
  final setup = state.setup;
  String name(Side? side) =>
      side == null ? '' : playerFor(setup, side).fullName;

  final rows = <List<String?>>[
    [
      'game',
      'rally',
      'timestamp',
      'server',
      'box',
      'point_to',
      'score_a',
      'score_b',
      'appeal_by',
      'appeal_reason',
      'decision',
      'conduct_against',
      'conduct_penalty',
      'conduct_reason',
    ],
    for (final record in state.rallies)
      [
        '${record.gameNo}',
        '${record.rallyNo}',
        record.at.toIso8601String(),
        name(record.server),
        record.servedFrom.wire,
        name(record.winner),
        '${record.scoreA}',
        '${record.scoreB}',
        name(record.appeal?.by),
        record.appeal?.reason?.label,
        record.appeal?.decision.label,
        name(record.conduct?.against),
        record.conduct?.penalty.label,
        record.conduct?.reason?.label,
      ],
  ];

  return rows
      .map((row) => row.map(_csvCell).join(','))
      .join('\n');
}
