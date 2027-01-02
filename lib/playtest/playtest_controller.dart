import 'dart:math';

import 'package:flutter/foundation.dart';

import '../models/card_definition.dart';
import '../models/deck.dart';
import '../store/deck_store.dart';
import 'abilities.dart';
import 'ability_desk.dart';
import 'playtest_engine.dart';
import 'playtest_state.dart';

/// What the board is waiting for.
enum PlaytestStage {
  /// You are still choosing which opening cards to put back.
  mulligan,

  /// Your turn, and yours to drive.
  yours,

  /// The attack has been guarded: the drive check and the damage are the
  /// attacking player's to confirm, so what came off the top can be read
  /// before it resolves.
  yourAttack,

  /// An attack has been declared and the defender is being asked to guard it.
  guarding,

  over,
}

/// Drives a game and tells the screen what to show.
///
/// The engine knows the rules; this is the
/// piece that decides when each of them gets to move, and holds the little
/// bits of presentation state -- what the last drive check turned up -- that
/// the board needs in order to show a player what just happened to them.
class PlaytestController extends ChangeNotifier {
  PlaytestController({
    required DeckStore store,
    required Deck yourDeck,
    required Deck opponentDeck,
    TurnOrder turnOrder = TurnOrder.playerOneFirst,
    Random? random,
  }) {
    engine = PlaytestEngine.start(
      store: store,
      yourDeck: yourDeck,
      opponentDeck: opponentDeck,
      turnOrder: turnOrder,
      random: random,
    );
    gameId = yourDeck.gameId;
    mulliganSide = state.you;
    playsSetOrders = [state.you, state.opponent].any(
      (side) => [
        ...side.deck,
        ...side.hand,
        ...side.rideDeck,
      ].any((card) => card.isSetOrder),
    );
    strides = [state.you, state.opponent].any((side) => side.gZone.isNotEmpty);
    binds = [state.you, state.opponent].any(
      (side) => [
        ...side.deck,
        ...side.hand,
        ...side.rideDeck,
      ].any((card) => _bindsText.hasMatch(card.effect)),
    );
  }

  /// "bind", "binds" or "bind zone" in a card's text, but not "Love-binding".
  static final _bindsText = RegExp(r'\bbind(s)?\b', caseSensitive: false);

  /// Whether either deck has a card that binds, or counts the bind zone:
  /// a deck whose table will hold bound cards as the game goes.
  late final bool binds;

  /// Whether either deck has a set order in it, which a desktop board makes
  /// room for beside the field.
  ///
  /// Settled once, as the game starts: the room comes out of the size the
  /// cards are drawn at, and they should stay that size for the whole game
  /// rather than shrinking the moment the first order is set. A deck with
  /// none never gives up the room at all.
  late final bool playsSetOrders;

  /// Whether either deck strides, which is the deck a stride crest such as
  /// Nightrose is played for -- "You can perform [Stride]".
  ///
  /// A stride crest is in no deck: it is played into the crest zone from
  /// outside the game, part way through one. So it cannot be counted as the
  /// game starts the way a set order is, and the deck that will want one is
  /// counted instead: a deck with a G zone.
  late final bool strides;

  /// Whether a desktop board keeps a column beside each field for the cards
  /// that sit on the table there: set orders, and a stride deck's crest.
  bool get keepsTableColumn => playsSetOrders || strides || binds;

  /// The game being played, for the screens that need to ask its rules or its
  /// card database something -- choosing a crest to play, among them.
  late final String gameId;

  late final PlaytestEngine engine;

  PlaytestState get state => engine.state;

  /// The near side of the board: the deck you set up as yours. It stays at
  /// the bottom of the screen whoever is playing it.
  PlaytestSide get you => state.you;

  /// The far side.
  PlaytestSide get opponent => state.opponent;

  /// The side you are acting as right now: whoever's turn it is.
  ///
  /// Both hands are yours, so every control on the board goes on working and
  /// it works for the player whose turn it is.
  PlaytestSide get me => state.active;

