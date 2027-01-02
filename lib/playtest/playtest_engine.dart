import 'dart:math';

import '../games/game_definition.dart';
import '../games/vanguard/vanguard_data.dart';
import '../models/card_definition.dart';
import '../models/deck.dart';
import '../store/deck_store.dart';
import 'ability_desk.dart';
import 'order_tokens.dart';
import 'playtest_state.dart';

/// The rules of a game of Vanguard, as far as they can be played without
/// understanding what any individual card does.
///
/// The structure is all here and is enforced: riding in grade order, who may
/// attack whom, how many drive checks a vanguard makes, what each trigger is
/// worth, whether an attack got through, when the sixth damage ends it. What
/// is deliberately absent is card abilities. They are English prose in the
/// card database -- "[AUTO]:When this unit is placed on (VC), [COST][Counter-
/// Blast 1], choose one of your opponent's rear-guards, and retire it" -- and
/// nothing here can execute that. So the engine runs the game around them and
/// the player reads the text and applies it by hand, which is also how a
/// paper playtest against a patient opponent goes.
/// Where a card taken off the top of the deck goes.
///
/// The abilities that look at the top few cards all end by sending what they
/// found somewhere, and which somewhere is the whole point: a card put into
/// hand is a card drawn, one into the drop feeds a deck that wants a deep
/// drop, and one on the bottom is out of the way.
enum DeckPick { hand, drop, soul, bottom }

class PlaytestEngine {
  PlaytestEngine(this.state, {Random? random}) : _random = random ?? Random();

  final PlaytestState state;
  final Random _random;

  /// What has happened that a card's [AUTO] ability could be waiting for,
  /// since whoever reads these last emptied the list.
  final List<BoardMoment> moments = [];

  void _moment(
    MomentKind kind,
    PlaytestSide side, {
    GameCard? card,
    Circle? circle,
    GameCard? other,
    bool vsVanguard = false,
    PlaytestPhase? phase,
  }) => moments.add(
    BoardMoment(
      kind,
      side,
      card: card,
      circle: circle,
      other: other,
      vsVanguard: vsVanguard,
      phase: phase,
    ),
  );

  /// The moves a cost is paid with, for the ability desk.
  CostPayer get costPayer => CostPayer(
    counterBlast: counterBlast,
    soulBlast: soulBlast,
    energyBlast: (side, count) => setEnergy(side, side.energy - count),
    rest: (side, circle) {
      if (!(side.field[circle]?.rested ?? true)) toggleRest(side, circle);
    },
    retire: retire,
    unitToSoul: unitToSoul,
    handToSoul: handToSoul,
    bind: bindCard,
  );

  /// Every card ever dealt gets a number, so two copies of one card are
  /// separate pieces on the board.
  static int _nextInstanceId = 1;

  /// What a trigger gives the unit it is placed on.
  ///
  /// Ten thousand, not the five thousand the game started with: the V-series
  /// rules revision doubled it, and every format the app supports -- Standard,
  /// V Premium and Premium -- is played under those rules, whatever an old
  /// card's own printed text says.
  static const int triggerPower = 10000;

  /// What an over trigger gives, which is its own number and always was.
  static const int overTriggerPower = 100000;

  // ---------------------------------------------------------------- setting up

  /// Builds a game from two decks in the library.
  ///
  /// [yourDeck] and [opponentDeck] may be the same deck: a mirror match is the
  /// usual way to find out whether a deck simply works.
  static PlaytestEngine start({
    required DeckStore store,
    required Deck yourDeck,
    required Deck opponentDeck,
    TurnOrder turnOrder = TurnOrder.playerOneFirst,
    Random? random,
  }) {
    final rng = random ?? Random();
    // Both hands are yours, so the sides are told apart by number the way two
    // players across a table would be.
    final state = PlaytestState(
      you: PlaytestSide(name: 'Player 1'),
      opponent: PlaytestSide(name: 'Player 2'),
    );
    final engine = PlaytestEngine(state, random: rng);

    engine._deal(state.you, store.viewOf(yourDeck).items);
    engine._deal(state.opponent, store.viewOf(opponentDeck).items);
    engine._openingDeal(turnOrder);
    return engine;
  }

  /// Builds a game from decks that are not in this device's library.
  ///
  /// A game played across two devices has one deck from each, and the other
  /// player's arrives over the wire as cards rather than as a deck anybody
  /// here owns. It is dealt like any other: a deck is a list of cards and
  /// quantities however it got here.
  static PlaytestEngine startFromItems({
    required List<DeckItem> yourItems,
    required List<DeckItem> opponentItems,
    required String yourName,
    required String opponentName,
    TurnOrder turnOrder = TurnOrder.playerOneFirst,
    Random? random,
  }) {
    final rng = random ?? Random();
    final state = PlaytestState(
      you: PlaytestSide(name: yourName),
      opponent: PlaytestSide(name: opponentName),
    );
    final engine = PlaytestEngine(state, random: rng);
    engine._deal(state.you, yourItems);
    engine._deal(state.opponent, opponentItems);
    engine._openingDeal(turnOrder);
    return engine;
  }

  /// Everything both kinds of game do once the decks are dealt: who goes
  /// first, the opening vanguards, and five cards each.
  void _openingDeal(TurnOrder turnOrder) {
    // Who goes first, which the crest's energy rule cares about: the player
    // going second is paid three to make up for it.
    final youFirst = switch (turnOrder) {
      TurnOrder.playerOneFirst => true,
      TurnOrder.playerTwoFirst => false,
      TurnOrder.random => _random.nextBool(),
    };
    state.you.goesFirst = youFirst;
    state.opponent.goesFirst = !youFirst;

    // The first vanguard is the ride deck's grade 0, and it starts on the
    // field rather than in the ride deck.
    _standUpFirstVanguard(state.you);
    _standUpFirstVanguard(state.opponent);

    for (var i = 0; i < 5; i += 1) {
      _draw(state.you);
      _draw(state.opponent);
    }

    state.note(
      '${state.active.name} goes first, so they charge no energy on turn one. '
      '${state.inactive.name} is paid three energy for going second.',
    );
    state.note('Game on. Choose which cards to put back.');
  }

  void _deal(PlaytestSide side, List<DeckItem> items) {
    for (final item in items) {
      for (var i = 0; i < item.entry.quantity; i += 1) {
        final card = GameCard(_nextInstanceId++, item.card);
        switch (item.entry.zoneId) {
          case zoneRide:
            side.rideDeck.add(card);
          case zoneG:
            // The G zone sits beside the board rather than in the deck: it is
            // strided from, never drawn, and shuffling it in would corrupt
            // every draw.
            side.gZone.add(card);
          default:
            side.deck.add(card);
        }
      }
    }
    side.deck.shuffle(_random);
    side.rideDeck.sort((a, b) => a.grade.compareTo(b.grade));
  }

  void _standUpFirstVanguard(PlaytestSide side) {
    final crestIndex = side.rideDeck.indexWhere(
      (c) => c.cardType == 'ride-deck-crest',
    );
    if (crestIndex >= 0) side.rideCrest = side.rideDeck.removeAt(crestIndex);

    final firstIndex = side.rideDeck.indexWhere((c) => c.grade == 0);
    if (firstIndex < 0) return;
    final first = side.rideDeck.removeAt(firstIndex);
    side.field[Circle.vanguard] = FieldUnit(first);
  }

  // ------------------------------------------------------------------ mulligan

  /// Puts [chosen] back, shuffles, and draws that many again.
  void mulligan(PlaytestSide side, List<GameCard> chosen) {
    for (final card in chosen) {
      side.hand.remove(card);
      side.deck.add(card);
    }
    side.deck.shuffle(_random);
    for (var i = 0; i < chosen.length; i += 1) {
      _draw(side);
    }
    if (chosen.isEmpty) {
      state.note('${side.name} kept the opening hand.', by: side);
    } else {
      state.note('${side.name} put ${chosen.length} back.', by: side);
    }
  }

  /// Called once you have taken your own mulligan, to begin turn one.
  void beginPlay() {
    state.phase = PlaytestPhase.stand;
    state.turn = 0;
    state.yourTurn = state.you.goesFirst;
    _beginTurn();
  }

  // --------------------------------------------------------------------- turns

  void _beginTurn() {
    state.turn += 1;
    state.ridden = false;
    final side = state.active;

    for (final unit in side.units) {
      unit.rested = false;
    }
    // A rested set order stands with the units: the stand phase stands
    // everything its player has rested.
    side.restedOrders.clear();
    state.phase = PlaytestPhase.draw;
    state.note('--- Turn ${state.turn}: ${side.name} ---', by: side);

    // Both players draw on every turn of their own, the first turn included.
    // There is no skipped draw for whoever goes first.
    _draw(side);
    if (_checkForEnd()) return;
    state.phase = PlaytestPhase.ride;
    _moment(MomentKind.phase, side, phase: PlaytestPhase.ride);

    // "[AUTO]:At the beginning of your ride phase, [Energy-Charge 3]." Only
    // once the crest is in the crest zone, which it is not on turn one --
    // it arrives during the ride, after this moment has passed. That is why
    // whoever goes first starts a turn behind on energy.
    if (side.crestInPlay) {
      _chargeEnergy(side, crestCharge(side));
    }
  }

