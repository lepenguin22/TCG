import 'package:flutter/material.dart';

import '../playtest/playtest_state.dart';
import '../theme.dart';
import '../widgets/card_image.dart';
import 'play_mat.dart';

/// The card a desktop board is showing in its reader: the last one the
/// pointer was over, on the field or in hand.
///
/// A card on a circle is drawn at a size that fits twelve of them on the
/// screen, which is too small to read. Opening its sheet to find out what it
/// says is a click and a dismissal for a glance, so a wide board keeps a
/// reader beside the mat that follows the pointer instead.
class CardReader extends InheritedNotifier<ValueNotifier<GameCard?>> {
  const CardReader({
    super.key,
    required ValueNotifier<GameCard?> super.notifier,
    required super.child,
  });

  /// The card being read, rebuilding [context] when it changes.
  static GameCard? watch(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CardReader>()?.notifier?.value;

  /// Puts [card] in the reader, if there is one above [context].
  static void show(BuildContext context, GameCard card) {
    final reader = context.getInheritedWidgetOfExactType<CardReader>();
    reader?.notifier?.value = card;
  }
}

/// Puts [card] in the reader while the pointer is over [child].
class Readable extends StatelessWidget {
  const Readable({super.key, required this.card, required this.child});

  final GameCard card;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => CardReader.show(context, card),
      child: child,
    );
  }
}

/// The reader: the card large, its numbers, and what it says.
class CardReaderPanel extends StatelessWidget {
  const CardReaderPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final card = CardReader.watch(context);
    if (card == null) return const SizedBox.shrink();
    final stats = [
      if (card.isUnit || card.grade > 0) 'Grade ${card.grade}',
      if (card.power > 0) '${card.power} power',
      if (card.shield > 0) '${card.shield} shield',
      if (card.trigger != null) '${_capitalised(card.trigger!)} trigger',
      if (card.isOrder) 'Order',
    ];
    return Container(
      key: const ValueKey('card-reader'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: MatColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CardImage(url: card.imageUrl, width: 72),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      card.name,
                      style: const TextStyle(
                        color: AppColors.text,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    for (final line in stats)
                      Text(
                        line,
                        style: const TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 11,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (card.effect.isNotEmpty) ...[
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 150),
              child: SingleChildScrollView(
                child: Text(
                  card.effect,
                  style: const TextStyle(
                    color: AppColors.text,
                    fontSize: 11,
                    height: 1.35,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _capitalised(String word) =>
      word.isEmpty ? word : word[0].toUpperCase() + word.substring(1);
}
