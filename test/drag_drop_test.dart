import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:tcg_decks/playtest/playtest_controller.dart';
import 'package:tcg_decks/playtest/playtest_state.dart';
import 'package:tcg_decks/screens/playtest_screen.dart';
import 'package:tcg_decks/store/deck_store.dart';
import 'package:tcg_decks/theme.dart';

import 'abilities_test.dart' show card, toMain;
import 'playtest_engine_test.dart' show buildDeck;

/// Cards dragged out of the hand onto the mat, and the prompt in its middle.
void main() {
  Future<PlaytestController> pump(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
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
    return Provider.of<PlaytestController>(
      tester.element(find.byType(Scaffold)),
      listen: false,
    );
  }

  /// Drags [held] out of the hand, upward first, and lets go over [target].
  Future<void> dragTo(WidgetTester tester, GameCard held, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    final from = tester.getCenter(
      find.byKey(ValueKey('hand-${held.instanceId}')),
    );
    final gesture = await tester.startGesture(from);
    await gesture.moveBy(const Offset(0, -30));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(target));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
  }

  Finder circle(PlaytestSide side, Circle circle) =>
      find.byKey(ValueKey('circle-${side.name}-${circle.name}'));

  for (final (name, size) in [
    ('a phone', const Size(390, 844)),
    ('a desktop window', const Size(1280, 800)),
  ]) {
    testWidgets('on $name, a unit dragged to a circle is called there', (
      tester,
    ) async {
      final game = await pump(tester, size);
      toMain(game);
      final you = game.state.active;
      final unit = card(9100, 'Dragged', '');
      you.hand.add(unit);
      you.field.remove(Circle.frontLeft);
      game.setEnergy(you, you.energy);
      await tester.pumpAndSettle();

      await dragTo(tester, unit, circle(you, Circle.frontLeft));

      expect(you.field[Circle.frontLeft]?.card, unit);
      expect(you.hand, isNot(contains(unit)));
    });
  }

  testWidgets('a card dragged to the drop is discarded', (tester) async {
    final game = await pump(tester, const Size(1280, 800));
    toMain(game);
    final you = game.state.active;
    final unit = card(9101, 'Discarded', '');
    you.hand.add(unit);
    game.setEnergy(you, you.energy);
    await tester.pumpAndSettle();

    final drop = find.descendant(
      of: find.byKey(ValueKey('piles-${you.name}')),
      matching: find.text('Drop'),
    );
    await dragTo(tester, unit, drop);

    expect(you.drop, contains(unit));
    expect(you.hand, isNot(contains(unit)));
  });

  testWidgets('in the ride phase, a card dragged to the vanguard rides', (
    tester,
  ) async {
    final game = await pump(tester, const Size(1280, 800));
    final you = game.state.active;
    expect(game.state.phase, PlaytestPhase.ride);
    final next = card(9102, 'Next Grade', '');
    you.hand.add(next);
    game.setEnergy(you, you.energy);
    await tester.pumpAndSettle();

    await dragTo(tester, next, circle(you, Circle.vanguard));

    expect(you.vanguard?.card, next);
  });

  testWidgets('a card that cannot go somewhere is not put there', (
    tester,
  ) async {
    final game = await pump(tester, const Size(1280, 800));
    toMain(game);
    final you = game.state.active;
    final unit = card(9103, 'Too Big', '', grade: 3);
    you.hand.add(unit);
    you.field.remove(Circle.frontLeft);
    game.setEnergy(you, you.energy);
    await tester.pumpAndSettle();

    // A grade 3 over a grade 1 vanguard cannot be called.
    await dragTo(tester, unit, circle(you, Circle.frontLeft));
    expect(you.field[Circle.frontLeft], isNull);
    expect(you.hand, contains(unit));
  });

  testWidgets('a shield dragged to the guardian circle guards', (tester) async {
    final game = await pump(tester, const Size(1280, 800));
    // Turn one does not attack, so hand the turn over and take it back.
    for (var turn = 0; turn < 2; turn += 1) {
      final started = game.state.active;
      for (var i = 0; i < 8 && game.state.active == started; i += 1) {
        game.nextPhase();
      }
    }
    game.state.phase = PlaytestPhase.battle;
    game.selectAttacker(Circle.vanguard);
    game.attackWithSelected(Circle.vanguard);
    expect(game.stage, PlaytestStage.guarding);
    final shield = game.handSide.hand.firstWhere((c) => c.shield > 0);
    final before = game.state.attack!.defence;
    await tester.pumpAndSettle();

    await dragTo(tester, shield, find.byKey(const ValueKey('guardian-circle')));

    expect(game.state.attack!.defence, before + shield.shield);
  });

  testWidgets('a wide board asks in the middle of the mat, and folds away', (
    tester,
  ) async {
    final game = await pump(tester, const Size(1280, 800));
    final you = game.state.active;
    you.damage.add(you.deck.removeLast());
    toMain(game);
    final drawer = card(
      9104,
      'Drawer',
      '[AUTO](RC)[1/Turn]:When this unit is placed on (RC), '
          '[COST][Counter-Blast 1], and draw a card.',
    );
    you.hand.add(drawer);
    you.field.remove(Circle.frontLeft);
    game.hold(drawer);
    game.placeHeld(Circle.frontLeft);
    await tester.pumpAndSettle();

    final prompt = find.byKey(const ValueKey('centre-prompt'));
    expect(prompt, findsOneWidget);
    expect(
      find.descendant(
        of: prompt,
        matching: find.byKey(const ValueKey('ability-bar')),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('ability-fold')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ability-bar')), findsNothing);
    expect(find.text('1 ability waiting'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('ability-fold')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ability-use-0')));
    await tester.pumpAndSettle();
    expect(you.spentDamage, hasLength(1));
  });
}
