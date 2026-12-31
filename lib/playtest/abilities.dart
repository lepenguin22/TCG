/// A card's abilities, read off its text, and the moments they wait for.
///
/// Nothing here knows what an ability does: "draw a card", "retire one of
/// your opponent's rear-guards" are the player's to carry out. What can be
/// read reliably is the shape every ability is printed in -- [AUTO](RC)
/// [1/Turn]:When this unit attacks, [COST][Counter-Blast 1], ... -- and
/// that is enough to say when one fires, where it fires from, what it
/// costs, and whether it has been used this turn. So the board can ask at
/// the right moment, pay the cost, and leave the rest to the player.
library;

/// When an [AUTO] ability fires.
enum AbilityTrigger {
  placedVC('is placed on (VC)'),
  placedRC('is placed on (RC)'),
  placedAny('is placed on (VC) or (RC)'),
  placedGC('is put on (GC)'),
  rodeUpon('is ridden upon'),
  attacks('attacks'),
  attacksVanguard('attacks a vanguard'),
  vanguardAttacks('your vanguard attacks'),
  attacked('is attacked'),
  vanguardAttacked('your vanguard is attacked'),
  boosts('boosts'),
  hits('its attack hits'),
  boostedHits('the attack it boosted hits'),
  battleEndAttacked('the battle it attacked ends'),
  battleEndBoosted('the battle it boosted ends'),
  discarded('is discarded from hand'),
  retired('is retired'),
  beginRide('your ride phase begins'),
  beginMain('your main phase begins'),
  beginBattle('your battle phase begins'),
  endTurn('your turn ends'),
  endEachTurn('a turn ends'),
  boosted('is boosted'),
  vanguardHits('your vanguard\u2019s attack hits'),
  vanguardPlaced('your vanguard is placed'),
  otherAttacks('your other unit attacks'),
  unitAttacked('your unit is attacked'),
  orderZonePlaced('is put into the order zone'),
  orderPlayed('you play an order');

  const AbilityTrigger(this.label);

  /// What the moment is, said after the card's name: "Lubna attacks".
  final String label;
}

/// One way to pay a cost: "[COST][Soul-Blast 1 or Energy-Blast 3]" is two.
class CostOption {
  const CostOption({
    this.counterBlast = 0,
    this.soulBlast = 0,
    this.energyBlast = 0,
    this.restSelf = false,
    this.retireSelf = false,
    this.selfToSoul = false,
    this.bindSelf = false,
    this.byHand = const [],
    required this.text,
  });

  final int counterBlast;
  final int soulBlast;
  final int energyBlast;
  final bool restSelf;
  final bool retireSelf;
  final bool selfToSoul;
  final bool bindSelf;

  /// The parts the board cannot pay itself -- "discard a card from hand",
  /// "[Rest] two rear-guards" -- which the player pays by hand.
  final List<String> byHand;

  /// The cost as printed.
  final String text;

  bool get isFree =>
      counterBlast == 0 &&
      soulBlast == 0 &&
      energyBlast == 0 &&
      !restSelf &&
      !retireSelf &&
      !selfToSoul &&
      !bindSelf &&
      byHand.isEmpty;
}

/// One ability, as printed.
class CardAbility {
  const CardAbility({
    required this.index,
    required this.kind,
    required this.zones,
    required this.oncePerTurn,
    required this.trigger,
    required this.costs,
    required this.text,
    required this.body,
  });

  /// Which of the card's abilities this is, counting from 0, so two
  /// abilities of one card are told apart.
  final int index;

  /// AUTO, ACT or CONT.
  final String kind;

  /// Where it works from: VC, RC, GC, Soul, Drop, Hand, Order Zone ... Empty
  /// when the card names none.
  final Set<String> zones;

  /// [1/Turn].
  final bool oncePerTurn;

  /// When an [AUTO] fires, if the board can tell.
  final AbilityTrigger? trigger;

  /// The ways to pay its cost. Empty for an ability with none.
  final List<CostOption> costs;

  /// The whole ability as printed, bullet points included.
  final String text;

  /// What follows its tags: the condition, the cost and the effect.
  final String body;

  bool get isAuto => kind == 'AUTO';
  bool get isAct => kind == 'ACT';