  /// Puts a crest into the crest zone by hand.
  ///
  /// A Divinez deck brings its crest in its ride deck and the first ride puts
  /// it there on its own. Every other deck brings none -- a stride deck least
  /// of all -- so a playtest that wants one has to say which, and this is
  /// where it says it. What happens afterwards is the same either way: the
  /// crest charges on its own from the next ride phase, and pays the three
  /// its text owes whoever went second, since that is what the card says.
  void playCrest(PlaytestSide side, CardDefinition card) {
    _enterCrestZone(side, GameCard(_nextInstanceId++, card));
  }

  /// Puts a ticket into hand.
  ///
  /// A ticket is in nobody's deck: an ability makes one out of nothing --
  /// "put a Persona Shield ticket into your hand" -- so it comes from outside
  /// the game rather than off the top of something.
  void addToken(PlaytestSide side, CardDefinition card) {
    final ticket = GameCard(_nextInstanceId++, card);
    side.hand.add(ticket);
    state.note('${side.name} takes a ${ticket.name} into hand.', by: side);
  }

  /// Takes the crest back out of the crest zone.
  ///
  /// The energy it charged stays: it was spent or it was not, and taking the
  /// card away does not unspend it.
  void removeCrest(PlaytestSide side, GameCard crest) {
    if (!side.crestZone.remove(crest)) return;
    state.note(
      '${side.name} takes ${crest.name} out of the crest zone.',
      by: side,
    );
  }

  /// How much energy this side's crest charges each turn.
  ///
  /// Read off the crest where its text says, so a crest printing a different
  /// number is followed rather than overruled. Three is the Energy Generator's
  /// number and the default for a crest whose text the database never carried.
  int crestCharge(PlaytestSide side) =>
      side.crestZone.fold(0, (sum, crest) => sum + chargeOf(crest));

  /// What one crest charges every ride phase, off its own text.
  ///
  /// A crest whose text says nothing about energy charges none: a stride
  /// deck's crest is permission to stride, not an energy engine. The three is
  /// only for a crest with no text at all, which is the Energy Generator as
  /// the database once carried it -- blank, and charging three in every game
  /// that has ever been played with it.
  int chargeOf(GameCard crest) {
    final match = RegExp(
      r'Energy-Charge\s+(\d+)',
      caseSensitive: false,
    ).firstMatch(crest.effect);
    final printed = int.tryParse(match?.group(1) ?? '');
    if (printed != null) return printed;
    return crest.effect.trim().isEmpty ? 3 : 0;
  }

  /// Adds energy, up to the cap this player is playing under.
  void _chargeEnergy(PlaytestSide side, int amount) {
    if (amount <= 0) return;
    final before = side.energy;
    side.energy = (side.energy + amount).clamp(0, side.energyCap);
    final gained = side.energy - before;
    state.note(
      gained == amount
          ? '${side.name} energy-charges $amount (${side.energy}).'
          : '${side.name} energy-charges $gained to the cap of '
                '${side.energyCap}.',
      by: side,
    );
  }

  /// Sets how much energy this player may hold.
  ///
  /// Ten is what the Energy Generator says, and cards raise it -- a vanguard
  /// whose text puts the maximum up by five is playing to fifteen. Lowering
  /// the cap below the energy already held spills the difference, since the
  /// cap is a maximum rather than a promise.
  void setEnergyCap(PlaytestSide side, int cap) {
    final wanted = cap.clamp(1, 99);
    if (wanted == side.energyCap) return;
    side.energyCap = wanted;
    final spilled = side.energy > wanted;
    if (spilled) side.energy = wanted;
    state.note(
      '${side.name} may now hold $wanted energy'
      '${spilled ? ', so it is down to $wanted' : ''}.',
      by: side,
    );
  }

  /// Moves the game on to whatever comes after [state.phase].
  void advancePhase() {
    switch (state.phase) {
      case PlaytestPhase.ride:
        state.phase = PlaytestPhase.main;
        _moment(MomentKind.phase, state.active, phase: PlaytestPhase.main);
      case PlaytestPhase.main:
        state.phase = PlaytestPhase.battle;
        _moment(MomentKind.phase, state.active, phase: PlaytestPhase.battle);
      case PlaytestPhase.battle:
        state.phase = PlaytestPhase.end;
      case PlaytestPhase.end:
        endTurn();
      default:
        break;
    }
  }

  void endTurn() {
    final side = state.active;
    _moment(MomentKind.turnEnd, side);
    // A hollowed unit was borrowed for the turn, and the turn is over.
    for (final entry in side.occupied.toList()) {
      if (entry.value.hollowed) {
        state.note(
          '${side.name}: ${entry.value.card.name} was hollowed, '
          'and is retired.',
          by: side,
        );
        retire(side, entry.key);
      }
    }
    // A stride lasts one turn, so the G unit goes back before anything else.
    endStride(side);
    // Locked cards come back face up at the end of their owner's turn, which
    // is the turn after the one they were locked on: a lock costs the player
    // their use of that unit for exactly one turn of their own.
    unlockAll(side);
    for (final unit in side.units) {
      unit.clearTurnEffects();
    }
    for (final unit in state.inactive.units) {
      unit.clearTurnEffects();
    }
    state.attack = null;
    state.yourTurn = !state.yourTurn;
    _beginTurn();
  }

  bool _checkForEnd() {
    final winner = state.winner;
    if (winner == null) return false;
    state.phase = PlaytestPhase.over;
    state.note('${winner.name} wins.');
    return true;
  }

  // --------------------------------------------------------------------- cards

  GameCard? _draw(PlaytestSide side) {
    if (side.deck.isEmpty) return null;
    final card = side.deck.removeLast();
    side.hand.add(card);
    return card;
  }

  /// Draws for the player, as an ability that says to.
  void drawCard(PlaytestSide side) {
    final card = _draw(side);
    state.note(
      card == null
          ? '${side.name} has nothing left to draw.'
          : '${side.name} draws a card.',
      by: side,
    );
    _checkForEnd();
  }

  // ---------------------------------------------------------------------- ride

  /// Which ride deck card may be ridden right now.
  ///
  /// The ride deck is climbed a grade at a time, so this is the one card whose
  /// grade is exactly one above the vanguard's.
  GameCard? rideDeckOption(PlaytestSide side) {
    final current = side.vanguard?.card.grade ?? -1;
    for (final card in side.rideDeck) {
      if (card.grade == current + 1) return card;
    }
    return null;
  }

  /// Cards in hand that may be ridden: the same grade as the vanguard, or one
  /// above it.
  List<GameCard> handRideOptions(PlaytestSide side) {
    final current = side.vanguard?.card.grade ?? -1;
    return side.hand
        .where(
          (c) => c.isUnit && (c.grade == current || c.grade == current + 1),
        )
        .toList();
  }

  /// Whether the ride deck's next grade can actually be ridden.
  ///
  /// It costs a card out of hand, so an empty hand cannot pay for it however
  /// much the ride deck is holding.
  bool canRideFromDeck(PlaytestSide side) =>
      rideDeckOption(side) != null && side.hand.isNotEmpty;

  bool canRide(PlaytestSide side) =>
      !state.ridden &&
      state.phase == PlaytestPhase.ride &&
      (canRideFromDeck(side) || handRideOptions(side).isNotEmpty);

  /// The card the hand would rather lose to pay for a ride: the worst guard,
  /// and never the perfect guard.
  ///
  /// Only a suggestion. Which card to discard is a real decision, so the
  /// board asks; this is what it opens on.
  GameCard? rideCostSuggestion(PlaytestSide side) {
    final spare = side.hand.where((c) => !c.isSentinel).toList()
      ..sort((a, b) => a.shield.compareTo(b.shield));
    return spare.isNotEmpty ? spare.first : side.hand.firstOrNull;
  }

  /// Rides [card], from the ride deck or from hand. The unit it replaces goes
  /// to the soul, as a ridden-over vanguard always does.
  /// Rides [card], from the ride deck or out of hand.
  ///
  /// A ride out of the ride deck costs a card discarded from hand, which is
  /// what a ride deck is paid for with. [discard] names the card to pay with;
  /// left out, the hand's worst guard pays, and either way the log says which
  /// card it was. With nothing in hand the ride cannot be paid for and does
  /// not happen.
  ///
  /// Riding out of hand costs nothing but the card itself.
  void ride(
    PlaytestSide side,
    GameCard card, {
    required bool fromRideDeck,
    GameCard? discard,
  }) {
    var paid = '';
    if (fromRideDeck) {
      final cost = discard ?? rideCostSuggestion(side);
      if (cost == null || !side.hand.remove(cost)) return;
      side.drop.add(cost);
      paid = ', discarding ${cost.name}';
      side.rideDeck.remove(card);
      _moment(MomentKind.discarded, side, card: cost);
    } else {
      side.hand.remove(card);
    }
    final previous = side.vanguard;
    if (previous != null) {
      side.soul.add(previous.card);
      // A D-Legion is one vanguard of two cards, and both are ridden over.
      final mate = previous.legionMate;
      if (mate != null) side.soul.add(mate);
    }
    side.field[Circle.vanguard] = FieldUnit(card);
    state.ridden = true;
    if (previous != null) {
      _moment(MomentKind.rodeUpon, side, card: previous.card, other: card);
    }
    _moment(MomentKind.placed, side, card: card, circle: Circle.vanguard);
    state.note(
      '${side.name} rides ${card.name} '
      '(grade ${card.grade})${fromRideDeck ? ' from the ride deck' : ''}$paid.',
      by: side,
    );
    _placeCrest(side);
  }

