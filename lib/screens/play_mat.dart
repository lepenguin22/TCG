import 'package:flutter/material.dart';

import '../theme.dart';
import '../widgets/card_image.dart';

/// The colours of the play mat the board is drawn on.
///
/// A real table has a mat under the cards, printed with where each one goes,
/// and the board borrows that: a dark cloth with a faint grid, circles and
/// zones printed on it as thin glowing lines, and the cards laid on top.
class MatColors {
  const MatColors._();

  /// The cloth, darker towards the edges.
  static const clothCentre = Color(0xFF101A30);
  static const clothEdge = Color(0xFF070B16);

  /// The printed grid, barely there.
  static const grid = Color(0x146FA8FF);

  /// A printed circle or zone outline.
  static const line = Color(0xFF2D4270);

  /// A printed outline that is lit: somewhere a tap would do something.
  static const glow = Color(0xFF59C8FF);

  /// The words printed on the mat.
  static const label = Color(0xFF6C80AC);

  /// The back of a card.
  static const backTop = Color(0xFF3A2466);
  static const backBottom = Color(0xFF1A0F33);
  static const backTrim = Color(0xFF8C6BD6);
}

/// The style the mat prints its words in: small, spaced capitals.
const matLabelStyle = TextStyle(
  color: MatColors.label,
  fontSize: 9,
  fontWeight: FontWeight.w700,
  letterSpacing: 1.2,
);

/// The cloth the board is laid on.
class PlayMat extends StatelessWidget {
  const PlayMat({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      key: const ValueKey('play-mat'),
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          radius: 1.2,
          colors: [MatColors.clothCentre, MatColors.clothEdge],
        ),
      ),
      child: CustomPaint(painter: const _GridPainter(), child: child),
    );
  }
}

class _GridPainter extends CustomPainter {
  const _GridPainter();

  static const _step = 28.0;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = MatColors.grid
      ..strokeWidth = 1;
    for (var x = _step; x < size.width; x += _step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (var y = _step; y < size.height; y += _step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(_GridPainter oldDelegate) => false;
}

/// A circle printed on the mat, with its name in the middle.
///
/// Lit, it glows: it is where a tap would put the card being held, or the
/// unit an attack could be aimed at. The vanguard circle is printed with a
/// second ring inside the first, as it is on a real mat.
class MatRing extends StatelessWidget {
  const MatRing({
    super.key,
    this.label,
    this.colour = MatColors.line,
    this.lit = false,
    this.doubled = false,
    this.child,
  });

  final String? label;
  final Color colour;
  final bool lit;
  final bool doubled;

  /// Drawn in the middle in place of the label.
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _RingPainter(
        colour: lit && colour == MatColors.line ? MatColors.glow : colour,
        lit: lit,
        doubled: doubled,
      ),
      child: Center(
        child:
            child ??
            (label == null
                ? null
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label!,
                      style: matLabelStyle.copyWith(
                        color: lit ? MatColors.glow : MatColors.label,
                        fontSize: 11,
                      ),
                    ),
                  )),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter({
    required this.colour,
    required this.lit,
    required this.doubled,
  });

  final Color colour;
  final bool lit;
  final bool doubled;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero);
    final radius = size.shortestSide / 2 * 0.9;
    if (lit) {
      canvas.drawCircle(
        centre,
        radius,
        Paint()
          ..color = colour.withValues(alpha: 0.35)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 6
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      );
    }
    final ring = Paint()
      ..color = colour
      ..style = PaintingStyle.stroke
      ..strokeWidth = lit ? 2 : 1.4;
    canvas.drawCircle(
      centre,
      radius,
      Paint()..color = colour.withValues(alpha: lit ? 0.10 : 0.05),
    );
    canvas.drawCircle(centre, radius, ring);
    if (doubled) {
      canvas.drawCircle(centre, radius * 0.8, ring..strokeWidth = 1);
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.colour != colour || old.lit != lit || old.doubled != doubled;
}

/// The back of a card, for a pile that is face down.
class CardBack extends StatelessWidget {
  const CardBack({super.key, this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [MatColors.backTop, MatColors.backBottom],
        ),
        borderRadius: BorderRadius.circular(3),
        border: Border.all(color: MatColors.backTrim.withValues(alpha: 0.7)),
      ),
      child: CustomPaint(
        painter: const _EmblemPainter(),
        child: child == null ? null : Center(child: child),
      ),
    );
  }
}

