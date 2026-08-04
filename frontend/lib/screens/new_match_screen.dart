import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../domain/match.dart';
import '../domain/player.dart';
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

  final _nameFocusA = FocusNode();
  final _nameFocusB = FocusNode();

  BestOf _bestOf = BestOf.five;
  MatchMode _mode = MatchMode.regular;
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
    _nameFocusA.dispose();
    _nameFocusB.dispose();
    super.dispose();
  }

  String get _trimmedA => _nameA.text.trim();
  String get _trimmedB => _nameB.text.trim();

  /// The same person cannot play both sides, and letting it through would
  /// resolve both refs to a single registry entry.
  bool get _samePlayer =>
      _trimmedA.isNotEmpty &&
      normaliseName(_trimmedA) == normaliseName(_trimmedB);

  bool get _canStart =>
      _trimmedA.isNotEmpty && _trimmedB.isNotEmpty && !_samePlayer;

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
            mode: _mode,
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
              _PlayerNameField(
                controller: _nameA,
                focusNode: _nameFocusA,
                placeholder: 'Player A',
                semanticLabel: 'Player A name',
                directory: store.directory,
                onSelected: (player) {
                  _clubA.text = player.club ?? '';
                  _countryA.text = player.country ?? '';
                },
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
              _PlayerNameField(
                controller: _nameB,
                focusNode: _nameFocusB,
                placeholder: 'Player B',
                semanticLabel: 'Player B name',
                directory: store.directory,
                onSelected: (player) {
                  _clubB.text = player.club ?? '';
                  _countryB.text = player.country ?? '';
                },
              ),
              if (_samePlayer)
                Padding(
                  padding: const EdgeInsets.only(bottom: Spacing.two),
                  child: Text(
                    'Both players have the same name.',
                    style: AppText.small.copyWith(color: colors.danger),
                  ),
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
              _SectionLabel('Officiating'),
              SegmentedControl<MatchMode>(
                value: _mode,
                onChanged: (value) => setState(() => _mode = value),
                options: const [
                  SegmentedOption(value: MatchMode.regular, label: 'Regular'),
                  SegmentedOption(
                    value: MatchMode.eliteFinals,
                    label: 'Elite finals',
                  ),
                  SegmentedOption(value: MatchMode.training, label: 'Training'),
                ],
              ),
              const SizedBox(height: Spacing.two),
              Text(
                switch (_mode) {
                  MatchMode.regular =>
                    'Single referee or self-scoring. Appeals are decided '
                        'directly.',
                  MatchMode.eliteFinals =>
                    'Three-referee system: central and two side referees vote '
                        'privately on every appeal; the majority decides and '
                        'only the final decision is announced.',
                  MatchMode.training =>
                    'Practice refereeing: each decision shows the WSF Rule 8 '
                        'rationale so markers can learn no let, yes let, and '
                        'stroke.',
                },
                style: AppText.small.copyWith(color: colors.textSecondary),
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

/// A name field that suggests players already in the registry.
///
/// Picking a suggestion is what pins the match to an existing player rather
/// than creating a near-duplicate of them.
class _PlayerNameField extends StatelessWidget {
  const _PlayerNameField({
    required this.controller,
    required this.focusNode,
    required this.placeholder,
    required this.semanticLabel,
    required this.directory,
    required this.onSelected,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String placeholder;
  final String semanticLabel;
  final PlayerDirectory directory;
  final ValueChanged<Player> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    // The options overlay sits in an Overlay, which offers unbounded
    // constraints — it needs an explicit width and height of its own or
    // layout cannot resolve.
    return LayoutBuilder(
      builder: (context, constraints) => _autocomplete(
        context,
        colors,
        constraints.maxWidth,
      ),
    );
  }

  Widget _autocomplete(BuildContext context, AppColors colors, double width) {
    return RawAutocomplete<Player>(
      textEditingController: controller,
      focusNode: focusNode,
      displayStringForOption: (player) => player.fullName,
      optionsBuilder: (value) {
        // An exact match needs no suggesting — the name is already right.
        final matches = directory.search(value.text);
        if (matches.length == 1 &&
            normaliseName(matches.first.fullName) ==
                normaliseName(value.text)) {
          return const Iterable<Player>.empty();
        }
        return matches;
      },
      onSelected: onSelected,
      fieldViewBuilder: (context, controller, focusNode, onSubmitted) {
        return _Field(
          controller: controller,
          focusNode: focusNode,
          placeholder: placeholder,
          semanticLabel: semanticLabel,
          textCapitalization: TextCapitalization.words,
          onSubmitted: (_) => onSubmitted(),
        );
      },
      optionsViewBuilder: (context, onSelected, options) {
        return Align(
          alignment: Alignment.topLeft,
          child: Material(
            elevation: 4,
            borderRadius: BorderRadius.circular(Spacing.three),
            child: SizedBox(
              width: width,
              height: (options.length * 64.0).clamp(64.0, 208.0),
              child: ListView.builder(
                padding: EdgeInsets.zero,
                itemCount: options.length,
                itemBuilder: (context, index) {
                  final player = options.elementAt(index);
                  final detail = [player.country, player.club]
                      .where((part) => part != null && part.trim().isNotEmpty)
                      .join(' · ');

                  return ListTile(
                    dense: true,
                    title: Text(
                      player.fullName,
                      style: AppText.smallBold.copyWith(color: colors.text),
                    ),
                    subtitle: detail.isEmpty
                        ? null
                        : Text(
                            detail,
                            style: AppText.caption
                                .copyWith(color: colors.textSecondary),
                          ),
                    onTap: () => onSelected(player),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({
    required this.controller,
    required this.placeholder,
    required this.semanticLabel,
    this.textCapitalization = TextCapitalization.none,
    this.focusNode,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String placeholder;
  final String semanticLabel;
  final TextCapitalization textCapitalization;
  final FocusNode? focusNode;
  final ValueChanged<String>? onSubmitted;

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
          focusNode: focusNode,
          onSubmitted: onSubmitted,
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
