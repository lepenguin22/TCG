import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../games/card_catalog.dart';
import '../games/game_definition.dart';
import '../games/games.dart';
import '../models/card_definition.dart';
import '../models/deck.dart';
import '../playtest/abilities.dart';
import '../playtest/ability_desk.dart';
import '../playtest/order_tokens.dart';
import '../playtest/playtest_controller.dart';
import '../playtest/playtest_engine.dart';
import '../playtest/playtest_state.dart';
import '../store/deck_store.dart';
import '../theme.dart';
import '../widgets/card_image.dart';
import '../widgets/common.dart';
import '../widgets/table_cards.dart';
import 'card_reader.dart';
import 'play_mat.dart';

/// The playtest board.
///
/// Laid out the way the game sits on a table: the opponent's field across the
/// top, yours below it, your hand along the bottom. What you can do is driven
/// by the phase, so the screen only ever offers legal moves and the buttons
/// tell you what the rules are waiting for.
class PlaytestScreen extends StatefulWidget {
  const PlaytestScreen({
    super.key,
    required this.yourDeck,
    required this.opponentDeck,
    this.turnOrder = TurnOrder.playerOneFirst,
    this.random,
  });

  final Deck yourDeck;
  final Deck opponentDeck;

  /// Who takes turn one. Kept as the choice rather than the outcome, so a
  /// random order is rolled again on every restart.
  final TurnOrder turnOrder;

  /// The shuffle. Left unset in the app, where a game should be a fresh one
  /// every time; fixed by the tests, so a board they drive is the same board
  /// on every run rather than one that usually happens to work.
  final Random? random;

  @override
  State<PlaytestScreen> createState() => _PlaytestScreenState();
}

class _PlaytestScreenState extends State<PlaytestScreen> {
  PlaytestController? _controller;

  /// The card a wide board's reader is showing.
  final _reading = ValueNotifier<GameCard?>(null);

