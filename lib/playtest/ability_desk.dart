/// Abilities on the board: which fire when, what they cost, and paying it.
///
/// The engine records each moment an ability could be waiting for -- a unit
/// placed, an attack, a hit, a phase starting -- and the desk matches those
/// against every card's [AUTO] abilities, by what the card's own text says.
/// Each match is a prompt the player answers: use it, and the desk pays the
/// cost it can pay; skip it, and it goes. The effect is the player's.
library;

import 'abilities.dart';
import 'playtest_state.dart';

/// Something that happened on the board that an ability could answer.
enum MomentKind {
  placed,
  rodeUpon,
  attacks,
  boosts,
  attacked,
  hit,
  battleEnd,
  guardian,
  discarded,
  retired,
  orderZone,
  orderPlayed,
  phase,
  turnEnd,
}

class BoardMoment {
  const BoardMoment(
    this.kind,
    this.side, {
    this.card,
    this.circle,
    this.other,
    this.vsVanguard = false,
    this.phase,
  });

  final MomentKind kind;

  /// Whose card the moment is about: the attacker's for an attack, the
  /// defender's for "is attacked".
  final PlaytestSide side;
  final GameCard? card;
  final Circle? circle;

  /// The booster of an attack, the card that rode onto a ridden one.
  final GameCard? other;
  final bool vsVanguard;
  final PlaytestPhase? phase;
}

/// An [AUTO] ability that has fired and waits for its player.
class AbilityPrompt {
  AbilityPrompt({
    required this.id,
    required this.sideName,
    required this.card,
    required this.ability,
    required this.moment,
  });

  final int id;
  final String sideName;
  final GameCard card;
  final CardAbility ability;

  /// What set it off, in words: "Lubna attacks".
  final String moment;

  /// Paid, and waiting on the player to carry out what it does.
  bool paid = false;

  /// The cost paid, in words, once [paid].
  String? paidWith;
}

/// Where a card is, for whether an ability works from there.
typedef CardPlace = ({GameCard card, String zone, Circle? circle});

/// Every card of [side] that an ability could be on, and where.
List<CardPlace> placesOf(PlaytestSide side, {PendingAttack? attack}) => [
  for (final entry in side.field.entries) ...[
    (
      card: entry.value.card,
      zone: entry.key == Circle.vanguard ? 'VC' : 'RC',
      circle: entry.key,
    ),
    if (entry.value.legionMate != null)
      (card: entry.value.legionMate!, zone: 'VC', circle: entry.key),
  ],
  for (final card in side.soul) (card: card, zone: 'Soul', circle: null),
  for (final card in side.drop) (card: card, zone: 'Drop', circle: null),
  for (final card in side.hand) (card: card, zone: 'Hand', circle: null),
  for (final card in side.orderZone)
    (card: card, zone: 'Order Zone', circle: null),
  for (final card in side.damage) (card: card, zone: 'Damage', circle: null),
  for (final card in side.bind) (card: card, zone: 'Bind', circle: null),
  if (attack != null && attack.targetSide == side)
    for (final card in attack.guardians) (card: card, zone: 'GC', circle: null),
];

/// Where [card] is now on [side], if anywhere an ability can be.
CardPlace? placeOf(PlaytestSide side, GameCard card, {PendingAttack? attack}) =>
    placesOf(side, attack: attack).where((p) => p.card == card).firstOrNull;

class AbilityDesk {
  /// The prompts waiting, oldest first.
  final List<AbilityPrompt> prompts = [];

  /// "instance:ability" for every [1/Turn] ability used this turn.
  final Set<String> _used = {};
  int _turn = -1;
  int _nextId = 1;

  /// Abilities read off each card's text, kept so a card is read once.
  static final Map<String, List<CardAbility>> _read = {};

  static List<CardAbility> abilitiesFor(GameCard card) => _read.putIfAbsent(
    card.card.id + (card.card.attributes['effect'] ?? '').hashCode.toString(),
    () => abilitiesOf(card.card.attributes['effect'] ?? ''),
  );

  static String _key(GameCard card, CardAbility ability) =>
      '${card.instanceId}:${ability.index}';

  bool usedThisTurn(GameCard card, CardAbility ability) =>
      ability.oncePerTurn && _used.contains(_key(card, ability));

  void _newTurn(PlaytestState state) {
    if (_turn == state.turn) return;
    _turn = state.turn;
    _used.clear();
  }

  /// Turns [moments] into prompts, and empties the list.
  void collect(PlaytestState state, List<BoardMoment> moments) {
    _newTurn(state);
    for (final moment in moments) {
      for (final (card, ability) in _matches(state, moment)) {
        if (usedThisTurn(card, ability)) continue;
        final already = prompts.any(
          (p) =>
              !p.paid &&
              p.card == card &&
              p.ability.index == ability.index &&
              p.moment == _describe(card, ability),
        );
        if (already) continue;
        prompts.add(
          AbilityPrompt(
            id: _nextId++,
            sideName: _ownerOf(state, card)?.name ?? moment.side.name,
            card: card,
            ability: ability,
            moment: _describe(card, ability),
          ),
        );
      }
    }
    moments.clear();
  }