/// A diamond in the middle of a card back, so a back reads as a card and not
/// as a coloured box.
class _EmblemPainter extends CustomPainter {
  const _EmblemPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final w = size.width * 0.28;
    final h = size.height * 0.22;
    final path = Path()
      ..moveTo(c.dx, c.dy - h)
      ..lineTo(c.dx + w, c.dy)
      ..lineTo(c.dx, c.dy + h)
      ..lineTo(c.dx - w, c.dy)
      ..close();
    canvas.drawPath(
      path,
      Paint()
        ..color = MatColors.backTrim.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_EmblemPainter oldDelegate) => false;
}

/// Lets a card be dropped on [child], doing what [accept] says for it; [lit]
/// builds the child with whether a card that can be dropped is over it.
class CardDrop<T extends Object> extends StatelessWidget {
  const CardDrop({super.key, required this.accept, required this.builder});

  final VoidCallback? Function(T card) accept;
  final Widget Function(bool lit) builder;

  @override
  Widget build(BuildContext context) {
    return DragTarget<T>(
      onWillAcceptWithDetails: (details) => accept(details.data) != null,
      onAcceptWithDetails: (details) => accept(details.data)?.call(),
      builder: (context, candidates, _) => builder(candidates.isNotEmpty),
    );
  }
}

/// The word a trigger is tagged with, in hand: short enough for a phone's
/// cards.
String triggerTagLabel(String trigger) => switch (trigger) {
  'critical' => 'CRIT',
  _ => trigger.toUpperCase(),
};

/// The colour a trigger is tagged in, in hand.
Color triggerTagColour(String trigger) => switch (trigger) {
  'critical' => AppColors.warning,
  'draw' => const Color(0xFF6FB7FF),
  'front' => const Color(0xFFFF9F5A),
  'heal' => AppColors.success,
  'over' => const Color(0xFFC49BFF),
  _ => AppColors.textMuted,
};

/// A hand held the way a hand is held: fanned out in a shallow arc,
/// overlapping once there are more cards than fit side by side.
///
/// The card under the pointer lifts out of the fan and comes to the front,
/// as does the card picked up to be called. However far the cards overlap,
/// at least the middle of each stays uncovered, so every card can still be
/// tapped; past that the fan scrolls.
class FannedHand extends StatefulWidget {
  const FannedHand({
    super.key,
    required this.cards,
    required this.cardWidth,
    this.held = -1,
  });

  final List<Widget> cards;
  final double cardWidth;

  /// The card picked up to be called, if one is.
  final int held;

  @override
  State<FannedHand> createState() => FannedHandState();
}

class FannedHandState extends State<FannedHand> {
  int? _hovered;

  static const _gap = 6.0;
  static const _pad = 10.0;

  /// How far cards may overlap: each shows at least this share of itself
  /// from under the next, which leaves its middle clear to tap.
  static const _tightest = 0.62;

  @override
  Widget build(BuildContext context) {
    final count = widget.cards.length;
    final width = widget.cardWidth;
    final height = width / cardAspectRatio;
    return LayoutBuilder(
      builder: (context, constraints) {
        final room = constraints.maxWidth - _pad * 2;
        final step = count < 2
            ? 0.0
            : ((room - width) / (count - 1)).clamp(
                width * _tightest,
                width + _gap,
              );
        final span = width + step * (count - 1);
        final middle = (count - 1) / 2;
        // Tilt less the more cards there are, so a big hand does not fan
        // into a circle.
        final tilt = count < 2 ? 0.0 : (0.2 / count).clamp(0.0, 0.05);
        final front = _hovered ?? (widget.held >= 0 ? widget.held : null);

        Widget place(int i) {
          final offset = i - middle;
          final lifted = i == front;
          final drop = middle == 0
              ? 0.0
              : (offset / middle) * (offset / middle) * 4;
          return Positioned(
            left: step * i,
            top: 8 + (lifted ? -6 : drop),
            width: width + 4,
            height: height + 4,
            child: MouseRegion(
              onEnter: (_) => setState(() => _hovered = i),
              onExit: (_) {
                if (_hovered == i) setState(() => _hovered = null);
              },
              child: Transform.rotate(
                angle: lifted ? 0 : offset * tilt,
                alignment: Alignment.bottomCenter,
                child: widget.cards[i],
              ),
            ),
          );
        }

        final order = [
          for (var i = 0; i < count; i += 1)
            if (i != front) i,
          ?front,
        ];
        final fan = SizedBox(
          width: span + 4,
          child: Stack(
            clipBehavior: Clip.none,
            children: [for (final i in order) place(i)],
          ),
        );
        // Centred when it fits, scrolled when even the tightest fan does not.
        return span <= room
            ? Center(child: fan)
            : SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: _pad),
                child: fan,
              );
      },
    );
  }
}