  /// Whether you are the one playing [side]. Both of them are.
  bool controls(PlaytestSide side) => true;

  /// Whether it is [side]'s turn.
  bool isTurnOf(PlaytestSide side) => side == state.active;

  /// The hand the strip along the bottom shows: the defender's while a guard
  /// is being made, and otherwise the hand of whoever is playing.
  PlaytestSide get handSide =>
      stage == PlaytestStage.guarding ? state.inactive : me;

  PlaytestStage stage = PlaytestStage.mulligan;

  /// Cards you have picked out of the opening hand to put back.
  final Set<GameCard> mulliganPicks = {};

  /// Whose opening hand is being decided. With both hands yours, the second
  /// player's follows the first's.
  late PlaytestSide mulliganSide;

  /// The cards this battle has turned face up, drive and damage together.
  /// The engine keeps them; the board shows them as the trigger zone.
  List<CheckedCard> get triggerZone => state.triggerZone;

  /// A unit you have picked up and are about to place.
  GameCard? holding;

  /// The circle you have chosen to attack with, waiting on a target.
  Circle? selectedAttacker;

  /// Whether the booster behind the chosen attacker is coming along.
  ///
  /// Off until you say otherwise. Boosting is not always wanted: a unit that
  /// restands wants its booster kept back for the second swing, and a booster
  /// spent on the first one is not there for it.
  bool boostSelected = false;

  void _sync() {
    engine.clearLeftTokens();
    if (state.isOver) stage = PlaytestStage.over;
    // The openings set nothing off: the game has not started.
    if (stage == PlaytestStage.mulligan) {
      engine.moments.clear();
    } else {
      abilities.collect(state, engine.moments);
    }
    _record();
    notifyListeners();
  }

  // ---------------------------------------------------------------- abilities

  /// The board's view of every card's abilities: which [AUTO] ones have
  /// fired and wait for an answer, and which [1/Turn] ones are spent.
  final AbilityDesk abilities = AbilityDesk();

  List<AbilityPrompt> get prompts => abilities.prompts;

  PlaytestSide? _sideNamed(String name) => state.you.name == name
      ? state.you
      : state.opponent.name == name
      ? state.opponent
      : null;

  /// The side [card] is on, anywhere an ability can be.
  PlaytestSide? ownerOf(GameCard card) {
    for (final side in [state.you, state.opponent]) {
      if (placeOf(side, card, attack: state.attack) != null) return side;
    }
    return null;
  }

  /// Whether [option] can be paid for [card]'s ability now.
  bool canPay(GameCard card, CostOption option) {
    final side = ownerOf(card);
    return side != null && AbilityDesk.canPay(side, card, option);
  }

  /// Uses [ability] of [card]: pays [option], if it has a cost, and marks a
  /// [1/Turn] ability spent. What it does is the player's to carry out; the
  /// prompt stays up, paid, with the ability's text, until they say it is
  /// done. Answers [prompt] if it came from one; an [ACT] makes its own.
  void useAbility(
    GameCard card,
    CardAbility ability, {
    CostOption? option,
    AbilityPrompt? prompt,
  }) {
    final side = prompt == null ? ownerOf(card) : _sideNamed(prompt.sideName);
    if (side == null) return;
    if (option != null && !engine.costPayer.pay(side, card, option)) {
      return;
    }
    abilities.markUsed(state, card, ability);
    state.note(
      '${side.name} uses ${card.name}\u2019s ability'
      '${option == null ? '' : ', paying ${option.text}'}.',
      by: side,
    );
    final shown =
        prompt ??
        AbilityPrompt(
          id: -DateTime.now().microsecondsSinceEpoch,
          sideName: side.name,
          card: card,
          ability: ability,
          moment: '${card.name} \u2014 used',
        );
    shown
      ..paid = true
      ..paidWith = option?.text;
    if (prompt == null) abilities.prompts.add(shown);
    _sync();
  }