  String _describe(GameCard card, CardAbility ability) =>
      '${card.name} \u2014 ${ability.trigger?.label ?? 'ability'}';

  PlaytestSide? _ownerOf(PlaytestState state, GameCard card) {
    for (final side in [state.you, state.opponent]) {
      if (placeOf(side, card, attack: state.attack) != null) return side;
    }
    return null;
  }

  /// Every (card, ability) a moment sets off.
  Iterable<(GameCard, CardAbility)> _matches(
    PlaytestState state,
    BoardMoment m,
  ) sync* {
    final side = m.side;

    Iterable<(GameCard, CardAbility)> own(
      GameCard? card,
      Set<AbilityTrigger> triggers, {
      String? zone,
    }) sync* {
      if (card == null) return;
      final where = zone ?? placeOf(side, card, attack: state.attack)?.zone;
      for (final ability in abilitiesFor(card)) {
        if (!ability.isAuto || !triggers.contains(ability.trigger)) continue;
        if (where != null && !ability.worksFrom(where)) continue;
        yield (card, ability);
      }
    }

    // Abilities on the player's other cards that watch for this, from the
    // zone they name: "[AUTO](RC):When your vanguard attacks".
    Iterable<(GameCard, CardAbility)> watchers(
      PlaytestSide whose,
      Set<AbilityTrigger> triggers, {
      GameCard? except,
    }) sync* {
      for (final place in placesOf(whose, attack: state.attack)) {
        if (place.card == except) continue;
        for (final ability in abilitiesFor(place.card)) {
          if (!ability.isAuto || !triggers.contains(ability.trigger)) continue;
          if (ability.zones.isEmpty || !ability.worksFrom(place.zone)) {
            continue;
          }
          yield (place.card, ability);
        }
      }
    }

    String? zoneOf(Circle? c) =>
        c == null ? null : (c == Circle.vanguard ? 'VC' : 'RC');

    switch (m.kind) {
      case MomentKind.placed:
        final zone = zoneOf(m.circle);
        yield* own(m.card, {
          if (zone == 'RC') AbilityTrigger.placedRC,
          if (zone == 'VC') AbilityTrigger.placedVC,
          AbilityTrigger.placedAny,
        }, zone: zone);
        if (zone == 'VC') {
          yield* watchers(side, {
            AbilityTrigger.vanguardPlaced,
          }, except: m.card);
        }
      case MomentKind.rodeUpon:
        yield* own(m.card, {AbilityTrigger.rodeUpon});
      case MomentKind.attacks:
        yield* own(m.card, {
          AbilityTrigger.attacks,
          if (m.vsVanguard) AbilityTrigger.attacksVanguard,
        }, zone: zoneOf(m.circle));
        if (m.circle == Circle.vanguard) {
          yield* watchers(side, {
            AbilityTrigger.vanguardAttacks,
          }, except: m.card);
        }
        yield* watchers(side, {AbilityTrigger.otherAttacks}, except: m.card);
      case MomentKind.boosts:
        yield* own(m.card, {AbilityTrigger.boosts}, zone: 'RC');
        yield* own(m.other, {AbilityTrigger.boosted});
      case MomentKind.attacked:
        yield* own(m.card, {AbilityTrigger.attacked}, zone: zoneOf(m.circle));
        if (m.circle == Circle.vanguard) {
          yield* watchers(side, {
            AbilityTrigger.vanguardAttacked,
          }, except: m.card);
        }
        yield* watchers(side, {AbilityTrigger.unitAttacked}, except: m.card);
      case MomentKind.hit:
        yield* own(m.card, {AbilityTrigger.hits}, zone: zoneOf(m.circle));
        yield* own(m.other, {AbilityTrigger.boostedHits}, zone: 'RC');
        if (m.circle == Circle.vanguard) {
          yield* watchers(side, {AbilityTrigger.vanguardHits}, except: m.card);
        }
      case MomentKind.battleEnd:
        yield* own(m.card, {AbilityTrigger.battleEndAttacked});
        yield* own(m.other, {AbilityTrigger.battleEndBoosted});
      case MomentKind.guardian:
        yield* own(m.card, {AbilityTrigger.placedGC}, zone: 'GC');
      case MomentKind.discarded:
        yield* own(m.card, {AbilityTrigger.discarded});
      case MomentKind.retired:
        yield* own(m.card, {AbilityTrigger.retired});
      case MomentKind.orderZone:
        yield* own(m.card, {AbilityTrigger.orderZonePlaced});
      case MomentKind.orderPlayed:
        yield* watchers(side, {AbilityTrigger.orderPlayed});
      case MomentKind.phase:
        final trigger = switch (m.phase) {
          PlaytestPhase.ride => AbilityTrigger.beginRide,
          PlaytestPhase.main => AbilityTrigger.beginMain,
          PlaytestPhase.battle => AbilityTrigger.beginBattle,
          _ => null,
        };
        if (trigger != null) yield* watchers(side, {trigger});
      case MomentKind.turnEnd:
        yield* watchers(side, {
          AbilityTrigger.endTurn,
          AbilityTrigger.endEachTurn,
        });
        final foe = side == state.you ? state.opponent : state.you;
        yield* watchers(foe, {AbilityTrigger.endEachTurn});
    }
  }