/// A pile on the mat, drawn as the cards it is: a face-down pile as a card
/// back, a face-up one as its top card, an empty one as the outline the mat
/// prints where it goes. The count is over the card, the name under it.
class MatPile extends StatelessWidget {
  const MatPile({
    super.key,
    required this.label,
    required this.count,
    this.onTap,
    this.highlight = false,
    this.dragOver = false,
    this.faceDown = false,
    this.hasTop = false,
    this.topImage,
  });

  final String label;
  final int count;
  final VoidCallback? onTap;
  final bool highlight;

  /// Whether a card that can be dropped here is being held over it.
  final bool dragOver;

  /// Whether the pile is face down, like the deck.
  final bool faceDown;

  /// Whether a face-up pile shows its top card, and that card's art.
  final bool hasTop;
  final String? topImage;

  static const width = 40.0;
  static const height = 52.0;

  @override
  Widget build(BuildContext context) {
    final lit = highlight || dragOver;
    final face = count == 0
        ? null
        : faceDown
        ? const CardBack()
        : !hasTop
        ? null
        : Opacity(
            opacity: 0.75,
            child: CardImage(url: topImage, width: width),
          );
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: MatColors.clothEdge.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: dragOver
                ? MatColors.glow
                : highlight
                ? AppColors.accent
                : MatColors.line,
            width: lit ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ?face,
            Center(
              child: Text(
                '$count',
                style: const TextStyle(
                  color: AppColors.text,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  shadows: [Shadow(blurRadius: 4)],
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                color: MatColors.clothEdge.withValues(alpha: 0.75),
                padding: const EdgeInsets.symmetric(vertical: 1),
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.fade,
                  softWrap: false,
                  style: matLabelStyle.copyWith(
                    fontSize: 8,
                    letterSpacing: 0.4,
                    color: highlight ? AppColors.accent : MatColors.label,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The colour abilities are drawn in.
const matAbilityColour = Color(0xFFB79CFF);

/// A wide board's ability prompt: the bar [child] in a frame over the
/// middle of the mat.
///
/// It sits over the vanguards, which an ability often asks the player to
/// look at or tap, so it folds down to a pill saying how many prompts are
/// waiting, and back.
class CentrePrompt extends StatefulWidget {
  const CentrePrompt({super.key, required this.count, required this.child});

  /// How many prompts are waiting.
  final int count;
  final Widget child;

  @override
  State<CentrePrompt> createState() => _CentrePromptState();
}

class _CentrePromptState extends State<CentrePrompt> {
  bool _folded = false;

  @override
  Widget build(BuildContext context) {
    final count = widget.count;
    final fold = IconButton(
      key: const ValueKey('ability-fold'),
      tooltip: _folded ? 'Show the ability' : 'Fold it away',
      visualDensity: VisualDensity.compact,
      iconSize: 18,
      icon: Icon(_folded ? Icons.unfold_more : Icons.unfold_less),
      onPressed: () => setState(() => _folded = !_folded),
    );
    return Container(
      key: const ValueKey('centre-prompt'),
      constraints: const BoxConstraints(maxWidth: 460),
      margin: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: matAbilityColour, width: 2),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.6), blurRadius: 24),
          BoxShadow(
            color: matAbilityColour.withValues(alpha: 0.25),
            blurRadius: 16,
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: _folded
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(width: 10),
                const Icon(Icons.bolt, size: 16, color: matAbilityColour),
                const SizedBox(width: 4),
                Text(
                  count == 1 ? '1 ability waiting' : '$count abilities waiting',
                  style: const TextStyle(
                    color: AppColors.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                fold,
              ],
            )
          : Stack(
              children: [
                widget.child,
                Positioned(right: 0, top: 0, child: fold),
              ],
            ),
    );
  }
}