  /// Whether it works from [zone]. An ability that names no zone works
  /// wherever its card is when its moment comes.
  bool worksFrom(String zone) => zones.isEmpty || zones.contains(zone);
}

final _kind = RegExp(r'\[(AUTO|ACT|CONT)\]');

/// Every ability in [effect], in the order printed.
List<CardAbility> abilitiesOf(String effect) {
  final blocks = <String>[];
  for (final raw in effect.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final isBullet = line.startsWith('・') || line.startsWith('•');
    if (_kind.hasMatch(line) && !isBullet) {
      blocks.add(line);
    } else if (blocks.isNotEmpty && isBullet) {
      // "perform one of the following. / ・Draw a card." belongs to the
      // ability above it.
      blocks[blocks.length - 1] = '${blocks.last}\n$line';
    }
  }
  return [for (final (index, block) in blocks.indexed) ?_parse(index, block)];
}

CardAbility? _parse(int index, String block) {
  final match = _kind.firstMatch(block);
  if (match == null) return null;
  final kind = match.group(1)!;
  final rest = block.substring(match.end);
  final colon = rest.indexOf(':');
  final tags = colon < 0 ? '' : rest.substring(0, colon);
  final body = (colon < 0 ? rest : rest.substring(colon + 1)).trim();

  final zones = <String>{};
  for (final group in RegExp(r'\(([^)]*)\)').allMatches(tags)) {
    zones.addAll(_zones(group.group(1)!));
  }
  // "[AUTO]Order Zone:", "[ACT]Drop:", "[AUTO]Ride Deck:" -- named outside
  // any brackets.
  final bare = tags.replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), ' ');
  zones.addAll(_zones(bare));

  final once = RegExp(r'\[1/turn\]', caseSensitive: false).hasMatch(tags);
  return CardAbility(
    index: index,
    kind: kind,
    zones: zones,
    oncePerTurn: once,
    trigger: kind == 'AUTO' ? _trigger(body, zones) : null,
    costs: _costs(body),
    text: block,
    body: body,
  );
}

Set<String> _zones(String text) {
  final out = <String>{};
  for (final part in text.split(RegExp(r'[/,]'))) {
    final word = part.trim().toLowerCase();
    if (word.isEmpty) continue;
    final zone = switch (word) {
      'vc' => 'VC',
      'rc' => 'RC',
      'gc' => 'GC',
      'soul' => 'Soul',
      'drop' || 'drop zone' => 'Drop',
      'hand' => 'Hand',
      'order zone' => 'Order Zone',
      'ride deck' => 'Ride Deck',
      'damage zone' || 'damage' => 'Damage',
      'bind zone' || 'bind' => 'Bind',
      'crest zone' => 'Crest Zone',
      'g zone' => 'G Zone',
      _ => null,
    };
    if (zone != null) out.add(zone);
  }
  return out;
}