  /// "[AUTO]Ride Deck:When you ride, put this card into the crest zone, and
  /// if you went second, [Energy-Charge 3]."
  ///
  /// The three paid here is what makes up for going second: the player who
  /// went first has already passed the beginning of their ride phase with no
  /// crest in play, so they charge nothing on turn one.
  void _placeCrest(PlaytestSide side) {
    final crest = side.rideCrest;
    if (crest == null) return;
    side.rideCrest = null;
    _enterCrestZone(side, crest);
  }

  /// Puts one crest into the crest zone, however it got there.
  ///
  /// Whatever is already in the zone stays: a deck can hold the Energy
  /// Generator and a stride deck's crest at the same time, and playing the
  /// second must not cost the first.
  void _enterCrestZone(PlaytestSide side, GameCard crest) {
    side.crestZone.add(crest);
    state.note(
      '${side.name} puts ${crest.name} into the crest zone.',
      by: side,
    );
    // "and if you went second, [Energy-Charge 3]" -- the crest's own clause,
    // paid by the crest arriving rather than by the turn.
    if (!side.goesFirst) {
      _chargeEnergy(side, chargeOf(crest));
    }
  }

  // ----------------------------------------------------------------- D-Legion

  static final _dLegionMate = RegExp(r'\[D-Legion\]\s*"([^"]+)"');

  /// The card a vanguard D-Legions with, as its own text names it:
  /// `[ACT](VC):[D-Legion]"Brawler, Big Bang Slash Dragon"`. Null for a card
  /// with no D-Legion.
  static String? dLegionMateOf(GameCard card) =>
      _dLegionMate.firstMatch(card.effect)?.group(1);

  /// Whether [side]'s vanguard can D-Legion now: it names a partner, it has
  /// not D-Legioned yet -- once per unit, so a later D-Legion unit ridden on
  /// top has its own go -- it is their main phase, and -- the ability's own condition -- the opponent's vanguard is
  /// grade 3 or greater. Whether the drop holds a cost to pay is asked
  /// separately, as the cards are chosen.
  bool canDLegion(PlaytestSide side) {
    final vanguard = side.vanguard;
    if (vanguard == null || vanguard.legionMate != null) return false;
    if (dLegionMateOf(vanguard.card) == null) return false;
    if (state.active != side || state.phase != PlaytestPhase.main) {
      return false;
    }
    final foe = side == state.you ? state.opponent : state.you;
    return (foe.vanguard?.card.grade ?? 0) >= 3;
  }

  /// Whether a card in the drop can be returned for D-Legion at all: any
  /// card but a heal or an over trigger.
  static bool dLegionCostCard(GameCard card) =>
      card.trigger != 'heal' && card.trigger != 'over';

  /// Whether [cards] pay for D-Legion: four cards out of [side]'s drop, no
  /// more than two of them trigger units, and none of those a heal or an
  /// over.
  bool isDLegionCost(PlaytestSide side, List<GameCard> cards) {
    if (cards.length != 4 || cards.toSet().length != 4) return false;
    if (!cards.every(side.drop.contains)) return false;
    if (!cards.every(dLegionCostCard)) return false;
    return cards.where((c) => c.trigger != null).length <= 2;
  }

  /// D-Legions [side]'s vanguard.
  ///
  /// "Choose up to two trigger units other than [Heal] and [Over], and cards
  /// other than trigger units for a total of four cards from drop, return
  /// them to the deck, search the deck for the specified card, D-Legion."
  /// The four go back first, so a returned card can be the one found. The
  /// partner joins the vanguard on its circle, and the deck is shuffled
  /// afterwards, as a search always leaves it.
  ///
  /// Returns the partner, or null where the D-Legion could not be made --
  /// including a deck with no copy of the partner left in it, which still
  /// costs nothing, since the cost is checked before anything moves.
  GameCard? dLegion(PlaytestSide side, List<GameCard> returned) {
    if (!canDLegion(side) || !isDLegionCost(side, returned)) return null;
    final vanguard = side.vanguard!;
    final name = dLegionMateOf(vanguard.card)!;
    bool isMate(GameCard c) => c.name == name;
    if (!side.deck.any(isMate) && !returned.any(isMate)) return null;

    for (final card in returned) {
      side.drop.remove(card);
      side.deck.add(card);
    }
    final mate = side.deck.lastWhere(isMate);
    side.deck.remove(mate);
    side.deck.shuffle(_random);
    vanguard.legionMate = mate;
    // The partner is placed on (VC), though not ridden (FAQ).
    _moment(MomentKind.placed, side, card: mate, circle: Circle.vanguard);
    state.note(
      '${side.name} returns four cards from the drop and D-Legions '
      '${vanguard.card.name} with ${mate.name}.',
      by: side,
    );
    return mate;
  }

  // -------------------------------------------------------------------- stride

  /// Whether this side could stride right now.
  ///
  /// Stride is a Premium-era move: with a grade 3 vanguard you put a G unit on
  /// top of it for the turn, paying by discarding cards worth grade 3 or more
  /// between them.
  /// Whether a stride is legal right now.
  ///
  /// Striding again on top of a stride is legal and happens: the G unit
  /// standing there goes back to the G zone face up and the new one takes its
  /// place over the same heart. So being mid-stride is not a reason to
  /// refuse -- the grade of the unit underneath is what matters, and that is
  /// the heart while a stride is up.
  bool canStride(PlaytestSide side) =>
      side.gZone.isNotEmpty &&
      ((side.heart ?? side.vanguard)?.card.grade ?? 0) >= 3 &&
      strideCostAvailable(side);

  /// Whether the hand holds enough grades to pay for a stride.
  bool strideCostAvailable(PlaytestSide side) =>
      side.hand.fold(0, (sum, card) => sum + card.grade) >= 3;

  /// Whether [cost] is a legal stride cost: grade 3 or more between them.
  bool isStrideCost(List<GameCard> cost) =>
      cost.fold(0, (sum, card) => sum + card.grade) >= 3;

  /// Strides [card] over the vanguard, discarding [cost] to pay for it.
  ///
  /// The unit underneath stays put as the heart and comes back when the turn
  /// ends -- a stride is for one turn only.
  void stride(PlaytestSide side, GameCard card, List<GameCard> cost) {
    // Mid-stride the heart is the real vanguard; the unit on the circle is
    // the G unit already standing there, which this stride replaces.
    final heart = side.heart ?? side.vanguard;
    if (heart == null || !isStrideCost(cost)) return;
    if (!side.gZone.contains(card)) return;

    for (final paid in cost) {
      side.hand.remove(paid);
      side.drop.add(paid);
    }

    // A G unit that was already strided goes back where it came from, face
    // up: that is where the face-up G zone a Generation Break counts comes
    // from in the first place.
    final standing = side.field[Circle.vanguard];
    if (side.isStriding && standing != null) {
      side.gZone.add(standing.card);
      side.faceUpG.add(standing.card.instanceId);
    }

    side.gZone.remove(card);
    side.faceUpG.remove(card.instanceId);
    side.heart = heart;
    side.field[Circle.vanguard] = FieldUnit(card);
    _moment(MomentKind.placed, side, card: card, circle: Circle.vanguard);
    state.note(
      '${side.name} strides ${card.name} over ${heart.card.name}, '
      'discarding ${cost.length} to pay for it.',
      by: side,
    );
  }

  /// Turns a G zone card face up, for the abilities that ask for one, and
  /// face down again for the ones that put it back.
  void flipG(PlaytestSide side, GameCard card, {required bool faceUp}) {
    if (!side.gZone.contains(card)) return;
    final changed = faceUp
        ? side.faceUpG.add(card.instanceId)
        : side.faceUpG.remove(card.instanceId);
    if (!changed) return;
    state.note(
      '${side.name} turns ${card.name} '
      '${faceUp ? 'face up' : 'face down'} in the G zone '
      '(${side.generationBreak} face up).',
      by: side,
    );
  }

  /// Ends a stride, putting the G unit back and the heart back on top.
  void endStride(PlaytestSide side) {
    final heart = side.heart;
    if (heart == null) return;
    final strider = side.field[Circle.vanguard];
    if (strider != null) {
      // Back to the G zone face up, which is what makes a Generation Break
      // turn on after the first stride.
      side.gZone.add(strider.card);
      side.faceUpG.add(strider.card.instanceId);
    }
    side.field[Circle.vanguard] = heart;
    side.heart = null;
    state.note('${side.name}\'s stride ends.', by: side);
  }

  // ----------------------------------------------------------------- the zones

  /// Turns face-up damage face down to pay a counter-blast.
  void counterBlast(PlaytestSide side, int count) {
    var paid = 0;
    for (final card in side.damage) {
      if (paid >= count) break;
      if (side.spentDamage.add(card.instanceId)) paid += 1;
    }
    if (paid > 0) {
      state.note('${side.name} counter-blasts $paid.', by: side);
    }
  }

