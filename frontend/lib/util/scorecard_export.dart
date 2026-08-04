/// Builds the official match report and hands it to the platform share or
/// print sheet.
///
/// The React Native build rendered HTML and let the OS convert it; here the
/// document is composed directly with the `pdf` package, which keeps the
/// layout under our control and avoids shipping a web view.
library;

import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../domain/match.dart';
import '../domain/types.dart';
import 'format.dart';

const PdfColor _ink = PdfColor.fromInt(0xFF0F172A);
const PdfColor _muted = PdfColor.fromInt(0xFF475569);
const PdfColor _faint = PdfColor.fromInt(0xFF64748B);
const PdfColor _accent = PdfColor.fromInt(0xFF10B981);
const PdfColor _brandGreen = PdfColor.fromInt(0xFF34D399);
const PdfColor _line = PdfColor.fromInt(0xFFE2E8F0);
const PdfColor _wash = PdfColor.fromInt(0xFFF8FAFC);

String _orDash(String? value) =>
    value == null || value.trim().isEmpty ? '—' : value;

pw.Widget _metaCell(String label, String value) {
  return pw.Container(
    padding: const pw.EdgeInsets.all(10),
    decoration: pw.BoxDecoration(
      border: pw.Border.all(color: _line),
      borderRadius: pw.BorderRadius.circular(12),
    ),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(label, style: const pw.TextStyle(fontSize: 8, color: _muted)),
        pw.SizedBox(height: 3),
        pw.Text(
          value,
          style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
        ),
      ],
    ),
  );
}

pw.Widget _sectionTitle(String text) => pw.Padding(
      padding: const pw.EdgeInsets.only(top: 20, bottom: 8),
      child: pw.Text(
        text,
        style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold),
      ),
    );