  /// Lets an [AUTO] ability go unused.
  void skipPrompt(AbilityPrompt prompt) {
    abilities.drop(prompt);
    notifyListeners();
  }

  /// Puts away a used ability, its effect carried out.
  void finishPrompt(AbilityPrompt prompt) {
    abilities.drop(prompt);
    notifyListeners();
  }

  /// The [ACT] abilities [side] could use now.
  List<(GameCard, CardAbility, String)> actsOf(PlaytestSide side) =>
      abilities.acts(state, side);

  // ---------------------------------------------------------------------- undo

  /// The game after each change, oldest first, for taking a misclick back.
  /// The last is the game as it stands.
  final List<
    ({
      GameMemento memento,
      PlaytestStage stage,
      ({Set<String> used, int turn}) spent,
    })
  >
  _history = [];

  /// How many steps back undo can go.
  static const undoLimit = 200;

  void _record() {
    // The openings are settled before the game is: there is nothing to take
    // back to before them.
    if (stage == PlaytestStage.mulligan) return;
    final memento = GameMemento.of(state);
    final last = _history.lastOrNull;
    if (last != null &&
        last.stage == stage &&
        last.memento.fingerprint == memento.fingerprint &&
        last.spent.used.length == abilities.spent.used.length) {
      return;
    }
    _history.add((memento: memento, stage: stage, spent: abilities.spent));
    if (_history.length > undoLimit + 1) _history.removeAt(0);
  }

  /// Whether there is a step to take back.
  bool get canUndo => _history.length > 1;

  /// How many steps undo can still take back.
  int get undoSteps => _history.isEmpty ? 0 : _history.length - 1;

  /// Takes back the last change to the board, whatever it was: a call, a
  /// ride, a drive check, a heal, a misplaced token. Anything picked up or
  /// chosen on the way is put down too. The shuffle a search ended with is
  /// put back as it was, so the deck is in the order it was before.
  void undo() {
    if (!canUndo) return;
    _history.removeLast();
    final back = _history.last;
    back.memento.restoreInto(state);
    // What fired belonged to the game being taken back.
    abilities
      ..clear()
      ..spent = back.spent;
    engine.moments.clear();
    stage = back.stage;
    holding = null;
    selectedAttacker = null;
    boostSelected = false;
    notifyListeners();
  }

  // ------------------------------------------------------------------ mulligan

  void togglePick(GameCard card) {
    if (!mulliganPicks.remove(card)) mulliganPicks.add(card);
    notifyListeners();
  }

  void confirmMulligan() {
    engine.mulligan(mulliganSide, mulliganPicks.toList());
    mulliganPicks.clear();
    // Both hands are yours, so the other player decides their own opening
    // before the game starts rather than having one decided for them.
    if (mulliganSide == state.you) {
      mulliganSide = state.opponent;
      notifyListeners();
      return;
    }
    engine.beginPlay();
    stage = PlaytestStage.yours;
    _sync();
  }

  // ---------------------------------------------------------------- your turn

  void ride(GameCard card, {required bool fromRideDeck, GameCard? discard}) {
    engine.ride(me, card, fromRideDeck: fromRideDeck, discard: discard);
    _sync();
  }

  void hold(GameCard? card) {
    holding = card;
    notifyListeners();
  }

  void placeHeld(Circle circle) {
    final card = holding;
    if (card == null) return;
    if (!engine.canCall(me, card, circle)) return;
    engine.call(me, card, circle);
    holding = null;
    _sync();
  }

  /// Plays a blitz order from the hand the board is showing, which during a
  /// guard is the defender's.
  void playBlitz(GameCard card, {int shield = 0}) {
    engine.playBlitz(handSide, card, shield: shield);
    holding = null;
    _sync();
  }

  void addShield(PlaytestSide side, int amount) {
    engine.addShield(side, amount);
    _sync();
  }

  void playSetOrder(GameCard card) {
    engine.playSetOrder(handSide, card);
    holding = null;
    _sync();
  }

