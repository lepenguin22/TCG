import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../games/card_catalog.dart';
import '../games/games.dart';
import '../models/card_definition.dart';

import '../playtest/net/playtest_intent.dart';
import '../playtest/net/playtest_wire.dart';
import '../playtest/net/remote_board.dart';
import '../playtest/playtest_engine.dart' show PlaytestEngine;
import '../playtest/abilities.dart';
import '../playtest/ability_desk.dart';
import '../playtest/order_tokens.dart';
import '../playtest/playtest_state.dart';
import '../theme.dart';
import '../widgets/card_image.dart';
import '../widgets/table_cards.dart';
import 'play_mat.dart';
import 'playtest_screen.dart'
    show MarkerBadge, OrderTokenPicker, costLabel, phaseColor, wideBoardWidth;
import 'card_reader.dart';

/// The board of a game being played on another device.
///
/// Everything here is drawn from the last picture the host sent, and every
/// control asks the host for something rather than doing it. That is the
/// whole difference from the board you play alone: this one has no engine
/// behind it, so it can only show what it has been told and ask for what it
/// wants.
class RemoteBoardView extends StatefulWidget {
  const RemoteBoardView({
    super.key,
    required this.board,
    required this.onLeave,
    this.notice,
    this.deckEffects = const [],
  });

  final RemoteBoard board;
  final VoidCallback onLeave;

  /// The rules text of this player's deck, which says what tokens it puts
  /// into the order zone.
  final List<String> deckEffects;

  /// Something the game wants said across the top of the board: the other
  /// phone has dropped off, this one is dialling again. The board stays
  /// underneath it either way.
  final String? notice;

  @override
  State<RemoteBoardView> createState() => _RemoteBoardViewState();
}

class _RemoteBoardViewState extends State<RemoteBoardView> {
  /// The opening cards this player has picked out to put back. Kept here
  /// rather than read back off the board: they are a decision in progress,
  /// and nobody else needs to see them being made.
  final Set<int> _picks = {};

  /// The unit chosen to attack with, waiting on a target.
  Circle? _attacker;
  bool _boost = false;

  RemoteBoard get board => widget.board;

  /// The card a wide window's reader is showing.
  final _reading = ValueNotifier<GameCard?>(null);

  /// The heals already put to this player, by the heal trigger's card, so
  /// each is asked about once.
  final Set<int> _healsOffered = {};
  bool _askingHeal = false;

  @override
  void initState() {
    super.initState();
    board.addListener(_offerHeal);
    // A heal that went off before this board was drawn is asked about too.
    _offerHeal();
  }

  @override
  void didUpdateWidget(RemoteBoardView old) {
    super.didUpdateWidget(old);
    if (old.board != widget.board) {
      old.board.removeListener(_offerHeal);
      widget.board.addListener(_offerHeal);
    }
  }

  @override
  void dispose() {
    board.removeListener(_offerHeal);
    _reading.dispose();
    super.dispose();
  }

  /// The damage one of this player's heals could have taken instead of the
  /// one it did: anything in the damage zone but the checked card itself.
  List<int> _healOptions(CheckSnapshot check) => [
    for (final id in snapshot.me.damageIds)
      if (id != check.cardId) id,
  ];

