import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:tcg_decks/games/card_catalog.dart';
import 'package:tcg_decks/models/card_definition.dart';
import 'package:tcg_decks/playtest/abilities.dart';
import 'package:tcg_decks/playtest/net/playtest_intent.dart';
import 'package:tcg_decks/playtest/playtest_controller.dart';
import 'package:tcg_decks/playtest/playtest_state.dart';
import 'package:tcg_decks/screens/playtest_screen.dart';
import 'package:tcg_decks/store/deck_store.dart';
import 'package:tcg_decks/theme.dart';

import 'playtest_engine_test.dart' show buildDeck;
import 'playtest_net_test.dart' show seatedGame;

GameCard card(int id, String name, String effect, {int grade = 1}) => GameCard(
  id,
  CardDefinition(
    id: 'ability-$id',
    gameId: 'vanguard',
    name: name,
    attributes: {
      'grade': '$grade',
      'cardType': 'normal',
      'power': '8000',
      'shield': '5000',
      'effect': effect,
    },
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
  ),
);

Future<PlaytestController> started() async {
  final (store, deck) = await buildDeck();
  final game = PlaytestController(
    store: store,
    yourDeck: deck,
    opponentDeck: deck,
    random: Random(5),
  );
  game.confirmMulligan();
  game.confirmMulligan();
  return game;
}

/// Rides up a grade, so a grade 1 can be called, and goes to the main phase.
void toMain(PlaytestController game) {
  final side = game.state.active;
  game.ride(game.engine.rideDeckOption(side)!, fromRideDeck: true);
  while (game.state.phase != PlaytestPhase.main) {
    game.nextPhase();
  }
  game.prompts.clear();
}