  /// Turns spent damage back face up.
  void counterCharge(PlaytestSide side, int count) {
    var charged = 0;
    for (final card in side.damage.reversed) {
      if (charged >= count) break;
      if (side.spentDamage.remove(card.instanceId)) charged += 1;
    }
    if (charged > 0) {
      state.note('${side.name} counter-charges $charged.', by: side);
    }
  }

  /// Moves a card out of the soul and into the drop, for a soul-blast.
  void soulBlast(PlaytestSide side, GameCard card) {
    if (!side.soul.remove(card)) return;
    side.drop.add(card);
    state.note('${side.name} soul-blasts ${card.name}.', by: side);
  }

  /// Puts the top of the deck into the soul, for a soul-charge.
  void soulCharge(PlaytestSide side, int count) {
    for (var i = 0; i < count; i += 1) {
      if (side.deck.isEmpty) break;
      side.soul.add(side.deck.removeLast());
    }
    state.note('${side.name} soul-charges $count.', by: side);
    _checkForEnd();
  }

  /// Takes a named card out of the deck, for an ability that searches.
  ///
  /// The deck is shuffled afterwards, as searching it always requires.
  void searchDeck(PlaytestSide side, GameCard card, {bool toHand = true}) {
    if (!side.deck.remove(card)) return;
    (toHand ? side.hand : side.drop).add(card);
    side.deck.shuffle(_random);
    state.note(
      '${side.name} searches out ${card.name} '
      '${toHand ? 'to hand' : 'to the drop zone'}.',
      by: side,
    );
  }

  void shuffleDeck(PlaytestSide side) {
    side.deck.shuffle(_random);
    state.note('${side.name} shuffles.', by: side);
  }

  /// The top [count] cards of the deck, the top one first.
  ///
  /// Looking is not taking: the cards stay where they are and in the order
  /// they are in, which is what "look at the top five cards" means before you
  /// have chosen anything out of them.
  List<GameCard> topOfDeck(PlaytestSide side, int count) =>
      side.deck.reversed.take(count).toList();

