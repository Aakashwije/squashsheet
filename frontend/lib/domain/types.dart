/// Core match types for SquashSheet.
///
/// The persisted document is [Match] — immutable setup plus an append-only list
/// of rallies. Everything a scorecard needs (scores, server, service box, game
/// results, per-rally history) is *derived* from that log by `projectMatch`.
///
/// Keeping the log as the source of truth means undo is a pop, the audit trail
/// needed for the PDF export comes for free, and there are no snapshots to keep
/// in sync.
library;

enum Side {
  a('A'),
  b('B');

  const Side(this.wire);

  /// The single letter used in stored JSON and on the scorecard.
  final String wire;

  static Side? tryParse(Object? value) => switch (value) {
        'A' => Side.a,
        'B' => Side.b,
        _ => null,
      };
}

/// Service box the serve is played from. `L` = left, `R` = right.
enum ServiceBox {
  left('L'),
  right('R');

  const ServiceBox(this.wire);

  final String wire;

  /// `left` / `right`, for the serve instruction on the scoring screen.
  String get longName => this == ServiceBox.left ? 'left' : 'right';

  static ServiceBox? tryParse(Object? value) => switch (value) {
        'L' => ServiceBox.left,
        'R' => ServiceBox.right,
        _ => null,
      };
}

/// How the match is officiated. Stored on the setup so the scoring screen can
/// route appeals to the right decision flow for the whole match.
enum MatchMode {
  regular('regular'),
  eliteFinals('elite'),
  training('training');

  const MatchMode(this.wire);

  final String wire;

  String get label => switch (this) {
        MatchMode.regular => 'Regular',
        MatchMode.eliteFinals => 'Elite finals',
        MatchMode.training => 'Training',
      };

  static MatchMode? tryParse(Object? value) {
    for (final mode in MatchMode.values) {
      if (mode.wire == value) return mode;
    }
    return null;
  }
}

/// Outcome of an interference appeal, WSF Rule 8.
enum RefereeDecision {
  noLet('no-let'),
  yesLet('yes-let'),
  stroke('stroke');

  const RefereeDecision(this.wire);

  final String wire;

  String get label => switch (this) {
        RefereeDecision.noLet => 'No let',
        RefereeDecision.yesLet => 'Yes let',
        RefereeDecision.stroke => 'Stroke',
      };

  static RefereeDecision? tryParse(Object? value) {
    for (final decision in RefereeDecision.values) {
      if (decision.wire == value) return decision;
    }
    return null;
  }
}

/// Why the striker asked for a let.
enum AppealReason {
  access('access', 'Access interference'),
  swing('swing', 'Swing interference'),
  frontWall('front-wall', 'Front-wall interference'),
  turning('turning', 'Turning'),
  furtherAttempt('further-attempt', 'Further attempt'),
  safety('safety', 'Safety concern'),
  unsighted('unsighted', 'Unsighted / fair view'),
  ballHitOpponent('ball-hit-opponent', 'Ball hit opponent'),
  other('other', 'Other');

  const AppealReason(this.wire, this.label);

  final String wire;
  final String label;

  static AppealReason? tryParse(Object? value) {
    for (final reason in AppealReason.values) {
      if (reason.wire == value) return reason;
    }
    return null;
  }
}

/// An interference appeal and how it was decided.
///
/// [votes] holds the three individual panel votes (central, side 1, side 2)
/// in elite finals mode. They are part of the admin record only — the
/// announcement shows just the final [decision].
class AppealRecord {
  const AppealRecord({
    required this.by,
    required this.decision,
    this.reason,
    this.votes,
    this.videoReview = false,
  });

  final Side by;
  final RefereeDecision decision;
  final AppealReason? reason;
  final List<RefereeDecision>? votes;

  /// True when the final decision was confirmed or changed on video review.
  final bool videoReview;

  Map<String, Object?> toJson() => {
        'by': by.wire,
        'decision': decision.wire,
        if (reason != null) 'reason': reason!.wire,
        if (votes != null) 'votes': [for (final vote in votes!) vote.wire],
        if (videoReview) 'videoReview': true,
      };
}

/// Escalating conduct penalties, WSF Rule 15.
enum ConductPenalty {
  warning('warning'),
  stroke('stroke'),
  game('game'),
  match('match');

  const ConductPenalty(this.wire);

  final String wire;

  String get label => switch (this) {
        ConductPenalty.warning => 'Conduct warning',
        ConductPenalty.stroke => 'Conduct stroke',
        ConductPenalty.game => 'Conduct game',
        ConductPenalty.match => 'Conduct match',
      };

