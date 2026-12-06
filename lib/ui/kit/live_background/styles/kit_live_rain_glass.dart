import 'dart:math' as math;
import 'dart:ui';

import '../../../../l10n/app_localizations.dart';
import '../kit_live_style.dart';
import 'kit_live_toolkit.dart';

/// Calm drizzle-on-glass backdrop inspired by `exhale`'s Rainy Dusk scene:
/// fine stationary condensation droplets with soft specular highlights plus
/// gravity-weighted sliding rivulets leaving delicate micro-bead trails.
///
/// State lives in [KitLiveFrame.memory] so the `const` style stays reusable
/// across previews and screens. Alpha stays within [KitLivePalette.ceiling].
class KitLiveRainGlass extends KitLiveStyle {
  const KitLiveRainGlass();

  @override
  String get id => 'rain_glass';

  @override
  String label(AppLocalizations l10n) => l10n.liveStyleRainGlass;

  @override
  int get framesPerSecond => 12;

  @override
  void paint(Canvas canvas, Size size, KitLiveFrame f) {
    final p = f.palette;
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;

    final t = f.t;
    final run = f.running;
    // Light grounds check bare text3 across every 4x4 block; scale gently there.
    final ceil = p.ceiling * f.strength * (p.dark ? 0.58 : 0.32);
    final cool = mixColor(p.blue, p.teal, 0.45);
    final glint = p.ink;

    // 1. Subtle twilight vertical atmospheric wash.
    final washAlpha = (ceil * (0.45 + run * 0.22)).clamp(0.0, 0.055);
    final wash = Paint()
      ..shader = Gradient.linear(
        Offset.zero,
        Offset(0, h),
        [
          withA(cool, washAlpha),
          withA(p.green, washAlpha * 0.25),
          withA(p.ground, 0),
        ],
        const [0.0, 0.55, 1.0],
      );
    canvas.drawRect(Offset.zero & size, wash);

    final state = f.memory.of<_RainState>('rain', _RainState.new);
    var dt = t - state.lastT;
    state.lastT = t;
    if (dt < 0 || dt > 0.25) dt = 1 / 12;

    // 2. Stationary fine glass condensation mist beads.
    final beadBody = Paint();
    final beadSpec = Paint();
    for (final m in state.mist) {
      final shimmer = 0.72 + math.sin(t * 0.9 + m.phase) * 0.28;
      final cx = m.x * w;
      final cy = m.y * h;
      beadBody.color = withA(
        cool,
        (ceil * 0.55 * m.alpha * shimmer).clamp(0.0, 0.08),
      );
      canvas.drawCircle(Offset(cx, cy), m.r, beadBody);
      beadSpec.color = withA(
        glint,
        (ceil * 0.9 * m.alpha * shimmer).clamp(0.0, 0.14),
      );
      canvas.drawCircle(
        Offset(cx - m.r * 0.28, cy - m.r * 0.28),
        math.max(0.4, m.r * 0.34),
        beadSpec,
      );
    }

    // 3. Slow sliding raindrop rivulets with fading micro-bead trails.
    final trailPaint = Paint()..strokeCap = StrokeCap.round;
    final dropPaint = Paint();
    final speedBoost = 1.0 + run * 0.85;
    for (final d in state.drops) {
      // Gentle start-stop surface tension cadence.
      final cadence =
          0.45 +
          0.55 *
              math.pow(
                (math.sin(t * d.cadenceFreq + d.phase) * 0.5 + 0.5),
                1.6,
              );
      d.y += d.vy * dt * cadence * speedBoost;
      final wobble = math.sin(d.y * 19.0 + d.phase) * 0.0022;
      if (d.y > 1.08) {
        d.y = -0.06 - (d.phase % 0.18);
      }
      final x = (d.x + wobble) * w;
      final y = d.y * h;
      final tailLen = d.tail * h;

      // Delicate wet track line above the droplet.
      trailPaint
        ..strokeWidth = math.max(0.6, d.r * 0.42)
        ..shader = Gradient.linear(Offset(x, y - tailLen), Offset(x, y), [
          withA(cool, 0),
          withA(glint, (ceil * 0.52).clamp(0.0, 0.075)),
        ]);
      canvas.drawLine(Offset(x, y - tailLen), Offset(x, y), trailPaint);

      // Trailing micro-beads pinned along the wet path.
      for (var k = 1; k <= 3; k++) {
        final frac = k / 4.0;
        final by = y - tailLen * frac;
        final bx =
            (d.x + math.sin((d.y - d.tail * frac) * 19.0 + d.phase) * 0.0022) *
            w;
        dropPaint.color = withA(
          glint,
          (ceil * (1.0 - frac) * 0.65).clamp(0.0, 0.09),
        );
        canvas.drawCircle(
          Offset(bx, by),
          math.max(0.55, d.r * (0.42 - frac * 0.14)),
          dropPaint,
        );
      }

      // Elongated glass drop head + bottom refraction glint.
      final dropRect = Rect.fromCenter(
        center: Offset(x, y),
        width: d.r * 1.9,
        height: d.r * 2.55,
      );
      dropPaint.color = withA(cool, (ceil * 0.85).clamp(0.0, 0.095));
      canvas.drawOval(dropRect, dropPaint);
      beadSpec.color = withA(glint, (ceil * 1.25).clamp(0.0, 0.16));
      canvas.drawCircle(
        Offset(x - d.r * 0.25, y + d.r * 0.42),
        math.max(0.55, d.r * 0.36),
        beadSpec,
      );
    }
  }
}

class _MistBead {
  const _MistBead({
    required this.x,
    required this.y,
    required this.r,
    required this.alpha,
    required this.phase,
  });

  final double x;
  final double y;
  final double r;
  final double alpha;
  final double phase;
}

class _RivuletDrop {
  _RivuletDrop({
    required this.x,
    required this.y,
    required this.r,
    required this.vy,
    required this.tail,
    required this.phase,
    required this.cadenceFreq,
  });

  final double x;
  double y;
  final double r;
  final double vy;
  final double tail;
  final double phase;
  final double cadenceFreq;
}

class _RainState {
  _RainState() {
    final rnd = math.Random(20261205);
    mist = List.generate(
      42,
      (i) => _MistBead(
        x: rnd.nextDouble(),
        y: rnd.nextDouble(),
        r: 0.7 + rnd.nextDouble() * 1.3,
        alpha: 0.45 + rnd.nextDouble() * 0.55,
        phase: i * 0.63,
      ),
    );
    drops = List.generate(
      14,
      (i) => _RivuletDrop(
        x: 0.06 + (i + 0.5) / 14.0 * 0.88 + (rnd.nextDouble() - 0.5) * 0.04,
        y: rnd.nextDouble(),
        r: 1.4 + rnd.nextDouble() * 1.15,
        vy: 0.024 + rnd.nextDouble() * 0.028,
        tail: 0.06 + rnd.nextDouble() * 0.09,
        phase: rnd.nextDouble() * math.pi * 2,
        cadenceFreq: 0.45 + rnd.nextDouble() * 0.65,
      ),
    );
  }

  late final List<_MistBead> mist;
  late final List<_RivuletDrop> drops;
  double lastT = 0;
}