void main() {
  group('reading abilities off a card', () {
    late final Map<String, String> byNumber;
    setUpAll(() {
      final cards = parseCatalog(
        File('assets/cards/vanguard.json').readAsStringSync(),
      );
      byNumber = {
        for (final c in cards)
          for (final n in c.allNumbers) n: c.attributes['effect'] ?? '',
      };
    });

    test('Varga Dragres "Tensei": its four abilities, timed and costed', () {
      final abilities = abilitiesOf(byNumber['DZ-BT17/001']!);
      expect(
        [for (final a in abilities) a.kind],
        ['CONT', 'ACT', 'AUTO', 'AUTO'],
      );
      final attack = abilities[2];
      expect(attack.zones, {'VC'});
      expect(attack.oncePerTurn, isTrue);
      expect(attack.trigger, AbilityTrigger.attacksVanguard);
      expect(attack.costs.single.counterBlast, 1);
      // The Divine Skill, behind its "[Divine Skill] - " prefix.
      expect(abilities[3].trigger, AbilityTrigger.battleEndAttacked);
      expect(abilities[1].costs.single.byHand, isNotEmpty);
    });

    test('a cost with a choice in it is two ways to pay', () {
      // Shuura: [COST][Soul-Blast 1 or Energy-Blast 3].
      final shuura = abilitiesOf(byNumber['DZ-BT17/002']!);
      final discard = shuura.first;
      expect(discard.trigger, AbilityTrigger.discarded);
      expect(discard.costs, hasLength(2));
      expect(discard.costs[0].soulBlast, 1);
      expect(discard.costs[1].energyBlast, 3);
    });

    test('an ability from the drop, set off by your vanguard', () {
      // Nabiila: [AUTO](Drop): When your ... vanguard ... is attacked,
      // [COST][bind this card].
      final drop = abilitiesOf(byNumber['DZ-BT17/049']!)[1];
      expect(drop.zones, {'Drop'});
      expect(drop.trigger, AbilityTrigger.vanguardAttacked);
      expect(drop.costs.single.bindSelf, isTrue);
    });

    test('an older card prints its cost first', () {
      final old = abilitiesOf(
        '[AUTO](VC):[Counter-Blast 1 & Soul-Blast 1] When this unit attacks '
        'a vanguard, you may pay the cost. If you do, draw a card.',
      ).single;
      expect(old.trigger, AbilityTrigger.attacksVanguard);
      expect(old.costs.single.counterBlast, 1);
      expect(old.costs.single.soulBlast, 1);
    });

    test('bullet points belong to the ability above', () {
      final list = abilitiesOf(
        '[AUTO]:When this unit is placed on (RC), perform one of the '
        'following.\n・Draw a card.\n・[Counter Charge](1).',
      );
      expect(list, hasLength(1));
      expect(list.single.text, contains('Counter Charge'));
      expect(list.single.trigger, AbilityTrigger.placedRC);
    });
  });

  group('the board asks', () {
    const placedText =
        '[AUTO](RC)[1/Turn]:When this unit is placed on (RC), '
        '[COST][Counter-Blast 1], and draw a card.';

    test('a call sets off "when placed on (RC)", and Use pays it', () async {
      final game = await started();
      final you = game.state.active;
      // Two face-up damage to pay with.
      you.damage.addAll([you.deck.removeLast(), you.deck.removeLast()]);
      toMain(game);
      final drawer = card(9001, 'Drawer', placedText);
      you.hand.add(drawer);
      you.field.remove(Circle.frontLeft);
      game.hold(drawer);
      game.placeHeld(Circle.frontLeft);

      final prompt = game.prompts.single;
      expect(prompt.card, drawer);
      expect(prompt.moment, contains('placed on (RC)'));
      final cost = prompt.ability.costs.single;
      expect(game.canPay(drawer, cost), isTrue);

      game.useAbility(drawer, prompt.ability, option: cost, prompt: prompt);
      expect(you.spentDamage, hasLength(1));
      expect(prompt.paid, isTrue);
      game.finishPrompt(prompt);
      expect(game.prompts, isEmpty);

      // [1/Turn]: a second time this turn, it does not ask.
      game.retire(you, Circle.frontLeft);
      you.drop.remove(drawer);
      you.hand.add(drawer);
      game.hold(drawer);
      game.placeHeld(Circle.frontLeft);
      expect(game.prompts, isEmpty);
    });

    test(
      'a cost that cannot be paid cannot be used; Skip lets it go',
      () async {
        final game = await started();
        final you = game.state.active;
        toMain(game);
        final drawer = card(9002, 'Drawer', placedText);
        you.hand.add(drawer);
        you.field.remove(Circle.frontRight);
        game.hold(drawer);
        game.placeHeld(Circle.frontRight);
        final prompt = game.prompts.single;
        expect(game.canPay(drawer, prompt.ability.costs.single), isFalse);
        game.skipPrompt(prompt);
        expect(game.prompts, isEmpty);
      },
    );

    test('an attack asks the attacker, and the drop answers for the '
        'vanguard it hits', () async {
      final game = await started();
      final first = game.state.active;
      while (game.state.active == first) {
        game.nextPhase();
      }
      while (game.state.phase != PlaytestPhase.battle) {
        game.nextPhase();
      }
      final attacker = game.state.active;
      final defender = game.state.inactive;
      game.prompts.clear();
      attacker.field[Circle.vanguard] = FieldUnit(
        card(
          9010,
          'Swinger',
          '[AUTO](VC):When this unit attacks a vanguard, draw a card.',
          grade: 3,
        ),
      );
      final keeper = card(
        9011,
        'Keeper',
        '[AUTO](Drop):When your vanguard is attacked, [COST][bind this card], '
            'and that unit gets [Power]+10000 until end of that battle.',
      );
      defender.drop.add(keeper);

      game.selectAttacker(Circle.vanguard);
      game.attackWithSelected(Circle.vanguard);

      final names = [for (final p in game.prompts) p.card.name];
      expect(names, containsAll(['Swinger', 'Keeper']));
      final keep = game.prompts.firstWhere((p) => p.card == keeper);
      expect(keep.sideName, defender.name);
      game.useAbility(
        keeper,
        keep.ability,
        option: keep.ability.costs.single,
        prompt: keep,
      );
      expect(defender.bind, contains(keeper));
    });

    test(
      'undo takes a paid cost back, and the ability can fire again',
      () async {
        final game = await started();
        final you = game.state.active;
        you.damage.add(you.deck.removeLast());
        toMain(game);
        final drawer = card(9003, 'Drawer', placedText);
        you.hand.add(drawer);
        you.field.remove(Circle.backLeft);
        game.hold(drawer);
        game.placeHeld(Circle.backLeft);
        final prompt = game.prompts.single;
        game.useAbility(
          drawer,
          prompt.ability,
          option: prompt.ability.costs.single,
          prompt: prompt,
        );
        expect(you.spentDamage, hasLength(1));

        game.undo();
        expect(you.spentDamage, isEmpty);
        expect(game.prompts, isEmpty);
        expect(game.abilities.usedThisTurn(drawer, prompt.ability), isFalse);
      },
    );

    testWidgets('the bar shows the ability, and Use pays', (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final (store, deck) = await buildDeck();
      await tester.pumpWidget(
        ChangeNotifierProvider<DeckStore>.value(
          value: store,
          child: MaterialApp(
            theme: buildTheme(),
            home: PlaytestScreen(
              yourDeck: deck,
              opponentDeck: deck,
              random: Random(7),
            ),
          ),
        ),
      );
      await tester.pump();
      for (var i = 0; i < 2; i += 1) {
        await tester.tap(find.text('Keep this hand'));
        await tester.pumpAndSettle();
      }
      final game = tester
          .element(find.byType(PlaytestScreen))
          .read<PlaytestController?>();
      final controller =
          game ??
          Provider.of<PlaytestController>(
            tester.element(find.byKey(const ValueKey('undo'))),
            listen: false,
          );
      final you = controller.state.active;
      you.damage.add(you.deck.removeLast());
      toMain(controller);
      final drawer = card(9004, 'Drawer', placedText);
      you.hand.add(drawer);
      you.field.remove(Circle.frontLeft);
      controller.hold(drawer);
      controller.placeHeld(Circle.frontLeft);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('ability-bar')), findsOneWidget);
      expect(find.text('Pay CB1'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ability-use-0')));
      await tester.pumpAndSettle();
      expect(you.spentDamage, hasLength(1));
      await tester.tap(find.byKey(const ValueKey('ability-done')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ability-bar')), findsNothing);
    });
  });

  test(
    'across two devices the prompt goes to its owner, who pays it',
    () async {
      final game = await seatedGame();
      final active = game.host.state.active;
      final mine = active == game.sideOne ? game.one : game.two;
      final theirs = active == game.sideOne ? game.two : game.one;
      // A grade 3 vanguard, so anything can be called; two face-up damage.
      active.field[Circle.vanguard] = FieldUnit(
        card(9020, 'Big', 'Nothing.', grade: 3),
      );
      active.damage.addAll([
        active.deck.removeLast(),
        active.deck.removeLast(),
      ]);
      game.host.state.phase = PlaytestPhase.main;
      final drawer = card(
        9021,
        'Drawer',
        '[AUTO](RC):When this unit is placed on (RC), [COST][Counter-Blast 1], '
            'and draw a card.',
      );
      active.hand.add(drawer);
      active.field.remove(Circle.frontLeft);
      game.host.broadcast();
      await pumpEventQueue();

      mine.ask(
        const PlaytestIntent(
          IntentKind.call,
          card: 9021,
          circle: Circle.frontLeft,
        ),
      );
      await pumpEventQueue();
      final prompt = mine.snapshot!.prompts.single;
      expect(prompt.cardId, 9021);
      expect(theirs.snapshot!.prompts, isEmpty);

      // Not the other player's to answer.
      theirs.ask(
        PlaytestIntent(
          IntentKind.useAbility,
          card: 9021,
          cards: const [0, 0],
          amount: prompt.id,
        ),
      );
      await pumpEventQueue();
      expect(active.spentDamage, isEmpty);

      mine.ask(
        PlaytestIntent(
          IntentKind.useAbility,
          card: 9021,
          cards: const [0, 0],
          amount: prompt.id,
        ),
      );
      await pumpEventQueue();
      expect(active.spentDamage, hasLength(1));
      expect(mine.snapshot!.prompts.single.paid, isTrue);

      mine.ask(PlaytestIntent(IntentKind.finishAbility, amount: prompt.id));
      await pumpEventQueue();
      expect(mine.snapshot!.prompts, isEmpty);
    },
  );
}