/// The moment an [AUTO] waits for, from the start of what it says.
AbilityTrigger? _trigger(String body, Set<String> zones) {
  // An older card prints its cost first: "[Counter-Blast 1] When this unit
  // attacks, ...".
  var text = body.replaceFirst(
    RegExp(r'^\[[^\]]*(\[[^\]]*\][^\]]*)*\]\s*'),
    '',
  );
  // The moment is the opening clause.
  final comma = text.indexOf(', ');
  if (comma > 0) text = text.substring(0, comma);
  final t = text.toLowerCase();
  if (!t.startsWith('when') && !t.startsWith('at ')) return null;

  if (t.contains('beginning of your ride phase')) {
    return AbilityTrigger.beginRide;
  }
  if (t.contains('beginning of your main phase')) {
    return AbilityTrigger.beginMain;
  }
  if (t.contains('beginning of your battle phase')) {
    return AbilityTrigger.beginBattle;
  }
  if (RegExp(r'at the end of (your|the) turn').hasMatch(t)) {
    return AbilityTrigger.endTurn;
  }
  if (t.contains('at the end of each turn')) return AbilityTrigger.endEachTurn;
  if (RegExp(r"your [^.]*vanguard[^.]*'s attack hits").hasMatch(t)) {
    return AbilityTrigger.vanguardHits;
  }
  if (RegExp(r'(put|placed) (into|in) (your |the )?order zone').hasMatch(t)) {
    return AbilityTrigger.orderZonePlaced;
  }
  if (RegExp(r'when you play an? (normal |blitz )?order').hasMatch(t)) {
    return AbilityTrigger.orderPlayed;
  }
  if (RegExp(r'end of the battle (that )?this unit attacked').hasMatch(t)) {
    return AbilityTrigger.battleEndAttacked;
  }
  if (RegExp(r'end of the battle (that )?this unit boosted').hasMatch(t)) {
    return AbilityTrigger.battleEndBoosted;
  }
  if (RegExp(r'attack (that )?this unit boosted hits').hasMatch(t)) {
    return AbilityTrigger.boostedHits;
  }
  if (RegExp(
    r"this unit's attack hits|the attack of this unit hits|when (it|this unit) attacks and hits|when its attack hits",
  ).hasMatch(t)) {
    return AbilityTrigger.hits;
  }
  if (RegExp(r'when (this unit|it) attacks a vanguard').hasMatch(t)) {
    return AbilityTrigger.attacksVanguard;
  }
  if (RegExp(r'when (this unit|it) attacks').hasMatch(t)) {
    return AbilityTrigger.attacks;
  }
  if (RegExp(r'when your [^.]*vanguard[^.]* attacks').hasMatch(t)) {
    return AbilityTrigger.vanguardAttacks;
  }
  if (RegExp(r'when (this unit|it) is boosted').hasMatch(t)) {
    return AbilityTrigger.boosted;
  }
  if (RegExp(r'when your [^.]*vanguard[^.]* is placed').hasMatch(t)) {
    return AbilityTrigger.vanguardPlaced;
  }
  if (RegExp(r'when (this unit|it) is attacked').hasMatch(t)) {
    return AbilityTrigger.attacked;
  }
  if (RegExp(r'when your [^.]*vanguard[^.]* is attacked').hasMatch(t)) {
    return AbilityTrigger.vanguardAttacked;
  }
  if (RegExp(r'when your (other )?[^.]*unit[^.]* attacks').hasMatch(t)) {
    return AbilityTrigger.otherAttacks;
  }
  if (RegExp(r'when your [^.]*unit[^.]* is attacked').hasMatch(t)) {
    return AbilityTrigger.unitAttacked;
  }
  if (RegExp(r'when (this unit|it) boosts').hasMatch(t)) {
    return AbilityTrigger.boosts;
  }
  if (RegExp(r'(placed|put) on \(gc\)').hasMatch(t)) {
    return AbilityTrigger.placedGC;
  }
  if (RegExp(r'rode upon|ridden upon|is ridden by|ridden by').hasMatch(t)) {
    return AbilityTrigger.rodeUpon;
  }
  if (RegExp(r'placed on \(vc\) or \(rc\)|placed on \(rc\) or \(vc\)')
      .hasMatch(t)) {
    return AbilityTrigger.placedAny;
  }
  if (RegExp(r'(this (unit|card)|when) (is )?(placed|put) on \(rc\)')
      .hasMatch(t)) {
    return AbilityTrigger.placedRC;
  }
  if (RegExp(r'(this (unit|card)|when) (is )?placed on \(vc\)|placed by riding')
      .hasMatch(t)) {
    return AbilityTrigger.placedVC;
  }
  if (RegExp(r'^when placed').hasMatch(t)) {
    // An older card: "[AUTO](RC):When placed, ...".
    if (zones.length == 1 && zones.contains('RC')) {
      return AbilityTrigger.placedRC;
    }
    if (zones.length == 1 && zones.contains('VC')) {
      return AbilityTrigger.placedVC;
    }
    return AbilityTrigger.placedAny;
  }
  if (RegExp(r'discarded from (your )?hand').hasMatch(t)) {
    return AbilityTrigger.discarded;
  }
  if (RegExp(r'when (this unit|this card|it) is retired').hasMatch(t)) {
    return AbilityTrigger.retired;
  }
  return null;
}