  /// The [ACT] abilities [side] could use now, wherever their cards are.
  List<(GameCard, CardAbility, String)> acts(
    PlaytestState state,
    PlaytestSide side,
  ) => [
    for (final place in placesOf(side, attack: state.attack))
      for (final ability in abilitiesFor(place.card))
        if (ability.isAct &&
            (ability.zones.isEmpty
                ? place.zone == 'VC' || place.zone == 'RC'
                : ability.worksFrom(place.zone)) &&
            !usedThisTurn(place.card, ability))
          (place.card, ability, place.zone),
  ];

  /// Whether [option] can be paid by [side] for [card] now.
  static bool canPay(PlaytestSide side, GameCard card, CostOption option) {
    final faceUp = side.damage
        .where((c) => !side.spentDamage.contains(c.instanceId))
        .length;
    if (faceUp < option.counterBlast) return false;
    if (side.soul.length < option.soulBlast) return false;
    if (side.energy < option.energyBlast) return false;
    final circle = _circleOf(side, card);
    if (option.restSelf &&
        (circle == null || (side.field[circle]?.rested ?? true))) {
      return false;
    }
    if ((option.retireSelf || option.selfToSoul) &&
        circle == null &&
        !(option.selfToSoul && side.hand.contains(card))) {
      return false;
    }
    if (option.bindSelf &&
        !side.soul.contains(card) &&
        !side.drop.contains(card)) {
      return false;
    }
    return true;
  }

  static Circle? _circleOf(PlaytestSide side, GameCard card) => side
      .field
      .entries
      .where((e) => e.value.card == card)
      .map((e) => e.key)
      .firstOrNull;

  /// Marks [ability] used, for [1/Turn].
  void markUsed(PlaytestState state, GameCard card, CardAbility ability) {
    _newTurn(state);
    if (ability.oncePerTurn) _used.add(_key(card, ability));
  }

  void drop(AbilityPrompt prompt) => prompts.remove(prompt);

  /// The next number for a prompt this desk did not make from a moment: an
  /// [ACT] used, which shows in the bar like a prompt does.
  int takeId() => _nextId++;

  /// "instance:ability" for every spent [1/Turn] ability on [cards].
  List<String> spentOn(Iterable<GameCard> cards) {
    final ids = {for (final c in cards) '${c.instanceId}:'};
    return [
      for (final key in _used)
        if (ids.any(key.startsWith)) key,
    ];
  }

  /// What [1/Turn] abilities are spent, for undo to put back.
  ({Set<String> used, int turn}) get spent => (used: {..._used}, turn: _turn);

  set spent(({Set<String> used, int turn}) value) {
    _used
      ..clear()
      ..addAll(value.used);
    _turn = value.turn;
  }

  /// Forgets every prompt: for a game taken back to before they fired.
  void clear() => prompts.clear();
}

/// What paying a cost does to the board, given the moves to make it with.
/// The engine passes its own; the desk does not know the engine.
class CostPayer {
  const CostPayer({
    required this.counterBlast,
    required this.soulBlast,
    required this.energyBlast,
    required this.rest,
    required this.retire,
    required this.unitToSoul,
    required this.handToSoul,
    required this.bind,
  });

  final void Function(PlaytestSide side, int count) counterBlast;
  final void Function(PlaytestSide side, GameCard card) soulBlast;
  final void Function(PlaytestSide side, int count) energyBlast;
  final void Function(PlaytestSide side, Circle circle) rest;
  final void Function(PlaytestSide side, Circle circle) retire;
  final void Function(PlaytestSide side, Circle circle) unitToSoul;
  final void Function(PlaytestSide side, GameCard card) handToSoul;
  final void Function(PlaytestSide side, GameCard card) bind;

  /// Pays [option] for [card]. False, and nothing paid, if it cannot be.
  bool pay(PlaytestSide side, GameCard card, CostOption option) {
    if (!AbilityDesk.canPay(side, card, option)) return false;
    if (option.counterBlast > 0) counterBlast(side, option.counterBlast);
    // The soul's oldest cards first: the bottom of the pile.
    for (final soul in side.soul.take(option.soulBlast).toList()) {
      soulBlast(side, soul);
    }
    if (option.energyBlast > 0) energyBlast(side, option.energyBlast);
    final circle = AbilityDesk._circleOf(side, card);
    if (option.restSelf && circle != null) rest(side, circle);
    if (option.bindSelf) bind(side, card);
    if (option.selfToSoul) {
      if (circle != null) {
        unitToSoul(side, circle);
      } else {
        handToSoul(side, card);
      }
    }
    if (option.retireSelf && circle != null) retire(side, circle);
    return true;
  }
}