  static ConductPenalty? tryParse(Object? value) {
    for (final penalty in ConductPenalty.values) {
      if (penalty.wire == value) return penalty;
    }
    return null;
  }
}

enum ConductReason {
  dissent('dissent', 'Dissent'),
  racketAbuse('racket-abuse', 'Abuse of racket'),
  physicalAbuse('physical-abuse', 'Physical abuse'),
  verbalAbuse('verbal-abuse', 'Verbal abuse'),
  dangerousPlay('dangerous-play', 'Dangerous play'),
  timeWasting('time-wasting', 'Time wasting'),
  coaching('coaching', 'Coaching'),
  unsportsmanlike('unsportsmanlike', 'Unsportsmanlike conduct');

  const ConductReason(this.wire, this.label);

  final String wire;
  final String label;

  static ConductReason? tryParse(Object? value) {
    for (final reason in ConductReason.values) {
      if (reason.wire == value) return reason;
    }
    return null;
  }
}

/// A conduct penalty against [against]. Warning changes nothing on the score;
/// stroke awards a point; game and match award the game or match outright.
class ConductRecord {
  const ConductRecord({
    required this.against,
    required this.penalty,
    this.reason,
  });

  final Side against;
  final ConductPenalty penalty;
  final ConductReason? reason;

  Map<String, Object?> toJson() => {
        'against': against.wire,
        'penalty': penalty.wire,
        if (reason != null) 'reason': reason!.wire,
      };
}

enum BestOf {
  three(3),
  five(5);

  const BestOf(this.games);

  /// Total games in the match — the number stored in JSON.
  final int games;

  static BestOf? tryParse(Object? value) => switch (value) {
        3 => BestOf.three,
        5 => BestOf.five,
        _ => null,
      };
}

class PlayerRef {
  const PlayerRef({
    required this.id,
    required this.fullName,
    this.club,
    this.country,
  });

  final String id;
  final String fullName;
  final String? club;
  final String? country;

  Map<String, Object?> toJson() => {
        'id': id,
        'fullName': fullName,
        if (club != null) 'club': club,
        if (country != null) 'country': country,
      };
}

/// Fixed at match creation; never mutated once scoring starts.
class MatchSetup {
  const MatchSetup({
    required this.matchId,
    required this.createdAt,
    required this.bestOf,
    required this.playerA,
    required this.playerB,
    required this.firstServer,
    required this.firstServiceBox,
    this.mode = MatchMode.regular,
    this.event,
    this.division,
    this.round,
    this.court,
    this.refereeName,
    this.markerName,
  });

  final MatchMode mode;

  final String matchId;
  final DateTime createdAt;

  final String? event;
  final String? division;
  final String? round;
  final String? court;
  final String? refereeName;
  final String? markerName;

  final BestOf bestOf;
  final PlayerRef playerA;
  final PlayerRef playerB;

  /// Winner of the toss.
  final Side firstServer;

  /// Box the first server chose for the opening serve of game 1.
  final ServiceBox firstServiceBox;

  PlayerRef player(Side side) => side == Side.a ? playerA : playerB;

  Map<String, Object?> toJson() => {
        'matchId': matchId,
        'createdAtIso': createdAt.toIso8601String(),
        if (event != null) 'event': event,
        if (division != null) 'division': division,
        if (round != null) 'round': round,
        if (court != null) 'court': court,
        if (refereeName != null) 'refereeName': refereeName,
        if (markerName != null) 'markerName': markerName,
        'mode': mode.wire,
        'bestOf': bestOf.games,
        'playerA': playerA.toJson(),
        'playerB': playerB.toJson(),
        'firstServer': firstServer.wire,
        'firstServiceBox': firstServiceBox.wire,
      };
}

/// One entry in the match log. [servedFrom] is recorded rather than derived
/// because after a hand-out the incoming server *chooses* the box — that
/// choice is an input to the projection, not an output of it.
///
/// [winner] is the point recipient, and is null for entries that score no
/// point: a yes-let replay, a conduct warning, or a conduct game/match award
/// (which the projection applies at game level instead).
class RallyEvent {
  const RallyEvent({
    this.winner,
    required this.servedFrom,
    required this.at,
    this.appeal,
    this.conduct,
  });

  final Side? winner;
  final ServiceBox servedFrom;
  final DateTime at;

  /// Present when this entry records an interference appeal.
  final AppealRecord? appeal;

  /// Present when this entry records a conduct penalty.
  final ConductRecord? conduct;

  Map<String, Object?> toJson() => {
        if (winner != null) 'winner': winner!.wire,
        'servedFrom': servedFrom.wire,
        'atIso': at.toIso8601String(),
        if (appeal != null) 'appeal': appeal!.toJson(),
        if (conduct != null) 'conduct': conduct!.toJson(),
      };
}

