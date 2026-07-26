import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../domain/match.dart';
import '../domain/types.dart';
import '../state/match_store.dart';
import '../theme/app_theme.dart';
import '../widgets/app_button.dart';
import '../widgets/brand_logo.dart';
import '../widgets/layout.dart';
import '../widgets/segmented_control.dart';

class NewMatchScreen extends StatefulWidget {
  const NewMatchScreen({super.key});

  @override
  State<NewMatchScreen> createState() => _NewMatchScreenState();
}

class _NewMatchScreenState extends State<NewMatchScreen> {
  final _nameA = TextEditingController();
  final _nameB = TextEditingController();
  final _clubA = TextEditingController();
  final _clubB = TextEditingController();
  final _countryA = TextEditingController();
  final _countryB = TextEditingController();
  final _event = TextEditingController();
  final _division = TextEditingController();
  final _round = TextEditingController();
  final _court = TextEditingController();
  final _referee = TextEditingController();

  BestOf _bestOf = BestOf.five;
  Side _firstServer = Side.a;
  ServiceBox _firstServiceBox = ServiceBox.right;

  @override
  void initState() {
    super.initState();
    // The format and first-serve controls label themselves with the typed
    // names, so both name fields drive a rebuild.
    _nameA.addListener(_onNameChanged);
    _nameB.addListener(_onNameChanged);
  }

  void _onNameChanged() => setState(() {});

  @override
  void dispose() {
    for (final controller in [
      _nameA,
      _nameB,
      _clubA,
      _clubB,
      _countryA,
      _countryB,
      _event,
      _division,
      _round,
      _court,
      _referee,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  String get _trimmedA => _nameA.text.trim();
  String get _trimmedB => _nameB.text.trim();
  bool get _canStart => _trimmedA.isNotEmpty && _trimmedB.isNotEmpty;

  String? _optional(TextEditingController controller) {
    final value = controller.text.trim();
    return value.isEmpty ? null : value;
  }

  void _start() {
    if (!_canStart) return;
    const uuid = Uuid();

    context.read<MatchStore>().startMatch(
          StartMatchInput(
            bestOf: _bestOf,
            playerA: PlayerRef(
              id: uuid.v4(),
              fullName: _trimmedA,
              club: _optional(_clubA),
              country: _optional(_countryA),
            ),
            playerB: PlayerRef(
              id: uuid.v4(),
              fullName: _trimmedB,
              club: _optional(_clubB),
              country: _optional(_countryB),
            ),
            firstServer: _firstServer,
            firstServiceBox: _firstServiceBox,
            event: _optional(_event),
            division: _optional(_division),
            round: _optional(_round),
            court: _optional(_court),
            refereeName: _optional(_referee),
          ),
        );
    context.push('/scoring');
  }

  Future<void> _handleStart(bool matchInProgress) async {
    if (!matchInProgress) {
      _start();
      return;
    }

    final replace = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Replace the live match?'),
        content: const Text(
          'The current unfinished match will be permanently discarded.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep current match'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              'Replace match',
              style: TextStyle(color: context.colors.danger),
            ),
          ),
        ],
      ),
    );

