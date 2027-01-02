import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tcg_decks/models/card_definition.dart';
import 'package:tcg_decks/playtest/net/playtest_host.dart';
import 'package:tcg_decks/playtest/net/playtest_intent.dart';
import 'package:tcg_decks/playtest/net/playtest_transport.dart';
import 'package:tcg_decks/playtest/net/remote_board.dart';
import 'package:tcg_decks/playtest/playtest_engine.dart';
import 'package:tcg_decks/playtest/playtest_state.dart';
import 'package:tcg_decks/screens/remote_board_view.dart';
import 'package:tcg_decks/theme.dart';

import 'abilities_test.dart' show card;
import 'playtest_engine_test.dart' show buildDeck;

/// A board on a device, with the game running on another one.
Future<({PlaytestHost host, RemoteBoard mine, RemoteBoard theirs})>
hosted() async {
  final (store, deck) = await buildDeck();
  final engine = PlaytestEngine.startFromItems(
    yourItems: store.viewOf(deck).items,
    opponentItems: store.viewOf(deck).items,
    yourName: 'Player 1',
    opponentName: 'Player 2',
    random: Random(7),
  );
  final host = PlaytestHost(engine);
  final (hostOne, deviceOne) = LoopbackTransport.pair();
  final (hostTwo, deviceTwo) = LoopbackTransport.pair();
  final mine = RemoteBoard(transport: deviceOne, gameId: 'vanguard');
  final theirs = RemoteBoard(transport: deviceTwo, gameId: 'vanguard');
  host
    ..seat(engine.state.you, hostOne)
    ..seat(engine.state.opponent, hostTwo);
  return (host: host, mine: mine, theirs: theirs);
}

/// Whether the table card under [key] is drawn on its side.
bool rested(String key) => find
    .descendant(
      of: find.byKey(ValueKey(key)),
      matching: find.byType(RotatedBox),
    )
    .evaluate()
    .isNotEmpty;