  /// Takes one of the cards you are looking at, and puts it where the card
  /// that let you look says it goes.
  ///
  /// Deliberately without a shuffle. Some of these abilities shuffle
  /// afterwards and some put the rest on the bottom in order, so the shuffle
  /// is its own decision rather than something that happens to you.
  void takeFromTop(PlaytestSide side, GameCard card, DeckPick to) {
    if (!side.deck.remove(card)) return;
    switch (to) {
      case DeckPick.hand:
        side.hand.add(card);
      case DeckPick.drop:
        side.drop.add(card);
      case DeckPick.soul:
        side.soul.add(card);
      case DeckPick.bottom:
        side.deck.insert(0, card);
    }
    state.note(
      '${side.name} takes ${card.name} off the top of the deck '
      '${switch (to) {
        DeckPick.hand => 'into hand',
        DeckPick.drop => 'into the drop zone',
        DeckPick.soul => 'into the soul',
        DeckPick.bottom => 'and puts it on the bottom',
      }}.',
      by: side,
    );
  }

  /// Returns a card from the drop zone to the hand.
  void returnFromDrop(PlaytestSide side, GameCard card) {
    if (!side.drop.remove(card)) return;
    side.hand.add(card);
    state.note('${side.name} takes ${card.name} back from the drop.', by: side);
  }

  /// Puts a card on the bottom of the deck, from wherever it is now.
  ///
  /// Costs ask for this from the hand most often -- "put a card from your
  /// hand on the bottom of your deck" -- but the drop zone and the soul are
  /// asked for it too, so the card comes out of whichever holds it.
  void bottomDeck(PlaytestSide side, GameCard card) {
    final from = _takeFrom(side, card);
    if (from == null) return;
    side.deck.insert(0, card);
    state.note(
      '${side.name} puts ${card.name} under the deck'
      '${from == 'hand' ? '' : ' from the $from'}.',
      by: side,
    );
  }

  /// Puts a unit on the field on the bottom of the deck.
  ///
  /// The other half of the same cost: plenty of cards pay by putting a
  /// rear-guard, or themselves, back into the deck rather than retiring it,
  /// which is a different place for it to end up and worth keeping straight.
  void bottomDeckUnit(PlaytestSide side, Circle circle) {
    final unit = side.field.remove(circle);
    if (unit == null) return;
    side.deck.insert(0, unit.card);
    state.note('${side.name} puts ${unit.card.name} under the deck.', by: side);
  }

  /// Puts a rear-guard into the soul, which a good many of them pay to do.
  ///
  /// The vanguard cannot go: it is the unit the soul sits under, and a game
  /// with nothing on the vanguard circle is not a game. Everything else about
  /// this is the same as retiring, except where the card ends up -- and where
  /// it ends up is the point, since a soul-blast can spend it later.
  void unitToSoul(PlaytestSide side, Circle circle) {
    if (circle == Circle.vanguard) return;
    final unit = side.field.remove(circle);
    if (unit == null) return;
    side.soul.add(unit.card);
    state.note('${side.name} puts ${unit.card.name} into the soul.', by: side);
  }

  // ---------------------------------------------------------------------- call

  /// Whether [card] may be called to [circle].
  ///
  /// A unit cannot be called above the vanguard's grade, which is what stops a
  /// grade 3 hitting the field on turn one.
  bool canCall(PlaytestSide side, GameCard card, Circle circle) {
    if (circle == Circle.vanguard || !card.isUnit) return false;
    // A locked card holds its circle: it is face down, not a unit that can be
    // retired to make room.
    if (side.field[circle]?.locked ?? false) return false;
    // A G unit is strided, never called: it lives in the G zone and only ever
    // reaches the field on top of the vanguard.
    if (card.cardType == 'g-unit') return false;
    final vanguardGrade = side.vanguard?.card.grade ?? 0;
    return card.grade <= vanguardGrade;
  }

  /// Calls [card] to [circle], from wherever it currently is.
  ///
  /// Most calls come out of hand, but plenty of abilities call from the deck,
  /// the drop zone or the soul, so the card is taken from whichever zone
  /// holds it rather than from hand alone. A call out of the deck shuffles
  /// it afterwards, the way looking through it always does.
  ///
  /// A unit already on the circle is retired to make room.
  void call(PlaytestSide side, GameCard card, Circle circle) {
    // Checked before the card is taken out of wherever it is: a call that
    // cannot happen must not cost the card it was going to be made with.
    final existing = side.field[circle];
    if (existing != null && existing.locked) return;

    final from = _takeFrom(side, card, deck: true);
    if (from == null) return;

    if (existing != null) {
      side.drop.add(existing.card);
      state.note(
        '${side.name} moves ${existing.card.name} to the drop zone.',
        by: side,
      );
    }
    side.field[circle] = FieldUnit(card);
    _moment(MomentKind.placed, side, card: card, circle: circle);
    state.note(
      '${side.name} calls ${card.name} to ${circle.label}'
      '${from == 'hand' ? '' : ' from the $from'}.',
      by: side,
    );
    if (from == 'deck') side.deck.shuffle(_random);
  }

  /// Takes [card] out of the zone holding it, naming that zone. Null when the
  /// card is in none of them.
  ///
  /// The deck is only searched where the caller says so: a call may come out
  /// of it, but a card being put under the deck never comes from the deck.
  String? _takeFrom(PlaytestSide side, GameCard card, {bool deck = false}) {
    if (side.hand.remove(card)) return 'hand';
    if (deck && side.deck.remove(card)) return 'deck';
    if (side.drop.remove(card)) return 'drop zone';
    if (side.soul.remove(card)) return 'soul';
    if (side.bind.remove(card)) return 'bind zone';
    return null;
  }

  /// The circle a rear-guard may move to: the other row of its own column.
  ///
  /// Only the left and right columns can do this. The middle column's front
  /// circle is the vanguard's, and nothing moves onto that, so a unit in the
  /// back centre has nowhere to go.
  Circle? moveTargetOf(Circle circle) => switch (circle) {
    Circle.frontLeft => Circle.backLeft,
    Circle.backLeft => Circle.frontLeft,
    Circle.frontRight => Circle.backRight,
    Circle.backRight => Circle.frontRight,
    _ => null,
  };

  /// Whether the unit on [circle] can move right now.
  ///
  /// Moving is a main phase action, so it cannot be used to shuffle the board
  /// around mid-battle after seeing what an attack ran into.
  bool canMove(PlaytestSide side, Circle circle) {
    if (state.phase != PlaytestPhase.main) return false;
    final unit = side.field[circle];
    if (unit == null || unit.locked) return false;
    final to = moveTargetOf(circle);
    if (to == null) return false;
    // Nor can it swap with a locked card, which does not move either.
    return !(side.field[to]?.locked ?? false);
  }

  /// Moves a rear-guard between the rows of its column, swapping with
  /// whatever is already there.
  ///
  /// The units keep everything about themselves -- a rested unit stays
  /// rested, and the power an ability gave it travels with it. Only where
  /// they stand changes, which is the point: a booster moves up to attack, or
  /// an attacker drops back to boost.
  void moveUnit(PlaytestSide side, Circle from) {
    if (!canMove(side, from)) return;
    final to = moveTargetOf(from);
    if (to == null) return;
    _exchange(side, from, to);
  }

  /// Whether the unit on [from] can change places with [to].
  ///
  /// The wider version of [canMove]: a card that says to exchange the
  /// positions of two of your rear-guards is not limited to one column, and
  /// most often reads front row for back row across the board. So any two
  /// rear-guard circles will do, and unlike the column move this is not a
  /// main phase action -- an ability fires when it fires.
  ///
  /// The vanguard's circle is not one of them: nothing moves onto it or off
  /// it. Neither is a circle taking part in the attack on the table, since
  /// the attack remembers where its units are standing and moving one out
  /// from under it would settle the battle against whoever arrived.
  bool canSwap(PlaytestSide side, Circle from, Circle to) {
    if (from == to || !from.isRearGuard || !to.isRearGuard) return false;
    final moving = side.field[from];
    if (moving == null || moving.locked) return false;
    if ((side.field[to]?.locked ?? false)) return false;
    final attack = state.attack;
    if (attack != null && side == state.active) {
      if (from == attack.attackerCircle || to == attack.attackerCircle) {
        return false;
      }
      final boosting = attack.attackerCircle.boostedBy;
      if (attack.booster != null && (from == boosting || to == boosting)) {
        return false;
      }
    }
    if (attack != null && side == state.inactive) {
      if (from == attack.targetCircle || to == attack.targetCircle) {
        return false;
      }
    }
    return true;
  }

  /// Exchanges two rear-guards, for the ability that says to.
  ///
  /// Where the circle named is empty this is a move rather than a swap, which
  /// is the same thing with one unit in it.
  void swapUnits(PlaytestSide side, Circle from, Circle to) {
    if (!canSwap(side, from, to)) return;
    _exchange(side, from, to);
  }

  /// Puts what is on [from] onto [to] and what is on [to] onto [from].
  void _exchange(PlaytestSide side, Circle from, Circle to) {
    final moving = side.field[from];
    if (moving == null) return;
    final displaced = side.field[to];

    side.field[to] = moving;
    if (displaced == null) {
      side.field.remove(from);
      state.note(
        '${side.name} moves ${moving.card.name} to ${to.label}.',
        by: side,
      );
    } else {
      side.field[from] = displaced;
      state.note(
        '${side.name} swaps ${moving.card.name} and '
        '${displaced.card.name} between ${from.label} and ${to.label}.',
        by: side,
      );
    }
  }

  /// Locks a card: turns it face down on its circle.
  ///
  /// A locked card is not a unit. It cannot attack, boost, be attacked or be
  /// chosen for anything, and nothing can be called over it -- it simply
  /// holds the circle shut, which is the whole point of locking one.
  ///
  /// The vanguard is never locked, so only rear-guards are offered it.
  void lock(PlaytestSide side, Circle circle) {
    if (circle == Circle.vanguard) return;
    final unit = side.field[circle];
    if (unit == null || unit.locked) return;
    unit.locked = true;
    state.note('${side.name} locks ${unit.card.name}.', by: side);
  }

  /// Turns a locked card face up again, for the effect that unlocks early.
  ///
  /// The rule unlocks it on its own at the end of its owner's turn; this is
  /// for the cards that say otherwise.
  void unlock(PlaytestSide side, Circle circle) {
    final unit = side.field[circle];
    if (unit == null || !unit.locked) return;
    unit.locked = false;
    state.note('${side.name} unlocks ${unit.card.name}.', by: side);
  }

  /// Unlocks everything this side has face down.
  ///
  /// The end of its owner's turn does this by the rules; an ability that
  /// unlocks the board calls it directly.
  void unlockAll(PlaytestSide side) {
    for (final entry in side.occupied.toList()) {
      if (entry.value.locked) unlock(side, entry.key);
    }
  }

  /// Sends a unit on the field to the drop zone, as a retire cost or an
  /// opponent's ability says to.
  void retire(PlaytestSide side, Circle circle) {
    final unit = side.field.remove(circle);
    if (unit == null) return;
    side.drop.add(unit.card);
    _moment(MomentKind.retired, side, card: unit.card, circle: circle);
    state.note('${side.name} retires ${unit.card.name}.', by: side);
  }

  /// Plays a set order, which stays on the table rather than being spent.
  void playSetOrder(PlaytestSide side, GameCard card) {
    if (!side.hand.remove(card)) return;
    side.orderZone.add(card);
    _moment(MomentKind.orderPlayed, side, card: card);
    _moment(MomentKind.orderZone, side, card: card);
    state.note('${side.name} sets ${card.name} in the order zone.', by: side);
  }

  /// Calls a token unit to one of [side]'s rear-guard circles, as the
  /// ability that makes one says: "call up to four Plant tokens to (RC)".
  /// Whatever stood there goes to the drop zone, as with any call -- and a
  /// token that was there simply stops existing. Null for the vanguard
  /// circle, or a locked card's.
  GameCard? callToken(PlaytestSide side, Circle circle, CardDefinition token) {
    if (!circle.isRearGuard) return null;
    final existing = side.field[circle];
    if (existing != null && existing.locked) return null;
    final card = GameCard(_nextInstanceId++, token);
    if (existing != null) {
      side.field.remove(circle);
      if (!existing.card.isUnitToken) side.drop.add(existing.card);
      state.note(
        '${side.name} moves ${existing.card.name} '
        '${existing.card.isUnitToken ? 'off the field' : 'to the drop zone'}.',
        by: side,
      );
    }
    side.field[circle] = FieldUnit(card);
    _moment(MomentKind.placed, side, card: card, circle: circle);
    state.note(
      '${side.name} calls a ${card.name} token to ${circle.label}.',
      by: side,
    );
    return card;
  }

  /// Takes away every token unit that has left the field.
  ///
  /// A token is only ever a unit on a circle: retired, put into the soul,
  /// returned to hand or under the deck, it stops existing rather than going
  /// there. Rather than teach each of the many ways a unit leaves about
  /// tokens, the board is swept after every change.
  void clearLeftTokens() {
    for (final side in [state.you, state.opponent]) {
      for (final zone in [
        side.drop,
        side.soul,
        side.hand,
        side.deck,
        side.damage,
        side.bind,
        side.removed,
        side.autoMod,
        side.gZone,
        side.orderZone,
      ]) {
        zone.removeWhere((card) => card.isUnitToken);
      }
    }
  }

  /// Puts a token into the order zone, as the ability that makes one says:
  /// "put a SYSTEM CODE: X-ceed token into your order zone". It is in no
  /// deck, so it comes from outside the game.
  GameCard placeOrderToken(PlaytestSide side, CardDefinition token) {
    final card = GameCard(_nextInstanceId++, token);
    side.orderZone.add(card);
    _moment(MomentKind.orderZone, side, card: card);
    state.note(
      '${side.name} puts a ${card.name} token into the order zone.',
      by: side,
    );
    return card;
  }

  /// Puts a marker on one of [side]'s rear-guard circles, as the ability
  /// that makes one says. Null where [circle] is the vanguard circle, which
  /// the markers in the game are never put on.
  GameCard? placeMarker(
    PlaytestSide side,
    Circle circle,
    CardDefinition marker,
  ) {
    if (!circle.isRearGuard) return null;
    final card = GameCard(_nextInstanceId++, marker);
    side.markers.putIfAbsent(circle, () => []).add(card);
    state.note(
      '${side.name} puts a ${card.name} marker on ${circle.label}.',
      by: side,
    );
    return card;
  }

  /// Puts [card] face up as [side]'s AutoMOD gauge, from wherever it is:
  /// the drop, most often, or the deck when an ability looks at the top of
  /// it. False when the card is in none of the places a gauge is taken from.
  bool toAutoMod(PlaytestSide side, GameCard card) {
    final from = [
      (side.drop, 'the drop zone'),
      (side.deck, 'the deck'),
      (side.hand, 'hand'),
      (side.soul, 'the soul'),
      (side.damage, 'the damage zone'),
      (side.bind, 'the bind zone'),
    ].where((zone) => zone.$1.contains(card)).firstOrNull;
    if (from == null) return false;
    from.$1.remove(card);
    side.autoMod.add(card);
    state.note(
      '${side.name} puts ${card.name} from ${from.$2} face up as an AutoMOD '
      'gauge (${side.autoMod.length}).',
      by: side,
    );
    return true;
  }

  /// Takes a card out of [side]'s AutoMOD gauge, to [to].
  void fromAutoMod(
    PlaytestSide side,
    GameCard card, {
    OrderExit to = OrderExit.hand,
  }) {
    if (!side.autoMod.remove(card)) return;
    switch (to) {
      case OrderExit.drop:
        side.drop.add(card);
      case OrderExit.soul:
        side.soul.add(card);
      case OrderExit.hand:
        side.hand.add(card);
      case OrderExit.removed:
        side.removed.add(card);
    }
    state.note(
      '${side.name} takes ${card.name} out of the AutoMOD gauge '
      '${switch (to) {
        OrderExit.drop => 'to the drop zone',
        OrderExit.soul => 'into the soul',
        OrderExit.hand => 'into hand',
        OrderExit.removed => 'and out of the game',
      }}.',
      by: side,
    );
  }

  /// Takes a marker off a circle. It stops existing, as a token does.
  void removeMarker(PlaytestSide side, Circle circle, GameCard marker) {
    final on = side.markers[circle];
    if (on == null || !on.remove(marker)) return;
    if (on.isEmpty) side.markers.remove(circle);
    state.note(
      '${side.name} takes the ${marker.name} marker off ${circle.label}.',
      by: side,
    );
  }

  /// Takes a set order off the table, wherever its text says it goes.
  ///
  /// A token goes nowhere: a token that leaves the order zone stops
  /// existing, whatever [to] says.
  void removeOrder(
    PlaytestSide side,
    GameCard card, {
    OrderExit to = OrderExit.drop,
  }) {
    if (!side.orderZone.remove(card)) return;
    // Wherever it goes, it arrives standing.
    side.restedOrders.remove(card.instanceId);
    if (isTokenCard(card.card)) {
      state.note(
        '${side.name}\u2019s ${card.name} token leaves the order zone, '
        'and is gone.',
        by: side,
      );
      return;
    }
    switch (to) {
      case OrderExit.drop:
        side.drop.add(card);
      case OrderExit.soul:
        side.soul.add(card);
      case OrderExit.hand:
        side.hand.add(card);
      case OrderExit.removed:
        side.removed.add(card);
    }
    state.note(
      '${side.name} takes ${card.name} out of the order zone '
      '${switch (to) {
        OrderExit.drop => 'to the drop zone',
        OrderExit.soul => 'into the soul',
        OrderExit.hand => 'back to hand',
        OrderExit.removed => 'and out of the game',
      }}.',
      by: side,
    );
  }

  /// Rests a set order in the order zone, or stands it again, as one that
  /// rests for its cost says to.
  void toggleOrderRest(PlaytestSide side, GameCard card) {
    if (!side.orderZone.contains(card)) return;
    final id = card.instanceId;
    final rested = side.restedOrders.add(id);
    if (!rested) side.restedOrders.remove(id);
    state.note(
      '${side.name} ${rested ? 'rests' : 'stands'} ${card.name}.',
      by: side,
    );
  }

  /// Plays an order: it does its work as text and goes straight to the drop.
  void playOrder(PlaytestSide side, GameCard card) {
    side.hand.remove(card);
    side.drop.add(card);
    _moment(MomentKind.orderPlayed, side, card: card);
    state.note('${side.name} plays ${card.name}.', by: side);
  }

  /// Plays a blitz order out of hand in the middle of a battle.
  ///
  /// The one kind of card that can be played then, and the reason a defender
  /// with no guardians is not out of answers: either player may play one
  /// during a battle phase. What it does is the card's own business, so the
  /// shield it hands over is given here rather than read off it.
  void playBlitz(PlaytestSide side, GameCard card, {int shield = 0}) {
    if (!side.hand.remove(card)) return;
    side.drop.add(card);
    _moment(MomentKind.orderPlayed, side, card: card);
    state.note('${side.name} plays ${card.name} as a blitz order.', by: side);
    if (shield > 0) addShield(side, shield);
  }

  /// Adds shield to the battle on the table, from something that is not a
  /// guardian.
  ///
  /// Shield and power come to the same thing while an attack is being
  /// settled -- both are subtracted from what the attacker needs -- so this
  /// is also where "the unit being attacked gets [Power]+10000" lands. It is
  /// bought for one battle and goes when the battle does.
  void addShield(PlaytestSide side, int amount) {
    final pending = state.attack;
    if (pending == null || amount == 0) return;
    pending.shieldBonus += amount;
    state.note(
      '${side.name} adds $amount shield to the battle '
      '(${pending.attackPower} against ${pending.defence}).',
      by: side,
    );
  }

  /// Uses a card's ability from the drop zone, which removes it from the game.
  ///
  /// Two kinds of card do this and both end the same way. An order can be
  /// played a second time out of the drop; a unit can carry an "[ACT](Drop)"
  /// or "[AUTO](Drop)" ability whose cost is "[remove this card]". Either
  /// way the card does not go back to the drop it came from, so it can never
  /// be used a third time.
  void activateFromDrop(PlaytestSide side, GameCard card) {
    if (!side.drop.remove(card)) return;
    side.removed.add(card);
    state.note(
      '${side.name} ${card.isOrder ? 'plays' : 'activates'} ${card.name} '
      'from the drop zone, and it is removed from the game.',
      by: side,
    );
  }

  /// Removes a card in the drop from the game without using it.
  ///
  /// The costs that ask for this name other cards -- "remove two cards with
  /// the same card name as this card from drop" -- so paying one means taking
  /// cards out of the drop that are not the card being played.
  void removeFromDrop(PlaytestSide side, GameCard card) {
    if (!side.drop.remove(card)) return;
    side.removed.add(card);
    state.note('${side.name} removes ${card.name} from the game.', by: side);
  }

  /// Binds a card out of the soul or the drop zone, as an ability says to.
  void bindCard(PlaytestSide side, GameCard card) {
    final String from;
    if (side.soul.remove(card)) {
      from = 'soul';
    } else if (side.drop.remove(card)) {
      from = 'drop zone';
    } else {
      return;
    }
    side.bind.add(card);
    state.note('${side.name} binds ${card.name} from the $from.', by: side);
  }

  /// Takes a card out of the bind zone, wherever the ability says it goes.
  void unbindCard(
    PlaytestSide side,
    GameCard card, {
    OrderExit to = OrderExit.drop,
  }) {
    if (!side.bind.remove(card)) return;
    switch (to) {
      case OrderExit.drop:
        side.drop.add(card);
      case OrderExit.soul:
        side.soul.add(card);
      case OrderExit.hand:
        side.hand.add(card);
      case OrderExit.removed:
        side.removed.add(card);
    }
    state.note(
      '${side.name} takes ${card.name} out of the bind zone '
      '${switch (to) {
        OrderExit.drop => 'to the drop zone',
        OrderExit.soul => 'into the soul',
        OrderExit.hand => 'to hand',
        OrderExit.removed => 'and out of the game',
      }}.',
      by: side,
    );
  }

  /// Puts [side]'s hand in order: by grade, then by name, with the order the
  /// cards were drawn in breaking ties, so sorting twice changes nothing.
  void sortHand(PlaytestSide side) {
    side.hand.sort(
      (a, b) => a.grade != b.grade
          ? a.grade.compareTo(b.grade)
          : a.name != b.name
          ? a.name.compareTo(b.name)
          : a.instanceId.compareTo(b.instanceId),
    );
  }

  /// Puts a card from hand into the soul.
  ///
  /// Asked for both ways round: as a cost -- "put a card from your hand into
  /// your soul" -- and as what an ability does, so it is an action of its own
  /// rather than a discard that lands somewhere else.
  void handToSoul(PlaytestSide side, GameCard card) {
    if (!side.hand.remove(card)) return;
    side.soul.add(card);
    state.note('${side.name} puts ${card.name} into the soul.', by: side);
  }

  /// Discards from hand, for a cost the card's text asks for.
  void discard(PlaytestSide side, GameCard card) {
    side.hand.remove(card);
    side.drop.add(card);
    _moment(MomentKind.discarded, side, card: card);
    state.note('${side.name} discards ${card.name}.', by: side);
  }

  // -------------------------------------------------------------------- attack

  /// The units that could attack right now: standing, and in the front row.
  /// The back row boosts rather than attacks.
  /// Whether this side may attack at all this turn.
  ///
  /// Whoever goes first does not attack on their first turn: they are a turn
  /// ahead on the board and would be swinging into a vanguard that has had no
  /// turn to answer with. It is the oldest balancing rule in the game.
  bool canAttack(PlaytestSide side) => !(state.turn == 1 && side.goesFirst);

  List<Circle> attackers(PlaytestSide side) => [
    if (canAttack(side))
      for (final entry in side.field.entries)
        if (entry.key.isFrontRow && !entry.value.rested && entry.value.isActive)
          entry.key,
  ];

  /// What an attack may be aimed at: the vanguard, or a rear-guard standing in
  /// the front row. A unit in the back row cannot be reached.
  List<Circle> targets(PlaytestSide side) => [
    for (final entry in side.field.entries)
      if (entry.key.isFrontRow && entry.value.isActive) entry.key,
  ];

  /// Declares an attack, resting the attacker and any booster behind it.
  PendingAttack declareAttack({
    required Circle from,
    required Circle to,
    bool boost = false,
  }) {
    final side = state.active;
    final foe = state.inactive;
    final attacker = side.field[from]!;
    final target = foe.field[to]!;

    FieldUnit? booster;
    final boosterCircle = from.boostedBy;
    if (boost && boosterCircle != null) {
      final candidate = side.field[boosterCircle];
      // Grade decides this: only a grade 0 or 1 has [Boost] printed on it,
      // unless an ability has handed this one the keyword for the turn.
      if (candidate != null && !candidate.rested && candidate.canBoost) {
        booster = candidate;
        candidate.rested = true;
      }
    }
    attacker.rested = true;

    final pending = PendingAttack(
      attacker: attacker,
      attackerCircle: from,
      target: target,
      targetCircle: to,
      booster: booster,
      attackerSide: side,
      targetSide: foe,
    );
    state.attack = pending;
    // A new battle, so the last one's checks come off the trigger zone.
    state.triggerZone.clear();
    _moment(
      MomentKind.attacks,
      side,
      card: attacker.card,
      circle: from,
      vsVanguard: to == Circle.vanguard,
    );
    if (booster != null) {
      _moment(
        MomentKind.boosts,
        side,
        card: booster.card,
        circle: boosterCircle,
        other: attacker.card,
      );
    }
    _moment(MomentKind.attacked, foe, card: target.card, circle: to);
    state.note(
      '${side.name} attacks ${target.card.name} with ${attacker.card.name}'
      '${booster == null ? '' : ' boosted by ${booster.card.name}'} '
      '(${pending.attackPower} power).',
      by: side,
    );
    return pending;
  }

  /// Cards the defender could call to guard: they need a shield, or to be a
  /// sentinel.
  List<GameCard> guardOptions(PlaytestSide side) =>
      side.hand.where((c) => c.canGuard).toList();

  void addGuardian(GameCard card) {
    final pending = state.attack;
    if (pending == null) return;
    final defender = state.inactive;
    defender.hand.remove(card);
    pending.guardians.add(card);
    _moment(MomentKind.guardian, defender, card: card);
    if (card.isSentinel) {
      pending.perfectGuarded = true;
      state.note(
        '${defender.name} guards perfectly with ${card.name}.',
        by: defender,
      );
    } else {
      state.note(
        '${defender.name} guards with ${card.name} (+${card.shield} shield).',
        by: defender,
      );
    }
  }

  /// How many drive checks a unit's attack makes.
  ///
  /// A grade 3 vanguard twin drives and a grade 4 triple drives; everything
  /// below checks once. A rear-guard checks nothing of its own -- drive is
  /// the vanguard's -- so [asVanguard] is false for one, and it drive checks
  /// only for as much as an ability gave it. Several cards do exactly that.
  int driveCount(FieldUnit unit, {bool asVanguard = true}) =>
      driveChecksOf(unit, asVanguard: asVanguard);

  /// How many drive checks the attack on the table still owes.
  ///
  /// Counted rather than stored, so an ability that changes the vanguard's
  /// drive between one check and the next is followed.
  int drivesLeft() => state.attack?.drivesOwed ?? 0;

  /// Flips one drive check, or null where there is none left to flip.
  ///
  /// One at a time, because that is how the check is made at a table: a twin
  /// drive is two separate moments, and what the first turns up -- a critical
  /// trigger's power, a heal, a stand -- is read before the second is flipped.
  GameCard? driveCheckOne() {
    final pending = state.attack;
    final side = state.active;
    if (pending == null) return null;
    if (drivesLeft() <= 0) {
      pending.driveChecked = true;
      return null;
    }
    if (side.deck.isEmpty) {
      // Nothing left to check with, so the attack is not left owing one.
      pending.driveChecked = true;
      return null;
    }

    pending.drivesTaken += 1;
    final card = side.deck.removeLast();
    // An over trigger is removed from the game as it resolves: it does not
    // reach the hand the rest of a drive check does.
    final over = card.trigger == 'over';
    if (over) {
      side.removed.add(card);
    } else {
      side.hand.add(card);
    }
    state.triggerZone.add(CheckedCard(card, CheckKind.drive, side.name));
    state.note(
      '${side.name} drive checks ${card.name}'
      '${over ? ', which is removed from the game' : ''}.',
      by: side,
    );
    _applyTrigger(side, card, pending.attacker);
    if (drivesLeft() <= 0) pending.driveChecked = true;
    _checkForEnd();
    return card;
  }

  /// Flips every drive check the attack still owes, for the callers that want
  /// the whole thing settled in one go, which is what the tests want.
  List<GameCard> driveCheck() {
    final pending = state.attack;
    if (pending == null) return const [];

    final flipped = <GameCard>[];
    while (drivesLeft() > 0) {
      final card = driveCheckOne();
      if (card == null) break;
      flipped.add(card);
    }
    // Recorded even when nothing was flipped, since a vanguard on no drive
    // has still done its checking and the attack is ready to resolve.
    pending.driveChecked = true;
    return flipped;
  }

  /// Hands a checked trigger's power or critical to a different unit.
  ///
  /// The board gives a trigger to the unit that is fighting, which is right
  /// nearly every time and is a decision made for you. The game does not make
  /// it: a critical trigger can put its critical on the vanguard and its power
  /// on a rear-guard about to swing, and the split is often the whole point.
  /// So what was given is taken back off the unit that got it and handed to
  /// the one you name.
  void moveTriggerGift(
    PlaytestSide side,
    CheckedCard checked,
    Circle to, {
    required bool power,
  }) {
    final from = power ? checked.powerTo : checked.criticalTo;
    final amount = power ? checked.powerGiven : checked.criticalGiven;
    if (amount <= 0 || from == to) return;
    final taker = side.field[to];
    if (taker == null || !taker.isActive) return;

    final giver = from == null ? null : side.field[from];
    if (power) {
      giver?.powerBonus -= amount;
      taker.powerBonus += amount;
      checked.powerTo = to;
    } else {
      giver?.criticalBonus -= amount;
      taker.criticalBonus += amount;
      checked.criticalTo = to;
    }
    state.note(
      '${checked.card.name}\'s ${power ? '$amount power' : 'critical'} '
      'goes to ${taker.card.name} instead.',
      by: side,
    );
  }

  /// The damage a heal trigger could have healed instead of the one it did:
  /// everything in the damage zone but the card that was itself checked,
  /// which a heal never takes.
  List<GameCard> healOptions(PlaytestSide side, CheckedCard checked) => [
    for (final card in side.damage)
      if (card != checked.card) card,
  ];

  /// Heals [instead] rather than the card the heal trigger took.
  ///
  /// Which damage a heal sends to the drop zone is the healing player's
  /// choice. The board takes the newest, so this sends [instead] to the drop
  /// zone and puts that one back in the place [instead] leaves, face up or
  /// face down as it was.
  void changeHeal(PlaytestSide side, CheckedCard checked, GameCard instead) {
    final healed = checked.healed;
    if (healed == null || instead == healed || instead == checked.card) return;
    if (side.name != checked.sideName) return;
    // Both have to be where the heal left them: a card that has moved on
    // since is no longer this heal's to give back.
    if (!side.drop.contains(healed)) return;
    final at = side.damage.indexOf(instead);
    if (at < 0) return;

    side.damage[at] = healed;
    final wasSpent = side.spentDamage.remove(instead.instanceId);
    if (checked.healedWasSpent) side.spentDamage.add(healed.instanceId);
    side.drop
      ..remove(healed)
      ..add(instead);

    checked
      ..healed = instead
      ..healedWasSpent = wasSpent;
    state.note(
      '${side.name} heals ${instead.name} instead, and ${healed.name} goes '
      'back to the damage zone.',
      by: side,
    );
  }

  /// Resolves the attack: a hit on a vanguard is damage, a hit on a rear-guard
  /// retires it.
  /// Settles the attack on the table, and says whether it connected -- which
  /// is what a "when this unit's attack hits" ability is waiting to hear.
  bool resolveAttack() {
    final pending = state.attack;
    if (pending == null) return false;
    final side = state.active;
    final foe = state.inactive;

    for (final card in pending.guardians) {
      foe.drop.add(card);
    }

    void battleEnd() => _moment(
      MomentKind.battleEnd,
      side,
      card: pending.attacker.card,
      circle: pending.attackerCircle,
      other: pending.booster?.card,
    );

    if (!pending.connects) {
      state.note(
        'The attack is stopped '
        '(${pending.attackPower} against ${pending.defence}).',
        by: side,
      );
      state.attack = null;
      _endOfBattle();
      battleEnd();
      return false;
    }

    _moment(
      MomentKind.hit,
      side,
      card: pending.attacker.card,
      circle: pending.attackerCircle,
      other: pending.booster?.card,
      vsVanguard: pending.hitsVanguard,
    );

    if (pending.hitsVanguard) {
      final hits = pending.attacker.critical;
      state.note(
        '${pending.target.card.name} is hit for $hits damage.',
        by: side,
      );
      for (var i = 0; i < hits; i += 1) {
        _damageCheck(foe);
        if (foe.isDefeated) break;
      }
    } else {
      foe.field.remove(pending.targetCircle);
      foe.drop.add(pending.target.card);
      _moment(
        MomentKind.retired,
        foe,
        card: pending.target.card,
        circle: pending.targetCircle,
      );
      state.note('${pending.target.card.name} is retired.', by: side);
    }

    state.attack = null;
    _endOfBattle();
    battleEnd();
    _checkForEnd();
    return true;
  }

  /// Clears what an ability gave "until end of that battle", which is a
  /// shorter life than the end of turn everything else wears off at.
  void _endOfBattle() {
    for (final unit in [...state.you.units, ...state.opponent.units]) {
      unit.clearBattleEffects();
    }
  }

  void _damageCheck(PlaytestSide side) {
    if (side.deck.isEmpty) {
      state.note('${side.name} has no cards left to check.', by: side);
      return;
    }
    final card = side.deck.removeLast();
    final over = card.trigger == 'over';
    state.triggerZone.add(CheckedCard(card, CheckKind.damage, side.name));

    // The trigger resolves while the checked card is still face up in front
    // of the player rather than in the damage zone. Two rules turn on that:
    // a heal counts the damage already taken and not this one, and the card
    // it heals is one of those -- never the card being checked.
    _applyTrigger(side, card, side.vanguard);

    // Then it lands. An over trigger is removed from the game as it
    // resolves: the card removed is the damage, so the damage is not taken.
    if (over) {
      side.removed.add(card);
    } else {
      side.damage.add(card);
    }
    state.note(
      '${side.name} damage checks ${card.name}'
      '${over ? ', which is removed from the game rather than taken as damage' : ' (${side.damageCount} damage)'}.',
      by: side,
    );
  }

  /// Applies a trigger's automatic half: the power, the critical, the heal.
  ///
  /// The draw and stand triggers move cards and units, so they are done here
  /// too. What is left to the player is only ever a choice of which unit
  /// benefits, and the engine takes the sensible default of the unit doing the
  /// fighting.
  void _applyTrigger(PlaytestSide side, GameCard card, FieldUnit? beneficiary) {
    final trigger = card.trigger;
    if (trigger == null) return;

    final target = beneficiary ?? side.vanguard;
    // Where the gift went, so it can be handed to another unit afterwards
    // without the board having to guess what a trigger was worth.
    final checked = state.triggerZone.isEmpty ? null : state.triggerZone.last;
    final targetCircle = target == null
        ? null
        : side.field.entries
              .where((e) => e.value == target)
              .map((e) => e.key)
              .firstOrNull;
    void gave({int power = 0, int critical = 0}) {
      if (checked == null || checked.card != card) return;
      if (power > 0) {
        checked.powerTo = targetCircle;
        checked.powerGiven = power;
      }
      if (critical > 0) {
        checked.criticalTo = targetCircle;
        checked.criticalGiven = critical;
      }
    }

    switch (trigger) {
      case 'critical':
        target?.powerBonus += triggerPower;
        target?.criticalBonus += 1;
        gave(power: triggerPower, critical: 1);
        state.note(
          'Critical trigger: +$triggerPower power and +1 critical.',
          by: side,
        );
      case 'draw':
        target?.powerBonus += triggerPower;
        gave(power: triggerPower);
        _draw(side);
        state.note('Draw trigger: +$triggerPower power and a card.', by: side);
      case 'front':
        // The front trigger spreads its power across the front row instead of
        // giving it all to one unit, which is why it is not the target here.
        for (final entry in side.field.entries) {
          if (entry.key.isFrontRow && entry.value.isActive) {
            entry.value.powerBonus += triggerPower;
          }
        }
        state.note('Front trigger: +$triggerPower to the front row.', by: side);
      case 'heal':
        target?.powerBonus += triggerPower;
        gave(power: triggerPower);
        // Heal only works while you are not ahead on damage. On a damage
        // check the card being checked is not in the damage zone yet, so it
        // counts towards neither the comparison nor what can be healed.
        final foe = side == state.you ? state.opponent : state.you;
        if (side.damageCount >= foe.damageCount && side.damage.isNotEmpty) {
          // The newest damage by default; the player can pick another with
          // [changeHeal] once it has resolved.
          final healed = side.damage.removeLast();
          final wasSpent = side.spentDamage.remove(healed.instanceId);
          side.drop.add(healed);
          if (checked != null && checked.card == card) {
            checked
              ..healed = healed
              ..healedWasSpent = wasSpent;
          }
          state.note(
            'Heal trigger: +$triggerPower power and a damage healed.',
            by: side,
          );
        } else {
          state.note('Heal trigger: +$triggerPower power, no heal.', by: side);
        }
      case 'stand':
        target?.powerBonus += triggerPower;
        gave(power: triggerPower);
        final rested = side.units.where((u) => u.rested).toList();
        if (rested.isNotEmpty) rested.first.rested = false;
        state.note(
          'Stand trigger: +$triggerPower power and a unit stands.',
          by: side,
        );
      case 'over':
        target?.powerBonus += overTriggerPower;
        gave(power: overTriggerPower);
        state.note(
          'Over trigger: +$overTriggerPower power. Read the card for the rest.',
          by: side,
        );
      default:
        break;
    }
  }

  // ------------------------------------------------------- applied by the user

  /// Gives a unit [Boost] for the turn, or takes it back.
  ///
  /// Grades 0 and 1 have it printed and never need this. Everything else that
  /// boosts in this game does so because a card said it could -- "this unit
  /// gets 'Boost' until end of turn" -- and that is a decision the player
  /// makes off the card's text, so it is offered rather than assumed.
  void grantBoost(PlaytestSide side, Circle circle, {required bool granted}) {
    final unit = side.field[circle];
    if (unit == null || unit.grantedBoost == granted) return;
    unit.grantedBoost = granted;
    state.note(
      granted
          ? '${unit.card.name} gets [Boost] until end of turn.'
          : '${unit.card.name} loses [Boost].',
      by: side,
    );
  }

  /// Hollows a unit: it stays and fights, and is retired at the end of turn.
  ///
  /// A choice, not an automatic consequence -- the card says "you may" -- so
  /// it is offered rather than taken.
  void hollow(PlaytestSide side, Circle circle) {
    final unit = side.field[circle];
    if (unit == null || unit.hollowed || unit.locked) return;
    unit.hollowed = true;
    state.note(
      '${side.name} hollows ${unit.card.name} '
      '(retired at end of turn).',
      by: side,
    );
  }

  /// Gives a unit power, for an ability the player is applying by hand.
  void addPower(PlaytestSide side, Circle circle, int amount) {
    final unit = side.field[circle];
    if (unit == null) return;
    unit.powerBonus += amount;
    state.note(
      '${unit.card.name} gets ${amount >= 0 ? '+' : ''}$amount power.',
      by: side,
    );
  }

  /// Gives a unit critical, for an ability that says to.
  ///
  /// Critical is how many damage a hit on the vanguard deals, so this is the
  /// other half of what an ability does to a unit besides power -- and, like
  /// power, it lasts the turn and goes at the end of it. A unit cannot be put
  /// below nought critical, which is what a card reducing it aims at.
  void addCritical(PlaytestSide side, Circle circle, int amount) {
    final unit = side.field[circle];
    if (unit == null) return;
    final before = unit.critical;
    unit.criticalBonus = (unit.criticalBonus + amount).clamp(-1, 98);
    final gained = unit.critical - before;
    if (gained == 0) return;
    state.note(
      '${unit.card.name} gets ${gained >= 0 ? '+' : ''}$gained critical '
      '(now ${unit.critical}).',
      by: side,
    );
  }

  /// Gives a unit another drive check, for an ability that grants one.
  ///
  /// Usually the vanguard, which is the only unit that drive checks by
  /// itself. A rear-guard granted drive checks too, though: the ability is
  /// printed on real cards, and a rear-guard on +1 drive checks once when it
  /// attacks. Like power and critical it lasts the turn: a card that grants
  /// drive for the turn needs nothing further, and one that grants it
  /// continuously is re-applied each turn -- which is the safer way round,
  /// because forgetting to add it shows up as a missing check, where
  /// forgetting to take it away would quietly hand out cards.
  void addDrive(PlaytestSide side, Circle circle, int amount) {
    final unit = side.field[circle];
    if (unit == null) return;
    final asVanguard = circle == Circle.vanguard;
    final before = driveCount(unit, asVanguard: asVanguard);
    unit.driveBonus += amount;
    final now = driveCount(unit, asVanguard: asVanguard);
    if (now == before) {
      unit.driveBonus -= amount;
      return;
    }
    state.note(
      '${unit.card.name} drive checks ${now > before ? 'one more' : 'one '
                'fewer'} (now $now).',
      by: side,
    );
  }

  /// Stands or rests a unit by hand, for the same reason.
  void toggleRest(PlaytestSide side, Circle circle) {
    final unit = side.field[circle];
    if (unit == null) return;
    unit.rested = !unit.rested;
    state.note(
      '${unit.card.name} is ${unit.rested ? 'rested' : 'stood'}.',
      by: side,
    );
  }

  /// Energy spent or gained by an ability the player is applying by hand. The
  /// crest's own charge is automatic; everything else lands here.
  void setEnergy(PlaytestSide side, int value) {
    side.energy = value.clamp(0, side.energyCap);
  }

  /// Deals damage directly, for an ability that says to.
  void dealDamage(PlaytestSide side) {
    _damageCheck(side);
    _checkForEnd();
  }
}

/// Decks that can actually be played out.
///
/// A playtest needs a first vanguard to stand up and cards to draw, so a deck
/// still being built is not one you can take into a game.
String? playtestBlocker(DeckView view) {
  final ride = view.items.where((i) => i.entry.zoneId == zoneRide);
  final main = view.items
      .where((i) => i.entry.zoneId == zoneMain)
      .fold(0, (sum, i) => sum + i.entry.quantity);

  final hasFirstVanguard = ride.any(
    (i) => (i.card.attributes['grade'] ?? '') == '0',
  );
  if (!hasFirstVanguard) {
    return 'This deck has no grade 0 in its ride deck, so there is no unit to '
        'start as the vanguard.';
  }
  if (main < 10) {
    return 'This deck has only $main cards in its main deck. Add more before '
        'playtesting it.';
  }
  return null;
}