enum MatchIncidentType {
  timeout('timeout'),
  injury('injury'),
  bloodInjury('blood-injury'),
  equipmentChange('equipment-change'),
  conductWarning('conduct-warning'),
  yellowCard('yellow-card'),
  redCard('red-card'),
  let('let'),
  noLet('no-let'),
  stroke('stroke');

  const MatchIncidentType(this.wire);

  final String wire;

  /// `CONDUCT WARNING` — the form shown on the scorecard and in the PDF.
  String get label => wire.replaceFirst('-', ' ').toUpperCase();

  static MatchIncidentType? tryParse(Object? value) {
    for (final type in MatchIncidentType.values) {
      if (type.wire == value) return type;
    }
    return null;
  }
}

class MatchIncident {
  const MatchIncident({
    required this.type,
    required this.at,
    this.side,
    this.note,
  });

  final MatchIncidentType type;
  final Side? side;
  final DateTime at;
  final String? note;

  Map<String, Object?> toJson() => {
        'type': type.wire,
        if (side != null) 'side': side!.wire,
        'atIso': at.toIso8601String(),
        if (note != null) 'note': note,
      };
}

/// The persisted match document.
class Match {
  const Match({
    required this.setup,
    required this.rallies,
    this.incidents = const [],
  });

  final MatchSetup setup;
  final List<RallyEvent> rallies;

  /// Non-scoring official decisions recorded alongside the rally log.
  final List<MatchIncident> incidents;

  Match copyWith({List<RallyEvent>? rallies, List<MatchIncident>? incidents}) =>
      Match(
        setup: setup,
        rallies: rallies ?? this.rallies,
        incidents: incidents ?? this.incidents,
      );

  Map<String, Object?> toJson() => {
        'setup': setup.toJson(),
        'rallies': [for (final rally in rallies) rally.toJson()],
        if (incidents.isNotEmpty)
          'incidents': [for (final incident in incidents) incident.toJson()],
      };
}

/// A log entry with its derived context, as it appears on the scorecard.
class RallyRecord {
  const RallyRecord({
    required this.gameNo,
    required this.rallyNo,
    required this.at,
    required this.server,
    required this.servedFrom,
    required this.winner,
    required this.handOut,
    required this.scoreA,
    required this.scoreB,
    this.appeal,
    this.conduct,
  });

  final int gameNo;
  final int rallyNo;
  final DateTime at;

  /// Who served this rally.
  final Side server;
  final ServiceBox servedFrom;

  /// Point recipient — null when the entry scored no point.
  final Side? winner;

  /// True when the receiver won, so the serve changed hands.
  final bool handOut;

  /// Game score after the rally.
  final int scoreA;
  final int scoreB;

  final AppealRecord? appeal;
  final ConductRecord? conduct;

  /// True when this entry put a point on the board.
  bool get isPoint => winner != null;
}

class GameState {
  const GameState({
    required this.gameNo,
    required this.scoreA,
    required this.scoreB,
    required this.startingServer,
    required this.rallies,
    this.startedAt,
    this.endedAt,
    this.winner,
  });

  final int gameNo;
  final int scoreA;
  final int scoreB;

  /// Player who served the first rally of this game.
  final Side startingServer;
  final DateTime? startedAt;
  final DateTime? endedAt;
  final Side? winner;
  final List<RallyRecord> rallies;
}

/// Everything derived from a [Match].
class MatchState {
  const MatchState({
    required this.setup,
    required this.games,
    required this.currentGame,
    required this.gamesWonA,
    required this.gamesWonB,
    required this.server,
    required this.serviceBox,
    required this.boxChoiceOpen,
    required this.isComplete,
    required this.rallies,
    this.winner,
    this.startedAt,
    this.endedAt,
  });

  final MatchSetup setup;
  final List<GameState> games;

  /// The game currently being played, or the final game once complete.
  final GameState currentGame;
  final int gamesWonA;
  final int gamesWonB;

  /// Player due to serve the next rally.
  final Side server;

  /// Box the next serve is due to be played from.
  final ServiceBox serviceBox;

  /// True when the incoming server may pick either box (start of a game, or
  /// after a hand-out). [serviceBox] holds the default until they choose.
  final bool boxChoiceOpen;
  final Side? winner;
  final bool isComplete;
  final DateTime? startedAt;
  final DateTime? endedAt;

  /// Flat rally history across all games, in play order.
  final List<RallyRecord> rallies;

  /// Games that have been won, in play order.
  List<GameState> get completedGames =>
      [for (final game in games) if (game.winner != null) game];
}
