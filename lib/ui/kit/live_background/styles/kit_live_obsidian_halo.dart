import 'dart:math' as math;
import 'dart:ui';

import '../../../../l10n/app_localizations.dart';
import '../kit_live_style.dart';
import 'kit_live_toolkit.dart';

/// Atmospheric dark-glow / frosted-halo look inspired by `exhale`'s
/// Obsidian Halo scene:
///  1. Soft upper radial dome glow gently shifting over time;
///  2. Diagonal volumetric prism veil (`violet -> cyan`);
///  3. Whisper-faint concentric aperture rings expanding while a reply runs;
///  4. Luminous sweeping quadratic Bézier horizon arc with a drifting specular
///     comet spark and crisp 4-point optical diffraction cross;
///  5. Tranquil twinkling stardust specks drifting slowly upward.
///
/// Alpha layers stay strictly harmonized with [KitLivePalette.ceiling] and use
/// no red/amber hues so text keeps AA readability across every theme pack.
class KitLiveObsidianHalo extends KitLiveStyle {
  const KitLiveObsidianHalo();

  @override
  String get id => 'obsidian_halo';

  @override
  String label(AppLocalizations l10n) => l10n.liveStyleObsidianHalo;

  @override
  bool wantsTextHalo(KitLivePalette palette) => palette.dark;

  @override
  double get ceilingFactor => 1.0;

