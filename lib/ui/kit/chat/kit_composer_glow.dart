part of 'kit_composer.dart';

/// How the activity glow is drawn.
enum _GlowMode {
  /// Full motion: the soft ring sweeps the box, one lap in 8 s (never faster
  /// than [KitMotion.edgeLightMaxLapsPerSecond]).
  live,

  /// Calm: a slow, still glow at half strength; nothing travels.
  calm,

  /// One frame of the live sweep (tests and screenshots: loops are off).
  frame,
}

/// A part of KitComposer: the "Soft ring" style of "Glowing border while
/// replying" (Settings › Appearance › Effects): a soft ring sweep around
/// the whole message box in the theme pack's primary and tertiary hues.
/// Hues fade into each other and into nothing; there is no head, no seam and
/// no sharp line. One painter on one repaint boundary, no backdrop filter.
///
/// The ticker runs only while a reply runs (and while the glow fades out),
/// and stops with the route (TickerMode).
class _ActivityGlow extends StatefulWidget {
  const _ActivityGlow({
    required this.active,
    required this.mode,
    required this.radius,
    required this.primary,
    required this.partner,
    required this.lapsPerSecond,
    this.prism = false,
    this.core,
    this.wash = true,
    this.ringWidth,
  });

  /// Exhale-inspired orbiting 1 px optical prism beam with a trailing
  /// multi-stop tail and crisp specular head.
  final bool prism;

  /// Specular head ink for [prism] mode (supplied from [ThemeRoles.text1]).
  final Color? core;

  /// The soft wash under the line, and the line's width (hook H8).
  final bool wash;
  final double? ringWidth;

  final bool active;
  final _GlowMode mode;
  final double radius;
  final Color primary;
  final Color partner;

  /// The sweep's pace (clamped to the kit's cap on use).
  final double lapsPerSecond;

  /// The line's width, the wash's width and blur, and their strongest alpha
  /// (from the appearance spike's ring sweep).
  static const double lineWidth = 2.2;
  static const double washWidth = 12;
  static const double washBlur = 7;
  static const double linePeak = .75;
  static const double washPeak = .22;

  /// Where a still frame starts the sweep, as a share of a lap.
  static const double framePhase = .08;

  @override
  State<_ActivityGlow> createState() => _ActivityGlowState();
}

class _ActivityGlowState extends State<_ActivityGlow>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_step);
  final _repaint = ValueNotifier<int>(0);
  double _strength = 0;
  double _phase = _ActivityGlow.framePhase;
  Duration _last = Duration.zero;

  double get _target => !widget.active
      ? 0
      : widget.mode == _GlowMode.calm
      ? .5
      : 1;

  bool get _travels => widget.mode == _GlowMode.live;

  @override
  void initState() {
    super.initState();
    _settle();
  }

  @override
  void didUpdateWidget(_ActivityGlow old) {
    super.didUpdateWidget(old);
    _settle();
  }

  void _settle() {
    if (widget.mode == _GlowMode.live) {
      if (!_ticker.isActive && (widget.active || _strength > 0.005)) {
        _last = Duration.zero;
        unawaited(_ticker.start());
      }
    } else {
      // Still modes change at once: nothing animates.
      _ticker.stop();
      _strength = _target;
    }
    _repaint.value++;
  }

  void _step(Duration elapsed) {
    final dt = _last == Duration.zero
        ? 0.016
        : ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _last = elapsed;
    final k =
        1 - math.exp(-dt / (KitMotion.edgeLightHueFade.inMilliseconds / 1500));
    _strength += (_target - _strength) * k;
    if (_travels) {
      _phase =
          (_phase +
              math.min(
                    widget.lapsPerSecond,
                    KitMotion.edgeLightMaxLapsPerSecond,
                  ) *
                  dt) %
          1;
    }
    if (!widget.active && _strength < 0.005) {
      _strength = 0;
      _ticker.stop();
    }
    _repaint.value++;
    // The widget tree drops the paint once it is gone.
    if (_strength == 0 && mounted) setState(() {});
  }

  @override
  void dispose() {
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_strength < 0.005 && !widget.active) return const SizedBox.shrink();
    return IgnorePointer(
      child: ExcludeSemantics(
        child: RepaintBoundary(
          child: CustomPaint(
            key: ValueKey('kit-activity-glow-${widget.mode.name}'),
            painter: _GlowPainter(
              strength: () => _strength,
              phase: () => _phase,
              radius: widget.radius,
              primary: widget.primary,
              partner: widget.partner,
              prism: widget.prism,
              core: widget.core ?? widget.primary,
              wash: widget.wash,
              lineWidth: widget.prism
                  ? (widget.ringWidth != null
                        ? math.min(widget.ringWidth!, 1.6)
                        : 1.4)
                  : (widget.ringWidth ?? _ActivityGlow.lineWidth),
              repaint: _repaint,
            ),
          ),
        ),
      ),
    );
  }
}

