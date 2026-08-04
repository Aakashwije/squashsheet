/// Interference decisions (WSF Rule 8) and the three-referee panel used in
/// elite finals. Pure logic — the scoring impact of a decision lives in
/// `match.dart`, and the announcement UI lives in the scoring screen.
library;

import 'rules.dart';
import 'types.dart';

/// Officials on an elite finals panel, in submission order.
const List<String> panelRoles = [
  'Central Referee',
  'Side Referee 1',
  'Side Referee 2',
];

/// Resolves a three-referee panel. Any decision chosen by a majority is final;
/// when all three referees choose differently the appeal is resolved as a
/// yes let and the rally is replayed.
RefereeDecision resolvePanelDecision(List<RefereeDecision> votes) {
  assert(votes.length == panelRoles.length, 'a panel has exactly three votes');
  for (final candidate in RefereeDecision.values) {
    if (votes.where((vote) => vote == candidate).length >
        panelRoles.length ~/ 2) {
      return candidate;
    }
  }
  return RefereeDecision.yesLet;
}

/// Who the decision awards the point to, for an appeal raised by [by] —
/// null for a yes let, where the rally is replayed instead.
Side? decisionPointTo(Side by, RefereeDecision decision) => switch (decision) {
      RefereeDecision.stroke => by,
      RefereeDecision.noLet => otherSide(by),
      RefereeDecision.yesLet => null,
    };

/// Short referee-facing rationale for each decision, per WSF Rule 8. Shown in
/// training mode after a decision, never during live elite scoring.
String decisionExplanation(RefereeDecision decision) => switch (decision) {
      RefereeDecision.noLet =>
        'There was no interference or it was minimal, or the striker did not '
            'make every effort to get to and play the ball, or could not have '
            'made a good return.',
      RefereeDecision.yesLet =>
        'Interference occurred, the opponent made every effort to avoid it, '
            'and the striker could have made a good return. The rally is '
            'replayed.',
      RefereeDecision.stroke =>
        'The opponent prevented the swing, the access, or a direct shot to '
            'the front wall, or did not make every effort to avoid the '
            'interference — or the striker would have made a winning return.',
    };
