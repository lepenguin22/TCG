import 'package:flutter/material.dart';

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