  void removeOrder(
    PlaytestSide side,
    GameCard card, {
    OrderExit to = OrderExit.drop,
  }) {
    engine.removeOrder(side, card, to: to);
    _sync();
  }

  void toggleOrderRest(PlaytestSide side, GameCard card) {
    engine.toggleOrderRest(side, card);
    _sync();
  }

  void playOrder(GameCard card) {
    engine.playOrder(me, card);
    holding = null;
    _sync();
  }

  void activateFromDrop(PlaytestSide side, GameCard card) {
    engine.activateFromDrop(side, card);
    _sync();
  }

  void removeFromDrop(PlaytestSide side, GameCard card) {
    engine.removeFromDrop(side, card);
    _sync();
  }

  void discard(GameCard card) {
    engine.discard(handSide, card);
    holding = null;
    _sync();
  }

  void handToSoul(GameCard card) {
    engine.handToSoul(handSide, card);
    holding = null;
    _sync();
  }

  void nextPhase() {
    selectedAttacker = null;
    boostSelected = false;
    holding = null;
    engine.advancePhase();
    // The turn simply passes to the other player, who is also you.
    _sync();
  }

  void selectAttacker(Circle? circle) {
    selectedAttacker = circle;
    boostSelected = false;
    notifyListeners();
  }

  /// The unit that could boost the attacker you have chosen, if there is one
  /// standing behind it that is allowed to.
  ///
  /// A grade 2 or greater in the back row is not a booster: it can only boost
  /// if an ability has given it [Boost], which is a button on its own sheet.
  FieldUnit? get availableBooster {
    final from = selectedAttacker;
    final circle = from?.boostedBy;
    if (circle == null) return null;
    final booster = me.field[circle];
    if (booster == null || booster.rested || !booster.canBoost) return null;
    return booster;
  }

  /// The unit behind the attacker that would boost if it could, so the board
  /// can say why it is not being offered.
  FieldUnit? get boosterThatCannot {
    final circle = selectedAttacker?.boostedBy;
    if (circle == null) return null;
    final behind = me.field[circle];
    if (behind == null || behind.rested || behind.canBoost) return null;
    return behind;
  }

  void toggleBoost() {
    if (availableBooster == null) return;
    boostSelected = !boostSelected;
    notifyListeners();
  }

  /// Attacks [target] with the unit you picked, boosting only if you asked
  /// for it.
  void attackWithSelected(Circle target) {
    final from = selectedAttacker;
    if (from == null) return;
    final boost = boostSelected && availableBooster != null;
    selectedAttacker = null;
    boostSelected = false;
    attack(from: from, to: target, boost: boost);
  }

  /// Declares an attack. The guard is yours to make as well, so the board
  /// asks the defender for it before handing the attack back to be resolved.
  void attack({required Circle from, required Circle to, bool boost = false}) {
    // The turn one rule, kept here as well as in what the board offers: a
    // caller that has not asked cannot make an attack that is not allowed.
    if (!engine.canAttack(me)) return;
    engine.declareAttack(from: from, to: to, boost: boost);
    stage = PlaytestStage.guarding;
    _sync();
  }

  /// Flips the next drive check for the attack on the table.
  ///
  /// One per tap: a twin drive is two moments, and what the first turns up
  /// changes what the second is worth reading against.
  void driveCheck() {
    engine.driveCheckOne();
    _sync();
  }

  /// How many checks the attack still owes.
  int get drivesLeft => engine.drivesLeft();

  /// Settles your attack and returns the board to you.
  void resolveYourAttack() {
    engine.resolveAttack();
    // The trigger zone is deliberately left standing: the damage this attack
    // just dealt was checked during the resolve, and clearing it here would
    // hide the card before it had been read.
    stage = state.isOver ? PlaytestStage.over : PlaytestStage.yours;
    _sync();
  }

  /// Adds a card from the defender's hand to the guardian circle.
  void guardWith(GameCard card) {
    engine.addGuardian(card);
    _sync();
  }