/// The ring sweep: one soft wash and one thin gradient line on the box's own
/// outline, a [SweepGradient] turned by
/// the phase.
class _GlowPainter extends CustomPainter {
  _GlowPainter({
    required this.strength,
    required this.phase,
    required this.radius,
    required this.primary,
    required this.partner,
    required this.prism,
    required this.core,
    required this.wash,
    required this.lineWidth,
    required super.repaint,
  });

  final bool prism;
  final Color core;
  final bool wash;
  final double lineWidth;

  final double Function() strength;
  final double Function() phase;
  final double radius;
  final Color primary;
  final Color partner;

  @override
  void paint(Canvas canvas, Size size) {
    final level = strength();
    if (level <= 0.01) return;
    final outline = _composerOutline(size, radius);
    if (prism) {
      final mid = Color.lerp(primary, partner, 0.5)!;
      final head = Color.lerp(primary, core, 0.72)!;
      Shader beamShader(double share) => SweepGradient(
        colors: [
          primary.withValues(alpha: 0),
          primary.withValues(alpha: 0),
          partner.withValues(alpha: 0.72 * level * share),
          mid.withValues(alpha: 0.9 * level * share),
          primary.withValues(alpha: 0.96 * level * share),
          head.withValues(alpha: 0.98 * level * share),
          primary.withValues(alpha: 0),
        ],
        stops: const [0.0, 0.56, 0.72, 0.84, 0.93, 0.975, 1.0],
        transform: GradientRotation(2 * math.pi * (phase() - .25)),
      ).createShader(Offset.zero & size);
      if (wash) {
        canvas.drawPath(
          outline,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 9
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8)
            ..shader = beamShader(0.24),
        );
      }
      canvas.drawPath(
        outline,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = lineWidth
          ..strokeCap = StrokeCap.round
          ..shader = beamShader(0.92),
      );
      return;
    }
    const peak = _ActivityGlow.linePeak;
    final colors = [
      primary.withValues(alpha: peak),
      partner.withValues(alpha: peak),
      partner.withValues(alpha: 0.12),
      primary.withValues(alpha: 0.12),
      primary.withValues(alpha: peak),
    ];
    Shader shader(double share) => SweepGradient(
      colors: [
        for (final c in colors) c.withValues(alpha: c.a * level * share),
      ],
      stops: const [0, .3, .55, .8, 1],
      transform: GradientRotation(2 * math.pi * (phase() - .25)),
    ).createShader(Offset.zero & size);
    if (wash) {
      canvas.drawPath(
        outline,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = _ActivityGlow.washWidth
          ..maskFilter = const MaskFilter.blur(
            BlurStyle.normal,
            _ActivityGlow.washBlur,
          )
          ..shader = shader(_ActivityGlow.washPeak / peak),
      );
    }
    canvas.drawPath(
      outline,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = lineWidth
        ..strokeCap = StrokeCap.round
        ..shader = shader(1),
    );
  }

  @override
  bool shouldRepaint(_GlowPainter old) =>
      old.radius != radius ||
      old.primary != primary ||
      old.partner != partner ||
      old.prism != prism ||
      old.core != core ||
      old.wash != wash ||
      old.lineWidth != lineWidth;
}

extension on KitGlowSpeed {
  /// The soft ring's laps per second: one lap in 12 s, 8 s or 6 s (the kit's
  /// cap for a ring with no bright head).
  double get softLaps => switch (this) {
    KitGlowSpeed.slow => 1 / 12,
    KitGlowSpeed.normal => KitMotion.activityGlowLapsPerSecond,
    KitGlowSpeed.fast => KitMotion.edgeLightMaxLapsPerSecond,
  };

  /// Exhale's prism beam sweep pace: 1/9.5 laps/s at normal, capped below
  /// [KitMotion.edgeLightMaxLapsPerSecond].
  double get prismLaps => switch (this) {
    KitGlowSpeed.slow => 1 / 13,
    KitGlowSpeed.normal => KitMotion.prismBeamLapsPerSecond,
    KitGlowSpeed.fast => KitMotion.edgeLightMaxLapsPerSecond,
  };
}