  /// Whether a heal is being asked about, so a second waits its turn
  /// rather than stacking a sheet on top of the first.
  bool _askingHeal = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller == null) {
      _controller = PlaytestController(
        store: context.read<DeckStore>(),
        yourDeck: widget.yourDeck,
        opponentDeck: widget.opponentDeck,
        turnOrder: widget.turnOrder,
        random: widget.random,
      );
      _controller!.addListener(_offerHeal);
    }
  }

  /// Puts a heal that has just gone off to the player: which damage goes.
  void _offerHeal() {
    final game = _controller;
    if (game == null || _askingHeal) return;
    final check = game.takeHealToChoose();
    if (check == null) return;
    final side = game.sideNamed(check.sideName);
    if (side == null) return;
    _askingHeal = true;
    // After the frame that drew the heal, so the sheet opens over a board
    // that already shows it.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _controller != game) {
        _askingHeal = false;
        return;
      }
      await _showHealSheet(context, game, side, check);
      _askingHeal = false;
      // A critical can deal two damage, and each can heal.
      if (mounted && _controller == game) _offerHeal();
    });
  }

  @override
  void dispose() {
    _controller?.dispose();
    _reading.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) return const SizedBox.shrink();

    return CardReader(notifier: _reading, child: _screen(controller));
  }

  Widget _screen(PlaytestController controller) {
    return ChangeNotifierProvider<PlaytestController>.value(
      value: controller,
      child: Consumer<PlaytestController>(
        builder: (context, game, _) {
          return PopScope(
            // A game is a board you cannot get back: leaving it throws away
            // the hands, the field and everything applied by hand, and a
            // back press is easy to make by accident on a phone. A finished
            // game has nothing left to lose, so that one leaves at once.
            canPop: game.stage == PlaytestStage.over,
            onPopInvokedWithResult: (didPop, _) async {
              if (didPop) return;
              final leave = await _confirmLeaving(context);
              if (leave && context.mounted) Navigator.of(context).pop();
            },
            // Ctrl+Z on a desktop, as anywhere else.
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.keyZ, control: true):
                    game.undo,
                const SingleActivator(LogicalKeyboardKey.keyZ, meta: true):
                    game.undo,
              },
              child: Focus(
                autofocus: true,
                child: Scaffold(
                  appBar: AppBar(
                    title: Text(
                      game.stage == PlaytestStage.mulligan
                          ? '${game.mulliganSide.name}\u2019s opening hand'
                          : 'Turn ${game.state.turn} · ${game.state.active.name}',
                    ),
                    // The turn as a bar of phases, always on screen rather than
                    // scrolling away with the board.
                    // A desktop window has the room to put it beside the
                    // mat instead, as a ladder ([_PhaseLadder]).
                    bottom:
                        game.stage == PlaytestStage.mulligan ||
                            MediaQuery.sizeOf(context).width >= ladderBoardWidth
                        ? null
                        : _PhaseBar(game: game),
                    actions: [
                      // Every change to the board can be taken back, one at a
                      // time, for the misclick that called the wrong card.
                      if (game.stage != PlaytestStage.mulligan)
                        IconButton(
                          key: const ValueKey('undo'),
                          tooltip: game.canUndo
                              ? 'Undo (${game.undoSteps})'
                              : 'Nothing to undo',
                          icon: const Icon(Icons.undo),
                          onPressed: game.canUndo ? game.undo : null,
                        ),
                      if (game.stage != PlaytestStage.mulligan)
                        IconButton(
                          key: const ValueKey('abilities'),
                          tooltip: 'Use an [ACT] ability',
                          icon: const Icon(Icons.bolt_outlined),
                          onPressed: () => showActSheet(context, game),
                        ),
                      IconButton(
                        tooltip: 'Game log',
                        icon: const Icon(Icons.receipt_long_outlined),
                        onPressed: () => _showLog(context, game),
                      ),
                      IconButton(
                        tooltip: 'Restart',
                        icon: const Icon(Icons.refresh),
                        onPressed: () => _restart(context),
                      ),
                    ],
                  ),
                  body: SafeArea(
                    child: game.stage == PlaytestStage.mulligan
                        ? _Mulligan(game: game)
                        : _Board(game: game),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// Asks before a game is thrown away.
  static Future<bool> _confirmLeaving(BuildContext context) async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Leave the game?'),
        content: const Text(
          'The board goes with it — both hands, both fields and everything '
          'applied by hand. The decks in your library are not touched.',
          style: TextStyle(color: AppColors.textMuted),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep playing'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Leave'),
          ),
        ],
      ),
    );
    return leave ?? false;
  }

  void _restart(BuildContext context) {
    _reading.value = null;
    setState(() {
      _controller?.dispose();
      _controller = PlaytestController(
        store: context.read<DeckStore>(),
        yourDeck: widget.yourDeck,
        opponentDeck: widget.opponentDeck,
        turnOrder: widget.turnOrder,
      )..addListener(_offerHeal);
      _askingHeal = false;
    });
  }

  static void _showLog(BuildContext context, PlaytestController game) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (_, scrollController) => ListView.builder(
          controller: scrollController,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          itemCount: game.state.log.length,
          itemBuilder: (_, index) {
            final entry = game.state.log[game.state.log.length - 1 - index];
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                entry.text,
                style: TextStyle(
                  color: entry.text.startsWith('---')
                      ? AppColors.text
                      : AppColors.textMuted,
                  fontWeight: entry.text.startsWith('---')
                      ? FontWeight.w700
                      : FontWeight.w400,
                  fontSize: 13,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The colour a phase is shown in, on the phase bar and around the board of
/// whoever is playing.
///
/// One colour per phase, so a glance at the board says where the turn is
/// without reading anything. Colour is never the only cue: the phase bar
/// names the phase as well, for a player who cannot tell two of these apart.
Color phaseColor(PlaytestPhase phase) => switch (phase) {
  PlaytestPhase.stand => const Color(0xFF6FA8DC),
  PlaytestPhase.draw => const Color(0xFF4FC08D),
  PlaytestPhase.ride => const Color(0xFF8C6BD1),
  PlaytestPhase.main => const Color(0xFFF0C24B),
  PlaytestPhase.battle => const Color(0xFFE4573D),
  PlaytestPhase.end => const Color(0xFF9AA5B1),
  PlaytestPhase.mulligan || PlaytestPhase.over => AppColors.textFaint,
};

/// The phases of a turn in order, as the bar shows them. The mulligan is not
/// one of them -- it happens before the first turn starts -- and neither is
/// the end of the game.
const _turnPhases = [
  PlaytestPhase.stand,
  PlaytestPhase.draw,
  PlaytestPhase.ride,
  PlaytestPhase.main,
  PlaytestPhase.battle,
  PlaytestPhase.end,
];

/// The turn laid out as six segments, with the one being played lit up.
///
/// Equal segments rather than a row of chips: the bar has to fit a narrow
/// phone, and one that scrolls could carry the lit segment off the edge --
/// which is the one thing it is there to show.
class _PhaseBar extends StatelessWidget implements PreferredSizeWidget {
  const _PhaseBar({required this.game});

  final PlaytestController game;

  @override
  Size get preferredSize => const Size.fromHeight(30);

  @override
  Widget build(BuildContext context) {
    final phase = game.state.phase;
    final current = _turnPhases.indexOf(phase);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Row(
        children: [
          for (final (index, each) in _turnPhases.indexed)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: _PhaseSegment(
                  phase: each,
                  // Where the turn has got to: the phase being played is lit,
                  // the ones already gone are dimmed rather than blank, so the
                  // bar reads as a turn in progress and not as six buttons.
                  state: each == phase
                      ? _SegmentState.now
                      : (current >= 0 && index < current)
                      ? _SegmentState.done
                      : _SegmentState.ahead,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

enum _SegmentState { done, now, ahead }

/// The phases of the turn down the side of a wide board, the one being
/// played lit and the ones already played struck off.
///
/// The same segments as [_PhaseBar], stood on end: a desktop window has more
/// width than height to spare, and a ladder beside the mat costs the fields
/// nothing where a bar above them costs a row.
class _PhaseLadder extends StatelessWidget {
  const _PhaseLadder({required this.game});

  final PlaytestController game;

  @override
  Widget build(BuildContext context) {
    final phase = game.state.phase;
    final current = _turnPhases.indexOf(phase);
    return Column(
      key: const ValueKey('phase-ladder'),
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text('TURN ${game.state.turn}', style: matLabelStyle),
        const SizedBox(height: 8),
        for (final (index, each) in _turnPhases.indexed) ...[
          if (index > 0)
            Container(
              width: 2,
              height: 10,
              color: current >= index
                  ? phaseColor(_turnPhases[index - 1]).withValues(alpha: 0.5)
                  : MatColors.line,
            ),
          _PhaseSegment(
            phase: each,
            height: 28,
            state: each == phase
                ? _SegmentState.now
                : (current >= 0 && index < current)
                ? _SegmentState.done
                : _SegmentState.ahead,
          ),
        ],
      ],
    );
  }
}

class _PhaseSegment extends StatelessWidget {
  const _PhaseSegment({
    required this.phase,
    required this.state,
    this.height = 22,
  });

  final PlaytestPhase phase;
  final _SegmentState state;
  final double height;

  @override
  Widget build(BuildContext context) {
    final color = phaseColor(phase);
    final lit = state == _SegmentState.now;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      height: height,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: lit
            ? color
            : state == _SegmentState.done
            ? color.withValues(alpha: 0.18)
            : AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(6),
        boxShadow: lit
            ? [BoxShadow(color: color.withValues(alpha: 0.5), blurRadius: 10)]
            : null,
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            phase.label,
            key: ValueKey('phase-${phase.name}'),
            maxLines: 1,
            style: TextStyle(
              // Dark text on the lit segment: these colours are bright, and
              // white on gold is not readable.
              color: lit ? AppColors.bg : AppColors.textMuted,
              fontSize: 11,
              fontWeight: lit ? FontWeight.w700 : FontWeight.w600,
              letterSpacing: 0.6,
              // A phase already played is struck off, like a list of steps.
              decoration: state == _SegmentState.done
                  ? TextDecoration.lineThrough
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}

/// One player's half of the board, framed while it is their turn.
///
/// The frame is the phase's colour, so whose turn it is and what part of it
/// they are in are the same glance.
class _SideFrame extends StatelessWidget {
  const _SideFrame({
    required this.game,
    required this.side,
    required this.children,
  });

  final PlaytestController game;
  final PlaytestSide side;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theirs = game.state.active == side && !game.state.isOver;
    final color = phaseColor(game.state.phase);
    return AnimatedContainer(
      key: ValueKey('frame-${side.name}'),
      duration: const Duration(milliseconds: 180),
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: BoxDecoration(
        color: theirs
            ? color.withValues(alpha: 0.05)
            : MatColors.clothEdge.withValues(alpha: 0.35),
        border: Border.all(
          color: theirs ? color : AppColors.border,
          width: theirs ? 2 : 1,
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(children: children),
    );
  }
}

// --------------------------------------------------------------------- mulligan

class _Mulligan extends StatelessWidget {
  const _Mulligan({required this.game});

  final PlaytestController game;

  @override
  Widget build(BuildContext context) {
    final side = game.mulliganSide;
    final hand = side.hand;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                side.goesFirst
                    ? '${side.name} goes first.'
                    : '${side.name} goes second, and is paid three '
                          'energy for it.',
                style: const TextStyle(
                  color: AppColors.text,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Tap the cards you want to put back, then keep the rest. '
                'They are shuffled away and replaced.',
                style: TextStyle(color: AppColors.textMuted, height: 1.4),
              ),
            ],
          ),
        ),
        Expanded(
          child: GridView.count(
            padding: const EdgeInsets.all(16),
            crossAxisCount: 3,
            childAspectRatio: cardAspectRatio,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            children: [
              for (final card in hand)
                _HandCard(
                  card: card,
                  selected: game.mulliganPicks.contains(card),
                  onTap: () => game.togglePick(card),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: game.confirmMulligan,
              child: Text(
                game.mulliganPicks.isEmpty
                    ? 'Keep this hand'
                    : 'Put ${game.mulliganPicks.length} back',
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _HandCard extends StatelessWidget {
  const _HandCard({
    required this.card,
    required this.onTap,
    this.selected = false,
  });

  final GameCard card;
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? AppColors.accent : Colors.transparent,
            width: 2,
          ),
        ),
        child: Opacity(
          opacity: selected ? 0.55 : 1,
          child: Stack(
            fit: StackFit.expand,
            children: [
              CardImage(url: card.imageUrl, width: 200),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  color: Colors.black.withValues(alpha: 0.65),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: Text(
                    'G${card.grade} · ${card.name}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 9, color: Colors.white),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------------ board

/// Where a window stops being a phone.
///
/// Below this the board is a column you scroll: the phone it was drawn for
/// cannot show two players at once and does not pretend to. Above it there
/// is room to put the piles beside each field instead of above and below,
/// which is what makes both boards fit on the screen together.
const wideBoardWidth = 820.0;

/// The width of the column down the left of a wide board, holding the battle
/// and the log.
const _sideColumn = 220.0;

/// How wide the phase ladder beside a wide board's mat is.
const _ladderColumn = 64.0;

/// How wide a window has to be for the phases to go down the side of the mat
/// rather than across the top of the screen. Narrower, the ladder's column
/// would come out of the circles.
const ladderBoardWidth = 1100.0;

/// The width of a player's piles beside their own field. Four pile chips
/// across, and the damage zone's six places on a line of their own.
const _railColumn = 176.0;

/// The largest and smallest a circle is drawn on a wide board. The large end
/// is about the size of a card on a phone -- past that the board stops
/// looking like a table and starts looking like a shop window -- and the
/// small end is where a card stops being readable.
const _widestCircle = 132.0;
const _narrowestCircle = 64.0;

/// How wide a set order is drawn beside a wide board's field, as a share of
/// a circle, and the room kept around the column of them.
const _orderShare = 0.55;
const _orderGutter = 12.0;

/// What a board's frame takes out of its width: its padding, and its border
/// at the heavier weight it has on the side whose turn it is. The order
/// column's sums use the heavier one, so it fits on either board.
const _frameWidth = 16.0 + 2 * 2;

/// The column a wide board keeps beside each field for set orders, in a game
/// where either deck plays them. Nothing at all in one where neither does,
/// so those games keep every pixel for the units.
double _orderColumn(double circle, {required bool reserved}) =>
    reserved ? circle * _orderShare + _orderGutter : 0;

class _Board extends StatelessWidget {
  const _Board({required this.game});

  final PlaytestController game;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= wideBoardWidth;
    return Column(
      children: [
        Expanded(
          child: PlayMat(
            child: wide ? _wide(width >= ladderBoardWidth) : _stacked(),
          ),
        ),
        // What a card's ability is waiting on, the moment it fires. A wide
        // board shows it in the middle of the mat instead.
        if (game.prompts.isNotEmpty && !wide) AbilityBar(game: game),
        _Hand(game: game),
        _Controls(game: game),
      ],
    );
  }

  /// The board as a phone shows it: everything in one column, scrolled.
  Widget _stacked() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Column(
        children: [
          _SideFrame(
            game: game,
            side: game.opponent,
            children: [
              _SideSummary(side: game.opponent, game: game),
              const SizedBox(height: 6),
              _ZoneRail(game: game, side: game.opponent),
              const SizedBox(height: 8),
              _OrderStrip(game: game, side: game.opponent),
              _Field(game: game, side: game.opponent, isYours: false),
            ],
          ),
          const SizedBox(height: 10),
          _Middle(game: game),
          const SizedBox(height: 10),
          _SideFrame(
            game: game,
            side: game.you,
            children: [
              _Field(game: game, side: game.you, isYours: true),
              _OrderStrip(game: game, side: game.you, below: true),
              const SizedBox(height: 8),
              _ZoneRail(game: game, side: game.you),
              const SizedBox(height: 6),
              _SideSummary(side: game.you, game: game),
            ],
          ),
        ],
      ),
    );
  }

  /// The board as a desktop window shows it: both players at once, without
  /// scrolling.
  ///
  /// Three columns. The battle and the log go down the left, where a phone
  /// puts the battle between the two boards and hides the log in a sheet.
  /// Each player's piles sit beside their own field, on the side of the
  /// table they would be on. What is left is the fields, drawn at whatever
  /// size fits both of them in the height there is.
  Widget _wide(bool ladder) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: _sideColumn,
            child: _BattleColumn(game: game),
          ),
          const SizedBox(width: 12),
          if (ladder) ...[
            SizedBox(
              width: _ladderColumn,
              child: _PhaseLadder(game: game),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final circle = circleSizeFor(
                        constraints.maxHeight,
                        constraints.maxWidth,
                        orders: game.keepsTableColumn,
                      );
                      // How far right of centre both fields sit to keep the order
                      // column clear, worked out once from the board's own width so
                      // it is the same for both. Worked out per board, the one whose
                      // turn it is -- framed a pixel heavier -- came out a pixel
                      // off, and the two fields stopped lining up.
                      final free =
                          constraints.maxWidth -
                          _frameWidth -
                          _railColumn -
                          _Field.widthFor(circle);
                      final reserved = _orderColumn(
                        circle,
                        reserved: game.keepsTableColumn,
                      );
                      final shift = reserved > free / 2
                          ? reserved - free / 2
                          : 0.0;
                      // Scrollable only as a last resort: the size above is worked
                      // out so that everything fits, and the scroll view is there
                      // for a window too short for even the smallest cards.
                      return SingleChildScrollView(
                        key: const ValueKey('board-scroll'),
                        child: Column(
                          children: [
                            _SideFrame(
                              game: game,
                              side: game.opponent,
                              children: [
                                _WideSide(
                                  game: game,
                                  side: game.opponent,
                                  isYours: false,
                                  circle: circle,
                                  shift: shift,
                                ),
                              ],
                            ),
                            _GuardianBand(
                              game: game,
                              circle: circle,
                              shift: shift,
                            ),
                            _SideFrame(
                              game: game,
                              side: game.you,
                              children: [
                                _WideSide(
                                  game: game,
                                  side: game.you,
                                  isYours: true,
                                  circle: circle,
                                  shift: shift,
                                ),
                              ],
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                // What a card's ability is waiting on, in the middle of the
                // mat where the eye already is.
                if (game.prompts.isNotEmpty)
                  Align(child: _CentrePrompt(game: game)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// How wide to draw a circle so that both fields fit in the room there is.
  ///
  /// The height is what usually decides it: four rows of circles share it --
  /// two fields of two rows each -- along with the gap between the boards
  /// and the frames drawn around them. A narrow window can run out of width
  /// first, with the piles taking a strip out of each row, so both are
  /// worked out and the smaller wins.
  ///
  /// Neither depends on anything that changes during a game, so the cards
  /// stay the size they were when an attack starts rather than resizing
  /// under the hand that is playing them.
  ///
  /// A game where either deck plays set orders also keeps a column beside
  /// each field for them, which can take a little off the width the circles
  /// get in a narrow window. That is settled as the game starts, like the
  /// rest of this, so the cards do not shrink when the first order is set.
  static double circleSizeFor(
    double height,
    double width, {
    bool orders = false,
  }) {
    // The guardian circle between the two boards, and each frame's padding
    // and border.
    const chrome = _GuardianBand.height + 2 * 16.0;
    final perRow = (height - chrome) / 4;
    final byHeight = (perRow - _Field.rowGap * 2) * _Field.shape;
    // Three circles and their gaps, and the order column if there is one:
    // 3c + 3 * gap + (share * c + gutter), solved for c.
    final byWidth = orders
        ? (width -
                  _frameWidth -
                  _railColumn -
                  3 * _Field.columnGap -
                  _orderGutter) /
              (3 + _orderShare)
        : (width - _frameWidth - _railColumn) / 3 - _Field.columnGap;
    return (byHeight < byWidth ? byHeight : byWidth).clamp(
      _narrowestCircle,
      _widestCircle,
    );
  }
}

/// The line across the middle of a wide board's mat, with the guardian
/// circle on it, in the vanguards' column.
///
/// The circle is printed on the mat whether or not anything is guarding, as
/// it is on a real one. During an attack it is lit, and says what the
/// guardians called to it are adding; the cards themselves are in the
/// battle column.
class _GuardianBand extends StatelessWidget {
  const _GuardianBand({
    required this.game,
    required this.circle,
    required this.shift,
  });

  final PlaytestController game;
  final double circle;
  final double shift;

  /// How tall the band is, taken out of the height the fields share.
  static const height = 28.0;

  @override
  Widget build(BuildContext context) {
    final field = _Field.widthFor(circle);
    return SizedBox(
      height: height,
      child: Stack(
        children: [
          Positioned.fill(
            child: Center(child: Container(height: 1, color: MatColors.line)),
          ),
          // Laid out as a [_WideSide] is -- inside the frame's padding, the
          // field right of centre by [shift], the rail after it -- so the
          // circle lands in the vanguards' column.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final free = constraints.maxWidth - field;
                      final wanted = free / 2 + shift;
                      final spare = wanted < free ? wanted : free;
                      return Row(
                        children: [
                          SizedBox(width: spare > 0 ? spare : 0),
                          SizedBox(
                            width: field,
                            child: Center(
                              child: SizedBox.square(
                                dimension: height,
                                child: _GuardianRing(game: game),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(width: _railColumn),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The guardian circle as the mat prints it: lit while an attack is on, with
/// the shield the guardians are adding.
class _GuardianRing extends StatelessWidget {
  const _GuardianRing({required this.game});

  final PlaytestController game;

  @override
  Widget build(BuildContext context) {
    return _HandDrop(
      accept: (card) => guardianDrop(game, card),
      builder: _ring,
    );
  }

  Widget _ring(bool dragOver) {
    final attack = game.state.attack;
    final guarded = attack != null && attack.guardians.isNotEmpty;
    return MatRing(
      key: const ValueKey('guardian-circle'),
      lit: attack != null || dragOver,
      colour: attack?.perfectGuarded == true
          ? AppColors.success
          : MatColors.line,
      label: !guarded
          ? 'GC'
          : attack.perfectGuarded
          ? 'PG'
          : '+${attack.shield ~/ 1000}k',
    );
  }
}

/// One player's half of a wide board: their piles beside their field.
///
/// Both players' piles go on the same side, which looks less like a table
/// than mirroring them would but plays far better: it leaves the two fields
/// in the same columns, so an attacker sits directly above what it is
/// attacking and a glance down a column is a glance down a column.
class _WideSide extends StatelessWidget {
  const _WideSide({
    required this.game,
    required this.side,
    required this.isYours,
    required this.circle,
    this.shift = 0,
  });

  final PlaytestController game;
  final PlaytestSide side;
  final bool isYours;
  final double circle;

  /// How far right of centre the field sits, to keep the order column
  /// beside it clear. The same for both boards, so their fields line up.
  final double shift;

  @override
  Widget build(BuildContext context) {
    // The field decides how tall this half of the board is, so the piles are
    // held to the same height rather than being allowed to stretch it. A
    // window short enough to squeeze them scrolls that column alone, which
    // costs a few pixels of pile rather than half the board.
    final fieldHeight = (circle / _Field.shape + _Field.rowGap * 2) * 2;
    final rail = SizedBox(
      width: _railColumn,
      height: fieldHeight,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _SideSummary(side: side, game: game),
            const SizedBox(height: 8),
            _ZoneRail(game: game, side: side, stacked: true),
          ],
        ),
      ),
    );
    final field = SizedBox(
      width: _Field.widthFor(circle),
      child: _Field(
        game: game,
        side: side,
        isYours: isYours,
        circleSize: circle,
      ),
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // The field is centred, and moved right of centre by however
              // much the order column needs. The orders take the room left
              // of the field and nothing more. The column is kept whether or
              // not this player has set anything, so both boards' circles
              // stay in the same columns.
              final free = constraints.maxWidth - _Field.widthFor(circle);
              final wanted = free / 2 + shift;
              final spare = wanted < free ? wanted : free;
              return Row(
                children: [
                  SizedBox(
                    width: spare > 0 ? spare : 0,
                    height: fieldHeight,
                    // A set order dragged here is set, as it would be from
                    // its sheet.
                    child: _HandDrop(
                      accept: (card) => _setOrderDrop(game, side, card),
                      builder: (lit) => DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          border: lit
                              ? Border.all(color: MatColors.glow, width: 2)
                              : null,
                        ),
                        child: _OrderTable(
                          game: game,
                          side: side,
                          circle: circle,
                        ),
                      ),
                    ),
                  ),
                  field,
                ],
              );
            },
          ),
        ),
        rail,
      ],
    );
  }
}

/// The cards one board has on the table beside its field, crests first, each
/// opening the sheet it belongs to: the crest zone for a crest, the order
/// zone for an order. A crest is framed in the crest colour, since a small
/// card's art alone does not say which kind it is.
List<Widget> _tableTiles(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side, {
  required double width,
  int? limit,
}) {
  final crests = tableCrests(side.crestZone);
  final orders = side.orderZone;
  final bound = side.bind;
  final cards = [
    for (var i = 0; i < crests.length; i += 1)
      TableCard(
        key: ValueKey('crest-${side.name}-$i'),
        card: crests[i],
        width: width,
        accent: tableCrestColour,
        badge: 'CR',
        onTap: () => _showCrestSheet(context, game, side),
      ),
    for (var i = 0; i < orders.length; i += 1)
      TableCard(
        key: ValueKey('order-${side.name}-$i'),
        card: orders[i],
        width: width,
        rested: side.isRestedOrder(orders[i]),
        onTap: () => _showOrderZoneSheet(context, game, side),
      ),
    // Bound cards last: they come and go within a turn, where crests and
    // set orders stay put.
    for (var i = 0; i < bound.length; i += 1)
      TableCard(
        key: ValueKey('bind-${side.name}-$i'),
        card: bound[i],
        width: width,
        accent: tableBindColour,
        badge: 'BIND',
        onTap: () => _showBindSheet(context, game, side),
      ),
  ];
  if (limit == null || cards.length <= limit) return cards;
  // Past what fits, the last place stands for the rest rather than a card
  // quietly going missing, and opens the pile the first hidden card is in.
  final shown = limit - 1;
  return [
    ...cards.take(shown),
    _MoreOrders(
      key: ValueKey('order-${side.name}-more'),
      count: cards.length - shown,
      width: width,
      onTap: shown < crests.length
          ? () => _showCrestSheet(context, game, side)
          : shown < crests.length + orders.length
          ? () => _showOrderZoneSheet(context, game, side)
          : () => _showBindSheet(context, game, side),
    ),
  ];
}

/// A wide board's order zone, drawn as the cards on the table beside the
/// field rather than as a count to open.
///
/// A set order is face up and doing what it says for as long as it is there,
/// so the player wants to read it the way they read a unit, without opening
/// anything. A phone has no room beside its field and draws them in a strip
/// below it instead ([_OrderStrip]). A desktop window too narrow to fit a
/// readable card draws none, and leaves the pile on the rail to open.
///
/// The cards fill the room the centred field leaves to its left: a column
/// beside the field, then more columns outward as the window allows. Past
/// what fits, the last place says how many more there are. Clicking any of
/// them opens the order zone, which is where an order is taken off the table.
class _OrderTable extends StatelessWidget {
  const _OrderTable({
    required this.game,
    required this.side,
    required this.circle,
  });

  final PlaytestController game;
  final PlaytestSide side;
  final double circle;

  /// A card narrower than this is a coloured smudge, not something to read,
  /// so a window that cannot fit one draws none.
  static const _narrowestCard = 40.0;

  /// The room between cards, and between the cards and the field.
  static const _gap = 6.0;

  /// The height of the caption above the cards.
  static const _caption = 16.0;

  @override
  Widget build(BuildContext context) {
    final crests = tableCrests(side.crestZone);
    final orders = side.orderZone;
    final count = crests.length + orders.length + side.bind.length;
    if (count == 0) return const SizedBox.shrink();

    return LayoutBuilder(
      builder: (context, constraints) {
        final room = constraints.maxWidth - _gap;
        // Never taller than the field beside it, whatever the window.
        final tallest = (constraints.maxHeight - _caption) * cardAspectRatio;
        final widest = room < tallest ? room : tallest;
        if (widest < _narrowestCard) return const SizedBox.shrink();
        // Room for this many cards across and down at [width].
        (int, int) grid(double width) {
          final height = width / cardAspectRatio;
          final down =
              ((constraints.maxHeight - _caption + _gap) / (height + _gap))
                  .floor();
          final across = ((room + _gap) / (width + _gap)).floor();
          return (across < 1 ? 1 : across, down < 1 ? 1 : down);
        }

        // As large as a little over half a circle -- these sit beside the
        // units rather than among them -- and smaller where that is what it
        // takes to show every order, down to the smallest card still worth
        // reading. A deck built on set orders has three or four out, and
        // hiding them behind a count is the thing this is here to avoid.
        var width = (circle * _orderShare).clamp(_narrowestCard, widest);
        while (width > _narrowestCard) {
          final (across, down) = grid(width);
          if (across * down >= count) break;
          width = width - 1 < _narrowestCard ? _narrowestCard : width - 1;
        }
        final (columns, perColumn) = grid(width);
        final tiles = _tableTiles(
          context,
          game,
          side,
          width: width,
          limit: perColumn * columns,
        );

        // Filled from the column beside the field outwards, so the first
        // order set is the one nearest the units.
        final grouped = <List<Widget>>[
          for (var start = 0; start < tiles.length; start += perColumn)
            tiles.sublist(
              start,
              start + perColumn > tiles.length
                  ? tiles.length
                  : start + perColumn,
            ),
        ];

        return Padding(
          key: ValueKey('order-table-${side.name}'),
          padding: const EdgeInsets.only(right: _gap),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              SizedBox(
                height: _caption,
                child: Text(
                  tableCaption(crests, orders, bound: side.bind),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final column in grouped.reversed) ...[
                    Column(
                      children: [
                        for (final tile in column) ...[
                          tile,
                          if (tile != column.last) const SizedBox(height: _gap),
                        ],
                      ],
                    ),
                    if (column != grouped.first) const SizedBox(width: _gap),
                  ],
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// A phone's order zone: the set orders on the table as a strip of cards
/// against the field, on the side away from the battle.
///
/// A phone has no room beside its field, but its board is a column that
/// scrolls, so the room is found below the field instead -- or above it, for
/// the far player. The strip is only there while something is set, since
/// most decks set nothing all game and a phone has no space to keep empty.
/// More orders than fit across scroll sideways. Tapping one opens the order
/// zone, which is where an order is taken off the table.
class _OrderStrip extends StatelessWidget {
  const _OrderStrip({
    required this.game,
    required this.side,
    this.below = false,
  });

  final PlaytestController game;
  final PlaytestSide side;

  /// Whether the strip is under the field rather than over it, which only
  /// decides which side of it the gap goes.
  final bool below;

  @override
  Widget build(BuildContext context) {
    final crests = tableCrests(side.crestZone);
    final orders = side.orderZone;
    if (crests.isEmpty && orders.isEmpty && side.bind.isEmpty) {
      return const SizedBox.shrink();
    }
    return TableStrip(
      key: ValueKey('order-strip-${side.name}'),
      listKey: ValueKey('order-strip-list-${side.name}'),
      caption: tableCaption(crests, orders, bound: side.bind),
      tiles: _tableTiles(context, game, side, width: TableStrip.width),
      below: below,
    );
  }
}

/// The last place on a full order table, standing for the orders past it.
class _MoreOrders extends StatelessWidget {
  const _MoreOrders({
    super.key,
    required this.count,
    required this.width,
    required this.onTap,
  });

  final int count;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: width,
        height: width / cardAspectRatio,
        decoration: BoxDecoration(
          color: AppColors.surfaceAlt,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: AppColors.border),
        ),
        alignment: Alignment.center,
        child: Text(
          '+$count',
          style: const TextStyle(
            color: AppColors.text,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

/// The left-hand column of a wide board: the battle, and then the log.
///
/// On a phone the battle is a band between the two boards and the log is
/// behind a button. A desktop window has a column to spare, and both of them
/// are things you want to be able to read without opening anything.
class _BattleColumn extends StatelessWidget {
  const _BattleColumn({required this.game});

  final PlaytestController game;

  @override
  Widget build(BuildContext context) {
    final attack = game.state.attack;
    final checks = game.triggerZone;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (attack != null || checks.isNotEmpty) ...[
          _Middle(game: game),
          const SizedBox(height: 10),
        ],
        // The last card the pointer was over, large enough to read.
        if (CardReader.watch(context) != null) ...[
          const CardReaderPanel(),
          const SizedBox(height: 10),
        ],
        Expanded(child: _LogPanel(game: game)),
      ],
    );
  }
}

/// The game's own account of itself, most recent first.
class _LogPanel extends StatelessWidget {
  const _LogPanel({required this.game});

  final PlaytestController game;

  @override
  Widget build(BuildContext context) {
    final log = game.state.log;
    return Panel(
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'LOG',
            style: TextStyle(
              color: AppColors.textFaint,
              fontSize: 10,
              letterSpacing: 0.8,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: log.isEmpty
                ? const Text(
                    'Nothing yet.',
                    style: TextStyle(color: AppColors.textFaint, fontSize: 11),
                  )
                : ListView.builder(
                    key: const ValueKey('board-log'),
                    padding: EdgeInsets.zero,
                    itemCount: log.length,
                    itemBuilder: (_, index) {
                      final entry = log[log.length - 1 - index];
                      final heading = entry.text.startsWith('---');
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 5, right: 4),
                        child: Text(
                          entry.text,
                          style: TextStyle(
                            color: heading
                                ? AppColors.text
                                : AppColors.textMuted,
                            fontWeight: heading
                                ? FontWeight.w700
                                : FontWeight.w400,
                            fontSize: 11,
                            height: 1.35,
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// The damage, hand size, deck size and energy for one player.
class _SideSummary extends StatelessWidget {
  const _SideSummary({required this.side, required this.game});

  final PlaytestSide side;
  final PlaytestController game;

  @override
  Widget build(BuildContext context) {
    // A Wrap rather than a Row: six counters do not fit across a narrow
    // phone, and a summary that runs off the edge of the board is worse than
    // one that takes a second line.
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 10,
      runSpacing: 2,
      children: [
        Text(
          side.name,
          style: const TextStyle(
            color: AppColors.text,
            fontWeight: FontWeight.w700,
            fontSize: 13,
          ),
        ),
        // Whose turn it is, said again beside the name: the frame around this
        // half says so too, but the board scrolls and its edge can be off
        // screen while the summary is not.
        if (game.state.active == side && !game.state.isOver)
          _TurnMarker(phase: game.state.phase),
        _Pip(
          label: 'Dmg',
          value: '${side.damageCount}/6',
          danger: side.damageCount >= 5,
        ),
        _Pip(label: 'Hand', value: '${side.hand.length}'),
        // Energy is only ever gained by an ability, so it is a counter the
        // player keeps rather than something the board can work out. Tap to
        // add one, hold to take one away.
        GestureDetector(
          onTap: () => game.setEnergy(side, side.energy + 1),
          onLongPress: () => game.setEnergy(side, side.energy - 1),
          child: _Pip(label: 'Energy', value: '${side.energy}', tappable: true),
        ),
      ],
    );
  }
}

/// A pill beside a player's name saying the turn is theirs, and where in it
/// they are.
class _TurnMarker extends StatelessWidget {
  const _TurnMarker({required this.phase});

  final PlaytestPhase phase;

  @override
  Widget build(BuildContext context) {
    final color = phaseColor(phase);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.6)),
      ),
      child: Text(
        phase == PlaytestPhase.mulligan ? 'To play' : phase.label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _Pip extends StatelessWidget {
  const _Pip({
    required this.label,
    required this.value,
    this.danger = false,
    this.tappable = false,
  });

  final String label;
  final String value;
  final bool danger;
  final bool tappable;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$label ',
          style: const TextStyle(color: AppColors.textFaint, fontSize: 11),
        ),
        Text(
          value,
          style: TextStyle(
            color: danger
                ? AppColors.danger
                : (tappable ? AppColors.accent : AppColors.text),
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}

/// The zones that sit beside the field: the damage row, and the piles.
///
/// These are half the game once abilities come into it -- a counter-blast pays
/// out of damage, a soul-blast out of soul, a search goes through the deck --
/// so they are on the board and tappable rather than left as numbers.
class _ZoneRail extends StatelessWidget {
  const _ZoneRail({
    required this.game,
    required this.side,
    this.stacked = false,
  });

  final PlaytestController game;
  final PlaytestSide side;

  /// Whether this is the narrow column a wide board puts beside the field,
  /// where the damage count reads better above its places than beside them.
  final bool stacked;

  @override
  Widget build(BuildContext context) {
    // The damage zone gets a line of its own, with the piles wrapped below
    // it. Sharing one line meant every pile took a fixed width and the damage
    // took whatever was left, so a game that removed a card grew another pile
    // and squeezed the damage zone -- the one thing on the rail that says how
    // close someone is to losing -- down to a sliver.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          key: ValueKey('damage-${side.name}'),
          onTap: () => _showDamageSheet(context, game, side),
          behavior: HitTestBehavior.opaque,
          child: _DamageRow(side: side, stacked: stacked),
        ),
        const SizedBox(height: 4),
        Wrap(
          key: ValueKey('piles-${side.name}'),
          spacing: 4,
          runSpacing: 4,
          children: _piles(context),
        ),
      ],
    );
  }

  /// The piles beside the field, in the order they are reached for.
  List<Widget> _piles(BuildContext context) {
    return [
      _Pile(
        label: 'Deck',
        count: side.deck.length,
        faceDown: true,
        onTap: () => _showDeckSheet(context, game, side),
      ),
      _Pile(
        label: 'Drop',
        count: side.drop.length,
        top: side.drop.isEmpty ? null : side.drop.last,
        // Let go of a card here and it is discarded.
        accept: (card) =>
            _fromHandOf(game, side, card) ? () => game.discard(card) : null,
        onTap: () => _showPileSheet(
          context,
          game,
          side,
          title: 'Drop zone',
          cards: side.drop,
          actionLabel: 'To hand',
          onAction: (card) => game.returnFromDrop(side, card),
          callable: true,
          bottomable: true,
          fromDrop: true,
          bindable: true,
        ),
      ),
      _Pile(
        label: 'Soul',
        count: side.soul.length,
        top: side.soul.isEmpty ? null : side.soul.last,
        accept: (card) =>
            _fromHandOf(game, side, card) ? () => game.handToSoul(card) : null,
        onTap: () => _showSoulSheet(context, game, side),
      ),
      // Set orders, which stay on the table doing what they say. The pile
      // appears once one is set, since most decks set none all game -- or
      // from the start for a deck whose cards put a token there, which is
      // where that token is put from.
      if (side.orderZone.isNotEmpty ||
          (game.controls(side) &&
              orderTokenNamesIn(_effectsOf(side)).isNotEmpty))
        _Pile(
          label: 'Orders',
          count: side.orderZone.length,
          highlight: true,
          accept: (card) => _setOrderDrop(game, side, card),
          onTap: () => _showOrderZoneSheet(context, game, side),
        ),
      // The AutoMOD gauge, for a deck whose cards fill it -- or once anything
      // is in it.
      if (side.autoMod.isNotEmpty ||
          (game.controls(side) && _usesAutoMod(side)))
        _Pile(
          key: ValueKey('automod-${side.name}'),
          label: 'AutoMOD',
          count: side.autoMod.length,
          highlight: side.autoMod.isNotEmpty,
          onTap: () => _showAutoModSheet(context, game, side),
        ),
      // The crest. Shown even with none in play, since an empty crest zone
      // is where one gets played from -- a deck that brings no crest of its
      // own is exactly the deck that wants to choose one.
      _Pile(
        label: 'Crest',
        count: side.crestInPlay ? side.energy : 0,
        highlight: side.crestInPlay,
        onTap: () => _showCrestSheet(context, game, side),
      ),
      // Tickets are in no deck and on no pile: an ability makes one out of
      // nothing. The button is always there, since a deck that wants one
      // wants it on a turn the board cannot predict.
      if (game.controls(side))
        _Pile(
          label: 'Tickets',
          count: side.hand.where((c) => c.isTicket).length,
          onTap: () => _showTokenSheet(context, game, side),
        ),
      // Cards removed from the game, which only an over trigger does. The
      // pile appears once there is something in it, since a game with none
      // does not need the space.
      if (side.removed.isNotEmpty)
        _Pile(
          label: 'Removed',
          count: side.removed.length,
          onTap: () => _showPileSheet(
            context,
            game,
            side,
            title: 'Removed from the game',
            cards: side.removed,
            header: (_) => [
              const Text(
                'An over trigger is removed as it resolves, rather than '
                'reaching hand from a drive check or the damage zone from '
                'a damage one. Nothing comes back from here.',
                style: TextStyle(color: AppColors.textMuted, fontSize: 12),
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      // The bind zone, which an ability fills out of the soul and the drop.
      // Only there once something is bound, since most decks bind nothing.
      if (side.bind.isNotEmpty)
        _Pile(
          label: 'Bind',
          count: side.bind.length,
          highlight: true,
          onTap: () => _showBindSheet(context, game, side),
        ),
      // Only a deck that strides has a G zone, so it only appears for one.
      if (side.gZone.isNotEmpty)
        _Pile(
          // Face up over total: the face-up half is the number an ability
          // counting a Generation Break is asking about.
          label: side.generationBreak > 0 ? 'G ↑${side.generationBreak}' : 'G',
          count: side.gZone.length,
          highlight: game.engine.canStride(side),
          onTap: () => _showGZoneSheet(context, game, side),
        ),
    ];
  }
}

/// The damage zone, laid out as the cards it is rather than a number.
///
/// All six places are drawn, taken or not: how close someone is to losing is
/// the gap between what is filled and the sixth box, and a row that grew a
/// box at a time made that something to count rather than something to see.
/// A card turned face down has been spent on a counter-blast.
class _DamageRow extends StatelessWidget {
  const _DamageRow({required this.side, this.stacked = false});

  final PlaytestSide side;

  /// Whether to put the count above the row of places rather than beside it,
  /// for the narrow column a wide board puts the piles in.
  final bool stacked;

  /// The sixth card is the game, so the row says so before it gets there.
  static const _lethal = 6;

  @override
  Widget build(BuildContext context) {
    final taken = side.damage.length;
    final count = Text(
      taken == 0 ? 'No damage' : 'Damage $taken/$_lethal',
      style: TextStyle(
        color: taken >= 5 ? AppColors.danger : AppColors.textFaint,
        fontSize: 11,
        fontWeight: taken >= 5 ? FontWeight.w700 : FontWeight.w400,
      ),
    );
    final places = [
      for (var index = 0; index < _lethal; index += 1)
        Padding(
          padding: const EdgeInsets.only(right: 3),
          child: _DamageBox(
            // Past the end of the damage taken, this place is empty; up
            // to it, the card is either standing or spent.
            state: index >= taken
                ? _DamageState.empty
                : side.isSpent(side.damage[index])
                ? _DamageState.spent
                : _DamageState.taken,
            card: index < taken ? side.damage[index] : null,
          ),
        ),
    ];

    if (stacked) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          count,
          const SizedBox(height: 4),
          Row(children: places),
        ],
      );
    }
    return SizedBox(
      height: 30,
      child: Row(
        children: [
          Padding(padding: const EdgeInsets.only(right: 8), child: count),
          ...places,
        ],
      ),
    );
  }
}

enum _DamageState { empty, spent, taken }

class _DamageBox extends StatelessWidget {
  const _DamageBox({required this.state, this.card});

  final _DamageState state;

  /// The card in this place, face up unless it has been spent.
  final GameCard? card;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 20,
      height: 28,
      decoration: BoxDecoration(
        // An empty place is a hole in the row rather than a card, so it is
        // the mat's own outline and not a card.
        color: state == _DamageState.empty
            ? Colors.transparent
            : AppColors.surface,
        borderRadius: BorderRadius.circular(3),
        border: Border.all(
          color: switch (state) {
            _DamageState.empty => MatColors.line,
            _DamageState.spent => MatColors.backTrim,
            _DamageState.taken => AppColors.danger,
          },
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: switch (state) {
        _DamageState.empty => null,
        // Spent on a counter-blast, and turned face down.
        _DamageState.spent => const CardBack(),
        // Face up: the card itself, tinted so the row still reads as damage
        // before the art has loaded, or for a card with none.
        _DamageState.taken => Stack(
          fit: StackFit.expand,
          children: [
            Container(color: AppColors.danger.withValues(alpha: 0.6)),
            if (card?.imageUrl?.isNotEmpty ?? false)
              CardImage(url: card!.imageUrl, width: 20),
          ],
        ),
      },
    );
  }
}

/// A pile beside the field, drawn as the cards it is: a face-down pile as a
/// card back, a face-up one as its top card, an empty one as the outline the
/// mat prints where it goes. The count is over the card, the pile's name
/// under it.
class _Pile extends StatelessWidget {
  const _Pile({
    super.key,
    required this.label,
    required this.count,
    required this.onTap,
    this.highlight = false,
    this.faceDown = false,
    this.top,
    this.accept,
  });

  /// What dropping a card from hand on this pile would do, if anything.
  final VoidCallback? Function(GameCard card)? accept;

  final String label;
  final int count;
  final VoidCallback onTap;
  final bool highlight;

  /// Whether the pile is face down, like the deck.
  final bool faceDown;

  /// The card on top of a face-up pile, like the drop.
  final GameCard? top;

  static const width = 40.0;
  static const height = 52.0;

  @override
  Widget build(BuildContext context) {
    final take = accept;
    if (take == null) return _pile(false);
    return _HandDrop(accept: take, builder: _pile);
  }

  Widget _pile(bool dragOver) {
    final lit = highlight || dragOver;
    final face = count == 0
        ? null
        : faceDown
        ? const CardBack()
        : top == null
        ? null
        : Opacity(
            opacity: 0.75,
            child: CardImage(url: top!.imageUrl, width: width),
          );
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: MatColors.clothEdge.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: dragOver
                ? MatColors.glow
                : highlight
                ? AppColors.accent
                : MatColors.line,
            width: lit ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ?face,
            Center(
              child: Text(
                '$count',
                style: const TextStyle(
                  color: AppColors.text,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  shadows: [Shadow(blurRadius: 4)],
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                color: MatColors.clothEdge.withValues(alpha: 0.75),
                padding: const EdgeInsets.symmetric(vertical: 1),
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.fade,
                  softWrap: false,
                  style: matLabelStyle.copyWith(
                    fontSize: 8,
                    letterSpacing: 0.4,
                    color: highlight ? AppColors.accent : MatColors.label,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A sheet listing the cards in a zone, with one action per card.
void _showPileSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side, {
  required String title,
  required List<GameCard> cards,
  String? actionLabel,
  void Function(GameCard card)? onAction,
  List<Widget> Function(BuildContext sheetContext)? header,
  bool callable = false,
  bool bottomable = false,
  bool fromDrop = false,
  bool bindable = false,
  List<(String, void Function(GameCard card))> moves = const [],
}) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      builder: (_, scrollController) => ListView(
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        children: [
          SectionHeader(title: '$title (${cards.length})'),
          ...?header?.call(sheetContext),
          if (cards.isEmpty)
            const Text('Empty.', style: TextStyle(color: AppColors.textMuted)),
          // The actions sit under each card rather than beside it: a pile
          // can offer three of them, which will not fit alongside a card
          // name on a phone.
          for (final card in cards.reversed)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CardImage(url: card.imageUrl, width: 32),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          card.name,
                          style: const TextStyle(
                            color: AppColors.text,
                            fontSize: 14,
                          ),
                        ),
                        Text(
                          'Grade ${card.grade}'
                          '${card.trigger == null ? '' : ' · ${card.trigger} trigger'}',
                          style: const TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12,
                          ),
                        ),
                        Wrap(
                          spacing: 4,
                          children: [
                            // Abilities call out of the deck, the drop and
                            // the soul as readily as out of hand, so every
                            // pile offers it for a unit that could legally
                            // be called.
                            if (callable &&
                                game.controls(side) &&
                                game.engine.canCall(
                                  side,
                                  card,
                                  Circle.frontLeft,
                                ))
                              TextButton(
                                onPressed: () {
                                  game.hold(card);
                                  Navigator.of(sheetContext).pop();
                                },
                                child: const Text('Call'),
                              ),
                            if (onAction != null)
                              TextButton(
                                onPressed: () {
                                  onAction(card);
                                  Navigator.of(sheetContext).pop();
                                },
                                child: Text(actionLabel ?? 'Move'),
                              ),
                            // Cards work from the drop zone: an order played
                            // a second time, a unit with an "[ACT](Drop)"
                            // ability whose cost is removing itself. Which
                            // cards can is on the card, so the board offers
                            // it and the player reads the text -- and either
                            // way it leaves the game rather than going back
                            // to the drop.
                            if (fromDrop && game.controls(side))
                              TextButton(
                                onPressed: () async {
                                  Navigator.of(sheetContext).pop();
                                  game.activateFromDrop(side, card);
                                  // A drop ability used in the middle of a
                                  // battle is usually there to stop it, so
                                  // the board asks what it gave the same way
                                  // it asks for a blitz order.
                                  if (game.state.attack == null) return;
                                  if (!context.mounted) return;
                                  final shield = await _askBattleShield(
                                    context,
                                    card,
                                  );
                                  if (shield != null && shield > 0) {
                                    game.addShield(side, shield);
                                  }
                                },
                                child: Text(
                                  card.isOrder
                                      ? 'Play from drop'
                                      : 'Activate from drop',
                                ),
                              ),
                            // The other half of those abilities: a cost that
                            // removes cards from the drop which are not the
                            // one being played.
                            if (fromDrop && game.controls(side))
                              TextButton(
                                onPressed: () {
                                  game.removeFromDrop(side, card);
                                  Navigator.of(sheetContext).pop();
                                },
                                child: const Text('Remove'),
                              ),
                            // An ability binds cards out of the soul and the
                            // drop zone.
                            if (bindable && game.controls(side))
                              TextButton(
                                key: ValueKey('bind-${card.instanceId}'),
                                onPressed: () {
                                  game.bindCard(side, card);
                                  Navigator.of(sheetContext).pop();
                                },
                                child: const Text('To bind'),
                              ),
                            // Wherever a card goes next, where the pile says
                            // it can go more than one way.
                            if (game.controls(side))
                              for (final (label, move) in moves)
                                TextButton(
                                  onPressed: () {
                                    move(card);
                                    Navigator.of(sheetContext).pop();
                                  },
                                  child: Text(label),
                                ),
                            // Costs put cards under the deck out of the drop
                            // and the soul as well as out of hand.
                            if (bottomable && game.controls(side))
                              TextButton(
                                onPressed: () {
                                  game.bottomDeck(side, card);
                                  Navigator.of(sheetContext).pop();
                                },
                                child: const Text('To bottom'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    ),
  );
}

/// Choosing the four cards D-Legion returns from the drop.
///
/// Up to two may be triggers, and never a heal or an over, so those are
/// shown but cannot be picked, and a third trigger cannot be added.
void _showDLegionSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
) {
  final picked = <GameCard>[];
  final mateName = PlaytestEngine.dLegionMateOf(side.vanguard!.card)!;
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      builder: (_, scrollController) => StatefulBuilder(
        builder: (_, setState) {
          final triggers = picked.where((c) => c.trigger != null).length;
          final ready = game.engine.isDLegionCost(side, picked);
          bool pickable(GameCard card) =>
              PlaytestEngine.dLegionCostCard(card) &&
              (picked.contains(card) ||
                  (picked.length < 4 &&
                      (card.trigger == null || triggers < 2)));
          return ListView(
            key: const ValueKey('d-legion-sheet'),
            controller: scrollController,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            children: [
              SectionHeader(
                title: 'D-Legion with $mateName',
                caption:
                    'Choose four cards from the drop to return to the deck: '
                    'up to two triggers, and no heal or over. '
                    '${picked.length} of 4 chosen.',
              ),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  key: const ValueKey('d-legion-confirm'),
                  onPressed: !ready
                      ? null
                      : () {
                          final mate = game.dLegion(side, [...picked]);
                          Navigator.of(sheetContext).pop();
                          if (mate == null) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  'There is no $mateName left in the deck.',
                                ),
                              ),
                            );
                          }
                        },
                  child: const Text('Return them and D-Legion'),
                ),
              ),
              const SizedBox(height: 8),
              for (final card in side.drop.reversed)
                CheckboxListTile(
                  key: ValueKey('d-legion-pick-${card.instanceId}'),
                  contentPadding: EdgeInsets.zero,
                  value: picked.contains(card),
                  onChanged: pickable(card)
                      ? (on) => setState(() {
                          on == true ? picked.add(card) : picked.remove(card);
                        })
                      : null,
                  title: Text(
                    card.name,
                    style: const TextStyle(color: AppColors.text, fontSize: 14),
                  ),
                  subtitle: Text(
                    card.trigger == null
                        ? 'Grade ${card.grade}'
                        : PlaytestEngine.dLegionCostCard(card)
                        ? '${card.trigger} trigger'
                        : '${card.trigger} trigger — cannot be returned',
                    style: const TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 12,
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    ),
  );
}

/// The bind zone, and where each bound card goes next.
void _showBindSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
) {
  _showPileSheet(
    context,
    game,
    side,
    title: 'Bind zone',
    cards: side.bind,
    callable: true,
    bottomable: true,
    header: (_) => [
      const Text(
        'Bound out of the soul or the drop zone. Where a card goes '
        'next is on the card that bound it.',
        style: TextStyle(color: AppColors.textMuted, fontSize: 12),
      ),
      const SizedBox(height: 12),
    ],
    moves: [
      ('To drop', (card) => game.unbindCard(side, card)),
      ('To soul', (card) => game.unbindCard(side, card, to: OrderExit.soul)),
      ('To hand', (card) => game.unbindCard(side, card, to: OrderExit.hand)),
      (
        'Out of the game',
        (card) => game.unbindCard(side, card, to: OrderExit.removed),
      ),
    ],
  );
}

void _showDamageSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
) {
  _showPileSheet(
    context,
    game,
    side,
    title: 'Damage zone',
    cards: side.damage,
    header: (sheetContext) => [
      Text(
        '${side.openDamage} of ${side.damageCount} face up. '
        'A counter-blast turns damage face down to pay for an ability.',
        style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
      ),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        children: [
          OutlinedButton(
            onPressed: () {
              game.counterBlast(side, 1);
              Navigator.of(sheetContext).pop();
            },
            child: const Text('Counter-blast 1'),
          ),
          OutlinedButton(
            onPressed: () {
              game.counterBlast(side, 2);
              Navigator.of(sheetContext).pop();
            },
            child: const Text('Counter-blast 2'),
          ),
          OutlinedButton(
            onPressed: () {
              game.counterCharge(side, 1);
              Navigator.of(sheetContext).pop();
            },
            child: const Text('Counter-charge 1'),
          ),
          OutlinedButton(
            onPressed: () {
              game.dealDamage(side);
              Navigator.of(sheetContext).pop();
            },
            child: const Text('Take damage'),
          ),
        ],
      ),
      const SizedBox(height: 12),
    ],
  );
}

void _showSoulSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
) {
  _showPileSheet(
    context,
    game,
    side,
    title: 'Soul',
    cards: side.soul,
    actionLabel: 'Soul-blast',
    onAction: (card) => game.soulBlast(side, card),
    callable: true,
    bottomable: true,
    bindable: true,
    header: (sheetContext) => [
      OutlinedButton(
        onPressed: () {
          game.soulCharge(side, 1);
          Navigator.of(sheetContext).pop();
        },
        child: const Text('Soul-charge 1'),
      ),
      const SizedBox(height: 12),
    ],
  );
}

/// The deck: what can be done to it without looking at it.
///
/// Drawing is the common thing and looking is the rare one, so the list of
/// every card comes up only when it is asked for. Opening the deck to draw a
/// card meant reading the whole deck to take the top of it, which is not a
/// thing the game lets anyone do.
void _showDeckSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      // Scrollable: four actions and a heading do not fit a short screen,
      // and a sheet that overflows shows a stripe instead of a button.
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeader(
              title: 'Deck (${side.deck.length})',
              caption: side.deck.isEmpty
                  ? 'Empty. The next card drawn loses the game.'
                  : null,
            ),
            _SheetAction(
              icon: Icons.download_outlined,
              label: 'Draw a card',
              detail: 'The top card, face down to everyone but you.',
              onTap: () {
                game.drawCard(side);
                Navigator.of(sheetContext).pop();
              },
            ),
            _SheetAction(
              icon: Icons.shuffle,
              label: 'Shuffle',
              detail: 'For an ability that says to.',
              onTap: () {
                game.shuffleDeck(side);
                Navigator.of(sheetContext).pop();
              },
            ),
            _SheetAction(
              icon: Icons.vertical_align_top,
              label: 'Look at the top cards',
              detail:
                  'Three, five or seven, in order — and take what the card '
                  'says out of them.',
              onTap: () {
                Navigator.of(sheetContext).pop();
                _showTopOfDeckSheet(context, game, side);
              },
            ),
            _SheetAction(
              icon: Icons.search,
              label: 'Look through the deck',
              detail:
                  'Every card, to search or to call one. '
                  'Only when a card tells you to.',
              onTap: () {
                Navigator.of(sheetContext).pop();
                _showDeckSearchSheet(context, game, side);
              },
            ),
          ],
        ),
      ),
    ),
  );
}

/// The tickets a game hands out, which are in no deck.
///
/// "Put a Persona Shield ticket into your hand" makes a card out of nothing,
/// so there is nowhere on the board to take one from. This is that nowhere,
/// and the cards come from the database rather than from anything written
/// here: a ticket says what it is on its own face -- "(This card is a ticket
/// card, and cannot be put in a deck)" -- so a set that prints another is
/// picked up without the app being taught about it.
void _showTokenSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
) {
  final definition = gameById(game.gameId);
  final store = context.read<DeckStore>();
  final fromLibrary = store.cards
      .where((card) => card.gameId == definition.id && _isTicket(card))
      .toList();
  final options = _ticketOptions(context, definition);

  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (_, scrollController) => FutureBuilder<List<CatalogCard>>(
          future: options,
          builder: (builderContext, snapshot) {
            final tickets = <CardDefinition>[
              ...fromLibrary,
              for (final entry in snapshot.data ?? const <CatalogCard>[])
                if (!fromLibrary.any((c) => c.name == entry.name))
                  CardDefinition(
                    id: 'catalog:${entry.attributes['cardNo'] ?? entry.name}',
                    gameId: definition.id,
                    name: entry.name,
                    attributes: entry.attributes,
                    createdAt: DateTime.fromMillisecondsSinceEpoch(0),
                    updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
                  ),
            ];

            return ListView(
              controller: scrollController,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              children: [
                const SectionHeader(
                  title: 'Tickets',
                  caption:
                      'Cards in no deck: an ability makes one and puts it '
                      'into your hand. Take one when a card says to.',
                ),
                if (snapshot.connectionState == ConnectionState.waiting)
                  const Text(
                    'Reading the card database…',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                  ),
                if (snapshot.connectionState != ConnectionState.waiting &&
                    tickets.isEmpty)
                  const Text(
                    'The database knows no ticket cards.',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                  ),
                for (final ticket in tickets)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: CardImage(
                      url: ticket.attributes['imageUrl'],
                      width: 32,
                    ),
                    title: Text(
                      ticket.name,
                      style: const TextStyle(
                        color: AppColors.text,
                        fontSize: 14,
                      ),
                    ),
                    subtitle: Text(
                      [
                        ticket.attributes['cardNo'],
                        if ((ticket.attributes['shield'] ?? '').isNotEmpty)
                          '${ticket.attributes['shield']} shield',
                      ].whereType<String>().join(' · '),
                      style: const TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 12,
                      ),
                    ),
                    trailing: TextButton(
                      onPressed: () {
                        game.addToken(side, ticket);
                        Navigator.of(sheetContext).pop();
                      },
                      child: const Text('To hand'),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

/// A ticket says so on its own face, which is how one is told from a card
/// that merely mentions tickets.
bool _isTicket(CardDefinition card) => (card.attributes['effect'] ?? '')
    .toLowerCase()
    .contains('is a ticket card');

/// The ticket cards the database knows, or none where it is not there to be
/// read -- a test, or a build with no catalog.
Future<List<CatalogCard>> _ticketOptions(
  BuildContext context,
  GameDefinition game,
) async {
  final asset = game.catalogAsset;
  if (asset == null) return const [];
  final catalog = context.read<CardCatalog?>();
  if (catalog == null) return const [];
  final cards = await catalog.load(asset);
  return cards
      .where(
        (card) => (card.attributes['effect'] ?? '').toLowerCase().contains(
          'is a ticket card',
        ),
      )
      .toList();
}

/// The top few cards of the deck, in order, for the abilities that look at
/// them.
///
/// "Look at the top five cards of your deck, choose up to one, put it into
/// your hand" is one of the commonest shapes in the game, and the whole point
/// is that it is the *top* cards rather than the whole deck: what you leave
/// stays where it was, in the order it was in.
void _showTopOfDeckSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
) {
  // Five to begin with, because most of these abilities say five, and typed
  // over for the ones that say something else. Cards say every number from
  // one to a dozen, and a chip each was never going to cover them.
  var looking = game.engine.topOfDeck(side, 5);
  final howMany = TextEditingController(text: '5');

  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (_, scrollController) => StatefulBuilder(
          builder: (builderContext, setSheetState) => ListenableBuilder(
            listenable: game,
            builder: (_, _) {
              // What is still there: a card taken drops out of the list
              // rather than being replaced from underneath.
              final showing = looking.where(side.deck.contains).toList();
              return ListView(
                controller: scrollController,
                // Padded out from under the keyboard the number box brings
                // up, so the cards being looked at are not behind it.
                padding: EdgeInsets.fromLTRB(
                  20,
                  0,
                  20,
                  24 + MediaQuery.viewInsetsOf(builderContext).bottom,
                ),
                children: [
                  SectionHeader(
                    // However many were asked for, this is how many there
                    // were: a deck of three answers "look at the top five"
                    // with three.
                    title: 'Top ${looking.length} of the deck',
                    caption: showing.length == looking.length
                        ? 'The top card first. What you leave stays in the '
                              'order it is in — shuffle below if the card '
                              'says to.'
                        : '${showing.length} of ${looking.length} left to '
                              'choose from. Nothing new is turned over; what '
                              'you leave stays in the order it is in.',
                  ),
                  Row(
                    children: [
                      SizedBox(
                        width: 96,
                        child: TextField(
                          controller: howMany,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(2),
                          ],
                          decoration: const InputDecoration(
                            labelText: 'How many',
                            isDense: true,
                          ),
                          // A different number is a different look, so the
                          // window is read again as it is typed. Nothing is
                          // moved by looking, so reading it again costs
                          // nothing and a half-typed number puts nothing
                          // wrong on the screen.
                          onChanged: (typed) {
                            final wanted = int.tryParse(typed);
                            if (wanted == null || wanted < 1) return;
                            setSheetState(
                              () =>
                                  looking = game.engine.topOfDeck(side, wanted),
                            );
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text(
                          'cards from the top of the deck',
                          style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (showing.isEmpty)
                    Text(
                      looking.isEmpty
                          ? 'The deck is empty.'
                          : 'All of them have been taken.',
                      style: const TextStyle(color: AppColors.textMuted),
                    ),
                  for (final card in showing)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          CardImage(url: card.imageUrl, width: 32),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  card.name,
                                  style: const TextStyle(
                                    color: AppColors.text,
                                    fontSize: 14,
                                  ),
                                ),
                                Text(
                                  'Grade ${card.grade}'
                                  '${card.trigger == null ? '' : ' · ${card.trigger} trigger'}',
                                  style: const TextStyle(
                                    color: AppColors.textMuted,
                                    fontSize: 12,
                                  ),
                                ),
                                Wrap(
                                  spacing: 4,
                                  children: [
                                    for (final pick in [
                                      (DeckPick.hand, 'To hand'),
                                      (DeckPick.drop, 'To drop'),
                                      (DeckPick.soul, 'To soul'),
                                      (DeckPick.bottom, 'To bottom'),
                                    ])
                                      TextButton(
                                        onPressed: () => game.takeFromTop(
                                          side,
                                          card,
                                          pick.$1,
                                        ),
                                        child: Text(pick.$2),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton(
                        onPressed: () {
                          game.shuffleDeck(side);
                          Navigator.of(sheetContext).pop();
                        },
                        child: const Text('Shuffle and close'),
                      ),
                      OutlinedButton(
                        onPressed: () => Navigator.of(sheetContext).pop(),
                        child: const Text('Leave the order'),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  ).whenComplete(howMany.dispose);
}

/// The whole deck, listed, for the abilities that search it.
void _showDeckSearchSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
) {
  _showPileSheet(
    context,
    game,
    side,
    title: 'Deck',
    cards: side.deck,
    actionLabel: 'To hand',
    onAction: (card) => game.searchDeck(side, card),
    callable: true,
    header: (sheetContext) => [
      const Text(
        'The whole deck: take a card to hand, or call it straight to a circle '
        'where the card says to. It shuffles itself either way.',
        style: TextStyle(color: AppColors.textMuted, fontSize: 12),
      ),
      const SizedBox(height: 12),
    ],
  );
}

/// The crest zone: what is in it, what it charges, and what can be added.
///
/// A zone rather than a slot, because a player can hold more than one crest at
/// once -- the Energy Generator out of the ride deck and a stride deck's own
/// crest beside it. Playing the second must not cost the first, so this shows
/// what is there and offers what else could be, rather than making one crest
/// the only crest.
/// The order zone: the set orders on the table, and where each of them goes
/// when its work is done.
///
/// Not a pile of spent cards. Everything here is still doing something, and
/// a deck built on set orders counts them, so they are listed face up for
/// either player to read rather than swept out of sight.
/// Picking which rear-guard to exchange places with.
///
/// The column move is a rule of the game and sits on the unit itself. This
/// is the ability version: a card names two of your rear-guards and swaps
/// them, across columns and rows alike, so every circle that can take the
/// unit is offered rather than the one above or below it.
void _showSwapSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
  Circle from,
) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        children: [
          SectionHeader(
            title: 'Swap ${side.field[from]?.card.name ?? 'this unit'} with',
            caption:
                'The two change places and nothing else about them changes: '
                'a rested unit stays rested, and what an ability gave it '
                'travels with it.',
          ),
          for (final to in Circle.values)
            if (game.engine.canSwap(side, from, to))
              ListTile(
                key: ValueKey('swap-to-${to.name}'),
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  to.isFrontRow ? Icons.arrow_upward : Icons.arrow_downward,
                  color: AppColors.textMuted,
                ),
                title: Text(
                  to.label,
                  style: const TextStyle(color: AppColors.text),
                ),
                subtitle: Text(
                  side.field[to]?.card.name ?? 'Empty — it moves there',
                  style: const TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 12,
                  ),
                ),
                onTap: () {
                  game.swapUnits(side, from, to);
                  Navigator.of(sheetContext).pop();
                },
              ),
        ],
      ),
    ),
  );
}

void _showOrderZoneSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
) {
  final definition = gameById(game.gameId);
  // Asked for once rather than on every rebuild, as the crest sheet does.
  final tokenOptions = _orderTokenOptions(context, definition);
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (_, scrollController) => ListenableBuilder(
          listenable: game,
          builder: (_, _) => ListView(
            controller: scrollController,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            children: [
              SectionHeader(
                title:
                    '${side.name}\u2019s order zone '
                    '(${side.orderZone.length})',
                caption:
                    'Set orders stay here face up, doing what they say. '
                    'One rested for a cost stands in your stand phase. '
                    'Where one goes when it leaves is on the card.',
              ),
              if (side.orderZone.isEmpty)
                const Text(
                  'Nothing set.',
                  style: TextStyle(color: AppColors.textMuted),
                ),
              for (final card in side.orderZone) ...[
                const SizedBox(height: 8),
                _CardHeading(card: card),
                if (side.isRestedOrder(card))
                  const Text(
                    'Rested',
                    style: TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                if (game.controls(side))
                  Wrap(
                    spacing: 4,
                    children: [
                      // A set order that rests for its cost stands again in
                      // its owner's stand phase, as a unit does.
                      TextButton(
                        key: ValueKey('order-rest-${card.instanceId}'),
                        onPressed: () => game.toggleOrderRest(side, card),
                        child: Text(
                          side.isRestedOrder(card) ? 'Stand it' : 'Rest it',
                        ),
                      ),
                      // A token that leaves stops existing, so it has one
                      // way out rather than four.
                      if (isTokenCard(card.card))
                        TextButton(
                          key: const ValueKey('order-token-remove'),
                          onPressed: () => game.removeOrder(side, card),
                          child: const Text('Remove the token'),
                        )
                      else
                        for (final exit in [
                          (OrderExit.drop, 'To the drop'),
                          (OrderExit.soul, 'To the soul'),
                          (OrderExit.hand, 'Back to hand'),
                          (OrderExit.removed, 'Out of the game'),
                        ])
                          TextButton(
                            key: ValueKey('order-exit-${exit.$1.name}'),
                            onPressed: () =>
                                game.removeOrder(side, card, to: exit.$1),
                            child: Text(exit.$2),
                          ),
                    ],
                  ),
              ],
              if (game.controls(side))
                OrderTokenPicker(
                  options: tokenOptions,
                  effects: _effectsOf(side),
                  gameId: definition.id,
                  onPick: (token) => game.placeOrderToken(side, token),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

void _showCrestSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
) {
  final definition = gameById(game.gameId);
  final store = context.read<DeckStore>();
  final fromLibrary = store.cards
      .where(
        (card) =>
            card.gameId == definition.id &&
            _crestTypes.contains(card.attributes['cardType']),
      )
      .toList();
  // Asked for once rather than on every rebuild: the sheet redraws whenever
  // the board changes, and a fresh future each time would reload the card
  // database under the reader.
  final crestOptions = _crestOptions(context, definition);

  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        // Listening to the board, so spending energy or changing the cap
        // shows in the numbers at the top of this sheet rather than waiting
        // for it to be closed and opened again.
        builder: (_, scrollController) => ListenableBuilder(
          listenable: game,
          builder: (_, _) => FutureBuilder<List<CatalogCard>>(
            future: crestOptions,
            builder: (builderContext, snapshot) {
              final catalogCrests = snapshot.data ?? const <CatalogCard>[];
              final options = <CardDefinition>[
                ...fromLibrary,
                for (final entry in catalogCrests)
                  if (!fromLibrary.any((c) => c.name == entry.name))
                    CardDefinition(
                      id: 'catalog:${entry.attributes['cardNo'] ?? entry.name}',
                      gameId: definition.id,
                      name: entry.name,
                      attributes: entry.attributes,
                      createdAt: DateTime.fromMillisecondsSinceEpoch(0),
                      updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
                    ),
              ];

              return ListView(
                controller: scrollController,
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                children: [
                  SectionHeader(
                    title: 'Crest zone (${side.crestZone.length})',
                    caption: '${side.energy} of ${side.energyCap} energy',
                  ),
                  if (side.rideCrest != null)
                    Text(
                      '${side.rideCrest!.name} is still in the ride deck. It '
                      'reaches the crest zone on the first ride — which is why '
                      'whoever goes first charges nothing on turn one.',
                      style: const TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  if (side.crestZone.isEmpty && side.rideCrest == null)
                    const Text(
                      'Empty. A ride deck crest puts itself here on the first '
                      'ride; a stride deck\'s crest is put here by an ability, '
                      'so you play it below when that ability fires.',
                      style: TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 12,
                      ),
                    ),

                  // What is in the zone, each with what it charges and a way
                  // back out. One crest leaving never disturbs the others.
                  for (final crest in side.crestZone) ...[
                    const SizedBox(height: 14),
                    _CardHeading(card: crest),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            game.engine.chargeOf(crest) == 0
                                ? 'Charges no energy of its own — what it does '
                                      'is on the card.'
                                : 'Charges ${game.engine.chargeOf(crest)} at the '
                                      'beginning of every ride phase, on its own.',
                            style: const TextStyle(
                              color: AppColors.textMuted,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () {
                            game.removeCrest(side, crest);
                            Navigator.of(sheetContext).pop();
                          },
                          child: const Text('Take it out'),
                        ),
                      ],
                    ),
                  ],

                  const SizedBox(height: 14),
                  const Text(
                    'Spending it is an ability, so it is yours to apply',
                    style: TextStyle(
                      color: AppColors.textFaint,
                      fontSize: 11,
                      letterSpacing: 0.6,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final cost in [1, 2, 3, 7])
                        OutlinedButton(
                          onPressed: side.energy < cost
                              ? null
                              : () => game.setEnergy(side, side.energy - cost),
                          child: Text('Blast $cost'),
                        ),
                      OutlinedButton(
                        onPressed: () => game.setEnergy(side, side.energy + 1),
                        child: const Text('Charge 1'),
                      ),
                    ],
                  ),

                  const SizedBox(height: 18),
                  const Text(
                    'How much you may hold',
                    style: TextStyle(
                      color: AppColors.textFaint,
                      fontSize: 11,
                      letterSpacing: 0.6,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'The Energy Generator says ten. A card that raises the '
                    'maximum -- "gets +5" -- is played to '
                    '${PlaytestSide.baseEnergyCap + 5}, and the new cap stays '
                    'until you change it back.',
                    style: const TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton(
                        onPressed: side.energyCap == 15
                            ? null
                            : () => game.setEnergyCap(side, 15),
                        child: const Text('Cap 15'),
                      ),
                      OutlinedButton(
                        onPressed: side.energyCap == PlaytestSide.baseEnergyCap
                            ? null
                            : () => game.setEnergyCap(
                                side,
                                PlaytestSide.baseEnergyCap,
                              ),
                        child: const Text('Cap 10'),
                      ),
                      OutlinedButton(
                        onPressed: () =>
                            game.setEnergyCap(side, side.energyCap + 1),
                        child: const Text('+1 cap'),
                      ),
                      OutlinedButton(
                        onPressed: side.energyCap <= 1
                            ? null
                            : () => game.setEnergyCap(side, side.energyCap - 1),
                        child: const Text('-1 cap'),
                      ),
                    ],
                  ),

                  const SizedBox(height: 18),
                  const Text(
                    'Play a crest',
                    style: TextStyle(
                      color: AppColors.textFaint,
                      fontSize: 11,
                      letterSpacing: 0.6,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Added to the crest zone beside whatever is already there.',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                  ),
                  if (snapshot.connectionState == ConnectionState.waiting)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text(
                        'Reading the card database…',
                        style: TextStyle(
                          color: AppColors.textFaint,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  if (snapshot.connectionState != ConnectionState.waiting &&
                      options.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text(
                        'No crest to play. Add one to your library and it will '
                        'show up here.',
                        style: TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  for (final option in options)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: CardImage(
                        url: option.attributes['imageUrl'],
                        width: 32,
                      ),
                      title: Text(
                        option.name,
                        style: const TextStyle(
                          color: AppColors.text,
                          fontSize: 14,
                        ),
                      ),
                      subtitle: Text(
                        option.attributes['effect']?.split('\n').first ??
                            'A crest.',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 12,
                        ),
                      ),
                      trailing: TextButton(
                        onPressed: () {
                          game.playCrest(side, option);
                          Navigator.of(sheetContext).pop();
                        },
                        child: const Text('Play'),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}

/// What counts as a crest: the ride deck crest a Divinez deck carries, and
/// the crest a Stride Deckset's own ability puts into the crest zone --
/// DZ-SS03/T01EN Nightrose and its like, which are what let those decks
/// stride at all.
/// The order zone tokens the card database knows, or none where it is not
/// there to be read.
Future<List<CatalogCard>> _orderTokenOptions(
  BuildContext context,
  GameDefinition game,
) async {
  final asset = game.catalogAsset;
  if (asset == null) return const [];
  final catalog = context.read<CardCatalog?>();
  if (catalog == null) return const [];
  return (await catalog.load(asset)).where(isOrderZoneToken).toList();
}

/// The rules text of every card [side] plays with, wherever it is now: what
/// says which tokens the deck makes.
List<String> _effectsOf(PlaytestSide side) => [
  for (final zone in [
    side.deck,
    side.hand,
    side.rideDeck,
    side.soul,
    side.drop,
    side.damage,
    side.bind,
    side.gZone,
    side.removed,
    side.orderZone,
  ])
    for (final card in zone) card.card.attributes['effect'] ?? '',
  for (final unit in side.field.values) ...[
    unit.card.card.attributes['effect'] ?? '',
    unit.legionMate?.card.attributes['effect'] ?? '',
  ],
];

/// Whether [side]'s cards fill an AutoMOD gauge.
bool _usesAutoMod(PlaytestSide side) =>
    _effectsOf(side).any((e) => e.contains('AutoMOD gauge'));

/// The AutoMOD gauge: what is in it, where each card goes when it leaves,
/// and putting one more there -- from the drop, as most of the deck's
/// abilities say, or from the top of the deck, as one that looks says.
void _showAutoModSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (_, scrollController) => ListenableBuilder(
          listenable: game,
          builder: (_, _) {
            final yours = game.controls(side);
            // The deck's top is its end; the top seven, top first.
            final top = side.deck.reversed.take(7).toList();
            Widget heading(String text) => Padding(
              padding: const EdgeInsets.only(top: 18, bottom: 4),
              child: Text(
                text,
                style: const TextStyle(
                  color: AppColors.textFaint,
                  fontSize: 11,
                  letterSpacing: 0.6,
                  fontWeight: FontWeight.w700,
                ),
              ),
            );
            Widget row(GameCard card, String key, Widget trailing) => ListTile(
              key: ValueKey(key),
              contentPadding: EdgeInsets.zero,
              leading: CardImage(
                url: card.card.attributes['imageUrl'],
                width: 32,
              ),
              title: Text(
                card.name,
                style: const TextStyle(color: AppColors.text, fontSize: 14),
              ),
              subtitle: Text(
                'Grade ${card.grade}',
                style: const TextStyle(
                  color: AppColors.textMuted,
                  fontSize: 12,
                ),
              ),
              trailing: trailing,
            );
            return ListView(
              key: const ValueKey('automod-sheet'),
              controller: scrollController,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              children: [
                SectionHeader(
                  title: 'AutoMOD gauge (${side.autoMod.length})',
                  caption:
                      'Face up and public. A card that counts gauges -- '
                      '"+5000 for every two of your AutoMOD gauges" -- counts '
                      'these, and X-ceed NET adds its power on its own.',
                ),
                if (side.autoMod.isEmpty)
                  const Text(
                    'Empty.',
                    style: TextStyle(color: AppColors.textMuted),
                  ),
                for (final card in side.autoMod) ...[
                  row(
                    card,
                    'automod-card-${card.instanceId}',
                    const SizedBox.shrink(),
                  ),
                  if (yours)
                    Wrap(
                      spacing: 4,
                      children: [
                        for (final exit in [
                          (OrderExit.hand, 'To hand'),
                          (OrderExit.drop, 'To the drop'),
                          (OrderExit.soul, 'To the soul'),
                          (OrderExit.removed, 'Out of the game'),
                        ])
                          TextButton(
                            key: ValueKey(
                              'automod-exit-${card.instanceId}-${exit.$1.name}',
                            ),
                            onPressed: () =>
                                game.fromAutoMod(side, card, to: exit.$1),
                            child: Text(exit.$2),
                          ),
                      ],
                    ),
                ],
                if (yours) ...[
                  heading('FROM THE DROP ZONE'),
                  if (side.drop.isEmpty)
                    const Text(
                      'The drop zone is empty.',
                      style: TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  for (final card in side.drop.reversed)
                    row(
                      card,
                      'automod-from-drop-${card.instanceId}',
                      TextButton(
                        onPressed: () => game.toAutoMod(side, card),
                        child: const Text('To gauge'),
                      ),
                    ),
                  heading('FROM THE TOP OF THE DECK'),
                  const Text(
                    'For an ability that looks at the top cards and puts one '
                    'face up as a gauge. Shuffle afterwards if it says to.',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                  ),
                  ExpansionTile(
                    key: const ValueKey('automod-deck-top'),
                    tilePadding: EdgeInsets.zero,
                    title: Text(
                      'Look at the top ${top.length}',
                      style: const TextStyle(color: AppColors.text),
                    ),
                    children: [
                      for (final card in top)
                        row(
                          card,
                          'automod-from-deck-${card.instanceId}',
                          TextButton(
                            onPressed: () => game.toAutoMod(side, card),
                            child: const Text('To gauge'),
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            );
          },
        ),
      ),
    ),
  );
}

const _crestTypes = {'ride-deck-crest', 'crest'};

/// The crests the card database knows, or none where it is not
/// there to be read -- a test, or a build with no catalog.
Future<List<CatalogCard>> _crestOptions(
  BuildContext context,
  GameDefinition game,
) async {
  final asset = game.catalogAsset;
  if (asset == null) return const [];
  final catalog = context.read<CardCatalog?>();
  if (catalog == null) return const [];
  final cards = await catalog.load(asset);
  return cards
      .where((card) => _crestTypes.contains(card.attributes['cardType']))
      .toList();
}

/// The G zone, and the stride it exists for.
void _showGZoneSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
) {
  final yours = game.controls(side);
  final canStride = yours && game.engine.canStride(side);

  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      builder: (_, scrollController) => ListView(
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        children: [
          SectionHeader(
            title: 'G zone (${side.gZone.length})',
            caption: '${side.generationBreak} face up',
          ),
          Text(
            canStride
                ? 'Pick a G unit to stride, then discard cards worth grade 3 '
                      'or more between them to pay for it. Striding again '
                      'over a stride is allowed: the unit standing there '
                      'goes back face up.'
                : 'A stride needs a grade 3 vanguard and grade 3 worth of '
                      'cards in hand to discard.',
            style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
          ),
          const SizedBox(height: 6),
          const Text(
            'A G unit comes back face up when its stride ends. Turn cards up '
            'and down here for the abilities that count them or pay with '
            'them.',
            style: TextStyle(color: AppColors.textMuted, fontSize: 12),
          ),
          const SizedBox(height: 12),
          // Same shape as the other piles: the card, then what can be done
          // with it underneath, since two actions will not sit beside a name.
          for (final card in side.gZone)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Opacity(
                    opacity: side.isFaceUp(card) ? 1 : 0.4,
                    child: CardImage(url: card.imageUrl, width: 32),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          card.name,
                          style: const TextStyle(
                            color: AppColors.text,
                            fontSize: 14,
                          ),
                        ),
                        Text(
                          'Grade ${card.grade} · ${card.power} power · '
                          '${side.isFaceUp(card) ? 'face up' : 'face down'}',
                          style: TextStyle(
                            color: side.isFaceUp(card)
                                ? AppColors.warning
                                : AppColors.textMuted,
                            fontSize: 12,
                          ),
                        ),
                        Wrap(
                          spacing: 4,
                          children: [
                            if (canStride)
                              TextButton(
                                onPressed: () {
                                  Navigator.of(sheetContext).pop();
                                  _showStrideCostSheet(
                                    context,
                                    game,
                                    side,
                                    card,
                                  );
                                },
                                child: const Text('Stride'),
                              ),
                            if (yours)
                              TextButton(
                                onPressed: () {
                                  game.flipG(
                                    side,
                                    card,
                                    faceUp: !side.isFaceUp(card),
                                  );
                                  Navigator.of(sheetContext).pop();
                                },
                                child: Text(
                                  side.isFaceUp(card)
                                      ? 'Turn face down'
                                      : 'Flip face up',
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    ),
  );
}

/// Picks the cards discarded to pay for a stride.
void _showStrideCostSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
  GameCard strider,
) {
  final picks = <GameCard>{};

  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => StatefulBuilder(
      builder: (builderContext, setSheetState) {
        final total = picks.fold(0, (sum, card) => sum + card.grade);
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SectionHeader(
                  title: 'Pay for ${strider.name}',
                  caption:
                      'Discard cards worth grade 3 or more. '
                      'Picked: $total.',
                ),
                for (final card in side.hand)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: picks.contains(card),
                    onChanged: (checked) => setSheetState(() {
                      if (checked ?? false) {
                        picks.add(card);
                      } else {
                        picks.remove(card);
                      }
                    }),
                    title: Text(
                      card.name,
                      style: const TextStyle(
                        color: AppColors.text,
                        fontSize: 14,
                      ),
                    ),
                    subtitle: Text(
                      'Grade ${card.grade}',
                      style: const TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: total < 3
                        ? null
                        : () {
                            game.stride(side, strider, picks.toList());
                            Navigator.of(sheetContext).pop();
                          },
                    child: Text(total < 3 ? 'Grade $total of 3' : 'Stride'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// One player's six circles, back row nearer the middle for the opponent so
/// the two boards face each other the way they would on a table.
class _Field extends StatelessWidget {
  const _Field({
    required this.game,
    required this.side,
    required this.isYours,
    this.circleSize,
  });

  final PlaytestController game;
  final PlaytestSide side;
  final bool isYours;

  /// How wide to draw each circle, where something has worked that out.
  ///
  /// A phone gives the field its whole width and the circles divide it up.
  /// A desktop window is wider than the board wants to be and shorter than
  /// two fields of that width would need, so there the size comes from the
  /// height there is to fit them in, and the field is only as wide as that
  /// makes it.
  final double? circleSize;

  /// The vertical gap above and below a row of circles.
  static const rowGap = 3.0;

  /// The gap between two circles, counting both their paddings.
  static const columnGap = 6.0;

  /// A circle is a shade wider than it is tall, like the card on it.
  static const shape = 1.05;

  /// How wide a field of circles [size] across comes out.
  static double widthFor(double size) => size * 3 + columnGap * 3;

  @override
  Widget build(BuildContext context) {
    const front = [Circle.frontLeft, Circle.vanguard, Circle.frontRight];
    const back = [Circle.backLeft, Circle.backCenter, Circle.backRight];
    // The far side of the table, seen from across it: their back row is
    // furthest away, and their left is on your right, so their front left
    // faces your front right as it does over a real mat.
    final rows = isYours
        ? [front, back]
        : [back.reversed.toList(), front.reversed.toList()];

    return Column(
      children: [
        for (final row in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: rowGap),
            child: Row(
              mainAxisSize: circleSize == null
                  ? MainAxisSize.max
                  : MainAxisSize.min,
              children: [
                for (final circle in row)
                  _sized(
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: columnGap / 2,
                      ),
                      child: _CircleSlot(
                        // Named so a test can reach one circle in particular
                        // rather than counting its way across the board.
                        key: ValueKey('circle-${side.name}-${circle.name}'),
                        game: game,
                        side: side,
                        circle: circle,
                        isYours: isYours,
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _sized(Widget child) => circleSize == null
      ? Expanded(child: child)
      : SizedBox(width: circleSize! + columnGap, child: child);
}

class _CircleSlot extends StatelessWidget {
  const _CircleSlot({
    super.key,
    required this.game,
    required this.side,
    required this.circle,
    required this.isYours,
  });

  final PlaytestController game;
  final PlaytestSide side;
  final Circle circle;
  final bool isYours;

  @override
  Widget build(BuildContext context) {
    return _HandDrop(
      accept: (card) => circleDrop(game, side, circle, card),
      builder: (lit) => _slot(context, dragOver: lit),
    );
  }

  Widget _slot(BuildContext context, {required bool dragOver}) {
    final unit = side.field[circle];
    final held = game.holding;
    // Calling is offered in the battle phase as well as the main one: the
    // abilities that call out of a deck fire mid-battle, and a board that
    // only allowed it before the fight could not play them.
    // Whose board this is, and whether you are the one playing it. With both
    // hands yours that is both boards, one turn at a time.
    final mine = game.controls(side) && game.isTurnOf(side);
    final canPlace =
        mine &&
        held != null &&
        game.engine.canCall(side, held, circle) &&
        (game.state.phase == PlaytestPhase.main ||
            game.state.phase == PlaytestPhase.battle);

    // Highlight what this tap would do right now: a place, an attack, or a
    // target for the attack you are making.
    final isAttackTarget =
        !game.isTurnOf(side) &&
        game.state.phase == PlaytestPhase.battle &&
        game.selectedAttacker != null &&
        circle.isFrontRow &&
        unit != null &&
        unit.isActive;
    final isAttacker =
        mine &&
        game.state.phase == PlaytestPhase.battle &&
        game.engine.canAttack(side) &&
        unit != null &&
        unit.isActive &&
        !unit.rested &&
        circle.isFrontRow;

    final borderColour = canPlace || isAttackTarget || dragOver
        ? AppColors.accent
        : (game.selectedAttacker == circle && game.isTurnOf(side)
              ? AppColors.warning
              : AppColors.border);

    return GestureDetector(
      onTap: () => _onTap(context, canPlace, isAttackTarget, isAttacker),
      onLongPress: unit == null
          ? null
          : () => _showUnitSheet(context, game, side, circle, unit),
      child: AspectRatio(
        aspectRatio: 1.05,
        child: unit == null
            ? _emptyCircle(borderColour)
            : _occupied(unit, borderColour),
      ),
    );
  }

  /// A circle with nothing on it: the ring printed on the mat, lit when a tap
  /// would do something with it.
  Widget _emptyCircle(Color highlight) {
    final lit = highlight != AppColors.border;
    return Stack(
      fit: StackFit.expand,
      children: [
        MatRing(
          label: circle == Circle.vanguard ? 'VC' : 'RC',
          doubled: circle == Circle.vanguard,
          lit: lit,
          colour: lit ? highlight : MatColors.line,
        ),
        // The circle's markers, which stay whatever unit is on it.
        if (side.markersOn(circle).isNotEmpty)
          Positioned(
            left: 0,
            top: 0,
            child: MarkerBadge(
              key: ValueKey('markers-${side.name}-${circle.name}'),
              markers: side.markersOn(circle),
            ),
          ),
      ],
    );
  }

  Widget _occupied(FieldUnit unit, Color borderColour) {
    return Readable(card: unit.card, child: _tile(unit, borderColour));
  }

  Widget _tile(FieldUnit unit, Color borderColour) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: borderColour,
          width: borderColour == AppColors.border ? 1 : 2,
        ),
        boxShadow: borderColour == AppColors.border
            ? null
            : [
                BoxShadow(
                  color: borderColour.withValues(alpha: 0.45),
                  blurRadius: 10,
                ),
              ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          _UnitTile(
            unit: unit,
            circle: circle,
            circlePower: side.circlePower(
              circle,
              ownTurn: game.state.active == side,
            ),
          ),
          // The circle's markers, which stay whatever unit is on it.
          if (side.markersOn(circle).isNotEmpty)
            Positioned(
              left: 0,
              top: 0,
              child: MarkerBadge(
                key: ValueKey('markers-${side.name}-${circle.name}'),
                markers: side.markersOn(circle),
              ),
            ),
        ],
      ),
    );
  }

  void _onTap(
    BuildContext context,
    bool canPlace,
    bool isAttackTarget,
    bool isAttacker,
  ) {
    if (canPlace) {
      game.placeHeld(circle);
      return;
    }
    if (isAttackTarget) {
      game.attackWithSelected(circle);
      return;
    }
    if (isAttacker) {
      game.selectAttacker(circle);
      return;
    }
    final unit = side.field[circle];
    if (unit != null) {
      _showUnitSheet(context, game, side, circle, unit);
    } else if (game.controls(side) && circle.isRearGuard) {
      // An empty circle is where a token is called to, and can still be
      // given a marker: the ability chooses a circle, not a unit.
      if (unitTokenNamesIn(_effectsOf(side)).isNotEmpty) {
        _showCallTokenSheet(context, game, side, circle);
      } else if (side.markersOn(circle).isNotEmpty ||
          markerNamesIn(_effectsOf(side)).isNotEmpty) {
        _showMarkerSheet(context, game, side, circle);
      }
    }
  }
}

/// The markers on a circle, in its corner. Shared with the two-device
/// board.
class MarkerBadge extends StatelessWidget {
  const MarkerBadge({super.key, required this.markers});

  final List<GameCard> markers;

  @override
  Widget build(BuildContext context) {
    final names = <String, int>{};
    for (final marker in markers) {
      names[marker.name] = (names[marker.name] ?? 0) + 1;
    }
    return Container(
      constraints: const BoxConstraints(maxWidth: 80),
      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
      decoration: const BoxDecoration(
        color: _markerColour,
        borderRadius: BorderRadius.only(bottomRight: Radius.circular(6)),
      ),
      child: Text(
        [
          for (final entry in names.entries)
            entry.value > 1 ? '${entry.key} ×${entry.value}' : entry.key,
        ].join(', '),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Colors.black,
          fontSize: 8,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

/// The colour a circle's markers are drawn in.
const _markerColour = Color(0xFF7FD6E8);

/// A rear-guard circle's markers: what is on it, and putting one more there.
void _showMarkerSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
  Circle circle,
) {
  final definition = gameById(game.gameId);
  final asset = definition.catalogAsset;
  final catalog = context.read<CardCatalog?>();
  final options = asset == null || catalog == null
      ? Future.value(const <CatalogCard>[])
      : catalog.load(asset).then((cards) => cards.where(isMarkerCard).toList());
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (_, scrollController) => ListenableBuilder(
          listenable: game,
          builder: (_, _) => ListView(
            key: const ValueKey('marker-sheet'),
            controller: scrollController,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            children: [
              SectionHeader(
                title: 'Markers on ${circle.label}',
                caption: side.field[circle] == null
                    ? 'No unit here. A marker stays on the circle for the '
                          'next one.'
                    : 'On ${side.field[circle]!.card.name}\u2019s circle. '
                          'What a marker gives is on the marker.',
              ),
              if (side.markersOn(circle).isEmpty)
                const Text(
                  'None yet.',
                  style: TextStyle(color: AppColors.textMuted),
                ),
              for (final marker in side.markersOn(circle)) ...[
                const SizedBox(height: 8),
                _CardHeading(card: marker),
                TextButton(
                  key: ValueKey('marker-remove-${marker.instanceId}'),
                  onPressed: () => game.removeMarker(side, circle, marker),
                  child: const Text('Take it off'),
                ),
              ],
              OrderTokenPicker.markers(
                options: options,
                effects: _effectsOf(side),
                gameId: definition.id,
                onPick: (marker) => game.placeMarker(side, circle, marker),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Calling a token unit -- a Plant -- to one of [side]'s rear-guard circles,
/// or to every one of them that is empty, as "call up to four Plant tokens
/// to (RC)" says.
void _showCallTokenSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
  Circle circle,
) {
  final definition = gameById(game.gameId);
  final asset = definition.catalogAsset;
  final catalog = context.read<CardCatalog?>();
  final options = asset == null || catalog == null
      ? Future.value(const <CatalogCard>[])
      : catalog
            .load(asset)
            .then((cards) => cards.where(isUnitTokenCard).toList());
  final makesMarkers =
      side.markersOn(circle).isNotEmpty ||
      markerNamesIn(_effectsOf(side)).isNotEmpty;
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (_, scrollController) => ListView(
          key: const ValueKey('token-sheet'),
          controller: scrollController,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          children: [
            SectionHeader(
              title: circle.label,
              caption: side.field[circle] == null
                  ? 'Empty.'
                  : 'Calling a token here puts '
                        '${side.field[circle]!.card.name} into the drop zone.',
            ),
            OrderTokenPicker.units(
              options: options,
              effects: _effectsOf(side),
              gameId: definition.id,
              onPick: (token) {
                game.callToken(side, circle, token);
                Navigator.of(sheetContext).pop();
              },
              onPickAll: (token) {
                for (final each in Circle.values) {
                  if (each.isRearGuard && side.field[each] == null) {
                    game.callToken(side, each, token);
                  }
                }
                Navigator.of(sheetContext).pop();
              },
            ),
            if (makesMarkers)
              ListTile(
                key: const ValueKey('token-sheet-markers'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(
                  Icons.push_pin_outlined,
                  color: AppColors.accent,
                ),
                title: const Text(
                  'Markers on this circle',
                  style: TextStyle(color: AppColors.text),
                ),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _showMarkerSheet(context, game, side, circle);
                },
              ),
          ],
        ),
      ),
    ),
  );
}

/// The colour a D-Legion is marked in on the board.
const _legionColour = Color(0xFFF5A35B);

class _UnitTile extends StatelessWidget {
  const _UnitTile({
    required this.unit,
    required this.circle,
    this.circlePower = 0,
  });

  final FieldUnit unit;
  final Circle circle;

  /// What the circle's markers give the unit: X-ceed NET's AutoMOD power.
  final int circlePower;

  @override
  Widget build(BuildContext context) {
    // A locked card is face down on the table, so it is face down here: the
    // art upside down and dimmed under a lock, with its power hidden, since
    // a locked card has none to give.
    if (unit.locked) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Opacity(
            opacity: 0.25,
            child: RotatedBox(
              quarterTurns: 2,
              child: CardImage(url: unit.card.imageUrl, width: 140),
            ),
          ),
          Container(color: AppColors.surface.withValues(alpha: 0.6)),
          const Center(
            child: Icon(Icons.lock_outline, size: 20, color: AppColors.warning),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              color: Colors.black.withValues(alpha: 0.7),
              padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
              child: const Text(
                'LOCKED',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  color: AppColors.warning,
                  letterSpacing: 0.5,
                ),
              ),
            ),
          ),
        ],
      );
    }

    final mate = unit.legionMate;
    final power = unit.power + circlePower;
    return LayoutBuilder(
      builder: (context, box) {
        // The numbers are sized to the circle, so a card reads the same on a
        // phone's small circles and a desktop's large ones.
        final big = (box.maxWidth * 0.17).clamp(11.0, 20.0);
        final small = (big * 0.55).clamp(8.0, 11.0);
        return Stack(
          fit: StackFit.expand,
          children: [
            // A rested unit is turned sideways, as it is on the table.
            unit.rested
                ? Opacity(
                    opacity: 0.8,
                    child: RotatedBox(
                      key: ValueKey('rested-${unit.card.instanceId}'),
                      quarterTurns: 1,
                      child: CardImage(url: unit.card.imageUrl, width: 140),
                    ),
                  )
                : CardImage(url: unit.card.imageUrl, width: 140),
            // The D-Legion partner stands beside the vanguard on its circle,
            // so it is drawn there, smaller, in the top corner.
            if (mate != null)
              Align(
                key: ValueKey('legion-mate-${mate.instanceId}'),
                alignment: Alignment.topRight,
                child: FractionallySizedBox(
                  widthFactor: 0.42,
                  child: Tooltip(
                    message: 'D-Legion: ${mate.name}',
                    child: AspectRatio(
                      aspectRatio: cardAspectRatio,
                      child: Container(
                        decoration: BoxDecoration(
                          border: Border.all(color: _legionColour, width: 1.5),
                        ),
                        child: CardImage(url: mate.imageUrl, width: 60),
                      ),
                    ),
                  ),
                ),
              ),
            if (mate != null)
              Positioned(
                left: 0,
                top: 0,
                child: Container(
                  color: _legionColour,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 3,
                    vertical: 1,
                  ),
                  child: const Text(
                    'D-LEGION',
                    style: TextStyle(
                      fontSize: 8,
                      fontWeight: FontWeight.w800,
                      color: Colors.black,
                    ),
                  ),
                ),
              ),
            // The card's name and numbers across the foot of the art, the
            // way a card on a mat is read: power large, critical beside it.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(4, 8, 4, 2),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0),
                      Colors.black.withValues(alpha: 0.85),
                    ],
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      unit.card.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: small,
                        color: Colors.white70,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              '$power',
                              style: TextStyle(
                                fontSize: big,
                                height: 1.1,
                                fontStyle: FontStyle.italic,
                                fontWeight: FontWeight.w900,
                                color: unit.powerBonus > 0 || circlePower > 0
                                    ? AppColors.success
                                    : Colors.white,
                              ),
                            ),
                          ),
                        ),
                        // A hollowed unit is on loan: it fights this turn and
                        // is retired at the end of it.
                        if (unit.hollowed)
                          Text(
                            ' ☠',
                            style: TextStyle(
                              fontSize: small,
                              color: AppColors.warning,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        // A unit given [Boost] by an ability is a booster for
                        // the turn, which its grade would not tell you.
                        if (unit.grantedBoost)
                          Text(
                            ' ⇧',
                            style: TextStyle(
                              fontSize: small,
                              color: AppColors.accent,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        const Spacer(),
                        Text(
                          '★${unit.critical}',
                          style: TextStyle(
                            fontSize: small + 1,
                            fontStyle: FontStyle.italic,
                            color: unit.criticalBonus > 0
                                ? AppColors.warning
                                : unit.criticalBonus < 0
                                ? AppColors.textFaint
                                : Colors.white,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The strip between the two boards: the battle, laid out as its zones.
///
/// A guardian circle and a trigger zone are where a fight is actually read in
/// the real game -- what was thrown in front of the attack, and what came off
/// the top -- so they are shown as the cards they are rather than folded into
/// a shield total and a log line.
class _Middle extends StatelessWidget {
  const _Middle({required this.game});

  final PlaytestController game;

  @override
  Widget build(BuildContext context) {
    final attack = game.state.attack;
    final checks = game.triggerZone;

    if (attack == null && checks.isEmpty) {
      // The middle of the mat, with the guardian circle printed on it.
      return SizedBox(
        height: 34,
        child: Stack(
          children: [
            Positioned.fill(
              child: Center(child: Container(height: 1, color: MatColors.line)),
            ),
            Center(
              child: SizedBox.square(
                dimension: 34,
                child: _GuardianRing(game: game),
              ),
            ),
          ],
        ),
      );
    }

    return _HandDrop(
      key: const ValueKey('battle-drop'),
      accept: (card) => guardianDrop(game, card),
      builder: (lit) => _panel(attack, checks, lit),
    );
  }

  Widget _panel(PendingAttack? attack, List<CheckedCard> checks, bool lit) {
    final panel = _battlePanel(attack, checks);
    // Lit while a card that could guard is held over it.
    return lit
        ? DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.accent, width: 2),
            ),
            child: panel,
          )
        : panel;
  }

  Widget _battlePanel(PendingAttack? attack, List<CheckedCard> checks) {
    return Panel(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (attack != null) ...[
            Text(
              '${attack.attacker.card.name} → ${attack.target.card.name}'
              '   ${attack.attackPower} vs ${attack.defence}'
              '${attack.perfectGuarded ? '  (perfect guard)' : ''}',
              style: TextStyle(
                color: attack.connects ? AppColors.danger : AppColors.success,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            _GuardianZone(attack: attack),
          ],
          if (checks.isNotEmpty) ...[
            const SizedBox(height: 8),
            _TriggerZone(game: game, checks: checks),
          ],
        ],
      ),
    );
  }
}

/// The guardian circle: what has been called in front of this attack.
class _GuardianZone extends StatelessWidget {
  const _GuardianZone({required this.attack});

  final PendingAttack attack;

  @override
  Widget build(BuildContext context) {
    return _ZoneStrip(
      label: 'Guardian',
      trailing: attack.perfectGuarded
          ? 'perfect guard'
          : attack.guardians.isEmpty
          ? null
          : '+${attack.shield} shield',
      empty: 'Nothing guarding',
      children: [
        for (final card in attack.guardians)
          _CheckTile(
            card: card,
            caption: card.isSentinel ? 'PG' : '${card.shield ~/ 1000}k',
            colour: card.isSentinel ? AppColors.success : AppColors.textMuted,
          ),
      ],
    );
  }
}

/// The trigger zone: every card this battle has turned face up, drive checks
/// and damage checks alike, in the order they were checked.
class _TriggerZone extends StatelessWidget {
  const _TriggerZone({required this.game, required this.checks});

  final PlaytestController game;
  final List<CheckedCard> checks;

  @override
  Widget build(BuildContext context) {
    return _ZoneStrip(
      label: 'Trigger',
      empty: 'Nothing checked',
      children: [
        for (final check in checks)
          _CheckTile(
            card: check.card,
            caption: check.card.trigger ?? check.kind.label.toLowerCase(),
            colour: check.card.trigger != null
                ? AppColors.warning
                : AppColors.textFaint,
            corner: check.kind == CheckKind.drive ? 'D' : '✚',
            cornerColour: check.kind == CheckKind.drive
                ? AppColors.accent
                : AppColors.danger,
            tooltip: check.healed != null
                ? '${check.sideName} · ${check.kind.label} — '
                      'tap to choose who gets it and what it heals'
                : check.isSplittable
                ? '${check.sideName} · ${check.kind.label} — '
                      'tap to choose who gets it'
                : '${check.sideName} · ${check.kind.label}',
            // A trigger's power and critical are the checking player's to
            // place, and they do not have to go to the same unit. A heal's
            // damage is theirs to pick, too.
            onTap: !check.isSplittable && check.healed == null
                ? null
                : () {
                    final side = game.sideNamed(check.sideName);
                    if (side == null || !game.controls(side)) return;
                    _showTriggerSplitSheet(context, game, side, check);
                  },
          ),
      ],
    );
  }
}

/// Who a checked trigger's power and critical go to.
///
/// The board hands them both to the unit that is fighting, because that is
/// right nearly every time. It is still a choice the game gives you, and the
/// split -- the critical on the vanguard, the power on a rear-guard about to
/// swing -- is the whole point of a good many attacks.
void _showTriggerSplitSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
  CheckedCard check,
) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (_, scrollController) => ListenableBuilder(
          listenable: game,
          builder: (_, _) {
            Widget targets({required bool power}) {
              final held = power ? check.powerTo : check.criticalTo;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final entry in side.field.entries)
                    if (entry.value.isActive)
                      ListTile(
                        key: ValueKey(
                          'trigger-${power ? 'power' : 'critical'}-'
                          '${entry.key.name}',
                        ),
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          held == entry.key
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked,
                          size: 18,
                          color: held == entry.key
                              ? AppColors.accent
                              : AppColors.textFaint,
                        ),
                        title: Text(
                          entry.value.card.name,
                          style: const TextStyle(
                            color: AppColors.text,
                            fontSize: 14,
                          ),
                        ),
                        subtitle: Text(
                          '${entry.key.label} · ${entry.value.power} power'
                          '${entry.value.critical == 1 ? '' : ' · ${entry.value.critical} critical'}',
                          style: const TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12,
                          ),
                        ),
                        onTap: () => game.moveTriggerGift(
                          side,
                          check,
                          entry.key,
                          power: power,
                        ),
                      ),
                ],
              );
            }

            return ListView(
              controller: scrollController,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              children: [
                SectionHeader(
                  title: check.card.name,
                  caption:
                      '${check.card.trigger} trigger — its power and its '
                      'critical can go to different units.',
                ),
                if (check.powerGiven > 0) ...[
                  Text(
                    'Power +${check.powerGiven}',
                    style: const TextStyle(
                      color: AppColors.textFaint,
                      fontSize: 11,
                      letterSpacing: 0.6,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  targets(power: true),
                ],
                if (check.criticalGiven > 0) ...[
                  const SizedBox(height: 12),
                  Text(
                    'Critical +${check.criticalGiven}',
                    style: const TextStyle(
                      color: AppColors.textFaint,
                      fontSize: 11,
                      letterSpacing: 0.6,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  targets(power: false),
                ],
                if (check.healed != null) ...[
                  const SizedBox(height: 12),
                  const Text(
                    'HEALED',
                    style: TextStyle(
                      color: AppColors.textFaint,
                      fontSize: 11,
                      letterSpacing: 0.6,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  ..._healChoices(game, side, check),
                ],
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    child: const Text('Done'),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

/// The damage a heal trigger can send to the drop zone, the one it sent
/// marked, and tapping another heals that one instead.
List<Widget> _healChoices(
  PlaytestController game,
  PlaytestSide side,
  CheckedCard check,
) {
  final healed = check.healed;
  if (healed == null) return const [];
  Widget choice(GameCard card, {required bool chosen, required bool spent}) =>
      ListTile(
        key: ValueKey('heal-choice-${card.instanceId}'),
        contentPadding: EdgeInsets.zero,
        leading: Icon(
          chosen ? Icons.radio_button_checked : Icons.radio_button_unchecked,
          size: 18,
          color: chosen ? AppColors.accent : AppColors.textFaint,
        ),
        title: Text(
          card.name,
          style: const TextStyle(color: AppColors.text, fontSize: 14),
        ),
        subtitle: Text(
          chosen
              ? 'Healed — in the drop zone'
              : spent
              ? 'Face down in the damage zone'
              : 'Face up in the damage zone',
          style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
        ),
        onTap: chosen ? null : () => game.changeHeal(side, check, card),
      );
  return [
    choice(healed, chosen: true, spent: check.healedWasSpent),
    for (final card in game.engine.healOptions(side, check).reversed)
      choice(card, chosen: false, spent: side.isSpent(card)),
  ];
}

/// Asks which damage a heal trigger heals, as soon as one goes off.
///
/// The board has already healed the newest damage, so closing this without
/// choosing keeps that. The trigger stays in the trigger zone, and tapping
/// it asks again.
Future<void> _showHealSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
  CheckedCard check,
) => showModalBottomSheet<void>(
  context: context,
  backgroundColor: AppColors.surface,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (sheetContext) => SafeArea(
    child: DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      builder: (_, scrollController) => ListenableBuilder(
        listenable: game,
        builder: (_, _) => ListView(
          key: const ValueKey('heal-sheet'),
          controller: scrollController,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          children: [
            SectionHeader(
              title: '${side.name} heals a damage',
              caption:
                  '${check.card.name} healed the newest damage. Pick another '
                  'to send it to the drop zone instead.',
            ),
            ..._healChoices(game, side, check),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const ValueKey('heal-done'),
                onPressed: () => Navigator.of(sheetContext).pop(),
                child: const Text('Done'),
              ),
            ),
          ],
        ),
      ),
    ),
  ),
);

/// A labelled row of cards, scrolling sideways when there are many.
class _ZoneStrip extends StatelessWidget {
  const _ZoneStrip({
    required this.label,
    required this.children,
    required this.empty,
    this.trailing,
  });

  final String label;
  final List<Widget> children;
  final String empty;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              label.toUpperCase(),
              style: const TextStyle(
                color: AppColors.textFaint,
                fontSize: 9,
                letterSpacing: 0.8,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 8),
              // Takes what is left of the line rather than however much it
              // wants: "+15000 shield" beside a label does not fit the
              // narrow column a wide board puts this in.
              Expanded(
                child: Text(
                  trailing!,
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 4),
        if (children.isEmpty)
          Text(
            empty,
            style: const TextStyle(color: AppColors.textFaint, fontSize: 11),
          )
        else
          SizedBox(
            height: 58,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final child in children)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: child,
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// One card in a zone strip, with a word underneath saying what it is doing.
class _CheckTile extends StatelessWidget {
  const _CheckTile({
    required this.card,
    required this.caption,
    required this.colour,
    this.corner,
    this.cornerColour,
    this.tooltip,
    this.onTap,
  });

  final GameCard card;
  final String caption;
  final Color colour;
  final String? corner;
  final Color? cornerColour;
  final String? tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tile = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Stack(
          children: [
            CardImage(url: card.imageUrl, width: 30),
            if (corner != null)
              Positioned(
                left: 0,
                top: 0,
                child: Container(
                  color: Colors.black.withValues(alpha: 0.75),
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Text(
                    corner!,
                    style: TextStyle(
                      fontSize: 8,
                      fontWeight: FontWeight.w700,
                      color: cornerColour ?? Colors.white,
                    ),
                  ),
                ),
              ),
          ],
        ),
        Text(
          caption,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 8, color: colour),
        ),
      ],
    );
    final label = tooltip;
    final wrapped = onTap == null
        ? tile
        : GestureDetector(onTap: onTap, child: tile);
    return label == null ? wrapped : Tooltip(message: label, child: wrapped);
  }
}

/// Your hand, and what tapping a card does in the phase you are in.
class _Hand extends StatelessWidget {
  const _Hand({required this.game});

  final PlaytestController game;

  /// How wide a card in hand is drawn, on a phone and on a desktop window.
  ///
  /// The board holds itself to a size that fits both players on the screen,
  /// and on a desktop that leaves room underneath it -- which the hand is
  /// the right thing to spend on, since the hand is what you are reading
  /// when you are deciding what to do.
  static const _cardWidth = 58.0;
  static const _wideCardWidth = 92.0;

  @override
  Widget build(BuildContext context) {
    final guarding = game.stage == PlaytestStage.guarding;
    final side = game.handSide;
    final hand = side.hand;
    final wide = MediaQuery.sizeOf(context).width >= wideBoardWidth;
    final cardWidth = wide ? _wideCardWidth : _cardWidth;
    // The card, the padding above and below it, and the line naming whose
    // hand this is: both of them are yours.
    final height = cardWidth / cardAspectRatio + 16 + 18;

    return Container(
      height: height,
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Both hands being yours, which one this is matters more than
          // anything else on the strip.
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    guarding
                        ? '${side.name}\u2019s hand — guarding'
                        : '${side.name}\u2019s hand',
                    style: const TextStyle(
                      color: AppColors.textFaint,
                      fontSize: 10,
                      letterSpacing: 0.6,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (hand.length > 1)
                  InkWell(
                    key: const ValueKey('sort-hand'),
                    onTap: () => game.sortHand(side),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.sort, size: 12, color: AppColors.textMuted),
                        SizedBox(width: 3),
                        Text(
                          'Sort by grade',
                          style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: hand.isEmpty
                ? const Center(
                    child: Text(
                      'No cards in hand',
                      style: TextStyle(
                        color: AppColors.textFaint,
                        fontSize: 12,
                      ),
                    ),
                  )
                : _FannedHand(
                    cardWidth: cardWidth,
                    held: hand.indexWhere((c) => game.holding == c),
                    cards: [
                      for (final card in hand)
                        _HandSlot(
                          key: ValueKey('hand-${card.instanceId}'),
                          game: game,
                          card: card,
                          guarding: guarding,
                          width: cardWidth,
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------ drag and drop

/// What dropping [card], dragged out of the hand, on [side]'s [circle] would
/// do -- ride it, or call it -- or null if it is not a card that can go there.
///
/// The same rules as tapping: a ride in the ride phase, onto the vanguard
/// circle, of a card the hand could ride; a call in the main or battle phase,
/// of a unit the circle takes.
VoidCallback? circleDrop(
  PlaytestController game,
  PlaytestSide side,
  Circle circle,
  GameCard card,
) {
  if (!_fromHandOf(game, side, card) || !game.isTurnOf(side)) return null;
  final phase = game.state.phase;
  if (circle == Circle.vanguard &&
      game.engine.canRide(side) &&
      game.engine.handRideOptions(side).contains(card)) {
    return () => game.ride(card, fromRideDeck: false);
  }
  if ((phase == PlaytestPhase.main || phase == PlaytestPhase.battle) &&
      card.isUnit &&
      game.engine.canCall(side, card, circle)) {
    return () {
      game.hold(card);
      game.placeHeld(circle);
    };
  }
  return null;
}

/// What dropping [card] on the guardian circle would do: guard with it,
/// while an attack is waiting on a guard and it is a card that guards.
VoidCallback? guardianDrop(PlaytestController game, GameCard card) {
  if (game.stage != PlaytestStage.guarding || !card.canGuard) return null;
  if (!game.handSide.hand.contains(card)) return null;
  return () => game.guardWith(card);
}

/// Whether [card] is being dragged out of the hand the board is showing,
/// and that hand is [side]'s.
bool _fromHandOf(PlaytestController game, PlaytestSide side, GameCard card) =>
    game.handSide == side && game.controls(side) && side.hand.contains(card);

/// What dropping [card] on [side]'s order zone would do: set it, for a set
/// order played on its own player's turn.
VoidCallback? _setOrderDrop(
  PlaytestController game,
  PlaytestSide side,
  GameCard card,
) => _fromHandOf(game, side, card) && game.isTurnOf(side) && card.isSetOrder
    ? () => game.playSetOrder(card)
    : null;

/// Lets a card be dropped on [child], doing what [accept] says for it; [lit]
/// builds the child with whether a card that can be dropped is over it.
class _HandDrop extends StatelessWidget {
  const _HandDrop({super.key, required this.accept, required this.builder});

  final VoidCallback? Function(GameCard card) accept;
  final Widget Function(bool lit) builder;

  @override
  Widget build(BuildContext context) {
    return DragTarget<GameCard>(
      onWillAcceptWithDetails: (details) => accept(details.data) != null,
      onAcceptWithDetails: (details) => accept(details.data)?.call(),
      builder: (context, candidates, _) => builder(candidates.isNotEmpty),
    );
  }
}

/// The word a trigger is tagged with, in hand: short enough for a phone's
/// cards.
String triggerTagLabel(String trigger) => switch (trigger) {
  'critical' => 'CRIT',
  _ => trigger.toUpperCase(),
};

/// The colour a trigger is tagged in, in hand.
Color triggerTagColour(String trigger) => switch (trigger) {
  'critical' => AppColors.warning,
  'draw' => const Color(0xFF6FB7FF),
  'front' => const Color(0xFFFF9F5A),
  'heal' => AppColors.success,
  'over' => const Color(0xFFC49BFF),
  _ => AppColors.textMuted,
};

/// A hand held the way a hand is held: fanned out in a shallow arc,
/// overlapping once there are more cards than fit side by side.
///
/// The card under the pointer lifts out of the fan and comes to the front,
/// as does the card picked up to be called. However far the cards overlap,
/// at least the middle of each stays uncovered, so every card can still be
/// tapped; past that the fan scrolls.
class _FannedHand extends StatefulWidget {
  const _FannedHand({
    required this.cards,
    required this.cardWidth,
    this.held = -1,
  });

  final List<Widget> cards;
  final double cardWidth;

  /// The card picked up to be called, if one is.
  final int held;

  @override
  State<_FannedHand> createState() => _FannedHandState();
}

class _FannedHandState extends State<_FannedHand> {
  int? _hovered;

  static const _gap = 6.0;
  static const _pad = 10.0;

  /// How far cards may overlap: each shows at least this share of itself
  /// from under the next, which leaves its middle clear to tap.
  static const _tightest = 0.62;

  @override
  Widget build(BuildContext context) {
    final count = widget.cards.length;
    final width = widget.cardWidth;
    final height = width / cardAspectRatio;
    return LayoutBuilder(
      builder: (context, constraints) {
        final room = constraints.maxWidth - _pad * 2;
        final step = count < 2
            ? 0.0
            : ((room - width) / (count - 1)).clamp(
                width * _tightest,
                width + _gap,
              );
        final span = width + step * (count - 1);
        final middle = (count - 1) / 2;
        // Tilt less the more cards there are, so a big hand does not fan
        // into a circle.
        final tilt = count < 2 ? 0.0 : (0.2 / count).clamp(0.0, 0.05);
        final front = _hovered ?? (widget.held >= 0 ? widget.held : null);

        Widget place(int i) {
          final offset = i - middle;
          final lifted = i == front;
          final drop = middle == 0
              ? 0.0
              : (offset / middle) * (offset / middle) * 4;
          return Positioned(
            left: step * i,
            top: 8 + (lifted ? -6 : drop),
            width: width + 4,
            height: height + 4,
            child: MouseRegion(
              onEnter: (_) => setState(() => _hovered = i),
              onExit: (_) {
                if (_hovered == i) setState(() => _hovered = null);
              },
              child: Transform.rotate(
                angle: lifted ? 0 : offset * tilt,
                alignment: Alignment.bottomCenter,
                child: widget.cards[i],
              ),
            ),
          );
        }

        final order = [
          for (var i = 0; i < count; i += 1)
            if (i != front) i,
          ?front,
        ];
        final fan = SizedBox(
          width: span + 4,
          child: Stack(
            clipBehavior: Clip.none,
            children: [for (final i in order) place(i)],
          ),
        );
        // Centred when it fits, scrolled when even the tightest fan does not.
        return span <= room
            ? Center(child: fan)
            : SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: _pad),
                child: fan,
              );
      },
    );
  }
}

class _HandSlot extends StatelessWidget {
  const _HandSlot({
    super.key,
    required this.game,
    required this.card,
    required this.guarding,
    this.width = 58,
  });

  final PlaytestController game;
  final GameCard card;
  final bool guarding;
  final double width;

  @override
  Widget build(BuildContext context) {
    final held = game.holding == card;
    // A blitz order is not a guardian, but it is the other thing a defender
    // can do about an attack, so it is not greyed out of a guard either.
    final usable = guarding
        ? (card.canGuard || card.isBlitz)
        : (game.isTurnOf(game.handSide) && !game.state.isOver);

    final slot = _slot(context, held, usable);
    // Dragged upward, a card goes to wherever it is let go: a circle, the
    // guardian circle, a pile. Sideways is left to the fan, which scrolls.
    return Readable(
      card: card,
      child: Draggable<GameCard>(
        data: card,
        affinity: Axis.vertical,
        onDragStarted: () => CardReader.show(context, card),
        feedback: Material(
          color: Colors.transparent,
          child: Opacity(
            opacity: 0.9,
            child: CardImage(url: card.imageUrl, width: width),
          ),
        ),
        childWhenDragging: Opacity(opacity: 0.3, child: slot),
        child: slot,
      ),
    );
  }

  Widget _slot(BuildContext context, bool held, bool usable) {
    return GestureDetector(
      onTap: () {
        if (guarding) {
          if (card.canGuard) {
            game.guardWith(card);
          } else if (card.isBlitz) {
            _showHandSheet(context, game, card);
          }
          return;
        }
        _showHandSheet(context, game, card);
      },
      child: Opacity(
        opacity: usable ? 1 : 0.4,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: held ? AppColors.accent : Colors.transparent,
              width: 2,
            ),
          ),
          child: Stack(
            children: [
              CardImage(url: card.imageUrl, width: width),
              Positioned(
                left: 0,
                top: 0,
                child: Container(
                  color: Colors.black.withValues(alpha: 0.7),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 3,
                    vertical: 1,
                  ),
                  child: Text(
                    guarding && card.canGuard
                        ? (card.isSentinel ? 'PG' : '${card.shield ~/ 1000}k')
                        : guarding && card.isBlitz
                        ? 'BLZ'
                        : 'G${card.grade}',
                    style: const TextStyle(
                      fontSize: 9,
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              // A trigger says which one it is, in its colour: what it will
              // do on a check is what decides whether to keep it in hand.
              // Under the grade, on the side of the card a fan leaves showing.
              if (card.trigger != null)
                Positioned(
                  left: 0,
                  top: 14,
                  child: Container(
                    key: ValueKey('trigger-tag-${card.instanceId}'),
                    color: triggerTagColour(card.trigger!),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 3,
                      vertical: 1,
                    ),
                    child: Text(
                      triggerTagLabel(card.trigger!),
                      style: const TextStyle(
                        fontSize: 8,
                        color: Colors.black,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The buttons that move the game on. What is here is always the thing the
/// rules are waiting for.
class _Controls extends StatelessWidget {
  const _Controls({required this.game});

  final PlaytestController game;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Row(children: _buttons(context)),
    );
  }

  List<Widget> _buttons(BuildContext context) {
    final state = game.state;

    if (state.isOver) {
      return [
        Expanded(
          child: Text(
            '${state.winner?.name ?? '—'} wins.',
            style: const TextStyle(
              color: AppColors.text,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ];
    }

    switch (game.stage) {
      case PlaytestStage.guarding:
        final attack = state.attack!;
        // The defender is a player with a name, and saying which one is the
        // difference between a guard made on purpose and one made with the
        // wrong hand.
        final whose = '${state.inactive.name}: ';
        return [
          Expanded(
            child: Text(
              attack.connects
                  ? '${whose}tap shields to guard — it hits for '
                        '${attack.attacker.critical} otherwise.'
                  : '${whose}the attack is held off.',
              style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
            ),
          ),
          FilledButton(
            onPressed: game.confirmGuard,
            child: const Text('Done guarding'),
          ),
        ];

      case PlaytestStage.yourAttack:
        final attack = state.attack!;
        // Owed a check or not, rather than "is this the vanguard": a
        // rear-guard an ability gave drive to checks like anything else.
        final drove = attack.driveChecked || game.drivesLeft == 0;
        // One check per tap. A twin drive is two moments at a table, and what
        // the first turns up is read before the second is flipped.
        final owed = game.drivesLeft;
        final taken = attack.drivesTaken;
        return [
          Expanded(
            child: Text(
              drove
                  ? '${attack.attackPower} against ${attack.defence}.'
                  : taken == 0
                  ? 'Drive check to see what you turn up.'
                  : '${attack.attackPower} against ${attack.defence} — '
                        '$owed to go.',
              style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
            ),
          ),
          if (!drove)
            FilledButton(
              onPressed: game.driveCheck,
              child: Text(
                owed > 1 ? 'Drive check ($owed left)' : 'Drive check',
              ),
            )
          else
            FilledButton(
              onPressed: game.resolveYourAttack,
              child: const Text('Resolve'),
            ),
        ];

      default:
        return _yourTurnButtons(context);
    }
  }

  List<Widget> _yourTurnButtons(BuildContext context) {
    final state = game.state;
    // Both hands are yours, so there is no turn that is not one of them.
    // Which player the bar is talking to is said out loud, since it could be
    // either of them.
    final whose = '${game.me.name}: ';

    return [
      Expanded(
        child: Text(
          whose +
              switch (state.phase) {
                PlaytestPhase.ride =>
                  state.ridden
                      ? 'Ridden. Move on to the main phase.'
                      : 'Ride phase — ride up a grade.',
                PlaytestPhase.main =>
                  game.holding == null
                      ? 'Main phase — drag a card from hand to a circle '
                            '(or tap it) to call it; tap a rear-guard to '
                            'move it up or back.'
                      : 'Tap a circle to call ${game.holding!.name}.',
                PlaytestPhase.battle =>
                  game.holding != null
                      ? 'Tap a circle to call ${game.holding!.name}.'
                      : !game.engine.canAttack(game.me)
                      // The turn one rule, said rather than left as a board that
                      // does not respond.
                      ? 'Turn one — whoever goes first does not attack.'
                      : game.selectedAttacker == null
                      ? 'Battle — tap a front row unit to attack with.'
                      : game.availableBooster == null
                      // Say why the boost is not on offer where a unit is standing
                      // behind and simply cannot give one.
                      ? game.boosterThatCannot == null
                            ? 'Tap the unit to attack.'
                            : '${game.boosterThatCannot!.card.name} cannot boost '
                                  '(grade ${game.boosterThatCannot!.card.grade}) — '
                                  'tap the unit to attack.'
                      : 'Boost is ${game.boostSelected ? 'on' : 'off'} — '
                            'tap the unit to attack.',
                _ => state.phase.label,
              },
          style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
        ),
      ),
      if (state.phase == PlaytestPhase.ride && !state.ridden)
        TextButton(
          onPressed: () => _showRideSheet(context, game),
          child: const Text('Ride'),
        ),
      // Boosting is a choice, not a default: a unit that restands wants its
      // booster kept back for the second swing.
      if (state.phase == PlaytestPhase.battle && game.availableBooster != null)
        TextButton.icon(
          onPressed: game.toggleBoost,
          icon: Icon(
            game.boostSelected
                ? Icons.check_box_outlined
                : Icons.check_box_outline_blank,
            size: 18,
          ),
          label: Text('+${game.availableBooster!.power}'),
          style: TextButton.styleFrom(
            foregroundColor: game.boostSelected
                ? AppColors.accent
                : AppColors.textMuted,
          ),
        ),
      if (state.phase == PlaytestPhase.battle && game.selectedAttacker != null)
        TextButton(
          onPressed: () => game.selectAttacker(null),
          child: const Text('Cancel'),
        ),
      FilledButton(
        onPressed: game.nextPhase,
        child: Text(state.phase == PlaytestPhase.battle ? 'End turn' : 'Next'),
      ),
    ];
  }
}

// ----------------------------------------------------------------- sheets

void _showRideSheet(BuildContext context, PlaytestController game) {
  final fromDeck = game.engine.rideDeckOption(game.me);
  final fromHand = game.engine.handRideOptions(game.me);

  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    // A hand can hold several units of a rideable grade, so the list has to be
    // free to scroll rather than run off the bottom of the sheet.
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SectionHeader(
              title: 'Ride',
              caption: 'The unit you ride over goes to the soul.',
            ),
            if (fromDeck == null && fromHand.isEmpty)
              const Text(
                'Nothing to ride: the ride deck has no next grade and your '
                'hand has nothing of the right grade.',
                style: TextStyle(color: AppColors.textMuted),
              ),
            if (fromDeck != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CardImage(url: fromDeck.imageUrl, width: 36),
                title: Text(
                  fromDeck.name,
                  style: const TextStyle(color: AppColors.text),
                ),
                subtitle: Text(
                  'Ride deck · grade ${fromDeck.grade} · '
                  '${game.me.hand.isEmpty ? 'needs a card to discard' : 'discard a card to ride it'}',
                  style: const TextStyle(color: AppColors.textMuted),
                ),
                // The discard is a choice, so it is asked for rather than
                // taken: which card leaves the hand decides the next turn.
                enabled: game.engine.canRideFromDeck(game.me),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _showRideCostSheet(context, game, fromDeck);
                },
              ),
            for (final card in fromHand)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CardImage(url: card.imageUrl, width: 36),
                title: Text(
                  card.name,
                  style: const TextStyle(color: AppColors.text),
                ),
                subtitle: Text(
                  'From hand · grade ${card.grade}',
                  style: const TextStyle(color: AppColors.textMuted),
                ),
                onTap: () {
                  game.ride(card, fromRideDeck: false);
                  Navigator.of(sheetContext).pop();
                },
              ),
          ],
        ),
      ),
    ),
  );
}

/// What a card in hand can do, and what it says.
/// Paying for a ride out of the ride deck.
///
/// The cost is one card discarded from hand, and which one is a real decision
/// -- the shield you keep, the grade you keep for a stride -- so the hand is
/// laid out and the choice is yours.
void _showRideCostSheet(
  BuildContext context,
  PlaytestController game,
  GameCard riding,
) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (_, scrollController) => ListView(
          controller: scrollController,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          children: [
            SectionHeader(
              title: 'Ride ${riding.name}',
              caption: 'Discard a card from hand to pay for it.',
            ),
            for (final card in game.me.hand)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CardImage(url: card.imageUrl, width: 32),
                title: Text(
                  card.name,
                  style: const TextStyle(color: AppColors.text, fontSize: 14),
                ),
                subtitle: Text(
                  'Grade ${card.grade}'
                  '${card.shield > 0 ? ' · ${card.shield} shield' : ''}'
                  '${card.isSentinel ? ' · perfect guard' : ''}',
                  style: const TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 12,
                  ),
                ),
                trailing: TextButton(
                  onPressed: () {
                    game.ride(riding, fromRideDeck: true, discard: card);
                    Navigator.of(sheetContext).pop();
                  },
                  child: const Text('Discard'),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

void _showHandSheet(
  BuildContext context,
  PlaytestController game,
  GameCard card,
) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: SingleChildScrollView(
        // Padded out from under the keyboard where anything brings one up.
        padding: EdgeInsets.fromLTRB(
          20,
          0,
          20,
          24 + MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardHeading(card: card),
            const SizedBox(height: 12),
            if (game.isTurnOf(game.handSide) &&
                (game.state.phase == PlaytestPhase.main ||
                    game.state.phase == PlaytestPhase.battle) &&
                card.isUnit)
              _SheetAction(
                icon: Icons.add_circle_outline,
                label: 'Call to a circle',
                detail: 'Then tap the circle to put it on.',
                onTap: () {
                  game.hold(card);
                  Navigator.of(sheetContext).pop();
                },
              ),
            // A set order is played and then stays on the table, which is
            // the whole of what makes it a set order.
            if (game.isTurnOf(game.handSide) && card.isSetOrder)
              _SheetAction(
                icon: Icons.push_pin_outlined,
                label: 'Set in the order zone',
                detail:
                    'It stays there, doing what it says, until something '
                    'takes it away.',
                onTap: () {
                  game.playSetOrder(card);
                  Navigator.of(sheetContext).pop();
                },
              ),
            if (game.isTurnOf(game.handSide) &&
                !card.isUnit &&
                !card.isSetOrder)
              _SheetAction(
                icon: Icons.bolt_outlined,
                label: 'Play as an order',
                detail: 'It goes to the drop zone; apply its text yourself.',
                onTap: () {
                  game.playOrder(card);
                  Navigator.of(sheetContext).pop();
                },
              ),
            // The one card that can be played in the middle of a battle, and
            // the defender's answer to an attack they cannot guard.
            if (card.isBlitz && game.state.attack != null)
              _SheetAction(
                icon: Icons.flash_on_outlined,
                label: 'Play as a blitz order',
                detail: game.isTurnOf(game.handSide)
                    ? 'In the middle of your own battle.'
                    : 'Against the attack on the table. Say what shield it '
                          'gives and the board counts it.',
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  final shield = await _askBattleShield(context, card);
                  if (shield != null) game.playBlitz(card, shield: shield);
                },
              ),
            _SheetAction(
              icon: Icons.delete_outline,
              label: 'Discard',
              detail: 'For a cost the card text asks for.',
              onTap: () {
                game.discard(card);
                Navigator.of(sheetContext).pop();
              },
            ),
            _SheetAction(
              icon: Icons.auto_awesome_outlined,
              label: 'To the soul',
              detail:
                  'What a card asks for either way round: as its cost, '
                  'or as the thing it does.',
              onTap: () {
                game.handToSoul(card);
                Navigator.of(sheetContext).pop();
              },
            ),
            _SheetAction(
              icon: Icons.vertical_align_bottom,
              label: 'To the bottom of the deck',
              detail: 'The other cost cards ask for, kept out of the drop.',
              onTap: () {
                game.bottomDeck(game.handSide, card);
                Navigator.of(sheetContext).pop();
              },
            ),
          ],
        ),
      ),
    ),
  );
}

/// Asks what a card played in the middle of a battle hands the defending
/// unit.
///
/// The card knows and the board does not: one gives ten thousand shield,
/// another gives the unit being attacked ten thousand power, which comes to
/// the same thing while an attack is being settled. So the number is asked
/// for rather than guessed at, with the common ones a tap away.
Future<int?> _askBattleShield(BuildContext context, GameCard card) {
  return showModalBottomSheet<int>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeader(
              title: card.name,
              caption:
                  'What does it hand the unit being attacked? Shield or '
                  'power, either way it is the same number off this attack.',
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final amount in [0, 5000, 10000, 15000, 20000])
                  OutlinedButton(
                    key: ValueKey('blitz-$amount'),
                    onPressed: () => Navigator.of(sheetContext).pop(amount),
                    child: Text(amount == 0 ? 'Nothing' : '+$amount'),
                  ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

/// A unit on the board: its text, and the hand-applied controls.
void _showUnitSheet(
  BuildContext context,
  PlaytestController game,
  PlaytestSide side,
  Circle circle,
  FieldUnit unit,
) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: SingleChildScrollView(
        // The power field brings up the keyboard, so the sheet is padded
        // out from under it rather than left half covered.
        padding: EdgeInsets.fromLTRB(
          20,
          0,
          20,
          24 + MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardHeading(
              card: unit.card,
              unit: unit,
              circle: circle,
              // A rear-guard shows a drive only once an ability has given it
              // one, since nought drive on a rear-guard is just what a
              // rear-guard is.
              drive: switch (game.engine.driveCount(
                unit,
                asVanguard: circle == Circle.vanguard,
              )) {
                final count when circle == Circle.vanguard || count > 0 =>
                  count,
                _ => null,
              },
            ),
            // A locked card is face down and can do nothing: there is only
            // one thing to offer, which is turning it back over.
            if (unit.locked) ...[
              const SizedBox(height: 14),
              const Text(
                'Locked. It is face down, so it is not a unit: it cannot '
                'attack, boost, be attacked or be chosen, and nothing can be '
                'called over it. It unlocks on its own at the end of its '
                "owner's turn.",
                style: TextStyle(color: AppColors.textMuted, fontSize: 12),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: () {
                  game.toggleLock(side, circle);
                  Navigator.of(sheetContext).pop();
                },
                child: const Text('Unlock'),
              ),
            ] else ...[
              if (unit.legionMate != null) ...[
                const SizedBox(height: 8),
                Text(
                  'D-Legioned with ${unit.legionMate!.name} '
                  '(${unit.legionMate!.power} power, added when this '
                  'vanguard attacks). Both go into the soul when it is '
                  'ridden over.',
                  style: const TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 12,
                  ),
                ),
              ],
              // D-Legion: the vanguard's own [ACT], once per unit.
              if (circle == Circle.vanguard &&
                  game.controls(side) &&
                  game.engine.canDLegion(side))
                ListTile(
                  key: const ValueKey('d-legion'),
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.group_add, color: _legionColour),
                  title: Text(
                    'D-Legion with '
                    '${PlaytestEngine.dLegionMateOf(unit.card)}',
                    style: const TextStyle(
                      color: AppColors.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: const Text(
                    'Return four cards from the drop to the deck -- up to '
                    'two triggers, no heal or over -- and search for it.',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                  ),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _showDLegionSheet(context, game, side);
                  },
                ),
              // Moving between the rows of a column is a rule the engine keeps,
              // not something applied by hand, so it sits above that line.
              if (game.controls(side) && game.engine.canMove(side, circle)) ...[
                const SizedBox(height: 14),
                _MoveAction(
                  game: game,
                  side: side,
                  circle: circle,
                  onDone: () => Navigator.of(sheetContext).pop(),
                ),
              ],
              // Exchanging two rear-guards anywhere on the board, which is
              // what the cards that move units about actually say -- the
              // column move above is the one the rules give for free.
              // A token can be called over a unit, which then goes to the
              // drop zone -- only for a deck that calls tokens.
              if (game.controls(side) &&
                  circle.isRearGuard &&
                  unitTokenNamesIn(_effectsOf(side)).isNotEmpty)
                ListTile(
                  key: ValueKey('token-over-${circle.name}'),
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.local_florist_outlined,
                    color: AppColors.accent,
                  ),
                  title: const Text(
                    'Call a token here',
                    style: TextStyle(
                      color: AppColors.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: const Text(
                    'Such as a Plant. This unit goes to the drop zone.',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                  ),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _showCallTokenSheet(context, game, side, circle);
                  },
                ),
              // Only for a deck that makes a marker, or a circle that has
              // one: most decks never put a marker anywhere.
              if (game.controls(side) &&
                  circle.isRearGuard &&
                  (side.markersOn(circle).isNotEmpty ||
                      markerNamesIn(_effectsOf(side)).isNotEmpty))
                ListTile(
                  key: ValueKey('markers-from-${circle.name}'),
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.push_pin_outlined,
                    color: AppColors.accent,
                  ),
                  title: Text(
                    side.markersOn(circle).isEmpty
                        ? 'Put a marker on this circle'
                        : 'Markers on this circle '
                              '(${side.markersOn(circle).length})',
                    style: const TextStyle(
                      color: AppColors.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: const Text(
                    'Such as X-ceed NET. It stays on the circle when the '
                    'unit leaves.',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                  ),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _showMarkerSheet(context, game, side, circle);
                  },
                ),
              if (game.controls(side) &&
                  circle.isRearGuard &&
                  Circle.values.any(
                    (to) => game.engine.canSwap(side, circle, to),
                  ))
                ListTile(
                  key: ValueKey('swap-from-${circle.name}'),
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.swap_horiz,
                    color: AppColors.accent,
                  ),
                  title: const Text(
                    'Swap with another rear-guard',
                    style: TextStyle(
                      color: AppColors.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: const Text(
                    'Any circle, front row or back, for an ability that '
                    'exchanges two of them.',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                  ),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _showSwapSheet(context, game, side, circle);
                  },
                ),
              const SizedBox(height: 14),
              const Text(
                'Applied by hand',
                style: TextStyle(
                  color: AppColors.textFaint,
                  fontSize: 11,
                  letterSpacing: 0.6,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              _PowerControl(game: game, side: side, circle: circle, unit: unit),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  // Critical is the other half of what an ability gives a unit:
                  // how many damage a hit on the vanguard is worth.
                  OutlinedButton(
                    onPressed: () => game.addCritical(side, circle, 1),
                    child: const Text('+1 critical'),
                  ),
                  OutlinedButton(
                    onPressed: unit.critical <= 0
                        ? null
                        : () => game.addCritical(side, circle, -1),
                    child: const Text('-1 critical'),
                  ),
                  // Drive is the vanguard's by default, but an ability can
                  // hand a rear-guard a check of its own, so the controls are
                  // on every circle.
                  OutlinedButton(
                    key: ValueKey('drive-up-${circle.name}'),
                    onPressed: () => game.addDrive(side, circle, 1),
                    child: const Text('+1 drive'),
                  ),
                  OutlinedButton(
                    key: ValueKey('drive-down-${circle.name}'),
                    onPressed:
                        game.engine.driveCount(
                              unit,
                              asVanguard: circle == Circle.vanguard,
                            ) <=
                            0
                        ? null
                        : () => game.addDrive(side, circle, -1),
                    child: const Text('-1 drive'),
                  ),
                  OutlinedButton(
                    onPressed: () => game.toggleRest(side, circle),
                    child: Text(unit.rested ? 'Stand' : 'Rest'),
                  ),
                  if (circle != Circle.vanguard) ...[
                    // [Boost] is printed on grades 0 and 1 only. Everything
                    // else that boosts does so because a card gave it the
                    // keyword, so that is offered here rather than assumed.
                    if (unit.card.grade >= 2)
                      OutlinedButton(
                        onPressed: () {
                          game.grantBoost(
                            side,
                            circle,
                            granted: !unit.grantedBoost,
                          );
                          Navigator.of(sheetContext).pop();
                        },
                        child: Text(
                          unit.grantedBoost
                              ? 'Take [Boost] back'
                              : 'Give [Boost]',
                        ),
                      ),
                    // Locking is done to a rear-guard, most often the
                    // opponent's, so it is offered on both sides of the board.
                    OutlinedButton(
                      onPressed: () {
                        game.toggleLock(side, circle);
                        Navigator.of(sheetContext).pop();
                      },
                      child: Text(unit.locked ? 'Unlock' : 'Lock'),
                    ),
                    OutlinedButton(
                      onPressed: () {
                        game.retire(side, circle);
                        Navigator.of(sheetContext).pop();
                      },
                      child: const Text('Retire'),
                    ),
                    // A rear-guard paying its way into the soul, which is
                    // where a soul-blast will find it later. Not a retire:
                    // the drop and the soul are different places, and which
                    // one a card ends up in decides what can spend it.
                    OutlinedButton(
                      onPressed: () {
                        game.unitToSoul(side, circle);
                        Navigator.of(sheetContext).pop();
                      },
                      child: const Text('To soul'),
                    ),
                    // A cost that puts a unit back in the deck rather than the
                    // drop zone, which is a different place for it to end up.
                    OutlinedButton(
                      onPressed: () {
                        game.bottomDeckUnit(side, circle);
                        Navigator.of(sheetContext).pop();
                      },
                      child: const Text('To bottom of deck'),
                    ),
                  ],
                  OutlinedButton(
                    onPressed: () => game.drawCard(side),
                    child: const Text('Draw a card'),
                  ),
                  OutlinedButton(
                    onPressed: () => game.dealDamage(side),
                    child: const Text('Take damage'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

/// The power an ability gives a unit, typed in rather than picked off a
/// short list of buttons.
///
/// Cards give 2000, 3000 and 4000 as readily as the 5000 and 10000 the board
/// used to offer, and rounding to whatever happened to be on screen is not
/// playing the card. So the amount is a field -- it opens on 5000, the most
/// common one -- and the two buttons add or take away exactly what is in it.
class _PowerControl extends StatefulWidget {
  const _PowerControl({
    required this.game,
    required this.side,
    required this.circle,
    required this.unit,
  });

  final PlaytestController game;
  final PlaytestSide side;
  final Circle circle;
  final FieldUnit unit;

  @override
  State<_PowerControl> createState() => _PowerControlState();
}

class _PowerControlState extends State<_PowerControl> {
  final TextEditingController _amount = TextEditingController(text: '5000');

  @override
  void initState() {
    super.initState();
    // What is typed decides whether the buttons do anything, so the row
    // follows the field.
    _amount.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  /// The typed amount, or null where there is nothing usable in the field.
  int? get _typed {
    final value = int.tryParse(_amount.text.trim());
    if (value == null || value <= 0) return null;
    return value;
  }

  void _apply(int sign) {
    final amount = _typed;
    if (amount == null) return;
    setState(
      () => widget.game.addPower(widget.side, widget.circle, sign * amount),
    );
  }

  @override
  Widget build(BuildContext context) {
    final typed = _typed;
    final bonus = widget.unit.powerBonus;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 104,
              child: TextField(
                controller: _amount,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: const TextStyle(color: AppColors.text, fontSize: 14),
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: 'Power',
                  hintText: '5000',
                ),
              ),
            ),
            OutlinedButton(
              onPressed: typed == null ? null : () => _apply(1),
              child: const Text('Add power'),
            ),
            OutlinedButton(
              onPressed: typed == null ? null : () => _apply(-1),
              child: const Text('Remove power'),
            ),
          ],
        ),
        // What has been applied by hand so far, and a way back out of it.
        if (bonus != 0) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${widget.unit.power} power '
                  '(${bonus > 0 ? '+' : ''}$bonus by hand)',
                  style: const TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 12,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => setState(
                  () =>
                      widget.game.addPower(widget.side, widget.circle, -bonus),
                ),
                child: const Text('Clear'),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// Moving a rear-guard between the front and back of its own column.
///
/// A main phase action of the real game, and one the board had no way of
/// doing: a booster that wants to attack had to stay where it was called.
class _MoveAction extends StatelessWidget {
  const _MoveAction({
    required this.game,
    required this.side,
    required this.circle,
    required this.onDone,
  });

  final PlaytestController game;
  final PlaytestSide side;
  final Circle circle;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final target = game.engine.moveTargetOf(circle);
    if (target == null) return const SizedBox.shrink();
    final occupant = side.field[target];
    final forward = target.isFrontRow;

    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        forward ? Icons.arrow_upward : Icons.arrow_downward,
        color: AppColors.accent,
      ),
      title: Text(
        occupant == null
            ? 'Move to ${target.label.toLowerCase()}'
            : 'Swap with ${occupant.card.name}',
        style: const TextStyle(
          color: AppColors.text,
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: Text(
        forward
            ? 'Into the front row, where it can attack.'
            : 'Into the back row, where it can boost.',
        style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
      ),
      onTap: () {
        game.moveUnit(side, circle);
        onDone();
      },
    );
  }
}

class _CardHeading extends StatelessWidget {
  const _CardHeading({required this.card, this.unit, this.circle, this.drive});

  final GameCard card;
  final FieldUnit? unit;
  final Circle? circle;

  /// How many drive checks this unit makes, where it makes any.
  final int? drive;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CardImage(url: card.imageUrl, width: 78),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                card.name,
                style: const TextStyle(
                  color: AppColors.text,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                [
                  'Grade ${card.grade}',
                  if (card.power > 0) '${unit?.power ?? card.power} power',
                  if (card.shield > 0) '${card.shield} shield',
                  if (card.trigger != null) '${card.trigger} trigger',
                  if (drive != null) '$drive drive',
                  if (circle != null) circle!.label,
                ].join(' · '),
                style: const TextStyle(
                  color: AppColors.textMuted,
                  fontSize: 12,
                ),
              ),
              if (card.effect.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  card.effect,
                  style: const TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 12,
                    height: 1.45,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _SheetAction extends StatelessWidget {
  const _SheetAction({
    required this.icon,
    required this.label,
    required this.detail,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String detail;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: AppColors.textMuted),
      title: Text(label, style: const TextStyle(color: AppColors.text)),
      subtitle: Text(
        detail,
        style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
      ),
      onTap: onTap,
    );
  }
}

/// Putting something an ability makes onto the board -- a token into the
/// order zone, a marker onto a circle: the ones this deck's cards name first,
/// then any other the card database has, then one by name for one the
/// database has no card for.
class OrderTokenPicker extends StatelessWidget {
  const OrderTokenPicker({
    super.key,
    required this.options,
    required this.effects,
    required this.gameId,
    required this.onPick,
    this.keyPrefix = 'order-token',
  }) : onPickAll = null,
       title = 'PUT A TOKEN HERE',
       caption =
           'A token an ability makes, such as SYSTEM CODE: X-ceed. It is '
           'in no deck, and taking it out of the order zone removes it '
           'from the game. The ones your deck names come first.',
       namesIn = orderTokenNamesIn,
       choicesFor = orderTokenChoices,
       fromCatalog = tokenFromCatalog,
       byName = namedTokenFor,
       hint = 'Forge',
       otherLabel = 'Another token, by name',
       actionLabel = 'Put here';

  /// The same, for a marker on a circle.
  const OrderTokenPicker.markers({
    super.key,
    required this.options,
    required this.effects,
    required this.gameId,
    required this.onPick,
    this.keyPrefix = 'marker',
  }) : onPickAll = null,
       title = 'PUT A MARKER HERE',
       caption =
           'A marker an ability puts on a circle, such as X-ceed NET. It '
           'is the circle\u2019s, not the unit\u2019s: it stays when the '
           'unit leaves. The ones your deck names come first.',
       namesIn = markerNamesIn,
       choicesFor = markerChoices,
       fromCatalog = markerFromCatalog,
       byName = namedMarkerFor,
       hint = 'Dragontree',
       otherLabel = 'Another marker, by name',
       actionLabel = 'Put here';

  /// The same, for a token unit called to a circle.
  const OrderTokenPicker.units({
    super.key,
    required this.options,
    required this.effects,
    required this.gameId,
    required this.onPick,
    this.keyPrefix = 'unit-token',
    this.onPickAll,
  }) : title = 'CALL A TOKEN HERE',
       caption =
           'A token unit an ability calls, such as a Plant. It is in no '
           'deck: when it leaves the field it stops existing. The ones your '
           'deck calls come first.',
       namesIn = unitTokenNamesIn,
       choicesFor = unitTokenChoices,
       fromCatalog = unitTokenFromCatalog,
       byName = namedUnitToken,
       hint = 'Plant',
       otherLabel = 'Another token, by name',
       actionLabel = 'Call';

  final Future<List<CatalogCard>> options;
  final List<String> effects;
  final String gameId;
  final void Function(CardDefinition made) onPick;

  /// The same choice made on every empty circle at once, where offered:
  /// "call up to four Plant tokens".
  final void Function(CardDefinition made)? onPickAll;
  final String keyPrefix;
  final String title;
  final String caption;
  final List<String> Function(Iterable<String> effects) namesIn;
  final List<CatalogCard> Function(
    List<CatalogCard> catalog,
    Iterable<String> effects,
  )
  choicesFor;
  final CardDefinition Function(CatalogCard card, String gameId) fromCatalog;
  final CardDefinition Function(
    String name,
    String gameId,
    Iterable<String> effects,
  )
  byName;
  final String hint;
  final String otherLabel;
  final String actionLabel;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<CatalogCard>>(
      future: options,
      builder: (context, snapshot) {
        final named = namesIn(effects);
        final choices = choicesFor(snapshot.data ?? const [], effects);
        final known = {for (final c in choices) c.name.toLowerCase()};
        // Named by the deck's cards, but not in the database.
        final unknown = [
          for (final name in named)
            if (!known.contains(name.toLowerCase())) name,
        ];
        final suggested = {for (final n in named) n.toLowerCase()};
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 18),
            Text(
              title,
              style: const TextStyle(
                color: AppColors.textFaint,
                fontSize: 11,
                letterSpacing: 0.6,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              caption,
              style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
            ),
            if (snapshot.connectionState == ConnectionState.waiting)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Reading the card database…',
                  style: TextStyle(color: AppColors.textFaint, fontSize: 12),
                ),
              ),
            for (final name in unknown)
              _row(
                context,
                key: '$keyPrefix-name-$name',
                title: name,
                subtitle: 'Named by your deck',
                onTap: () => onPick(byName(name, gameId, effects)),
                onTapAll: onPickAll == null
                    ? null
                    : () => onPickAll!(byName(name, gameId, effects)),
              ),
            for (final token in choices)
              _row(
                context,
                key: '$keyPrefix-${token.attributes['cardNo'] ?? token.name}',
                title: token.name,
                subtitle: [
                  if (suggested.contains(token.name.toLowerCase()))
                    'Named by your deck',
                  if ((token.attributes['power'] ?? '').isNotEmpty)
                    'Grade ${token.attributes['grade'] ?? '0'} · '
                        '${token.attributes['power']} power',
                  ?token.attributes['cardNo'],
                ].join(' · '),
                image: token.attributes['imageUrl'],
                onTap: () => onPick(fromCatalog(token, gameId)),
                onTapAll: onPickAll == null
                    ? null
                    : () => onPickAll!(fromCatalog(token, gameId)),
              ),
            TextButton.icon(
              key: ValueKey('$keyPrefix-other'),
              onPressed: () async {
                final name = await _askName(context, hint);
                if (name != null && name.trim().isNotEmpty) {
                  onPick(byName(name, gameId, effects));
                }
              },
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: Text(otherLabel),
            ),
          ],
        );
      },
    );
  }

  Widget _row(
    BuildContext context, {
    required String key,
    required String title,
    required String subtitle,
    String? image,
    required VoidCallback onTap,
    VoidCallback? onTapAll,
  }) => ListTile(
    key: ValueKey(key),
    contentPadding: EdgeInsets.zero,
    leading: CardImage(url: image, width: 32),
    title: Text(
      title,
      style: const TextStyle(color: AppColors.text, fontSize: 14),
    ),
    subtitle: subtitle.isEmpty
        ? null
        : Text(
            subtitle,
            style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
          ),
    trailing: onTapAll == null
        ? TextButton(onPressed: onTap, child: Text(actionLabel))
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(onPressed: onTap, child: Text(actionLabel)),
              TextButton(
                key: ValueKey('$key-all'),
                onPressed: onTapAll,
                child: const Text('Fill empty'),
              ),
            ],
          ),
  );

  static Future<String?> _askName(BuildContext context, String hint) {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Name'),
        content: TextField(
          key: const ValueKey('order-token-name'),
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(hintText: hint),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('order-token-name-ok'),
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('OK'),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
  }
}

// ----------------------------------------------------------------- abilities

/// The colour an ability prompt is drawn in.
const _abilityColour = Color(0xFFB79CFF);

/// The ability that has fired, at the moment it fires: its text, what it
/// costs, Use and Skip. Used, it stays up with what it does, for the player
/// to carry out, until they say it is done. Several waiting show one at a
/// time, oldest first.
/// A wide board's ability prompt: the [AbilityBar] in a frame over the
/// middle of the mat.
///
/// It sits over the vanguards, which an ability often asks the player to
/// look at or tap, so it folds down to a pill and back.
class _CentrePrompt extends StatefulWidget {
  const _CentrePrompt({required this.game});

  final PlaytestController game;

  @override
  State<_CentrePrompt> createState() => _CentrePromptState();
}

class _CentrePromptState extends State<_CentrePrompt> {
  bool _folded = false;

  @override
  Widget build(BuildContext context) {
    final count = widget.game.prompts.length;
    final fold = IconButton(
      key: const ValueKey('ability-fold'),
      tooltip: _folded ? 'Show the ability' : 'Fold it away',
      visualDensity: VisualDensity.compact,
      iconSize: 18,
      icon: Icon(_folded ? Icons.unfold_more : Icons.unfold_less),
      onPressed: () => setState(() => _folded = !_folded),
    );
    return Container(
      key: const ValueKey('centre-prompt'),
      constraints: const BoxConstraints(maxWidth: 460),
      margin: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _abilityColour, width: 2),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.6), blurRadius: 24),
          BoxShadow(
            color: _abilityColour.withValues(alpha: 0.25),
            blurRadius: 16,
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: _folded
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(width: 10),
                const Icon(Icons.bolt, size: 16, color: _abilityColour),
                const SizedBox(width: 4),
                Text(
                  count == 1 ? '1 ability waiting' : '$count abilities waiting',
                  style: const TextStyle(
                    color: AppColors.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                fold,
              ],
            )
          : Stack(
              children: [
                AbilityBar(game: widget.game, framed: true),
                Positioned(right: 0, top: 0, child: fold),
              ],
            ),
    );
  }
}

class AbilityBar extends StatelessWidget {
  const AbilityBar({super.key, required this.game, this.framed = false});

  final PlaytestController game;

  /// Whether it is drawn inside a frame of its own, which then draws the
  /// border.
  final bool framed;

  @override
  Widget build(BuildContext context) {
    final prompt = game.prompts.first;
    final ability = prompt.ability;
    final more = game.prompts.length - 1;
    return Container(
      key: const ValueKey('ability-bar'),
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(12, 8, framed ? 40 : 12, 6),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        border: framed
            ? null
            : const Border(top: BorderSide(color: _abilityColour, width: 2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(Icons.bolt, size: 16, color: _abilityColour),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  '${prompt.sideName}: ${prompt.moment}'
                  '${ability.oncePerTurn ? ' · 1/Turn' : ''}'
                  '${more > 0 ? '  (+$more more)' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          GestureDetector(
            onTap: () => _showAbilityText(context, prompt),
            child: Text(
              prompt.paid
                  ? '${prompt.paidWith == null ? 'Used' : 'Paid ${prompt.paidWith}'}'
                        '. Now carry out: ${ability.body}'
                  : ability.text,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: AppColors.textMuted, fontSize: 11),
            ),
          ),
          Wrap(
            spacing: 6,
            children: [
              if (prompt.paid)
                FilledButton.tonal(
                  key: const ValueKey('ability-done'),
                  onPressed: () => game.finishPrompt(prompt),
                  child: const Text('Done'),
                )
              else ...[
                if (ability.costs.isEmpty)
                  FilledButton.tonal(
                    key: const ValueKey('ability-use'),
                    onPressed: () =>
                        game.useAbility(prompt.card, ability, prompt: prompt),
                    child: const Text('Use'),
                  ),
                for (final (i, option) in ability.costs.indexed)
                  FilledButton.tonal(
                    key: ValueKey('ability-use-$i'),
                    onPressed: game.canPay(prompt.card, option)
                        ? () => game.useAbility(
                            prompt.card,
                            ability,
                            option: option,
                            prompt: prompt,
                          )
                        : null,
                    child: Text(costLabel(option)),
                  ),
                TextButton(
                  key: const ValueKey('ability-skip'),
                  onPressed: () => game.skipPrompt(prompt),
                  child: const Text('Skip'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// A cost as a button says it: "Pay CB1 + SB1", with what is left to pay by
/// hand after it.
String costLabel(CostOption option) {
  final paid = [
    if (option.counterBlast > 0) 'CB${option.counterBlast}',
    if (option.soulBlast > 0) 'SB${option.soulBlast}',
    if (option.energyBlast > 0) 'EB${option.energyBlast}',
    if (option.restSelf) 'rest it',
    if (option.retireSelf) 'retire it',
    if (option.selfToSoul) 'into soul',
    if (option.bindSelf) 'bind it',
  ];
  final byHand = option.byHand.isEmpty
      ? ''
      : ' (+ ${option.byHand.join(', ')})';
  return paid.isEmpty ? 'Use$byHand' : 'Pay ${paid.join(' + ')}$byHand';
}

void _showAbilityText(BuildContext context, AbilityPrompt prompt) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardHeading(card: prompt.card),
            const SizedBox(height: 10),
            Text(
              prompt.ability.text,
              style: const TextStyle(color: AppColors.text, fontSize: 13),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Every [ACT] ability either player could use now, by card. Using one pays
/// its cost and puts it up in the ability bar, with what it does.
void showActSheet(BuildContext context, PlaytestController game) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (_, scrollController) => ListenableBuilder(
          listenable: game,
          builder: (_, _) {
            final sides = [game.state.active, game.state.inactive];
            return ListView(
              key: const ValueKey('act-sheet'),
              controller: scrollController,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              children: [
                const SectionHeader(
                  title: '[ACT] abilities',
                  caption:
                      'Every [ACT] ability on the board, in the soul, the drop '
                      'zone and the order zone, where its card can use it '
                      'from. Using one pays its cost; what it does is yours to '
                      'carry out.',
                ),
                for (final side in sides) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 12, bottom: 4),
                    child: Text(
                      side.name.toUpperCase(),
                      style: const TextStyle(
                        color: AppColors.textFaint,
                        fontSize: 11,
                        letterSpacing: 0.6,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (game.actsOf(side).isEmpty)
                    const Text(
                      'None to use right now.',
                      style: TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  for (final (card, ability, zone) in game.actsOf(side)) ...[
                    const SizedBox(height: 8),
                    Text(
                      '${card.name} · $zone'
                      '${ability.oncePerTurn ? ' · 1/Turn' : ''}',
                      style: const TextStyle(
                        color: AppColors.text,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                    Text(
                      ability.body,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 12,
                      ),
                    ),
                    Wrap(
                      spacing: 6,
                      children: [
                        if (ability.costs.isEmpty)
                          TextButton(
                            key: ValueKey(
                              'act-${card.instanceId}-${ability.index}',
                            ),
                            onPressed: () {
                              game.useAbility(card, ability);
                              Navigator.of(sheetContext).pop();
                            },
                            child: const Text('Use'),
                          ),
                        for (final (i, option) in ability.costs.indexed)
                          TextButton(
                            key: ValueKey(
                              'act-${card.instanceId}-${ability.index}-$i',
                            ),
                            onPressed: game.canPay(card, option)
                                ? () {
                                    game.useAbility(
                                      card,
                                      ability,
                                      option: option,
                                    );
                                    Navigator.of(sheetContext).pop();
                                  }
                                : null,
                            child: Text(costLabel(option)),
                          ),
                      ],
                    ),
                  ],
                ],
              ],
            );
          },
        ),
      ),
    ),
  );
}