  /// Finishes the guard, which hands the board back to the attacking player:
  /// they drive and resolve it the way they would any attack of their own.
  void confirmGuard() {
    stage = PlaytestStage.yourAttack;
    _sync();
  }

  // --------------------------------------------------- applied by hand

  void addPower(PlaytestSide side, Circle circle, int amount) {
    engine.addPower(side, circle, amount);
    _sync();
  }

  void addCritical(PlaytestSide side, Circle circle, int amount) {
    engine.addCritical(side, circle, amount);
    _sync();
  }

  /// Hands a checked trigger's power or critical to a different unit.
  void moveTriggerGift(
    PlaytestSide side,
    CheckedCard checked,
    Circle to, {
    required bool power,
  }) {
    engine.moveTriggerGift(side, checked, to, power: power);
    _sync();
  }

  /// Heals [instead] rather than the damage a heal trigger took.
  void changeHeal(PlaytestSide side, CheckedCard checked, GameCard instead) {
    engine.changeHeal(side, checked, instead);
    _sync();
  }

  /// The heals already put to the player, so each is asked about once.
  final Set<CheckedCard> _healsOffered = {};

  /// A heal that has just gone off with another damage it could have taken
  /// instead, not yet put to the player. Taking it marks it asked.
  ///
  /// The board heals the newest damage straight away so the game never
  /// waits, and then asks: most of the time the answer is a face down card,
  /// which is worth more to lose than the face up one just taken.
  CheckedCard? takeHealToChoose() {
    for (final check in state.triggerZone) {
      if (check.healed == null || !_healsOffered.add(check)) continue;
      final side = sideNamed(check.sideName);
      if (side == null || !controls(side)) continue;
      // Nothing else it could have taken, so nothing to ask.
      if (engine.healOptions(side, check).isEmpty) continue;
      return check;
    }
    return null;
  }

  /// The side that goes by [name].
  PlaytestSide? sideNamed(String name) {
    if (name == you.name) return you;
    if (name == opponent.name) return opponent;
    return null;
  }

  void grantBoost(PlaytestSide side, Circle circle, {required bool granted}) {
    engine.grantBoost(side, circle, granted: granted);
    _sync();
  }

  void addDrive(PlaytestSide side, Circle circle, int amount) {
    engine.addDrive(side, circle, amount);
    _sync();
  }

  void toggleRest(PlaytestSide side, Circle circle) {
    engine.toggleRest(side, circle);
    _sync();
  }

  void retire(PlaytestSide side, Circle circle) {
    engine.retire(side, circle);
    _sync();
  }

  /// Moves one of your rear-guards between the rows of its column.
  void moveUnit(PlaytestSide side, Circle circle) {
    engine.moveUnit(side, circle);
    _sync();
  }

  void swapUnits(PlaytestSide side, Circle from, Circle to) {
    engine.swapUnits(side, from, to);
    _sync();
  }

  void setEnergy(PlaytestSide side, int value) {
    engine.setEnergy(side, value);
    _sync();
  }

  void setEnergyCap(PlaytestSide side, int cap) {
    engine.setEnergyCap(side, cap);
    _sync();
  }

  /// Puts [side]'s hand in order: by grade, then by name, with the order
  /// the cards were drawn in breaking ties, so sorting twice changes nothing.
  void sortHand(PlaytestSide side) {
    side.hand.sort(
      (a, b) => a.grade != b.grade
          ? a.grade.compareTo(b.grade)
          : a.name != b.name
          ? a.name.compareTo(b.name)
          : a.instanceId.compareTo(b.instanceId),
    );
    _sync();
  }

  void drawCard(PlaytestSide side) {
    engine.drawCard(side);
    _sync();
  }

  void dealDamage(PlaytestSide side) {
    engine.dealDamage(side);
    _sync();
  }

  /// Strides [side]'s G unit, paid for out of that side's hand.
  ///
  /// The side is passed in rather than assumed: with both hands yours the
  /// player striding is whichever G zone was opened, and a stride run against
  /// the wrong side finds the G unit missing and quietly does nothing.
  void stride(PlaytestSide side, GameCard card, List<GameCard> cost) {
    engine.stride(side, card, cost);
    _sync();
  }