/// The bracketed text that follows [from] in [text], brackets inside it
/// included: "[COST][[Rest] this unit]" gives "[Rest] this unit".
String? _bracketAfter(String text, int from) {
  if (from >= text.length || text[from] != '[') return null;
  var depth = 0;
  for (var i = from; i < text.length; i += 1) {
    if (text[i] == '[') depth += 1;
    if (text[i] == ']') {
      depth -= 1;
      if (depth == 0) return text.substring(from + 1, i);
    }
  }
  return null;
}

List<CostOption> _costs(String body) {
  String? cost;
  final marker = body.indexOf('[COST]');
  if (marker >= 0) {
    cost = _bracketAfter(body, marker + '[COST]'.length);
  } else {
    // "[Counter-Blast 1 & Soul-Blast 1] When this unit attacks": an older
    // card's cost, ahead of everything.
    final first = _bracketAfter(body, 0);
    if (first != null && RegExp(r'Blast|Rest|Retire|Discard').hasMatch(first)) {
      cost = first;
    }
  }
  if (cost == null || cost.trim().isEmpty) return const [];
  return [
    for (final option in _costParts(cost, ' or ')) _option(option.trim()),
  ];
}

final _costStart = RegExp(
  r'^\s*(\[?counter-blast|\[?soul-blast|\[?energy-blast|\[rest\]|discard|'
  r'retire|put |bind|reveal|return|remove|call |choose)',
  caseSensitive: false,
);

/// [_splitTop], keeping a piece that is not a cost of its own with the one
/// before it: "bind a card from your hand or soul" is one cost, "Soul-Blast
/// 1 or Energy-Blast 3" two.
List<String> _costParts(String text, String separator) {
  final out = <String>[];
  for (final piece in _splitTop(text, separator)) {
    if (out.isNotEmpty && !_costStart.hasMatch(piece)) {
      out[out.length - 1] = '${out.last}$separator$piece';
    } else {
      out.add(piece);
    }
  }
  return out;
}

/// Splits [text] at [separator] where it is not inside brackets.
List<String> _splitTop(String text, String separator) {
  final parts = <String>[];
  var depth = 0;
  var start = 0;
  for (var i = 0; i < text.length; i += 1) {
    final c = text[i];
    if (c == '[') depth += 1;
    if (c == ']') depth -= 1;
    if (depth == 0 && text.startsWith(separator, i)) {
      parts.add(text.substring(start, i));
      start = i + separator.length;
      i += separator.length - 1;
    }
  }
  parts.add(text.substring(start));
  return parts;
}

CostOption _option(String text) {
  var cb = 0;
  var sb = 0;
  var eb = 0;
  var rest = false;
  var retire = false;
  var soul = false;
  var bind = false;
  final byHand = <String>[];
  // "Soul-Blast 1 or Energy-Blast 3" inside an "&" is handled one level up;
  // here the parts are joined by "&" or ",".
  final parts = _costParts(text, ' & ')
      .expand((p) => _costParts(p, ', '))
      .map((p) => p.trim())
      .where((p) => p.isNotEmpty);
  for (final part in parts) {
    final lower = part.toLowerCase();
    final n = int.tryParse(RegExp(r'(\d+)').firstMatch(part)?.group(1) ?? '');
    if (lower.contains('counter-blast') && n != null) {
      cb += n;
    } else if (lower.contains('soul-blast') && n != null) {
      sb += n;
    } else if (lower.contains('energy-blast') && n != null) {
      eb += n;
    } else if (RegExp(r'^\[rest\] this unit$').hasMatch(lower)) {
      rest = true;
    } else if (RegExp(r'^retire this unit$').hasMatch(lower)) {
      retire = true;
    } else if (RegExp(r'^put this (unit|card) into (your )?soul$')
        .hasMatch(lower)) {
      soul = true;
    } else if (RegExp(r'^bind this (unit|card)$').hasMatch(lower)) {
      bind = true;
    } else {
      byHand.add(part.replaceAll(RegExp(r'^\[|\]$'), ''));
    }
  }
  return CostOption(
    counterBlast: cb,
    soulBlast: sb,
    energyBlast: eb,
    restSelf: rest,
    retireSelf: retire,
    selfToSoul: soul,
    bindSelf: bind,
    byHand: byHand,
    text: text,
  );
}