Future<void> pumpBoard(WidgetTester tester, RemoteBoard board) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(),
      home: Scaffold(
        body: RemoteBoardView(board: board, onLeave: () {}),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Scrolls [finder] on screen, then taps it: the board is taller than the
/// test window, and whatever is at the far end of it is below the fold.
Future<void> tapOn(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
}

void main() {
  testWidgets('it opens on the opening hand', (tester) async {
    final game = await hosted();
    await pumpBoard(tester, game.mine);

    expect(find.text('Your opening hand'), findsOneWidget);
    expect(find.text('Keep this hand'), findsOneWidget);
  });

  testWidgets('keeping the hand waits for the other player', (tester) async {
    final game = await hosted();
    await pumpBoard(tester, game.mine);

    await tester.tap(find.text('Keep this hand'));
    await tester.pumpAndSettle();

    // Nothing moves until both openings are settled, which is the one thing
    // a game across two devices has that a game on one does not: waiting.
    expect(find.text('Your opening hand'), findsOneWidget);

    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await tester.pumpAndSettle();
    expect(find.text('Your opening hand'), findsNothing);
  });

  testWidgets('the board draws both sides from one snapshot', (tester) async {
    final game = await hosted();
    game.mine.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await pumpBoard(tester, game.mine);

    // Both vanguards stood up at the start, and both are on the board.
    expect(find.byKey(const ValueKey('my-vanguard')), findsOneWidget);
    expect(find.byKey(const ValueKey('their-vanguard')), findsOneWidget);
    expect(find.textContaining('Player 1 (you)'), findsOneWidget);
    expect(find.text('Player 2'), findsOneWidget);
    // Five cards in hand, each of them a card this player can read.
    expect(find.byKey(const ValueKey('hand-1')), findsNothing);
    expect(
      tester.widgetList(find.byType(GestureDetector)).length,
      greaterThan(6),
      reason: 'the board is tappable',
    );
  });

  testWidgets('the phase bar follows the game', (tester) async {
    final game = await hosted();
    game.mine.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await pumpBoard(tester, game.mine);

    final lit = tester.widget<Text>(
      find.byKey(const ValueKey('remote-phase-ride')),
    );
    expect(lit.style!.color, AppColors.bg, reason: 'the ride phase is lit');

    await tester.tap(find.widgetWithText(FilledButton, 'Next'));
    await tester.pumpAndSettle();

    final now = tester.widget<Text>(
      find.byKey(const ValueKey('remote-phase-main')),
    );
    expect(now.style!.color, AppColors.bg);
  });

  testWidgets('the player who is not playing is told so', (tester) async {
    final game = await hosted();
    game.mine.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await pumpBoard(tester, game.theirs);

    expect(find.textContaining('Waiting for Player 1'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Next'), findsNothing);
  });

  testWidgets('the board fits a small phone', (tester) async {
    // The board you play alone is swept across four sizes; this one is new
    // and gets the same treatment at the tightest of them.
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final game = await hosted();
    await pumpBoard(tester, game.mine);
    expect(tester.takeException(), isNull, reason: 'the opening hand');

    await tester.tap(find.text('Keep this hand'));
    await tester.pumpAndSettle();
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'the board');

    // And through a turn, which is where the attack banner and the checks
    // turn up and the strip between the boards has the most in it.
    for (var i = 0; i < 6; i += 1) {
      final next = find.widgetWithText(FilledButton, 'Next');
      if (next.evaluate().isEmpty) break;
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'after step $i');
    }
  });

  testWidgets('a card played on one board shows up on the other', (
    tester,
  ) async {
    final game = await hosted();
    game.mine.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await tester.pump();

    // Player 1 rides, from the other device's seat.
    final riding = game.host.state.you.rideDeck.firstWhere(
      (card) => card.grade == 1,
    );
    game.mine.ask(PlaytestIntent(IntentKind.ride, card: riding.instanceId));

    // The far board is looking at it as the opponent's vanguard.
    await pumpBoard(tester, game.theirs);
    expect(find.text(riding.name), findsWidgets);
  });

  testWidgets('a set order sits in the order zone on both boards', (
    tester,
  ) async {
    // A phone's worth of room, so the strip of piles is not under the hand.
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final game = await hosted();
    game.mine.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await tester.pump();

    final you = game.host.state.you;
    // An id far above anything the engine hands out, so it is this card the
    // board finds and not whatever else the counter reached.
    final order = GameCard(
      900760,
      CardDefinition(
        id: 'catalog:test-set-order',
        gameId: 'vanguard',
        name: 'Pinned Product',
        attributes: const {'grade': '1', 'cardType': 'order-set'},
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );
    you.hand.add(order);
    game.mine.ask(
      PlaytestIntent(IntentKind.playSetOrder, card: order.instanceId),
    );

    // The other player's board says what is set, since they are playing
    // under it too.
    await pumpBoard(tester, game.theirs);
    expect(
      find.byKey(const ValueKey('remote-pile-their-Orders')),
      findsOneWidget,
    );
    // On the table against the field, too, where it can be read without
    // opening anything; tapping it opens the pile, with nothing to move.
    expect(find.byKey(const ValueKey('remote-order-their-0')), findsOneWidget);
    expect(find.text('ORDERS 1'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('remote-order-their-0')));
    await tester.pumpAndSettle();
    expect(find.text('Player 1’s Orders (1)'), findsOneWidget);
    expect(find.byKey(const ValueKey('move-order-900760')), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // And its owner can take it off the table again.
    await pumpBoard(tester, game.mine);
    // Tapping your own order opens what can be done with it: resting it
    // first, which turns it on its side on both boards.
    await tapOn(tester, find.byKey(const ValueKey('remote-order-my-0')));
    await tester.pumpAndSettle();
    expect(find.text('Pinned Product'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('remote-order-rest')));
    await tester.pumpAndSettle();
    expect(you.isRestedOrder(order), isTrue);
    expect(rested('remote-order-my-0'), isTrue);
    await pumpBoard(tester, game.theirs);
    expect(rested('remote-order-their-0'), isTrue);

    await pumpBoard(tester, game.mine);
    await tapOn(tester, find.byKey(const ValueKey('remote-order-my-0')));
    await tester.pumpAndSettle();
    expect(find.text('Stand it'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('remote-order-rest')));
    await tester.pumpAndSettle();
    expect(you.isRestedOrder(order), isFalse);
    expect(rested('remote-order-my-0'), isFalse);

    // The list behind the pile still moves it, too.
    await tapOn(tester, find.byKey(const ValueKey('remote-pile-my-Orders')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('move-order-900760')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('remote-order-exit-soul')));
    await tester.pumpAndSettle();

    expect(you.orderZone, isEmpty);
    expect(you.soul, contains(order));
  });

  testWidgets('a stride crest sits on the table on both boards', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final game = await hosted();
    game.mine.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await tester.pump();

    GameCard crest(int id, String name, String type) => GameCard(
      id,
      CardDefinition(
        id: 'catalog:test-$id',
        gameId: 'vanguard',
        name: name,
        attributes: {'grade': '0', 'cardType': type},
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );
    final you = game.host.state.you;
    you.crestZone
      ..add(crest(900770, 'Energy Generator', 'ride-deck-crest'))
      ..add(crest(900771, 'Nightrose', 'crest'));
    game.host.broadcast();

    for (final (board, whose) in [(game.theirs, 'my'), (game.mine, 'their')]) {
      // Each board names the other's table "their", and its own "my".
      final key = whose == 'my' ? 'their' : 'my';
      await pumpBoard(tester, board);
      expect(find.byKey(ValueKey('remote-crest-$key-0')), findsOneWidget);
      // The Energy Generator stays in its pile: its energy is a number on
      // the board already.
      expect(find.byKey(ValueKey('remote-crest-$key-1')), findsNothing);
      expect(find.text('CREST'), findsOneWidget);

      await tapOn(tester, find.byKey(ValueKey('remote-crest-$key-0')));
      await tester.pumpAndSettle();
      expect(find.text('Player 1’s Crest (2)'), findsOneWidget);
      expect(find.text('Energy Generator'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('a board with nothing on the table draws no strip', (
    tester,
  ) async {
    final game = await hosted();
    game.mine.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await pumpBoard(tester, game.mine);

    expect(find.byKey(const ValueKey('remote-table-my')), findsNothing);
    expect(find.byKey(const ValueKey('remote-table-their')), findsNothing);
  });

  testWidgets('your heal asks which damage it takes', (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final game = await hosted();
    game.mine.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await tester.pump();

    final you = game.host.state.you;
    final foe = game.host.state.opponent;
    you.damage.addAll(you.deck.sublist(0, 2));
    you.deck.removeRange(0, 2);
    foe.damage.addAll(foe.deck.sublist(0, 2));
    foe.deck.removeRange(0, 2);
    final older = you.damage.first;
    final heal = GameCard(
      900810,
      CardDefinition(
        id: 'catalog:test-heal',
        gameId: 'vanguard',
        name: 'Healer',
        attributes: const {
          'grade': '0',
          'cardType': 'trigger',
          'trigger': 'heal',
          'power': '5000',
          'shield': '20000',
        },
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );
    you.deck.add(heal);
    game.host.engine.dealDamage(you);
    game.host.broadcast();

    await pumpBoard(tester, game.mine);
    expect(find.byKey(const ValueKey('remote-heal-sheet')), findsOneWidget);
    await tester.tap(
      find.byKey(ValueKey('remote-heal-choice-${older.instanceId}')),
    );
    await tester.pumpAndSettle();
    expect(you.drop, contains(older));
    expect(you.damage, isNot(contains(older)));

    await tester.tap(find.byKey(const ValueKey('remote-heal-done')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('remote-heal-sheet')), findsNothing);

    // Not asked again, but the heal in the trigger zone opens it.
    await pumpBoard(tester, game.mine);
    expect(find.byKey(const ValueKey('remote-heal-sheet')), findsNothing);

    // And the other player is never asked about it.
    await pumpBoard(tester, game.theirs);
    expect(find.byKey(const ValueKey('remote-heal-sheet')), findsNothing);
  });

  testWidgets('a soul card is bound, and moved on again', (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final game = await hosted();
    game.mine.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await tester.pump();
    final you = game.host.state.you;
    game.host.engine.soulCharge(you, 1);
    game.host.broadcast();
    final card = you.soul.last;

    await pumpBoard(tester, game.mine);
    await tapOn(tester, find.byKey(const ValueKey('remote-pile-my-Soul')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('soul-card-${card.instanceId}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('remote-bind-${card.instanceId}')));
    await tester.pumpAndSettle();
    expect(you.bind, [card]);
    // On the table against your field.
    expect(find.byKey(const ValueKey('remote-bind-my-0')), findsOneWidget);
    expect(find.text('BIND 1'), findsOneWidget);

    // The other player sees it bound, on the table too, and cannot move it.
    await pumpBoard(tester, game.theirs);
    expect(find.byKey(const ValueKey('remote-bind-their-0')), findsOneWidget);
    await tapOn(tester, find.byKey(const ValueKey('remote-pile-their-Bind')));
    await tester.pumpAndSettle();
    expect(find.text(card.name), findsWidgets);
    expect(find.byKey(ValueKey('move-bound-${card.instanceId}')), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await pumpBoard(tester, game.mine);
    await tapOn(tester, find.byKey(const ValueKey('remote-pile-my-Bind')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('move-bound-${card.instanceId}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('remote-unbind-drop')));
    await tester.pumpAndSettle();
    expect(you.bind, isEmpty);
    expect(you.drop, contains(card));
  });

  testWidgets('your vanguard D-Legions from its sheet', (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final game = await hosted();
    game.mine.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await tester.pump();
    final state = game.host.state;
    final active = state.active;
    final board = active == state.you ? game.mine : game.theirs;
    final other = active == state.you ? game.theirs : game.mine;
    GameCard card(int id, String name, Map<String, String> attributes) =>
        GameCard(
          id,
          CardDefinition(
            id: 'remote-legion-$id',
            gameId: 'vanguard',
            name: name,
            attributes: attributes,
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );
    active.field[Circle.vanguard] = FieldUnit(
      card(990201, 'Knuckle', {
        'grade': '3',
        'cardType': 'normal',
        'power': '13000',
        'effect': '[ACT](VC):[D-Legion]"Slash" (...)',
      }),
    );
    state.inactive.field[Circle.vanguard] = FieldUnit(
      card(990202, 'Theirs', {'grade': '3', 'cardType': 'normal'}),
    );
    final mate = card(990203, 'Slash', {
      'grade': '2',
      'cardType': 'normal',
      'power': '10000',
    });
    active.deck.insert(0, mate);
    active.drop.addAll([
      for (var i = 0; i < 4; i += 1)
        card(990210 + i, 'Filler $i', {'grade': '1', 'cardType': 'normal'}),
    ]);
    state.phase = PlaytestPhase.main;
    game.host.broadcast();

    await pumpBoard(tester, board);
    await tester.tap(find.byKey(const ValueKey('my-vanguard')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('remote-d-legion')));
    await tester.pumpAndSettle();
    for (var i = 0; i < 4; i += 1) {
      await tester.tap(
        find.byKey(ValueKey('remote-d-legion-pick-${990210 + i}')),
      );
      await tester.pump();
    }
    await tester.tap(find.byKey(const ValueKey('remote-d-legion-confirm')));
    await tester.pumpAndSettle();

    expect(active.vanguard!.legionMate, mate);
    expect(find.byKey(const ValueKey('remote-legion-990203')), findsOneWidget);
    // The two powers add up only when the D-Legion attacks, so the circle
    // shows the leader's own.
    expect(find.text('13000'), findsWidgets);
    expect(find.text('23000'), findsNothing);

    // The other board sees it too.
    await pumpBoard(tester, other);
    expect(find.byKey(const ValueKey('remote-legion-990203')), findsOneWidget);
  });

  /// Drags hand card [id] upward out of the hand and lets go over [target].
  Future<void> dragTo(WidgetTester tester, int id, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(ValueKey('hand-$id'))),
    );
    await gesture.moveBy(const Offset(0, -30));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(target));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
  }

  testWidgets('a card dragged to your drop is discarded', (tester) async {
    final game = await hosted();
    game.mine.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await pumpBoard(tester, game.mine);
    final you = game.host.state.you;
    final discarded = you.hand.first;

    await dragTo(
      tester,
      discarded.instanceId,
      find.byKey(const ValueKey('remote-pile-my-Drop')),
    );

    expect(you.drop, contains(discarded));
    expect(you.hand, isNot(contains(discarded)));
  });

  testWidgets('a unit dragged to your circle is called there', (tester) async {
    final game = await hosted();
    game.mine.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await pumpBoard(tester, game.mine);
    await tester.tap(find.widgetWithText(FilledButton, 'Next'));
    await tester.pumpAndSettle();
    final you = game.host.state.you;
    expect(game.host.state.phase, PlaytestPhase.main);
    final unit = card(9200, 'Dragged', '', grade: 0);
    you.hand.add(unit);
    game.host.broadcast();
    await tester.pumpAndSettle();

    await dragTo(
      tester,
      unit.instanceId,
      find.byKey(const ValueKey('my-frontLeft')),
    );

    expect(you.field[Circle.frontLeft]?.card, unit);
  });

  testWidgets('sorting asks the host, and the hand comes back in order', (
    tester,
  ) async {
    final game = await hosted();
    game.mine.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await pumpBoard(tester, game.mine);
    final you = game.host.state.you;

    await tester.tap(find.byKey(const ValueKey('remote-sort-hand')));
    await tester.pumpAndSettle();

    final grades = [for (final card in you.hand) card.grade];
    expect(grades, [...grades]..sort());
    expect(game.mine.snapshot!.me.handIds, [
      for (final card in you.hand) card.instanceId,
    ], reason: 'the board shows the hand in the host\u2019s order');
  });

  testWidgets('a wide window reads the card under the pointer', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final game = await hosted();
    game.mine.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await pumpBoard(tester, game.mine);
    expect(find.byKey(const ValueKey('card-reader')), findsNothing);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    final vanguard = find.byKey(const ValueKey('my-vanguard'));
    await tester.ensureVisible(vanguard);
    await tester.pumpAndSettle();
    await mouse.moveTo(tester.getCenter(vanguard));
    await tester.pump();

    final name = game.host.state.you.vanguard!.card.name;
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('card-reader')),
        matching: find.text(name),
      ),
      findsOneWidget,
    );
  });

  testWidgets('a wide window asks in the middle of the mat, and folds away', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final game = await hosted();
    game.mine.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await pumpBoard(tester, game.mine);

    final you = game.host.state.you;
    you.field[Circle.vanguard] = FieldUnit(
      card(9300, 'Big', 'Nothing.', grade: 3),
    );
    you.damage.add(you.deck.removeLast());
    game.host.state.phase = PlaytestPhase.main;
    final drawer = card(
      9301,
      'Drawer',
      '[AUTO](RC):When this unit is placed on (RC), [COST][Counter-Blast 1], '
          'and draw a card.',
    );
    you.hand.add(drawer);
    you.field.remove(Circle.frontLeft);
    game.host.broadcast();
    await tester.pumpAndSettle();
    game.mine.ask(
      const PlaytestIntent(
        IntentKind.call,
        card: 9301,
        circle: Circle.frontLeft,
      ),
    );
    await tester.pumpAndSettle();

    final prompt = find.byKey(const ValueKey('centre-prompt'));
    expect(prompt, findsOneWidget);
    expect(
      find.descendant(
        of: prompt,
        matching: find.byKey(const ValueKey('remote-ability-bar')),
      ),
      findsOneWidget,
      reason: 'the bar is in the middle, not above the hand',
    );

    await tester.tap(find.byKey(const ValueKey('ability-fold')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('remote-ability-bar')), findsNothing);
    expect(find.text('1 ability waiting'), findsOneWidget);
  });

  testWidgets('a phone keeps the prompt above the hand', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final game = await hosted();
    game.mine.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    game.theirs.ask(const PlaytestIntent(IntentKind.confirmMulligan));
    await pumpBoard(tester, game.mine);

    final you = game.host.state.you;
    you.field[Circle.vanguard] = FieldUnit(
      card(9310, 'Big', 'Nothing.', grade: 3),
    );
    you.damage.add(you.deck.removeLast());
    game.host.state.phase = PlaytestPhase.main;
    you.hand.add(
      card(
        9311,
        'Drawer',
        '[AUTO](RC):When this unit is placed on (RC), '
            '[COST][Counter-Blast 1], and draw a card.',
      ),
    );
    you.field.remove(Circle.frontLeft);
    game.host.broadcast();
    await tester.pumpAndSettle();
    game.mine.ask(
      const PlaytestIntent(
        IntentKind.call,
        card: 9311,
        circle: Circle.frontLeft,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('centre-prompt')), findsNothing);
    expect(find.byKey(const ValueKey('remote-ability-bar')), findsOneWidget);
  });
}