  void counterBlast(PlaytestSide side, int count) {
    engine.counterBlast(side, count);
    _sync();
  }

  void counterCharge(PlaytestSide side, int count) {
    engine.counterCharge(side, count);
    _sync();
  }

  void soulBlast(PlaytestSide side, GameCard card) {
    engine.soulBlast(side, card);
    _sync();
  }

  void soulCharge(PlaytestSide side, int count) {
    engine.soulCharge(side, count);
    _sync();
  }

  void searchDeck(PlaytestSide side, GameCard card, {bool toHand = true}) {
    engine.searchDeck(side, card, toHand: toHand);
    _sync();
  }

  void shuffleDeck(PlaytestSide side) {
    engine.shuffleDeck(side);
    _sync();
  }

  void takeFromTop(PlaytestSide side, GameCard card, DeckPick to) {
    engine.takeFromTop(side, card, to);
    _sync();
  }

  void returnFromDrop(PlaytestSide side, GameCard card) {
    engine.returnFromDrop(side, card);
    _sync();
  }

  /// D-Legions [side]'s vanguard, paying with [returned] out of the drop.
  /// Returns the partner, or null where it could not be done.
  GameCard? dLegion(PlaytestSide side, List<GameCard> returned) {
    final mate = engine.dLegion(side, returned);
    _sync();
    return mate;
  }

  void bindCard(PlaytestSide side, GameCard card) {
    engine.bindCard(side, card);
    _sync();
  }

  void unbindCard(
    PlaytestSide side,
    GameCard card, {
    OrderExit to = OrderExit.drop,
  }) {
    engine.unbindCard(side, card, to: to);
    _sync();
  }

  void bottomDeck(PlaytestSide side, GameCard card) {
    engine.bottomDeck(side, card);
    _sync();
  }

  void bottomDeckUnit(PlaytestSide side, Circle circle) {
    engine.bottomDeckUnit(side, circle);
    _sync();
  }

  void unitToSoul(PlaytestSide side, Circle circle) {
    engine.unitToSoul(side, circle);
    _sync();
  }

  void playCrest(PlaytestSide side, CardDefinition card) {
    engine.playCrest(side, card);
    _sync();
  }

  void toAutoMod(PlaytestSide side, GameCard card) {
    engine.toAutoMod(side, card);
    _sync();
  }

  void fromAutoMod(PlaytestSide side, GameCard card, {OrderExit? to}) {
    engine.fromAutoMod(side, card, to: to ?? OrderExit.hand);
    _sync();
  }

  void callToken(PlaytestSide side, Circle circle, CardDefinition token) {
    engine.callToken(side, circle, token);
    _sync();
  }

  void placeMarker(PlaytestSide side, Circle circle, CardDefinition marker) {
    engine.placeMarker(side, circle, marker);
    _sync();
  }

  void removeMarker(PlaytestSide side, Circle circle, GameCard marker) {
    engine.removeMarker(side, circle, marker);
    _sync();
  }

  void placeOrderToken(PlaytestSide side, CardDefinition token) {
    engine.placeOrderToken(side, token);
    _sync();
  }

  void addToken(PlaytestSide side, CardDefinition card) {
    engine.addToken(side, card);
    _sync();
  }

  void removeCrest(PlaytestSide side, GameCard crest) {
    engine.removeCrest(side, crest);
    _sync();
  }

  void flipG(PlaytestSide side, GameCard card, {required bool faceUp}) {
    engine.flipG(side, card, faceUp: faceUp);
    _sync();
  }

  void hollow(PlaytestSide side, Circle circle) {
    engine.hollow(side, circle);
    _sync();
  }

  void toggleLock(PlaytestSide side, Circle circle) {
    if (side.field[circle]?.locked ?? false) {
      engine.unlock(side, circle);
    } else {
      engine.lock(side, circle);
    }
    _sync();
  }
}