  /// Puts a heal of this player's that has just gone off to them: which
  /// damage goes, where there is more than one it could be.
  void _offerHeal() {
    if (_askingHeal || !board.connected || board.snapshot == null) return;
    final check = snapshot.triggerZone
        .where(
          (c) =>
              c.healedId != null &&
              c.sideName == snapshot.me.name &&
              !_healsOffered.contains(c.cardId),
        )
        .firstOrNull;
    if (check == null) return;
    _healsOffered.add(check.cardId);
    if (_healOptions(check).isEmpty) return;
    _askingHeal = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await _healSheet(check.cardId);
      _askingHeal = false;
      // A critical can deal two damage, and each can heal.
      if (mounted) _offerHeal();
    });
  }

  PlaytestSnapshot get snapshot => board.snapshot!;

  void ask(PlaytestIntent intent) {
    board.ask(intent);
    setState(() {
      _attacker = null;
      _boost = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return CardReader(notifier: _reading, child: _view());
  }

  Widget _view() {
    return ListenableBuilder(
      listenable: board,
      builder: (context, _) {
        if (!board.connected) {
          return const Center(child: CircularProgressIndicator());
        }
        final refusal = board.refusal;
        final notice = widget.notice;
        return Column(
          children: [
            _PhaseBar(phase: snapshot.phase),
            if (notice != null)
              Container(
                width: double.infinity,
                color: AppColors.warning.withValues(alpha: 0.15),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppColors.warning,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        notice,
                        style: const TextStyle(
                          color: AppColors.warning,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (refusal != null)
              Container(
                width: double.infinity,
                color: AppColors.danger.withValues(alpha: 0.15),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                child: Text(
                  refusal,
                  style: const TextStyle(color: AppColors.danger, fontSize: 12),
                ),
              ),
            Expanded(
              child: snapshot.phase == PlaytestPhase.mulligan
                  ? _mulligan()
                  : _board(),
            ),
          ],
        );
      },
    );
  }

  // ------------------------------------------------------------- the opening

  Widget _mulligan() {
    final hand = snapshot.me.handIds;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        const Text(
          'Your opening hand',
          style: TextStyle(
            color: AppColors.text,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 4),
        const Text(
          'Tap the cards to put back, then keep the hand. The other player '
          'is deciding theirs at the same time.',
          style: TextStyle(color: AppColors.textMuted, fontSize: 13),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final id in hand)
              GestureDetector(
                key: ValueKey('mulligan-$id'),
                onTap: () {
                  setState(() {
                    _picks.contains(id) ? _picks.remove(id) : _picks.add(id);
                  });
                  board.ask(PlaytestIntent(IntentKind.togglePick, card: id));
                },
                child: _CardTile(
                  face: board.cardOf(id),
                  selected: _picks.contains(id),
                  width: 74,
                ),
              ),
          ],
        ),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: () =>
              board.ask(const PlaytestIntent(IntentKind.confirmMulligan)),
          child: Text(
            _picks.isEmpty
                ? 'Keep this hand'
                : 'Put ${_picks.length} back and draw',
          ),
        ),
      ],
    );
  }

  // --------------------------------------------------------------- the board

  Widget _board() {
    return Column(
      children: [
        Expanded(
          child: PlayMat(
            child: _withReader(
              SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Column(
                  children: [
                    _SideStrip(
                      side: snapshot.them,
                      board: board,
                      mine: false,
                      active: snapshot.activeName == snapshot.them.name,
                      phase: snapshot.phase,
                    ),
                    const SizedBox(height: 6),
                    _Table(side: snapshot.them, board: board, mine: false),
                    _Field(
                      side: snapshot.them,
                      board: board,
                      mine: false,
                      selected: null,
                      onTap: _tapTheirCircle,
                    ),
                    const SizedBox(height: 10),
                    _Middle(
                      snapshot: snapshot,
                      board: board,
                      onDrop: _dropOnGuardian,
                      // Your own heal can be asked again, to change what it took.
                      onTapCheck: (check) {
                        if (check.healedId != null &&
                            check.sideName == snapshot.me.name) {
                          _healSheet(check.cardId);
                        }
                      },
                    ),
                    const SizedBox(height: 10),
                    _Field(
                      side: snapshot.me,
                      board: board,
                      mine: true,
                      selected: _attacker,
                      onTap: _tapMyCircle,
                      onDrop: _dropOnCircle,
                    ),
                    _Table(
                      side: snapshot.me,
                      board: board,
                      mine: true,
                      onRemoveOrder: _removeOrder,
                      onBoundCard: _boundCard,
                      below: true,
                    ),
                    const SizedBox(height: 6),
                    _SideStrip(
                      side: snapshot.me,
                      board: board,
                      mine: true,
                      active: snapshot.myTurn,
                      phase: snapshot.phase,
                      onPlayFromDrop: _playFromDrop,
                      onRemoveOrder: _removeOrder,
                      onSoulCard: _soulCard,
                      onBoundCard: _boundCard,
                      onAutoModCard: _autoModCard,
                      onDropCard: _dropOnPile,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        // What one of your cards' abilities is waiting on. A wide window
        // shows it in the middle of the mat instead.
        if (snapshot.prompts.isNotEmpty && !_wide)
          _abilityBar(snapshot.prompts.first),
        _Hand(
          snapshot: snapshot,
          board: board,
          onTap: (id) => _handSheet(id),
          onSort: () => ask(const PlaytestIntent(IntentKind.sortHand)),
        ),
        _controls(),
      ],
    );
  }

  // ------------------------------------------------------------ drag and drop
  //
  // A card dragged out of the hand asks the host for what the same card's
  // sheet would: the host checks the rules again, so these only decide what
  // lights up and what is worth asking.

  /// What dropping hand card [id] on your [circle] would ask for.
  VoidCallback? _dropOnCircle(Circle circle, int id) {
    final face = board.cardOf(id);
    if (face == null || !face.isUnit || !snapshot.myTurn) return null;
    if (snapshot.attack != null) return null;
    if (circle == Circle.vanguard && snapshot.phase == PlaytestPhase.ride) {
      return () => ask(PlaytestIntent(IntentKind.ride, card: id));
    }
    if (circle.isRearGuard &&
        (snapshot.phase == PlaytestPhase.main ||
            snapshot.phase == PlaytestPhase.battle)) {
      return () =>
          ask(PlaytestIntent(IntentKind.call, card: id, circle: circle));
    }
    return null;
  }

  /// What dropping hand card [id] on the guardian circle would ask for.
  VoidCallback? _dropOnGuardian(int id) {
    final face = board.cardOf(id);
    final guarding = snapshot.attack != null && !snapshot.myTurn;
    if (face == null || !guarding || !face.canGuard) return null;
    return () => ask(PlaytestIntent(IntentKind.guard, card: id));
  }

  /// What dropping hand card [id] on your pile [label] would ask for.
  VoidCallback? _dropOnPile(String label, int id) {
    final face = board.cardOf(id);
    if (face == null || !snapshot.me.handIds.contains(id)) return null;
    return switch (label) {
      'Drop' => () => ask(PlaytestIntent(IntentKind.discard, card: id)),
      'Soul' => () => ask(PlaytestIntent(IntentKind.handToSoul, card: id)),
      'Orders' when face.isSetOrder && snapshot.myTurn => () => ask(
        PlaytestIntent(IntentKind.playSetOrder, card: id),
      ),
      _ => null,
    };
  }

  /// The board with a reader beside it, where the window is wide enough:
  /// the last card the pointer was over, large enough to read.
  ///
  /// A wide window also asks about abilities in the middle of the mat.
  Widget _withReader(Widget board) {
    if (!_wide) return board;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(12, 8, 0, 8),
          child: SizedBox(width: 220, child: CardReaderPanel()),
        ),
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(child: board),
              if (snapshot.prompts.isNotEmpty)
                Align(
                  child: CentrePrompt(
                    count: snapshot.prompts.length,
                    child: _abilityBar(snapshot.prompts.first, framed: true),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// Whether the window is wide enough for the reader and the centre prompt.
  bool get _wide => MediaQuery.sizeOf(context).width >= wideBoardWidth;

  void _tapMyCircle(Circle circle) {
    final unit = snapshot.me.units[circle];
    if (unit == null) {
      // An empty circle is where a token is called to, and can still be
      // given a marker: the ability chooses a circle, not a unit.
      if (!circle.isRearGuard) return;
      if (unitTokenNamesIn(widget.deckEffects).isNotEmpty) {
        _callTokenSheet(circle);
      } else if ((snapshot.me.markers[circle] ?? const []).isNotEmpty ||
          markerNamesIn(widget.deckEffects).isNotEmpty) {
        _markerSheet(circle);
      }
      return;
    }
    // In the battle phase a front row unit is picked up to attack with;
    // everywhere else, tapping a unit is asking what can be done to it.
    if (snapshot.phase == PlaytestPhase.battle &&
        snapshot.myTurn &&
        circle.isFrontRow &&
        !unit.rested &&
        snapshot.attack == null) {
      setState(() {
        _attacker = _attacker == circle ? null : circle;
        _boost = false;
      });
      return;
    }
    _unitSheet(circle, unit);
  }

  void _tapTheirCircle(Circle circle) {
    final from = _attacker;
    if (from == null || !circle.isFrontRow) return;
    if (snapshot.them.units[circle] == null) return;
    ask(
      PlaytestIntent(
        IntentKind.attack,
        circle: from,
        to: circle,
        amount: _boost ? 1 : 0,
      ),
    );
  }

  // ------------------------------------------------------------- the buttons

  Widget _controls() {
    final attack = snapshot.attack;
    final children = <Widget>[];
    String says;

    if (snapshot.winnerName != null) {
      says = '${snapshot.winnerName} wins.';
    } else if (attack != null) {
      final mine = snapshot.myTurn;
      says = mine
          ? '${attack.attackPower} against ${attack.defence}.'
          : 'They are attacking. Guard from your hand, or let it through.';
      // Owed a check or not, rather than "has it checked yet": a rear-guard
      // an ability gave drive to checks like anything else, and a vanguard
      // an ability took drive off has nothing to check.
      if (mine && attack.drivesOwed > 0) {
        children.add(
          FilledButton(
            onPressed: () => ask(const PlaytestIntent(IntentKind.driveCheck)),
            child: const Text('Drive check'),
          ),
        );
      } else if (mine) {
        children.add(
          FilledButton(
            onPressed: () =>
                ask(const PlaytestIntent(IntentKind.resolveAttack)),
            child: const Text('Resolve'),
          ),
        );
      }
    } else if (!snapshot.myTurn) {
      says = 'Waiting for ${snapshot.them.name}.';
    } else {
      says = switch (snapshot.phase) {
        PlaytestPhase.ride =>
          snapshot.ridden
              ? 'Ridden. On to the main phase.'
              : 'Ride phase — ride up a grade from your hand or ride deck.',
        PlaytestPhase.main =>
          'Main phase — tap a card in hand to call it, or a unit to move it.',
        PlaytestPhase.battle =>
          _attacker == null
              ? 'Battle — tap a front row unit to attack with.'
              : 'Tap the unit to attack.',
        _ => snapshot.phase.label,
      };
      if (snapshot.phase == PlaytestPhase.ride && !snapshot.ridden) {
        children.add(
          TextButton(onPressed: _rideSheet, child: const Text('Ride')),
        );
      }
      if (_attacker != null && _attacker!.boostedBy != null) {
        final booster = snapshot.me.units[_attacker!.boostedBy];
        if (booster != null && !booster.rested) {
          children.add(
            TextButton.icon(
              onPressed: () => setState(() => _boost = !_boost),
              icon: Icon(
                _boost
                    ? Icons.check_box_outlined
                    : Icons.check_box_outline_blank,
                size: 18,
              ),
              label: const Text('Boost'),
            ),
          );
        }
      }
      // A token an ability puts into the order zone, for a deck that has one.
      if (orderTokenNamesIn(widget.deckEffects).isNotEmpty) {
        children.add(
          TextButton(
            key: const ValueKey('remote-order-token'),
            onPressed: _orderTokenSheet,
            child: const Text('Token'),
          ),
        );
      }
      children.add(
        FilledButton(
          onPressed: () => ask(const PlaytestIntent(IntentKind.nextPhase)),
          child: Text(
            snapshot.phase == PlaytestPhase.battle ? 'End turn' : 'Next',
          ),
        ),
      );
    }

    // Your [ACT] abilities, wherever their cards are.
    if (snapshot.winnerName == null && _acts().isNotEmpty) {
      children.insert(
        0,
        IconButton(
          key: const ValueKey('remote-acts'),
          tooltip: 'Use an [ACT] ability',
          icon: const Icon(Icons.bolt_outlined),
          onPressed: _actSheet,
        ),
      );
    }
    // Taking back your own last move, for a misclick. The device running
    // the game says whether the last move was yours.
    if (snapshot.canUndo) {
      children.insert(
        0,
        IconButton(
          key: const ValueKey('remote-undo'),
          tooltip: 'Undo your last move',
          icon: const Icon(Icons.undo),
          onPressed: () => ask(const PlaytestIntent(IntentKind.undo)),
        ),
      );
    }
    // The AutoMOD gauge, for a deck whose cards fill one: on either
    // player's turn, since a gauge is added when damage is taken too.
    if (snapshot.winnerName == null &&
        widget.deckEffects.any((e) => e.contains('AutoMOD gauge'))) {
      children.insert(
        0,
        TextButton(
          key: const ValueKey('remote-automod'),
          onPressed: _autoModSheet,
          child: const Text('Gauge'),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              says,
              style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
            ),
          ),
          for (final child in children) ...[const SizedBox(width: 8), child],
        ],
      ),
    );
  }

  // ------------------------------------------------------------ abilities

  /// The ability [prompt] is about, read off its card's face.
  (GameCard, CardAbility)? _abilityOf(int cardId, int index) {
    final card = board.cardOf(cardId);
    if (card == null) return null;
    final ability = AbilityDesk.abilitiesFor(card)
        .where((a) => a.index == index)
        .firstOrNull;
    return ability == null ? null : (card, ability);
  }

  /// Whether [option] looks payable from what this device can see. The
  /// device running the game decides.
  bool _looksPayable(CostOption option) {
    final me = snapshot.me;
    final faceUp = me.damageIds.length - me.spentDamage.length;
    return faceUp >= option.counterBlast &&
        me.soulIds.length >= option.soulBlast &&
        me.energy >= option.energyBlast;
  }

  void _use(int cardId, CardAbility ability, int option, {int prompt = 0}) =>
      ask(
        PlaytestIntent(
          IntentKind.useAbility,
          card: cardId,
          cards: [ability.index, option],
          amount: prompt,
        ),
      );

  /// [framed] when it is drawn inside a [CentrePrompt], which then draws
  /// the border and puts its fold button top right.
  Widget _abilityBar(PromptSnapshot prompt, {bool framed = false}) {
    final found = _abilityOf(prompt.cardId, prompt.ability);
    final ability = found?.$2;
    final more = snapshot.prompts.length - 1;
    return Container(
      key: const ValueKey('remote-ability-bar'),
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(12, 8, framed ? 40 : 12, 6),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        border: framed
            ? null
            : const Border(top: BorderSide(color: matAbilityColour, width: 2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${prompt.moment}'
            '${(ability?.oncePerTurn ?? false) ? ' · 1/Turn' : ''}'
            '${more > 0 ? '  (+$more more)' : ''}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: AppColors.text,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            prompt.paid
                ? '${prompt.paidWith == null ? 'Used' : 'Paid ${prompt.paidWith}'}'
                      '. Now carry out: ${ability?.body ?? ''}'
                : ability?.text ?? '',
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: AppColors.textMuted, fontSize: 11),
          ),
          Wrap(
            spacing: 6,
            children: [
              if (prompt.paid)
                FilledButton.tonal(
                  key: const ValueKey('remote-ability-done'),
                  onPressed: () => ask(
                    PlaytestIntent(IntentKind.finishAbility, amount: prompt.id),
                  ),
                  child: const Text('Done'),
                )
              else if (ability != null) ...[
                if (ability.costs.isEmpty)
                  FilledButton.tonal(
                    key: const ValueKey('remote-ability-use'),
                    onPressed: () =>
                        _use(prompt.cardId, ability, -1, prompt: prompt.id),
                    child: const Text('Use'),
                  ),
                for (final (i, option) in ability.costs.indexed)
                  FilledButton.tonal(
                    key: ValueKey('remote-ability-use-$i'),
                    onPressed: _looksPayable(option)
                        ? () =>
                              _use(prompt.cardId, ability, i, prompt: prompt.id)
                        : null,
                    child: Text(costLabel(option)),
                  ),
                TextButton(
                  key: const ValueKey('remote-ability-skip'),
                  onPressed: () => ask(
                    PlaytestIntent(IntentKind.skipAbility, amount: prompt.id),
                  ),
                  child: const Text('Skip'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  /// Your [ACT] abilities this device can see, where their cards can use
  /// them from, less the [1/Turn] ones spent.
  List<(int, CardAbility, String)> _acts() {
    final me = snapshot.me;
    final places = <(int, String)>[
      for (final entry in me.units.entries) ...[
        (entry.value.cardId, entry.key == Circle.vanguard ? 'VC' : 'RC'),
        if (entry.value.legionMateId != null) (entry.value.legionMateId!, 'VC'),
      ],
      for (final id in me.soulIds) (id, 'Soul'),
      for (final id in me.dropIds) (id, 'Drop'),
      for (final id in me.handIds) (id, 'Hand'),
      for (final id in me.orderZoneIds) (id, 'Order Zone'),
    ];
    final spent = snapshot.spentAbilities.toSet();
    return [
      for (final (id, zone) in places)
        if (board.cardOf(id) case final card?)
          for (final ability in AbilityDesk.abilitiesFor(card))
            if (ability.isAct &&
                (ability.zones.isEmpty
                    ? zone == 'VC' || zone == 'RC'
                    : ability.worksFrom(zone)) &&
                !(ability.oncePerTurn &&
                    spent.contains('$id:${ability.index}')))
              (id, ability, zone),
    ];
  }

  Future<void> _actSheet() async {
    await _sheet([
      const Text(
        '[ACT] abilities',
        style: TextStyle(
          color: AppColors.text,
          fontSize: 16,
          fontWeight: FontWeight.w700,
        ),
      ),
      for (final (id, ability, zone) in _acts()) ...[
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(
            '${board.cardOf(id)?.name ?? 'A card'} · $zone'
            '${ability.oncePerTurn ? ' · 1/Turn' : ''}\n${ability.body}',
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
          ),
        ),
        if (ability.costs.isEmpty)
          _Action(
            key: ValueKey('remote-act-$id-${ability.index}'),
            icon: Icons.bolt,
            label: 'Use',
            onTap: () => _use(id, ability, -1),
          ),
        for (final (i, option) in ability.costs.indexed)
          if (_looksPayable(option))
            _Action(
              key: ValueKey('remote-act-$id-${ability.index}-$i'),
              icon: Icons.bolt,
              label: costLabel(option),
              onTap: () => _use(id, ability, i),
            ),
      ],
    ]);
  }

  // -------------------------------------------------------------- the sheets

  /// A card used out of your own drop zone, which leaves the game as it goes.
  ///
  /// The same moment as a blitz order when it happens in a battle, so it is
  /// asked the same question: what did it hand the unit being attacked.
  Future<void> _playFromDrop(int id) async {
    final face = board.cardOf(id);
    if (face == null) return;
    final inBattle = snapshot.attack != null;
    await _sheet([
      _CardHeading(face: face),
      if (!inBattle)
        _Action(
          icon: Icons.replay,
          label: face.isOrder ? 'Play it from the drop' : 'Use its ability',
          detail: 'It is removed from the game afterwards.',
          onTap: () =>
              ask(PlaytestIntent(IntentKind.activateFromDrop, card: id)),
        ),
      _bindAction(id),
      if (inBattle)
        for (final amount in [0, 5000, 10000, 15000, 20000])
          _Action(
            icon: Icons.replay,
            label: amount == 0
                ? 'Use it against this attack'
                : 'Use it, +$amount to the defence',
            detail: amount == 0
                ? 'It is removed from the game afterwards.'
                : 'Shield or power, it is the same off this attack.',
            onTap: () => ask(
              PlaytestIntent(
                IntentKind.activateFromDrop,
                card: id,
                amount: amount,
              ),
            ),
          ),
    ]);
  }

  /// Binding a card out of your own soul or drop zone, as an ability says.
  _Action _bindAction(int id) => _Action(
    key: ValueKey('remote-bind-$id'),
    icon: Icons.link,
    label: 'Put into the bind zone',
    onTap: () => ask(PlaytestIntent(IntentKind.bindCard, card: id)),
  );

  /// A card in your own soul: what can be done with it here.
  Future<void> _soulCard(int id) async {
    final face = board.cardOf(id);
    if (face == null) return;
    await _sheet([_CardHeading(face: face), _bindAction(id)]);
  }

  /// A card in your own bind zone, and where it goes next.
  Future<void> _boundCard(int id) async {
    final face = board.cardOf(id);
    if (face == null) return;
    await _sheet([
      _CardHeading(face: face),
      for (final exit in const [
        (OrderExit.drop, 'To the drop zone', Icons.delete_outline),
        (OrderExit.soul, 'Into the soul', Icons.auto_awesome_outlined),
        (OrderExit.hand, 'To hand', Icons.back_hand_outlined),
        (OrderExit.removed, 'Out of the game', Icons.block_outlined),
      ])
        _Action(
          key: ValueKey('remote-unbind-${exit.$1.name}'),
          icon: exit.$3,
          label: exit.$2,
          onTap: () => ask(
            PlaytestIntent(IntentKind.unbindCard, card: id, exit: exit.$1),
          ),
        ),
    ]);
  }

  /// Putting a card face up as an AutoMOD gauge: one out of the drop zone,
  /// or the top card of the deck.
  Future<void> _autoModSheet() async {
    await _sheet([
      Text(
        'AutoMOD gauge (${snapshot.me.autoModIds.length})',
        style: const TextStyle(
          color: AppColors.text,
          fontSize: 16,
          fontWeight: FontWeight.w700,
        ),
      ),
      _Action(
        key: const ValueKey('remote-automod-deck'),
        icon: Icons.layers_outlined,
        label: 'The top card of the deck',
        detail: 'Put face up as a gauge.',
        onTap: () => ask(const PlaytestIntent(IntentKind.toAutoMod)),
      ),
      for (final id in snapshot.me.dropIds.reversed)
        _Action(
          key: ValueKey('remote-automod-drop-$id'),
          icon: Icons.delete_outline,
          label: board.cardOf(id)?.name ?? 'A card',
          detail: 'From the drop zone.',
          onTap: () => ask(PlaytestIntent(IntentKind.toAutoMod, card: id)),
        ),
    ]);
  }

  /// A card in your own AutoMOD gauge, and where it goes.
  Future<void> _autoModCard(int id) async {
    final face = board.cardOf(id);
    if (face == null) return;
    await _sheet([
      _CardHeading(face: face),
      for (final exit in const [
        (OrderExit.hand, 'To hand', Icons.back_hand_outlined),
        (OrderExit.drop, 'To the drop zone', Icons.delete_outline),
        (OrderExit.soul, 'Into the soul', Icons.auto_awesome_outlined),
        (OrderExit.removed, 'Out of the game', Icons.block_outlined),
      ])
        _Action(
          key: ValueKey('remote-automod-exit-${exit.$1.name}'),
          icon: exit.$3,
          label: exit.$2,
          onTap: () => ask(
            PlaytestIntent(IntentKind.fromAutoMod, card: id, exit: exit.$1),
          ),
        ),
    ]);
  }

  /// Calling a token unit -- a Plant -- to one of your rear-guard circles, or
  /// to every empty one. The host makes it, from its own card database.
  Future<void> _callTokenSheet(Circle circle) async {
    final asset = gameById(board.gameId).catalogAsset;
    final catalog = context.read<CardCatalog?>();
    final options = asset == null || catalog == null
        ? Future.value(const <CatalogCard>[])
        : catalog
              .load(asset)
              .then((cards) => cards.where(isUnitTokenCard).toList());
    void call(CardDefinition token, {required bool all}) {
      Navigator.of(context).pop();
      ask(
        PlaytestIntent(
          IntentKind.callToken,
          circle: circle,
          name: token.name,
          cardNo: token.attributes['cardNo'],
          amount: all ? 1 : 0,
        ),
      );
    }

    await _sheet([
      Text(
        circle.label,
        style: const TextStyle(
          color: AppColors.text,
          fontSize: 16,
          fontWeight: FontWeight.w700,
        ),
      ),
      OrderTokenPicker.units(
        options: options,
        effects: widget.deckEffects,
        gameId: board.gameId,
        keyPrefix: 'remote-unit-token',
        onPick: (token) => call(token, all: false),
        onPickAll: (token) => call(token, all: true),
      ),
    ]);
  }

  /// One of your rear-guard circles' markers, and putting one there. The
  /// host makes it, from its own copy of the card database.
  Future<void> _markerSheet(Circle circle) async {
    final asset = gameById(board.gameId).catalogAsset;
    final catalog = context.read<CardCatalog?>();
    final options = asset == null || catalog == null
        ? Future.value(const <CatalogCard>[])
        : catalog
              .load(asset)
              .then((cards) => cards.where(isMarkerCard).toList());
    await _sheet([
      Text(
        'Markers on ${circle.label}',
        style: const TextStyle(
          color: AppColors.text,
          fontSize: 16,
          fontWeight: FontWeight.w700,
        ),
      ),
      for (final id in snapshot.me.markers[circle] ?? const <int>[])
        _Action(
          key: ValueKey('remote-marker-remove-$id'),
          icon: Icons.close,
          label: 'Take ${board.cardOf(id)?.name ?? 'the marker'} off',
          onTap: () => ask(
            PlaytestIntent(IntentKind.removeMarker, circle: circle, card: id),
          ),
        ),
      OrderTokenPicker.markers(
        options: options,
        effects: widget.deckEffects,
        gameId: board.gameId,
        keyPrefix: 'remote-marker',
        onPick: (marker) {
          Navigator.of(context).pop();
          ask(
            PlaytestIntent(
              IntentKind.placeMarker,
              circle: circle,
              name: marker.name,
              cardNo: marker.attributes['cardNo'],
            ),
          );
        },
      ),
    ]);
  }

  /// Putting a token into your own order zone. The host makes it, from its
  /// own copy of the card database.
  Future<void> _orderTokenSheet() async {
    final asset = gameById(board.gameId).catalogAsset;
    final catalog = context.read<CardCatalog?>();
    final options = asset == null || catalog == null
        ? Future.value(const <CatalogCard>[])
        : catalog
              .load(asset)
              .then((cards) => cards.where(isOrderZoneToken).toList());
    await _sheet([
      OrderTokenPicker(
        options: options,
        effects: widget.deckEffects,
        gameId: board.gameId,
        keyPrefix: 'remote-order-token',
        onPick: (token) {
          Navigator.of(context).pop();
          ask(
            PlaytestIntent(
              IntentKind.placeOrderToken,
              name: token.name,
              cardNo: token.attributes['cardNo'],
            ),
          );
        },
      ),
    ]);
  }

  /// Resting one of your own set orders, or taking it off the table,
  /// wherever its text says it goes.
  Future<void> _removeOrder(int id) async {
    final face = board.cardOf(id);
    if (face == null) return;
    final rested = snapshot.me.restedOrders.contains(id);
    await _sheet([
      _CardHeading(face: face),
      // A set order that rests for its cost stands again in its owner's
      // stand phase, as a unit does.
      _Action(
        key: const ValueKey('remote-order-rest'),
        icon: rested ? Icons.arrow_upward : Icons.arrow_downward,
        label: rested ? 'Stand it' : 'Rest it',
        detail: rested ? null : 'It stands again in your stand phase.',
        onTap: () => ask(PlaytestIntent(IntentKind.toggleOrderRest, card: id)),
      ),
      for (final exit in const [
        (OrderExit.drop, 'To the drop zone', Icons.delete_outline),
        (OrderExit.soul, 'Into the soul', Icons.auto_awesome_outlined),
        (OrderExit.hand, 'Back to hand', Icons.back_hand_outlined),
        (OrderExit.removed, 'Out of the game', Icons.block_outlined),
      ])
        _Action(
          key: ValueKey('remote-order-exit-${exit.$1.name}'),
          icon: exit.$3,
          label: exit.$2,
          onTap: () => ask(
            PlaytestIntent(IntentKind.removeOrder, card: id, exit: exit.$1),
          ),
        ),
    ]);
  }

  /// Which damage one of this player's heal triggers heals.
  ///
  /// The heal took the newest damage so the game never waits; picking
  /// another here sends that one to the drop zone instead. The sheet follows
  /// the board, so the choice shows as soon as the host has made it.
  Future<void> _healSheet(int triggerId) => showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: ListenableBuilder(
        listenable: board,
        builder: (_, _) {
          final check = board.snapshot?.triggerZone
              .where((c) => c.cardId == triggerId)
              .firstOrNull;
          final healed = check?.healedId;
          final spent = board.snapshot?.me.spentDamage ?? const <int>[];
          Widget choice(int id, {required bool chosen}) => ListTile(
            key: ValueKey('remote-heal-choice-$id'),
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              chosen
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 18,
              color: chosen ? AppColors.accent : AppColors.textFaint,
            ),
            title: Text(
              board.cardOf(id)?.name ?? 'A card',
              style: const TextStyle(color: AppColors.text, fontSize: 14),
            ),
            subtitle: Text(
              chosen
                  ? 'Healed — in the drop zone'
                  : spent.contains(id)
                  ? 'Face down in the damage zone'
                  : 'Face up in the damage zone',
              style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
            ),
            onTap: chosen
                ? null
                : () => board.ask(
                    PlaytestIntent(
                      IntentKind.chooseHeal,
                      card: id,
                      amount: triggerId,
                    ),
                  ),
          );
          return SingleChildScrollView(
            key: const ValueKey('remote-heal-sheet'),
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _SheetTitle(
                  '${board.cardOf(triggerId)?.name ?? 'The heal'} heals a damage',
                ),
                const Text(
                  'It healed the newest damage. Pick another to send it to '
                  'the drop zone instead.',
                  style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                ),
                const SizedBox(height: 8),
                if (check != null && healed != null) ...[
                  choice(healed, chosen: true),
                  for (final id in _healOptions(check).reversed)
                    choice(id, chosen: false),
                ],
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const ValueKey('remote-heal-done'),
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    child: const Text('Done'),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    ),
  );

  Future<void> _handSheet(int id) async {
    final face = board.cardOf(id);
    if (face == null) return;
    final attack = snapshot.attack;
    final guarding = attack != null && !snapshot.myTurn;
    await _sheet([
      _CardHeading(face: face),
      if (guarding && face.canGuard)
        _Action(
          icon: Icons.shield_outlined,
          label: 'Guard with it',
          detail: '${face.shield} shield',
          onTap: () => ask(PlaytestIntent(IntentKind.guard, card: id)),
        ),
      // The one card either player may play in the middle of a battle, and
      // the answer for a defender with nothing to guard with.
      if (face.isBlitz && attack != null)
        for (final amount in [0, 5000, 10000, 15000, 20000])
          _Action(
            icon: Icons.flash_on_outlined,
            label: amount == 0
                ? 'Play as a blitz order'
                : 'Play as a blitz order, +$amount',
            detail: amount == 0
                ? 'It goes to the drop zone; apply its text yourself.'
                : 'Shield or power, it is the same off this attack.',
            onTap: () => ask(
              PlaytestIntent(IntentKind.playBlitz, card: id, amount: amount),
            ),
          ),
      if (snapshot.myTurn && !guarding) ...[
        if (face.isUnit && snapshot.phase == PlaytestPhase.ride)
          _Action(
            icon: Icons.upgrade,
            label: 'Ride it',
            onTap: () => ask(PlaytestIntent(IntentKind.ride, card: id)),
          ),
        if (face.isUnit)
          for (final circle in Circle.values)
            if (snapshot.me.units[circle] == null || circle != Circle.vanguard)
              _Action(
                icon: Icons.add_circle_outline,
                label: 'Call to ${circle.label.toLowerCase()}',
                onTap: () => ask(
                  PlaytestIntent(IntentKind.call, card: id, circle: circle),
                ),
              ),
        // A set order is played and then stays on the table, which is the
        // whole of what makes it a set order, so it is not offered the way
        // out through the drop zone.
        if (face.isSetOrder)
          _Action(
            icon: Icons.push_pin_outlined,
            label: 'Set in the order zone',
            detail: 'It stays there until something takes it away.',
            onTap: () => ask(PlaytestIntent(IntentKind.playSetOrder, card: id)),
          ),
        if (face.isOrder && !face.isSetOrder)
          _Action(
            icon: Icons.bolt_outlined,
            label: 'Play as an order',
            onTap: () => ask(PlaytestIntent(IntentKind.playOrder, card: id)),
          ),
      ],
      _Action(
        icon: Icons.delete_outline,
        label: 'Discard',
        onTap: () => ask(PlaytestIntent(IntentKind.discard, card: id)),
      ),
      _Action(
        icon: Icons.auto_awesome_outlined,
        label: 'To the soul',
        onTap: () => ask(PlaytestIntent(IntentKind.handToSoul, card: id)),
      ),
      _Action(
        icon: Icons.vertical_align_bottom,
        label: 'To the bottom of the deck',
        onTap: () => ask(PlaytestIntent(IntentKind.bottomDeck, card: id)),
      ),
    ]);
  }

  Future<void> _rideSheet() async {
    final options = [
      ...snapshot.me.rideDeckIds,
      ...snapshot.me.handIds,
    ].where((id) => board.cardOf(id)?.isUnit ?? false);
    await _sheet([
      const _SheetTitle('Ride'),
      for (final id in options)
        _Action(
          icon: Icons.upgrade,
          label: board.cardOf(id)!.name,
          detail: snapshot.me.rideDeckIds.contains(id)
              ? 'Grade ${board.cardOf(id)!.grade} · ride deck'
              : 'Grade ${board.cardOf(id)!.grade} · hand',
          onTap: () => ask(PlaytestIntent(IntentKind.ride, card: id)),
        ),
    ]);
  }

  /// Which rear-guard to exchange places with, for an ability that says to.
  Future<void> _swapSheet(Circle from) async {
    await _sheet([
      const _SheetTitle('Swap with'),
      for (final to in Circle.values)
        if (to.isRearGuard && to != from)
          _Action(
            key: ValueKey('remote-swap-to-${to.name}'),
            icon: to.isFrontRow ? Icons.arrow_upward : Icons.arrow_downward,
            label: to.label,
            detail:
                board.cardOf(snapshot.me.units[to]?.cardId ?? -1)?.name ??
                'Empty — it moves there',
            onTap: () =>
                ask(PlaytestIntent(IntentKind.swapUnits, circle: from, to: to)),
          ),
    ]);
  }

  /// Whether this player's vanguard can D-Legion now, worked out from the
  /// board as this device sees it. The host checks again when asked.
  String? _dLegionMate(Circle circle, UnitSnapshot unit) {
    if (circle != Circle.vanguard || unit.legionMateId != null) return null;
    if (!snapshot.myTurn) return null;
    if (snapshot.phase != PlaytestPhase.main) return null;
    final theirs = snapshot.them.units[Circle.vanguard];
    if ((board.cardOf(theirs?.cardId ?? -1)?.grade ?? 0) < 3) return null;
    final face = board.cardOf(unit.cardId);
    return face == null ? null : PlaytestEngine.dLegionMateOf(face);
  }

  /// Choosing the four cards D-Legion returns from your drop.
  Future<void> _dLegionSheet(String mateName) async {
    final picked = <int>[];
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: StatefulBuilder(
          builder: (_, setState) {
            final drop = snapshot.me.dropIds;
            GameCard? faceOf(int id) => board.cardOf(id);
            final triggers = picked
                .where((id) => faceOf(id)?.trigger != null)
                .length;
            bool pickable(int id) {
              final card = faceOf(id);
              if (card == null || !PlaytestEngine.dLegionCostCard(card)) {
                return false;
              }
              return picked.contains(id) ||
                  (picked.length < 4 && (card.trigger == null || triggers < 2));
            }

            return SingleChildScrollView(
              key: const ValueKey('remote-d-legion-sheet'),
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SheetTitle('D-Legion with $mateName'),
                  Text(
                    'Choose four cards from your drop to return to the deck: '
                    'up to two triggers, and no heal or over. '
                    '${picked.length} of 4 chosen.',
                    style: const TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      key: const ValueKey('remote-d-legion-confirm'),
                      onPressed: picked.length != 4
                          ? null
                          : () {
                              Navigator.of(sheetContext).pop();
                              ask(
                                PlaytestIntent(
                                  IntentKind.dLegion,
                                  cards: [...picked],
                                ),
                              );
                            },
                      child: const Text('Return them and D-Legion'),
                    ),
                  ),
                  for (final id in drop.reversed)
                    CheckboxListTile(
                      key: ValueKey('remote-d-legion-pick-$id'),
                      contentPadding: EdgeInsets.zero,
                      value: picked.contains(id),
                      onChanged: pickable(id)
                          ? (on) => setState(() {
                              on == true ? picked.add(id) : picked.remove(id);
                            })
                          : null,
                      title: Text(
                        faceOf(id)?.name ?? 'A card',
                        style: const TextStyle(
                          color: AppColors.text,
                          fontSize: 14,
                        ),
                      ),
                      subtitle: Text(
                        switch (faceOf(id)) {
                          final card? when card.trigger == null =>
                            'Grade ${card.grade}',
                          final card?
                              when PlaytestEngine.dLegionCostCard(card) =>
                            '${card.trigger} trigger',
                          final card? =>
                            '${card.trigger} trigger — cannot be returned',
                          null => '',
                        },
                        style: const TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 12,
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _unitSheet(Circle circle, UnitSnapshot unit) async {
    final face = board.cardOf(unit.cardId);
    final mateName = _dLegionMate(circle, unit);
    final mate = unit.legionMateId == null
        ? null
        : board.cardOf(unit.legionMateId!);
    await _sheet([
      if (face != null) _CardHeading(face: face),
      if (mate != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            'D-Legioned with ${mate.name} (${mate.power} power, added when '
            'it attacks). Both go into the soul when it is ridden over.',
            style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
          ),
        ),
      if (mateName != null)
        _Action(
          key: const ValueKey('remote-d-legion'),
          icon: Icons.group_add,
          label: 'D-Legion with $mateName',
          detail:
              'Return four cards from the drop to the deck and search for '
              'it.',
          onTap: () => _dLegionSheet(mateName),
        ),
      if (circle.isRearGuard && unitTokenNamesIn(widget.deckEffects).isNotEmpty)
        _Action(
          key: const ValueKey('remote-token-over'),
          icon: Icons.local_florist_outlined,
          label: 'Call a token here',
          detail: 'Such as a Plant. This unit goes to the drop zone.',
          onTap: () => _callTokenSheet(circle),
        ),
      if (circle.isRearGuard &&
          ((snapshot.me.markers[circle] ?? const []).isNotEmpty ||
              markerNamesIn(widget.deckEffects).isNotEmpty))
        _Action(
          key: const ValueKey('remote-markers'),
          icon: Icons.push_pin_outlined,
          label: (snapshot.me.markers[circle] ?? const []).isEmpty
              ? 'Put a marker on this circle'
              : 'Markers on this circle',
          detail: 'Such as X-ceed NET. It stays when the unit leaves.',
          onTap: () => _markerSheet(circle),
        ),
      _Action(
        icon: unit.rested ? Icons.arrow_upward : Icons.arrow_downward,
        label: unit.rested ? 'Stand it' : 'Rest it',
        onTap: () => ask(PlaytestIntent(IntentKind.toggleRest, circle: circle)),
      ),
      _Action(
        icon: Icons.add,
        label: 'Give it 5000 power',
        onTap: () => ask(
          PlaytestIntent(IntentKind.addPower, circle: circle, amount: 5000),
        ),
      ),
      _Action(
        icon: Icons.priority_high,
        label: 'Give it a critical',
        onTap: () => ask(
          PlaytestIntent(IntentKind.addCritical, circle: circle, amount: 1),
        ),
      ),
      // Drive is the vanguard's by default, but abilities hand a rear-guard
      // a check of its own, so it is offered on every circle.
      _Action(
        key: ValueKey('remote-drive-up-${circle.name}'),
        icon: Icons.casino_outlined,
        label: 'Give it a drive check',
        onTap: () =>
            ask(PlaytestIntent(IntentKind.addDrive, circle: circle, amount: 1)),
      ),
      if (unit.driveBonus > 0)
        _Action(
          key: ValueKey('remote-drive-down-${circle.name}'),
          icon: Icons.casino_outlined,
          label: 'Take a drive check back',
          onTap: () => ask(
            PlaytestIntent(IntentKind.addDrive, circle: circle, amount: -1),
          ),
        ),
      if (circle.isRearGuard) ...[
        _Action(
          icon: Icons.swap_vert,
          label: 'Move it up or back',
          onTap: () => ask(PlaytestIntent(IntentKind.moveUnit, circle: circle)),
        ),
        _Action(
          key: ValueKey('remote-swap-${circle.name}'),
          icon: Icons.swap_horiz,
          label: 'Swap with another rear-guard',
          detail: 'Any circle, front row or back.',
          onTap: () => _swapSheet(circle),
        ),
        _Action(
          icon: Icons.auto_awesome_outlined,
          label: 'Into the soul',
          onTap: () =>
              ask(PlaytestIntent(IntentKind.unitToSoul, circle: circle)),
        ),
        _Action(
          icon: Icons.delete_outline,
          label: 'Retire it',
          onTap: () => ask(PlaytestIntent(IntentKind.retire, circle: circle)),
        ),
      ],
    ]);
  }

  Future<void> _sheet(List<Widget> children) => showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final child in children)
              if (child is _Action)
                _Action(
                  key: child.key,
                  icon: child.icon,
                  label: child.label,
                  detail: child.detail,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    child.onTap();
                  },
                )
              else
                child,
          ],
        ),
      ),
    ),
  );
}

/// The turn as six segments, the one being played lit, as on the board you
/// play alone.
class _PhaseBar extends StatelessWidget {
  const _PhaseBar({required this.phase});

  final PlaytestPhase phase;

  static const _turnPhases = [
    PlaytestPhase.stand,
    PlaytestPhase.draw,
    PlaytestPhase.ride,
    PlaytestPhase.main,
    PlaytestPhase.battle,
    PlaytestPhase.end,
  ];

  @override
  Widget build(BuildContext context) {
    final current = _turnPhases.indexOf(phase);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Row(
        children: [
          for (final (index, each) in _turnPhases.indexed)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Container(
                  height: 20,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: each == phase
                        ? phaseColor(each)
                        : AppColors.surfaceAlt,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      each.label,
                      key: ValueKey('remote-phase-${each.name}'),
                      style: TextStyle(
                        color: each == phase
                            ? AppColors.bg
                            : AppColors.textMuted,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.6,
                        // A phase already played is struck off.
                        decoration: current >= 0 && index < current
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// One player's counters and piles.
class _SideStrip extends StatelessWidget {
  const _SideStrip({
    required this.side,
    required this.board,
    required this.mine,
    required this.active,
    required this.phase,
    this.onPlayFromDrop,
    this.onRemoveOrder,
    this.onSoulCard,
    this.onBoundCard,
    this.onAutoModCard,
    this.onDropCard,
  });

  final SideSnapshot side;
  final RemoteBoard board;
  final bool mine;
  final bool active;
  final PlaytestPhase phase;

  /// What dropping a card from hand on one of this player's piles asks for.
  final VoidCallback? Function(String pile, int id)? onDropCard;
  final void Function(int id)? onPlayFromDrop;

  /// Taking one of this player's own set orders off the table.
  final void Function(int id)? onRemoveOrder;

  /// What can be done with a card in this player's own soul, or bind zone.
  final void Function(int id)? onSoulCard;
  final void Function(int id)? onBoundCard;

  /// Taking a card out of this player's own AutoMOD gauge.
  final void Function(int id)? onAutoModCard;

  @override
  Widget build(BuildContext context) {
    final colour = phaseColor(phase);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: active
            ? colour.withValues(alpha: 0.05)
            : MatColors.clothEdge.withValues(alpha: 0.35),
        border: Border.all(
          color: active ? colour : AppColors.border,
          width: active ? 2 : 1,
        ),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 2,
            children: [
              Text(
                mine ? '${side.name} (you)' : side.name,
                style: const TextStyle(
                  color: AppColors.text,
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
              _Count(label: 'Dmg', value: '${side.damageIds.length}/6'),
              _Count(label: 'Hand', value: '${side.handCount}'),
              _Count(label: 'Deck', value: '${side.deckCount}'),
              _Count(label: 'Energy', value: '${side.energy}'),
            ],
          ),
          const SizedBox(height: 4),
          // The damage zone as the cards in it: six places, a spent card
          // face down.
          Row(
            key: ValueKey('remote-damage-${mine ? 'my' : 'their'}'),
            children: [
              for (var i = 0; i < 6; i += 1)
                Padding(
                  padding: const EdgeInsets.only(right: 3),
                  child: _DamageCard(
                    id: i < side.damageIds.length ? side.damageIds[i] : null,
                    spent:
                        i < side.damageIds.length &&
                        side.spentDamage.contains(side.damageIds[i]),
                    board: board,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              MatPile(
                key: ValueKey('remote-pile-${mine ? 'my' : 'their'}-Deck'),
                label: 'Deck',
                count: side.deckCount,
                faceDown: true,
              ),
              for (final pile in [
                ('Drop', side.dropIds),
                ('Soul', side.soulIds),
                if (side.gZoneIds.isNotEmpty) ('G', side.gZoneIds),
                if (side.removedIds.isNotEmpty) ('Removed', side.removedIds),
                if (side.bindIds.isNotEmpty) ('Bind', side.bindIds),
                if (side.crestIds.isNotEmpty) ('Crest', side.crestIds),
                // Set orders are face up for both players, since both are
                // playing under what they say.
                if (side.orderZoneIds.isNotEmpty) ('Orders', side.orderZoneIds),
                if (side.autoModIds.isNotEmpty) ('AutoMOD', side.autoModIds),
              ])
                _PileChip(
                  key: ValueKey(
                    'remote-pile-${mine ? 'my' : 'their'}-${pile.$1}',
                  ),
                  label: pile.$1,
                  cards: pile.$2,
                  board: board,
                  owner: side.name,
                  accept: mine && onDropCard != null
                      ? (id) => onDropCard!(pile.$1, id)
                      : null,
                  // Cards work out of your own drop zone, and often in the
                  // middle of somebody else's attack. A set order comes off
                  // the table the same way: only its owner may move it.
                  onPlay: !mine
                      ? null
                      : switch (pile.$1) {
                          'Drop' => onPlayFromDrop,
                          'Orders' => onRemoveOrder,
                          'Soul' => onSoulCard,
                          'Bind' => onBoundCard,
                          'AutoMOD' => onAutoModCard,
                          _ => null,
                        },
                  playLabel: switch (pile.$1) {
                    'Orders' || 'Bind' || 'AutoMOD' => 'Move',
                    'Soul' => 'Bind',
                    _ => 'Play',
                  },
                  playKeyPrefix: switch (pile.$1) {
                    'Orders' => 'move-order',
                    'Soul' => 'soul-card',
                    'Bind' => 'move-bound',
                    'AutoMOD' => 'move-automod',
                    _ => 'play-from-drop',
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Count extends StatelessWidget {
  const _Count({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        '$label ',
        style: const TextStyle(color: AppColors.textFaint, fontSize: 11),
      ),
      Text(
        value,
        style: const TextStyle(
          color: AppColors.text,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    ],
  );
}

/// A public pile, which either player may look through.
/// One place in the damage zone: empty, a card face up, or a card spent on a
/// counter-blast and turned face down.
class _DamageCard extends StatelessWidget {
  const _DamageCard({
    required this.id,
    required this.spent,
    required this.board,
  });

  final int? id;
  final bool spent;
  final RemoteBoard board;

  @override
  Widget build(BuildContext context) {
    final face = id == null ? null : board.cardOf(id!);
    return Container(
      width: 20,
      height: 28,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(3),
        border: Border.all(
          color: id == null
              ? MatColors.line
              : spent
              ? MatColors.backTrim
              : AppColors.danger,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: id == null
          ? null
          : spent
          ? const CardBack()
          : Stack(
              fit: StackFit.expand,
              children: [
                Container(color: AppColors.danger.withValues(alpha: 0.6)),
                if (face?.imageUrl?.isNotEmpty ?? false)
                  CardImage(url: face!.imageUrl, width: 20),
              ],
            ),
    );
  }
}

class _PileChip extends StatelessWidget {
  const _PileChip({
    super.key,
    this.accept,
    required this.label,
    required this.cards,
    required this.board,
    required this.owner,
    this.onPlay,
    this.playLabel = 'Play',
    this.playKeyPrefix = 'play-from-drop',
  });

  final String label;
  final List<int> cards;
  final RemoteBoard board;
  final String owner;

  /// What a card in this pile can be asked to do, where it can do anything.
  final void Function(int id)? onPlay;

  /// What that reads as on the button, and what a test finds it by.
  final String playLabel;
  final String playKeyPrefix;

  /// What dropping a card from hand here asks for, if anything.
  final VoidCallback? Function(int id)? accept;

  @override
  Widget build(BuildContext context) {
    final take = accept;
    if (take == null) return _chip(context, false);
    return CardDrop<int>(accept: take, builder: (lit) => _chip(context, lit));
  }

  Widget _chip(BuildContext context, bool dragOver) {
    final top = cards.isEmpty ? null : board.cardOf(cards.last);
    return GestureDetector(
      // The whole chip, not just the letters on it: a chip is a small target
      // already without asking for the text to be hit exactly.
      behavior: HitTestBehavior.opaque,
      onTap: cards.isEmpty
          ? null
          : () => _showPile(
              context,
              label: label,
              cards: cards,
              board: board,
              owner: owner,
              onPlay: onPlay,
              playLabel: playLabel,
              playKeyPrefix: playKeyPrefix,
            ),
      child: MatPile(
        label: label,
        count: cards.length,
        dragOver: dragOver,
        // The G zone is face down until a card in it is used.
        faceDown: label == 'G',
        hasTop: top != null,
        topImage: top?.imageUrl,
      ),
    );
  }
}

/// A public pile laid out to read, each card with what it can be asked to
/// do, where it can do anything.
Future<void> _showPile(
  BuildContext context, {
  required String label,
  required List<int> cards,
  required RemoteBoard board,
  required String owner,
  void Function(int id)? onPlay,
  String playLabel = 'Play',
  String playKeyPrefix = 'play-from-drop',
}) => showModalBottomSheet<void>(
  context: context,
  backgroundColor: AppColors.surface,
  showDragHandle: true,
  builder: (_) => SafeArea(
    child: ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      children: [
        _SheetTitle('$owner’s $label (${cards.length})'),
        for (final id in cards.reversed)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: CardImage(url: board.cardOf(id)?.imageUrl, width: 30),
            title: Text(
              board.cardOf(id)?.name ?? 'A card',
              style: const TextStyle(color: AppColors.text, fontSize: 14),
            ),
            trailing: onPlay == null
                ? null
                : TextButton(
                    key: ValueKey('$playKeyPrefix-$id'),
                    onPressed: () {
                      Navigator.of(context).pop();
                      onPlay(id);
                    },
                    child: Text(playLabel),
                  ),
          ),
      ],
    ),
  ),
);

/// The cards one player has on the table against their field: a stride
/// deck's crest, such as Nightrose, and their set orders, face up for both
/// players to read, since both are playing under what they say.
///
/// Only there while there is something on the table, as on a phone's board
/// played alone: most decks set nothing all game, and a phone has no space
/// to keep empty. Tapping a card opens its pile, which is where its owner
/// takes an order back off the table.
class _Table extends StatelessWidget {
  const _Table({
    required this.side,
    required this.board,
    required this.mine,
    this.onRemoveOrder,
    this.onBoundCard,
    this.below = false,
  });

  final SideSnapshot side;
  final RemoteBoard board;
  final bool mine;

  /// Where one of this player's own bound cards goes next.
  final void Function(int id)? onBoundCard;

  /// What can be done with one of this player's own set orders: resting
  /// it, or taking it off the table.
  final void Function(int id)? onRemoveOrder;

  /// Whether this is under the field rather than over it.
  final bool below;

  @override
  Widget build(BuildContext context) {
    final whose = mine ? 'my' : 'their';
    final crests = tableCrests([
      for (final id in side.crestIds) ?board.cardOf(id),
    ]);
    final orderIds = [
      for (final id in side.orderZoneIds)
        if (board.cardOf(id) != null) id,
    ];
    final orders = [for (final id in orderIds) board.cardOf(id)!];
    final boundIds = [
      for (final id in side.bindIds)
        if (board.cardOf(id) != null) id,
    ];
    final bound = [for (final id in boundIds) board.cardOf(id)!];
    if (crests.isEmpty && orders.isEmpty && bound.isEmpty) {
      return const SizedBox.shrink();
    }
    void openCrests() => _showPile(
      context,
      label: 'Crest',
      cards: side.crestIds,
      board: board,
      owner: side.name,
    );
    void openOrders() => _showPile(
      context,
      label: 'Orders',
      cards: side.orderZoneIds,
      board: board,
      owner: side.name,
      onPlay: mine ? onRemoveOrder : null,
      playLabel: 'Move',
      playKeyPrefix: 'move-order',
    );
    return TableStrip(
      key: ValueKey('remote-table-$whose'),
      listKey: ValueKey('remote-table-list-$whose'),
      caption: tableCaption(crests, orders, bound: bound),
      below: below,
      tiles: [
        for (var i = 0; i < crests.length; i += 1)
          TableCard(
            key: ValueKey('remote-crest-$whose-$i'),
            card: crests[i],
            width: TableStrip.width,
            accent: tableCrestColour,
            badge: 'CR',
            onTap: openCrests,
          ),
        for (var i = 0; i < orders.length; i += 1)
          TableCard(
            key: ValueKey('remote-order-$whose-$i'),
            card: orders[i],
            width: TableStrip.width,
            rested: side.restedOrders.contains(orderIds[i]),
            // Your own order opens what can be done with it; theirs, the
            // pile to read.
            onTap: mine && onRemoveOrder != null
                ? () => onRemoveOrder!(orderIds[i])
                : openOrders,
          ),
        for (var i = 0; i < bound.length; i += 1)
          TableCard(
            key: ValueKey('remote-bind-$whose-$i'),
            card: bound[i],
            width: TableStrip.width,
            accent: tableBindColour,
            badge: 'BIND',
            // Your own bound card opens where it can go; theirs, the pile.
            onTap: mine && onBoundCard != null
                ? () => onBoundCard!(boundIds[i])
                : () => _showPile(
                    context,
                    label: 'Bind',
                    cards: side.bindIds,
                    board: board,
                    owner: side.name,
                  ),
          ),
      ],
    );
  }
}

/// Six circles, the front row nearest the middle of the table.
class _Field extends StatelessWidget {
  const _Field({
    required this.side,
    required this.board,
    required this.mine,
    required this.selected,
    required this.onTap,
    this.onDrop,
  });

  final SideSnapshot side;
  final RemoteBoard board;
  final bool mine;
  final Circle? selected;
  final void Function(Circle circle) onTap;

  /// What dropping a card from hand on one of these circles asks for.
  final VoidCallback? Function(Circle circle, int id)? onDrop;

  static const _front = [Circle.frontLeft, Circle.vanguard, Circle.frontRight];
  static const _back = [Circle.backLeft, Circle.backCenter, Circle.backRight];

  @override
  Widget build(BuildContext context) {
    // Your own front row sits nearest the middle, and so does theirs: the
    // two boards face each other the way they would on a table.
    // Their left is on your right, too, as it is across a real mat.
    final rows = mine
        ? [_front, _back]
        : [_back.reversed.toList(), _front.reversed.toList()];
    // Held to the width of a phone's field, so a tablet or a desktop window
    // does not draw each circle a quarter of the screen tall.
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: maxWidth),
        child: _rows(rows),
      ),
    );
  }

  /// How wide the field is allowed to get.
  static const maxWidth = 420.0;

  Widget _rows(List<List<Circle>> rows) {
    return Column(
      children: [
        for (final row in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                for (final circle in row)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: _UnitCell(
                        key: ValueKey(
                          '${mine ? 'my' : 'their'}-${circle.name}',
                        ),
                        circle: circle,
                        accept: onDrop == null
                            ? null
                            : (id) => onDrop!(circle, id),
                        unit: side.units[circle],
                        face: side.units[circle] == null
                            ? null
                            : board.cardOf(side.units[circle]!.cardId),
                        mate: side.units[circle]?.legionMateId == null
                            ? null
                            : board.cardOf(side.units[circle]!.legionMateId!),
                        markers: [
                          for (final id in side.markers[circle] ?? const [])
                            ?board.cardOf(id),
                        ],
                        markersKey: ValueKey(
                          '${mine ? 'my' : 'their'}-markers-${circle.name}',
                        ),
                        selected: selected == circle,
                        onTap: () => onTap(circle),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _UnitCell extends StatelessWidget {
  const _UnitCell({
    super.key,
    required this.circle,
    required this.unit,
    required this.face,
    required this.selected,
    required this.onTap,
    this.mate,
    this.markers = const [],
    this.markersKey,
    this.accept,
  });

  final Circle circle;
  final UnitSnapshot? unit;
  final GameCard? face;

  /// The markers on this circle, which stay whatever unit is on it.
  final List<GameCard> markers;
  final Key? markersKey;

  /// The vanguard's D-Legion partner, whose power is added to its own only
  /// when it attacks.
  final GameCard? mate;
  final bool selected;
  final VoidCallback onTap;

  /// What dropping a card from hand here asks for, if anything.
  final VoidCallback? Function(int id)? accept;

  @override
  Widget build(BuildContext context) {
    final take = accept;
    if (take == null) return _cell(false);
    return CardDrop<int>(accept: take, builder: _cell);
  }

  Widget _cell(bool dragOver) {
    final lit = selected || dragOver;
    final here = unit;
    return GestureDetector(
      onTap: onTap,
      child: AspectRatio(
        aspectRatio: 1.05,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (here == null)
              MatRing(
                label: circle == Circle.vanguard ? 'VC' : 'RC',
                doubled: circle == Circle.vanguard,
                lit: lit,
                colour: lit ? AppColors.accent : MatColors.line,
              )
            else
              _occupied(here, lit),
            if (markers.isNotEmpty)
              Positioned(
                left: 0,
                top: 0,
                child: MarkerBadge(key: markersKey, markers: markers),
              ),
          ],
        ),
      ),
    );
  }

  Widget _occupied(UnitSnapshot unit, bool lit) {
    final card = face;
    // A locked unit is face down, so there is nothing of it to read.
    if (card == null || unit.locked) return _tile(unit, lit);
    return Readable(card: card, child: _tile(unit, lit));
  }

  Widget _tile(UnitSnapshot unit, bool lit) {
    final power = face == null
        ? null
        : face!.power + unit.powerBonus + unit.battleBonus + unit.circleBonus;
    final powered =
        unit.powerBonus > 0 || unit.battleBonus > 0 || unit.circleBonus > 0;
    final critical = 1 + unit.criticalBonus;
    final art = CardImage(url: face?.imageUrl, width: 140);
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: lit ? AppColors.accent : AppColors.border,
          width: lit ? 2 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, box) {
          final big = (box.maxWidth * 0.17).clamp(11.0, 20.0);
          final small = (big * 0.55).clamp(8.0, 11.0);
          return Stack(
            fit: StackFit.expand,
            children: [
              // A locked unit is face down; a rested one is turned sideways.
              if (unit.locked)
                const CardBack()
              else if (unit.rested)
                Opacity(
                  opacity: 0.8,
                  child: RotatedBox(quarterTurns: 1, child: art),
                )
              else
                art,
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
                        unit.locked
                            ? 'Locked'
                            : mate == null
                            ? face?.name ?? 'A unit'
                            : 'D-Legion · ${mate!.name}',
                        key: mate == null
                            ? null
                            : ValueKey('remote-legion-${mate!.instanceId}'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: mate == null
                              ? Colors.white70
                              : const Color(0xFFF5A35B),
                          fontSize: small,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (!unit.locked)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  '${power ?? ''}',
                                  style: TextStyle(
                                    fontSize: big,
                                    height: 1.1,
                                    fontStyle: FontStyle.italic,
                                    fontWeight: FontWeight.w900,
                                    color: powered
                                        ? AppColors.success
                                        : Colors.white,
                                  ),
                                ),
                              ),
                            ),
                            const Spacer(),
                            Text(
                              '★$critical',
                              style: TextStyle(
                                fontSize: small + 1,
                                fontStyle: FontStyle.italic,
                                fontWeight: FontWeight.w800,
                                color: unit.criticalBonus > 0
                                    ? AppColors.warning
                                    : Colors.white,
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
      ),
    );
  }
}

/// The attack on the table, and what the checks have turned up.
class _Middle extends StatelessWidget {
  const _Middle({
    required this.snapshot,
    required this.board,
    required this.onTapCheck,
    required this.onDrop,
  });

  final PlaytestSnapshot snapshot;
  final RemoteBoard board;
  final void Function(CheckSnapshot check) onTapCheck;

  /// What dropping a card from hand on the guardian circle asks for.
  final VoidCallback? Function(int id) onDrop;

  @override
  Widget build(BuildContext context) {
    final attack = snapshot.attack;
    return Column(
      children: [
        // The middle of the mat, with the guardian circle printed on it. A
        // shield dragged here guards.
        SizedBox(
          height: 34,
          child: Stack(
            children: [
              Positioned.fill(
                child: Center(
                  child: Container(height: 1, color: MatColors.line),
                ),
              ),
              Center(
                child: SizedBox.square(
                  dimension: 34,
                  child: CardDrop<int>(
                    accept: onDrop,
                    builder: (lit) => MatRing(
                      key: const ValueKey('remote-guardian-circle'),
                      label: 'GC',
                      lit: attack != null || lit,
                      colour: attack?.perfectGuarded == true
                          ? AppColors.success
                          : MatColors.line,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (attack != null) const SizedBox(height: 6),
        if (attack != null)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.accent),
            ),
            child: Text(
              '${attack.attackPower} against ${attack.defence}'
              '${attack.perfectGuarded ? ' — guarded outright' : ''}',
              style: const TextStyle(color: AppColors.text, fontSize: 12),
            ),
          ),
        if (snapshot.triggerZone.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            children: [
              for (final check in snapshot.triggerZone)
                GestureDetector(
                  key: ValueKey('remote-check-${check.cardId}'),
                  onTap: () => onTapCheck(check),
                  child: _CardTile(face: board.cardOf(check.cardId), width: 44),
                ),
            ],
          ),
        ],
        if (snapshot.log.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            snapshot.log.last,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.textFaint, fontSize: 11),
          ),
        ],
      ],
    );
  }
}

/// Your hand, along the bottom, fanned as it is held. A card dragged up out
/// of it asks for whatever it is let go on.
class _Hand extends StatelessWidget {
  const _Hand({
    required this.snapshot,
    required this.board,
    required this.onTap,
    required this.onSort,
  });

  final PlaytestSnapshot snapshot;
  final RemoteBoard board;
  final void Function(int id) onTap;

  /// Asks for the hand in order, by grade.
  final VoidCallback onSort;

  static const _width = 60.0;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: _width / cardAspectRatio + 16 + 8 + 18,
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Your hand',
                    style: TextStyle(
                      color: AppColors.textFaint,
                      fontSize: 10,
                      letterSpacing: 0.6,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (snapshot.me.handIds.length > 1)
                  InkWell(
                    key: const ValueKey('remote-sort-hand'),
                    onTap: onSort,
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
          Expanded(child: _fan()),
        ],
      ),
    );
  }

  Widget _fan() {
    return FannedHand(
      cardWidth: _width,
      cards: [
        for (final id in snapshot.me.handIds)
          _HandCard(
            key: ValueKey('hand-$id'),
            id: id,
            face: board.cardOf(id),
            onTap: () => onTap(id),
          ),
      ],
    );
  }
}

class _HandCard extends StatelessWidget {
  const _HandCard({
    super.key,
    required this.id,
    required this.face,
    required this.onTap,
  });

  final int id;
  final GameCard? face;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final card = face;
    final art = CardImage(url: card?.imageUrl, width: _Hand._width);
    final tile = GestureDetector(
      onTap: onTap,
      child: Stack(
        children: [
          art,
          if (card != null)
            Positioned(
              left: 0,
              top: 0,
              child: Container(
                color: Colors.black.withValues(alpha: 0.7),
                padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
                child: Text(
                  'G${card.grade}',
                  style: const TextStyle(
                    fontSize: 9,
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          if (card?.trigger != null)
            Positioned(
              left: 0,
              top: 14,
              child: Container(
                color: triggerTagColour(card!.trigger!),
                padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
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
    );
    final drag = Draggable<int>(
      data: id,
      affinity: Axis.vertical,
      onDragStarted: card == null ? null : () => CardReader.show(context, card),
      feedback: Material(
        color: Colors.transparent,
        child: Opacity(opacity: 0.9, child: art),
      ),
      childWhenDragging: Opacity(opacity: 0.3, child: tile),
      child: tile,
    );
    return card == null ? drag : Readable(card: card, child: drag);
  }
}

class _CardTile extends StatelessWidget {
  const _CardTile({
    required this.face,
    required this.width,
    this.selected = false,
  });

  final GameCard? face;
  final double width;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: selected ? AppColors.accent : AppColors.border,
          width: selected ? 2 : 1,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // A card is taller than it is wide, so the picture is drawn
          // narrower than the tile to leave the name somewhere to go.
          CardImage(url: face?.imageUrl, width: width * 0.62),
          const SizedBox(height: 2),
          Text(
            face?.name ?? 'Face down',
            maxLines: 1,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: AppColors.text, fontSize: 9),
          ),
        ],
      ),
    );
  }
}

class _SheetTitle extends StatelessWidget {
  const _SheetTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Text(
      text,
      style: const TextStyle(
        color: AppColors.text,
        fontSize: 16,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class _CardHeading extends StatelessWidget {
  const _CardHeading({required this.face});

  final GameCard face;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CardImage(url: face.imageUrl, width: 44),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                face.name,
                style: const TextStyle(
                  color: AppColors.text,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                'Grade ${face.grade}'
                '${face.power > 0 ? ' · ${face.power} power' : ''}'
                '${face.shield > 0 ? ' · ${face.shield} shield' : ''}',
                style: const TextStyle(
                  color: AppColors.textMuted,
                  fontSize: 12,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

/// One thing a sheet offers to do.
class _Action extends StatelessWidget {
  const _Action({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.detail,
  });

  final IconData icon;
  final String label;
  final String? detail;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: Icon(icon, color: AppColors.textMuted),
    title: Text(
      label,
      style: const TextStyle(color: AppColors.text, fontSize: 14),
    ),
    subtitle: detail == null
        ? null
        : Text(
            detail!,
            style: const TextStyle(color: AppColors.textFaint, fontSize: 12),
          ),
    onTap: onTap,
  );
}