    if (replace == true) _start();
  }

  Future<void> _confirmDiscard() async {
    final store = context.read<MatchStore>();

    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard live match?'),
        content: const Text(
          'This removes every rally recorded in this match.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              'Discard',
              style: TextStyle(color: context.colors.danger),
            ),
          ),
        ],
      ),
    );

    if (discard == true) store.clearMatch();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final store = context.watch<MatchStore>();
    final state = store.state;
    final matchInProgress =
        store.isHydrated && state != null && !state.isComplete;

    return Scaffold(
      appBar: AppBar(title: const Text('New match')),
      body: SafeArea(
        child: ContentWidth(
          child: ListView(
            padding: const EdgeInsets.all(Spacing.three),
            keyboardDismissBehavior:
                ScrollViewKeyboardDismissBehavior.onDrag,
            children: [
              const BrandLogo(),
              const SizedBox(height: Spacing.four),

              if (matchInProgress) ...[
                SurfaceCard(
                  borderColor: colors.primary,
                  borderRadius: Spacing.three,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Match in progress',
                        style: AppText.smallBold.copyWith(color: colors.text),
                      ),
                      const SizedBox(height: Spacing.two),
                      Text(
                        '${state.setup.playerA.fullName} v '
                        '${state.setup.playerB.fullName} — game '
                        '${state.currentGame.gameNo}, '
                        '${state.currentGame.scoreA}-${state.currentGame.scoreB}',
                        style: AppText.small
                            .copyWith(color: colors.textSecondary),
                      ),
                      const SizedBox(height: Spacing.two),
                      Row(
                        children: [
                          Expanded(
                            child: AppButton(
                              title: 'Resume',
                              onPressed: () => context.push('/scoring'),
                            ),
                          ),
                          const SizedBox(width: Spacing.two),
                          Expanded(
                            child: AppButton(
                              title: 'Discard',
                              variant: AppButtonVariant.danger,
                              onPressed: _confirmDiscard,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: Spacing.four),
              ],

              if (store.isHydrated && (state?.isComplete ?? false)) ...[
                SurfaceCard(
                  borderRadius: Spacing.three,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Last match',
                        style: AppText.smallBold.copyWith(color: colors.text),
                      ),
                      const SizedBox(height: Spacing.two),
                      Text(
                        '${playerFor(state!.setup, state.winner!).fullName} won '
                        '${state.gamesWonA}-${state.gamesWonB} '
                        '(${formatGameSummary(state)})',
                        style: AppText.small
                            .copyWith(color: colors.textSecondary),
                      ),
                      const SizedBox(height: Spacing.two),
                      AppButton(
                        title: 'View scorecard',
                        variant: AppButtonVariant.secondary,
                        onPressed: () => context.push('/scoring'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: Spacing.four),
              ],

              Text(
                'New match',
                style: AppText.subtitle.copyWith(color: colors.text),
              ),
              const SizedBox(height: Spacing.two),
              Text(
                'Point-a-rally to 11, win by 2.',
                style: AppText.small.copyWith(color: colors.textSecondary),
              ),
              const SizedBox(height: Spacing.four),

              _SectionLabel('Players'),
              _Field(
                controller: _nameA,
                placeholder: 'Player A',
                semanticLabel: 'Player A name',
                textCapitalization: TextCapitalization.words,
              ),
              Row(
                children: [
                  Expanded(
                    child: _Field(
                      controller: _clubA,
                      placeholder: 'Club (optional)',
                      semanticLabel: 'Player A club',
                    ),
                  ),
                  const SizedBox(width: Spacing.two),
                  Expanded(
                    child: _Field(
                      controller: _countryA,
                      placeholder: 'Country',
                      semanticLabel: 'Player A country',
                    ),
                  ),
                ],
              ),
              _Field(
                controller: _nameB,
                placeholder: 'Player B',
                semanticLabel: 'Player B name',
                textCapitalization: TextCapitalization.words,
              ),
              Row(
                children: [
                  Expanded(
                    child: _Field(
                      controller: _clubB,
                      placeholder: 'Club (optional)',
                      semanticLabel: 'Player B club',
                    ),
                  ),
                  const SizedBox(width: Spacing.two),
                  Expanded(
                    child: _Field(
                      controller: _countryB,
                      placeholder: 'Country',
                      semanticLabel: 'Player B country',
                    ),
                  ),
                ],
              ),

              const SizedBox(height: Spacing.four),
              _SectionLabel('Match details'),
              _Field(
                controller: _event,
                placeholder: 'Tournament or event (optional)',
                semanticLabel: 'Tournament or event',
              ),
              _Field(
                controller: _division,
                placeholder: 'Division (optional)',
                semanticLabel: 'Division',
              ),
              _Field(
                controller: _round,
                placeholder: 'Round (optional)',
                semanticLabel: 'Round',
              ),
              _Field(
                controller: _court,
                placeholder: 'Court number (optional)',
                semanticLabel: 'Court number',
              ),
              _Field(
                controller: _referee,
                placeholder: 'Referee or marker (optional)',
                semanticLabel: 'Referee or marker',
              ),

              const SizedBox(height: Spacing.four),
              _SectionLabel('Format'),
              SegmentedControl<BestOf>(
                value: _bestOf,
                onChanged: (value) => setState(() => _bestOf = value),
                options: const [
                  SegmentedOption(value: BestOf.three, label: 'Best of 3'),
                  SegmentedOption(value: BestOf.five, label: 'Best of 5'),
                ],
              ),

              const SizedBox(height: Spacing.four),
              _SectionLabel('First serve'),
              Text(
                'Winner of the spin serves first and chooses a box.',
                style: AppText.small.copyWith(color: colors.textSecondary),
              ),
              const SizedBox(height: Spacing.two),
              SegmentedControl<Side>(
                value: _firstServer,
                onChanged: (value) => setState(() => _firstServer = value),
                options: [
                  SegmentedOption(
                    value: Side.a,
                    label: _trimmedA.isEmpty ? 'Player A' : _trimmedA,
                  ),
                  SegmentedOption(
                    value: Side.b,
                    label: _trimmedB.isEmpty ? 'Player B' : _trimmedB,
                  ),
                ],
              ),
              const SizedBox(height: Spacing.two),
              SegmentedControl<ServiceBox>(
                value: _firstServiceBox,
                onChanged: (value) =>
                    setState(() => _firstServiceBox = value),
                options: const [
                  SegmentedOption(value: ServiceBox.left, label: 'Left box'),
                  SegmentedOption(value: ServiceBox.right, label: 'Right box'),
                ],
              ),

              const SizedBox(height: Spacing.four),
              AppButton(
                title: matchInProgress
                    ? 'Review and replace current match'
                    : 'Start live scoring',
                onPressed:
                    _canStart ? () => _handleStart(matchInProgress) : null,
              ),
              const SizedBox(height: Spacing.two),
              AppButton(
                title: store.history.isNotEmpty
                    ? 'Match history (${store.history.length})'
                    : 'Match history',
                variant: AppButtonVariant.secondary,
                onPressed: () => context.push('/history'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: Spacing.two),
      child: Text(
        text,
        style: AppText.smallBold.copyWith(color: context.colors.text),
      ),
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({
    required this.controller,
    required this.placeholder,
    required this.semanticLabel,
    this.textCapitalization = TextCapitalization.none,
  });

  final TextEditingController controller;
  final String placeholder;
  final String semanticLabel;
  final TextCapitalization textCapitalization;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Padding(
      padding: const EdgeInsets.only(bottom: Spacing.two),
      child: Semantics(
        label: semanticLabel,
        textField: true,
        child: TextField(
          controller: controller,
          textCapitalization: textCapitalization,
          autocorrect: false,
          style: AppText.body.copyWith(color: colors.text),
          decoration: InputDecoration(
            hintText: placeholder,
            hintStyle: AppText.body.copyWith(color: colors.textSecondary),
            filled: true,
            fillColor: colors.backgroundElement,
            constraints: const BoxConstraints(minHeight: 48),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: Spacing.three,
              vertical: Spacing.two + Spacing.one,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(Spacing.three),
              borderSide: BorderSide(color: colors.border),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(Spacing.three),
              borderSide: BorderSide(color: colors.border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(Spacing.three),
              borderSide: BorderSide(color: colors.accent),
            ),
          ),
        ),
      ),
    );
  }
}
