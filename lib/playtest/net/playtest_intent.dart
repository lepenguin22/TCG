import '../playtest_state.dart';

/// Something a player asks to do.
///
/// A player's device never moves a card itself: it asks, and the device
/// running the game decides. That is what keeps the two boards the same, and
/// it is also the only honest way to run a game where one player's device
/// cannot be trusted with the other player's deck.
enum IntentKind {
  togglePick,
  confirmMulligan,
  ride,
  call,
  playOrder,
  playSetOrder,
  removeOrder,
  playBlitz,
  activateFromDrop,
  discard,
  handToSoul,
  bottomDeck,
  drawCard,
  nextPhase,
  attack,
  guard,
  driveCheck,
  resolveAttack,
  toggleRest,
  retire,
  moveUnit,
  swapUnits,
  unitToSoul,
  setEnergy,
  shuffleDeck,
  addPower,
  addCritical,
  addDrive,
  toggleOrderRest,

  /// Which damage a heal trigger heals: [PlaytestIntent.card] is the damage
  /// to heal and [PlaytestIntent.amount] the heal trigger's own card.
  chooseHeal,

  /// Binds [PlaytestIntent.card] out of the asker's soul or drop zone.
  bindCard,

  /// Takes [PlaytestIntent.card] out of the asker's bind zone, to
  /// [PlaytestIntent.exit].
  unbindCard,

  /// D-Legions the asker's vanguard, returning [PlaytestIntent.cards] from
  /// their drop.
  dLegion,

  /// Puts a token into the asker's order zone: the card database's token
  /// numbered [PlaytestIntent.cardNo], or one called [PlaytestIntent.name].
  placeOrderToken,

  /// Puts a marker on the asker's rear-guard circle [PlaytestIntent.circle]:
  /// the card database's marker numbered [PlaytestIntent.cardNo], or one
  /// called [PlaytestIntent.name].
  placeMarker,

  /// Takes marker [PlaytestIntent.card] off the asker's circle
  /// [PlaytestIntent.circle].
  removeMarker,

  /// Puts [PlaytestIntent.card] -- out of the asker's drop, soul, bind zone,
  /// damage or hand -- face up as their AutoMOD gauge; with no card, the
  /// top card of their deck.
  toAutoMod,

  /// Takes [PlaytestIntent.card] out of the asker's AutoMOD gauge, to
  /// [PlaytestIntent.exit].
  fromAutoMod,

  /// Calls a token unit to the asker's rear-guard circle
  /// [PlaytestIntent.circle] -- the card database's numbered
  /// [PlaytestIntent.cardNo], or one called [PlaytestIntent.name]. With
  /// [PlaytestIntent.amount] 1, to every empty rear-guard circle instead.
  callToken,

  /// Takes back the asker's last move, if the last move was theirs.
  undo,

  /// Uses ability [PlaytestIntent.cards]`[0]` of the asker's card
  /// [PlaytestIntent.card], paying cost option `cards[1]` (-1 for none),
  /// answering prompt [PlaytestIntent.amount] if it fired.
  useAbility,

  /// Lets prompt [PlaytestIntent.amount] go unused.
  skipAbility,

  /// Puts away used prompt [PlaytestIntent.amount], its effect carried out.
  finishAbility,

  /// Puts the asker's hand in order, by grade and then name.
  sortHand,
}

/// One request, named and with its arguments.
///
/// The arguments are read back out by name and checked against the game
/// before anything happens, so a message that names a card the asker cannot
/// see, or a circle that is not a circle, does nothing at all.
class PlaytestIntent {
  const PlaytestIntent(
    this.kind, {
    this.card,
    this.circle,
    this.to,
    this.amount,
    this.exit,
    this.cards,
    this.name,
    this.cardNo,
  });

  final IntentKind kind;

  /// A card, by instance id.
  final int? card;

  /// The circle a unit is called to, attacks from, or is otherwise named by.
  final Circle? circle;

  /// The circle an attack is aimed at.
  final Circle? to;

  /// A number: energy, power, however many.
  final int? amount;

  /// Where a set order goes when it is taken off the table.
  final OrderExit? exit;

  /// Several cards by instance id, for a cost paid with more than one.
  final List<int>? cards;

  /// A name, for a token that is made rather than drawn.
  final String? name;

  /// A card number in the card database, for the same.
  final String? cardNo;

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    if (card != null) 'card': card,
    if (circle != null) 'circle': circle!.name,
    if (to != null) 'to': to!.name,
    if (amount != null) 'amount': amount,
    if (exit != null) 'exit': exit!.name,
    if (cards != null) 'cards': cards,
    if (name != null) 'name': name,
    if (cardNo != null) 'cardNo': cardNo,
  };

  /// Reads an intent off the wire, or nothing at all.
  ///
  /// Anything unrecognised comes back null rather than throwing: the far end
  /// is another program, possibly a newer version of this one, and a message
  /// this build cannot read is not a crash.
  static PlaytestIntent? fromJson(Map<String, Object?> json) {
    final kind = IntentKind.values
        .where((k) => k.name == json['kind'])
        .firstOrNull;
    if (kind == null) return null;
    return PlaytestIntent(
      kind,
      card: json['card'] is int ? json['card']! as int : null,
      circle: _circle(json['circle']),
      to: _circle(json['to']),
      amount: json['amount'] is int ? json['amount']! as int : null,
      exit: OrderExit.values.where((e) => e.name == json['exit']).firstOrNull,
      cards: json['cards'] is List
          ? [
              for (final id in json['cards']! as List)
                if (id is int) id,
            ]
          : null,
      name: json['name'] is String ? json['name']! as String : null,
      cardNo: json['cardNo'] is String ? json['cardNo']! as String : null,
    );
  }

  static Circle? _circle(Object? name) =>
      Circle.values.where((c) => c.name == name).firstOrNull;
}