pw.TableRow _headerRow(List<String> cells) {
  return pw.TableRow(
    decoration: const pw.BoxDecoration(color: _wash),
    children: [
      for (final cell in cells)
        pw.Padding(
          padding: const pw.EdgeInsets.all(6),
          child: pw.Text(
            cell,
            style: pw.TextStyle(
              fontSize: 9,
              color: _muted,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
        ),
    ],
  );
}

pw.TableRow _bodyRow(List<String> cells) {
  return pw.TableRow(
    children: [
      for (final cell in cells)
        pw.Padding(
          padding: const pw.EdgeInsets.all(6),
          child: pw.Text(cell, style: const pw.TextStyle(fontSize: 9)),
        ),
    ],
  );
}

/// The decision column: the appeal or conduct outcome for entries that have
/// one, and an empty cell for a plainly-played rally.
String _decisionNote(MatchSetup setup, RallyRecord rally) {
  final appeal = rally.appeal;
  if (appeal != null) {
    final reason = appeal.reason == null ? '' : ' (${appeal.reason!.label})';
    return '${appeal.decision.label} · '
        '${playerFor(setup, appeal.by).fullName}$reason';
  }

  final conduct = rally.conduct;
  if (conduct != null) {
    final reason = conduct.reason == null ? '' : ' (${conduct.reason!.label})';
    return '${conduct.penalty.label} · '
        '${playerFor(setup, conduct.against).fullName}$reason';
  }

  return '';
}

/// Roboto, bundled as an asset. The PDF standard fonts cannot draw an en dash
/// or an accented name, and fetching a web font would make exporting a
/// scorecard fail courtside with no network — so the font ships with the app.
Future<pw.ThemeData> _scorecardTheme() async {
  final regular = await rootBundle.load('assets/fonts/Roboto-Regular.ttf');
  final bold = await rootBundle.load('assets/fonts/Roboto-Bold.ttf');

  return pw.ThemeData.withFont(
    base: pw.Font.ttf(regular),
    bold: pw.Font.ttf(bold),
  );
}

/// Renders the full scorecard: header, meta grid, games, every rally, and any
/// official decisions.
Future<pw.Document> buildScorecardDocument(Match match) async {
  final theme = await _scorecardTheme();
  final state = projectMatch(match);
  final setup = state.setup;
  final winner = state.winner == null
      ? 'In progress'
      : playerFor(setup, state.winner!).fullName;

  final document = pw.Document(
    title: '${setup.playerA.fullName} vs ${setup.playerB.fullName}',
    author: 'Squash Score Sheet',
  );

  document.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      theme: theme,
      build: (context) => [
        pw.Container(
          width: double.infinity,
          padding: const pw.EdgeInsets.all(24),
          decoration: pw.BoxDecoration(
            color: _ink,
            borderRadius: pw.BorderRadius.circular(18),
          ),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                'SQUASH SCORE SHEET · OFFICIAL MATCH REPORT',
                style: pw.TextStyle(
                  fontSize: 9,
                  color: _brandGreen,
                  fontWeight: pw.FontWeight.bold,
                  letterSpacing: 1.6,
                ),
              ),
              pw.SizedBox(height: 8),
              pw.Text(
                '${setup.playerA.fullName} vs ${setup.playerB.fullName}',
                style: pw.TextStyle(
                  fontSize: 26,
                  color: PdfColors.white,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
              pw.SizedBox(height: 4),
              pw.Text(
                '$winner won · ${state.gamesWonA}–${state.gamesWonB} · '
                '${formatGameSummary(state)}',
                style: pw.TextStyle(
                  fontSize: 16,
                  color: _accent,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
        pw.SizedBox(height: 16),
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Expanded(child: _metaCell('Event', _orDash(setup.event))),
            pw.SizedBox(width: 8),
            pw.Expanded(
              child: _metaCell(
                'Division / Round',
                _orDash([setup.division, setup.round]
                    .where((part) => part != null && part.trim().isNotEmpty)
                    .join(' · ')),
              ),
            ),
            pw.SizedBox(width: 8),
            pw.Expanded(child: _metaCell('Court', _orDash(setup.court))),
            pw.SizedBox(width: 8),
            pw.Expanded(
              child: _metaCell(
                'Official',
                _orDash(setup.refereeName ?? setup.markerName),
              ),
            ),
          ],
        ),
        _sectionTitle('Games'),
        pw.Table(
          border: pw.TableBorder(
            horizontalInside: const pw.BorderSide(color: _line),
            bottom: const pw.BorderSide(color: _line),
          ),
          columnWidths: const {
            0: pw.FlexColumnWidth(2),
            1: pw.FlexColumnWidth(2),
            2: pw.FlexColumnWidth(3),
            3: pw.FlexColumnWidth(2),
          },
          children: [
            _headerRow(const ['Game', 'Score', 'Winner', 'Duration']),
            for (final game in state.completedGames)
              _bodyRow([
                'Game ${game.gameNo}',
                '${game.scoreA}–${game.scoreB}',
                playerFor(setup, game.winner!).fullName,
                formatDuration(game.startedAt, game.endedAt) ?? '—',
              ]),
          ],
        ),
        _sectionTitle('Match timeline'),
        pw.Table(
          border: pw.TableBorder(
            horizontalInside: const pw.BorderSide(color: _line),
            bottom: const pw.BorderSide(color: _line),
          ),
          columnWidths: const {
            0: pw.FlexColumnWidth(1.4),
            1: pw.FlexColumnWidth(3),
            2: pw.FlexColumnWidth(1),
            3: pw.FlexColumnWidth(3),
            4: pw.FlexColumnWidth(1.6),
            5: pw.FlexColumnWidth(3),
          },
          children: [
            _headerRow(
              const ['Rally', 'Server', 'Box', 'Point to', 'Score', 'Decision'],
            ),
            for (final rally in state.rallies)
              _bodyRow([
                '${rally.gameNo}.${rally.rallyNo}',
                playerFor(setup, rally.server).fullName,
                rally.servedFrom.wire,
                rally.winner == null
                    ? '—'
                    : playerFor(setup, rally.winner!).fullName,
                '${rally.scoreA}–${rally.scoreB}',
                _decisionNote(setup, rally),
              ]),
          ],
        ),
        if (match.incidents.isNotEmpty) ...[
          _sectionTitle('Official decisions'),
          for (final incident in match.incidents)
            pw.Bullet(
              text: '${formatDateTime(incident.at)} · ${incident.type.label}'
                  '${incident.side == null ? '' : ' · ${playerFor(setup, incident.side!).fullName}'}'
                  '${incident.note == null ? '' : ' · ${incident.note}'}',
              style: const pw.TextStyle(fontSize: 9),
            ),
        ],
        pw.SizedBox(height: 24),
        pw.Text(
          'Generated by Squash Score Sheet · Professional Match Scoring. '
          'Simplified. · ${formatDateTime(DateTime.now())}',
          style: const pw.TextStyle(fontSize: 8, color: _faint),
        ),
      ],
    ),
  );

  return document;
}

enum ExportOutcome { shared, printed }

/// Shares the scorecard as a PDF, falling back to the print sheet on platforms
/// with no share target.
Future<ExportOutcome> exportScorecard(Match match) async {
  final document = await buildScorecardDocument(match);
  final bytes = await document.save();
  final summary = summariseMatch(match);
  final filename =
      'scorecard-${summary.playerAName}-v-${summary.playerBName}.pdf'
          .replaceAll(RegExp(r'[^A-Za-z0-9.\-]+'), '-');

  try {
    final shared = await Printing.sharePdf(bytes: bytes, filename: filename);
    if (shared) return ExportOutcome.shared;
  } catch (_) {
    // Restricted devices may not expose a share target.
  }

  await Printing.layoutPdf(onLayout: (_) async => bytes, name: filename);
  return ExportOutcome.printed;
}