  @override
  void paint(Canvas canvas, Size size, KitLiveFrame f) {
    final p = f.palette;
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;
    final shortSide = math.min(w, h);
    final longSide = math.max(w, h);
    final t = f.t;
    final run = f.running;
    // Light themes have less headroom between ground and text3 without a halo,
    // so keep stacked translucent strokes ultra-whisper on light grounds.
    final ceil = p.ceiling * f.strength * (p.dark ? 1.0 : 0.28);

    // Cool iridescent prism hues derived solely from the active palette so the
    // look adapts to every theme pack (on Obsidian Halo: cyan + violet + ice).
    final violet = mixColor(p.blue, p.glow, p.dark ? 0.28 : 0.2);
    final cyan = mixColor(p.green, p.teal, 0.42);
    final coreInk = p.ink;

    // 1. Soft upper dome radial glow.
    final domeCx = w * (0.5 + math.sin(t * 0.14) * 0.04);
    final domeCy = h * 0.34;
    final domeAlpha = (ceil * (0.68 + run * 0.25)).clamp(0.0, 0.14);
    final domePaint = Paint()
      ..shader = Gradient.radial(
        Offset(domeCx, domeCy),
        longSide * 0.62,
        [
          withA(violet, domeAlpha),
          withA(cyan, domeAlpha * 0.38),
          withA(p.ground, 0),
        ],
        const [0.0, 0.52, 1.0],
      );
    canvas.drawRect(Offset.zero & size, domePaint);

    // 2. Diagonal volumetric prism veil.
    canvas.save();
    final drift = math.sin(t * 0.18) * w * 0.06;
    canvas.translate(w * 0.56 + drift, h * 0.48);
    canvas.rotate(-0.56);
    final veilAlpha = (ceil * (0.48 + run * 0.3)).clamp(0.0, 0.1);
    final halfW = w * 0.22;
    final veilPaint = Paint()
      ..shader = Gradient.linear(
        Offset(-halfW, 0),
        Offset(halfW, 0),
        [
          withA(violet, 0),
          withA(p.teal, veilAlpha * 0.65),
          withA(violet, veilAlpha),
          withA(cyan, veilAlpha * 0.85),
          withA(cyan, 0),
        ],
        const [0.0, 0.28, 0.5, 0.74, 1.0],
      );
    canvas.drawRect(Rect.fromLTRB(-halfW, -h * 1.1, halfW, h * 1.1), veilPaint);
    canvas.restore();

    // 3. Whisper-faint concentric aperture rings.
    final ringCx = w * 0.74 + math.cos(t * 0.12) * shortSide * 0.015;
    final ringCy = h * 0.33 + math.sin(t * 0.15) * shortSide * 0.012;
    final baseR = shortSide * (0.2 + run * 0.024);
    final ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    for (var i = 0; i < 4; i++) {
      final rr = baseR + i * shortSide * 0.11;
      final ra = (ceil * (0.58 - i * 0.11)).clamp(0.0, 0.09);
      ringPaint.color = withA(coreInk, ra);
      canvas.drawCircle(Offset(ringCx, ringCy), rr, ringPaint);
    }

    // 4. Sweeping quadratic Bézier horizon arc + moving specular comet spark.
    final p0 = Offset(-0.04 * w, 0.61 * h);
    final p1 = Offset(
      0.5 * w + math.sin(t * 0.22) * shortSide * 0.02,
      0.28 * h + math.sin(t * 0.28) * 5.0,
    );
    final p2 = Offset(1.04 * w, 0.56 * h);

    final arcPath = Path()
      ..moveTo(p0.dx, p0.dy)
      ..quadraticBezierTo(p1.dx, p1.dy, p2.dx, p2.dy);

    Shader arcShader(double alpha) => Gradient.linear(
      Offset.zero,
      Offset(w, 0),
      [
        withA(p.teal, 0),
        withA(p.teal, alpha),
        withA(violet, alpha),
        withA(cyan, alpha),
        withA(cyan, 0),
      ],
      const [0.0, 0.18, 0.52, 0.84, 1.0],
    );

    final arcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    // Soft outer bloom pass.
    arcPaint
      ..strokeWidth = 14
      ..shader = arcShader((ceil * (0.45 + run * 0.28)).clamp(0.0, 0.09));
    canvas.drawPath(arcPath, arcPaint);

    // Inner halo pass.
    arcPaint
      ..strokeWidth = 4.2
      ..shader = arcShader((ceil * (0.78 + run * 0.35)).clamp(0.0, 0.14));
    canvas.drawPath(arcPath, arcPaint);

    // Razor-sharp core hairline arc.
    arcPaint
      ..strokeWidth = 1.2
      ..shader = arcShader((ceil * (1.35 + run * 0.45)).clamp(0.0, 0.24));
    canvas.drawPath(arcPath, arcPaint);

    // Traveling specular comet head along curve parameter u in [0, 1].
    final u = (t * 0.055 + 0.58) % 1.0;
    final omt = 1.0 - u;
    final sparkX = omt * omt * p0.dx + 2 * omt * u * p1.dx + u * u * p2.dx;
    final sparkY = omt * omt * p0.dy + 2 * omt * u * p1.dy + u * u * p2.dy;
    final edgeVis = math.pow(math.sin(math.pi * u).clamp(0.0, 1.0), 0.7);
    final sparkCenter = Offset(sparkX, sparkY);
    final sparkRadius = (shortSide * 0.065).clamp(16.0, 30.0);
    final sparkAlpha = (ceil * (1.1 + run * 0.35) * edgeVis).clamp(0.0, 0.18);

    final sparkPaint = Paint()
      ..shader = Gradient.radial(
        sparkCenter,
        sparkRadius,
        [
          withA(coreInk, sparkAlpha),
          withA(violet, sparkAlpha * 0.35),
          withA(violet, 0),
        ],
        const [0.0, 0.42, 1.0],
      );
    canvas.drawCircle(sparkCenter, sparkRadius, sparkPaint);

    // Crisp 4-point optical diffraction cross on comet spark.
    final crossPaint = Paint()
      ..strokeWidth = 0.85
      ..color = withA(coreInk, (sparkAlpha * 0.85).clamp(0.0, 0.18));
    final armH = sparkRadius * 0.65;
    final armV = sparkRadius * 0.48;
    canvas.drawLine(
      Offset(sparkX - armH, sparkY),
      Offset(sparkX + armH, sparkY),
      crossPaint,
    );
    canvas.drawLine(
      Offset(sparkX, sparkY - armV),
      Offset(sparkX, sparkY + armV),
      crossPaint,
    );

    // 5. Sparse twinkling stardust specks drifting gently upward.
    final dust = f.memory.of<_HaloDust>('dust', _HaloDust.new);
    var dt = t - dust.lastT;
    dust.lastT = t;
    if (dt < 0 || dt > 0.25) dt = 1 / 12;
    final speckPaint = Paint();
    for (final sp in dust.specs) {
      sp.y = (sp.y - sp.vy * dt * (1.0 + run * 0.9) + 1.04) % 1.04 - 0.02;
      sp.x = (sp.x + sp.vx * dt + 1.04) % 1.04 - 0.02;
      final twinkle = 0.55 + math.sin(t * 1.4 + sp.phase) * 0.45;
      speckPaint.color = withA(
        coreInk,
        (ceil * sp.weight * twinkle).clamp(0.0, 0.22),
      );
      canvas.drawCircle(Offset(sp.x * w, sp.y * h), sp.r, speckPaint);
    }
  }
}

class _DustSpec {
  _DustSpec({
    required this.x,
    required this.y,
    required this.r,
    required this.vy,
    required this.vx,
    required this.weight,
    required this.phase,
  });

  double x;
  double y;
  final double r;
  final double vy;
  final double vx;
  final double weight;
  final double phase;
}

class _HaloDust {
  _HaloDust()
    : specs = List.generate(
        24,
        (i) => _DustSpec(
          x: ((i * 97.3) % 100) / 100.0,
          y: ((i * 53.7) % 100) / 100.0,
          r: 0.65 + (i % 3) * 0.35,
          vy: 0.008 + (i % 4) * 0.003,
          vx: (i.isEven ? 1 : -1) * 0.002,
          weight: 1.0 + (i % 4) * 0.35,
          phase: i * 0.7,
        ),
      );

  final List<_DustSpec> specs;
  double lastT = 0;
}
