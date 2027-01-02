import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:tcg_decks/playtest/playtest_controller.dart';
import 'package:tcg_decks/playtest/playtest_state.dart';
import 'package:tcg_decks/screens/playtest_screen.dart';
import 'package:tcg_decks/store/deck_store.dart';
import 'package:tcg_decks/theme.dart';

import 'playtest_engine_test.dart' show buildStrideDeck;

/// Cards on the mat: the reader, the fanned hand and rested units.
void main() {
  Future<PlaytestController> pump(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final (store, deck) = await buildStrideDeck();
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
      await tester.pump();
    }
    return Provider.of<PlaytestController>(
      tester.element(find.byType(Scaffold)),
      listen: false,
    );
  }

  testWidgets('pointing at a unit puts it in the reader', (tester) async {
    final game = await pump(tester, const Size(1280, 800));
    expect(find.byKey(const ValueKey('card-reader')), findsNothing);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(
      tester.getCenter(find.byKey(const ValueKey('circle-Player 1-vanguard'))),
    );
    await tester.pump();

    final vanguard = game.you.field[Circle.vanguard]!.card;
    expect(find.byKey(const ValueKey('card-reader')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('card-reader')),
        matching: find.text(vanguard.name),
      ),
      findsOneWidget,
    );
  });

  testWidgets('the phases go down the side of a wide window', (tester) async {
    await pump(tester, const Size(1280, 800));
    expect(find.byKey(const ValueKey('phase-ladder')), findsOneWidget);
    expect(find.byKey(const ValueKey('phase-main')), findsOneWidget);
  });

  testWidgets('the hand sorts by grade, and every card can be tapped', (
    tester,
  ) async {
    // A small phone, and a hand big enough that the fan has to overlap.
    final game = await pump(tester, const Size(360, 640));
    final side = game.handSide;
    for (var i = 0; i < 4; i += 1) {
      game.drawCard(side);
    }
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sort-hand')));
    await tester.pump();
    final grades = [for (final card in side.hand) card.grade];
    expect(grades, [...grades]..sort());

    // However far the cards overlap, the middle of each is that card's own.
    for (final card in side.hand) {
      final slot = find.byKey(ValueKey('hand-${card.instanceId}'));
      // Past what fits, the fan scrolls: bring the card on screen first.
      await tester.ensureVisible(slot);
      await tester.pump();
      final own = slot.evaluate().single.renderObject!;
      // The topmost render object under the middle of the card.
      final hit = tester
          .hitTestOnBinding(tester.getCenter(slot))
          .path
          .firstWhere((entry) => entry.target is RenderObject);
      RenderObject? node = hit.target as RenderObject;
      while (node != null && !identical(node, own)) {
        node = node.parent;
      }
      expect(node, isNotNull, reason: card.name);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('a rested unit is turned sideways', (tester) async {
    final game = await pump(tester, const Size(1280, 800));
    final vanguard = game.you.field[Circle.vanguard]!;
    vanguard.rested = true;
    game.setEnergy(game.you, game.you.energy);
    await tester.pump();
    expect(
      find.byKey(ValueKey('rested-${vanguard.card.instanceId}')),
      findsOneWidget,
    );
  });
}
