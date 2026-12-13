import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Top-right delicate organic topographic contour lines seen on the black OLED canvas.
class ContourBackgroundPainter extends CustomPainter {
  const ContourBackgroundPainter({this.phase = 0.0});

  final double phase;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    final origin = Offset(size.width * 0.84, size.height * 0.02);
    for (var i = 0; i < 11; i++) {
      final frac = i / 10.0;
      paint.color = Colors.white.withValues(alpha: (0.095 - frac * 0.055).clamp(0.02, 0.1));
      final rx = 44.0 + i * 16.5;
      final ry = 28.0 + i * 13.5;
      final path = Path();
      const steps = 48;
      for (var s = 0; s <= steps; s++) {
        final t = (s / steps) * math.pi * 1.4 + math.pi * 0.35;
        final wobble = 1.0 +
            0.09 * math.sin(t * 2.0 + i * 0.25 + phase * 0.4) +
            0.05 * math.cos(t * 3.0 - i * 0.18);
        final x = origin.dx + math.cos(t) * rx * wobble;
        final y = origin.dy + math.sin(t) * ry * wobble;
        if (s == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(ContourBackgroundPainter old) => old.phase != phase;
}

/// Iridescent 3D liquid-glass morphing voice orb reacting to live 24-band FFT voice frequencies,
/// amplitude envelope, and active ICA speaker shifts.
class IridescentVoiceOrb extends StatefulWidget {
  const IridescentVoiceOrb({
    super.key,
    required this.listening,
    required this.paused,
    required this.level,
    required this.spectrum,
    required this.activeSpeakerId,
    this.size = 248,
    this.onTap,
  });

  final bool listening;
  final bool paused;
  final double level;
  final List<double> spectrum;
  final int activeSpeakerId;
  final double size;
  final VoidCallback? onTap;

  @override
  State<IridescentVoiceOrb> createState() => _IridescentVoiceOrbState();
}

class _IridescentVoiceOrbState extends State<IridescentVoiceOrb> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 12),
  )..repeat();

  double _phase = 0.0;
  double _smoothLevel = 0.0;
  Duration _lastElapsed = Duration.zero;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_tick);
  }

  void _tick() {
    final now = _ctrl.lastElapsedDuration ?? Duration.zero;
    final dt = _lastElapsed == Duration.zero
        ? 0.016
        : ((now - _lastElapsed).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _lastElapsed = now;

    final targetLevel = widget.listening ? widget.level : (widget.paused ? 0.04 : 0.08);
    _smoothLevel += (targetLevel - _smoothLevel) * math.min(1.0, dt * 11.0);

    final speed = widget.paused
        ? 0.18
        : widget.listening
        ? 1.15 + _smoothLevel * 2.4
        : 0.48;
    _phase = (_phase + dt * speed) % (math.pi * 200);
  }

  @override
  void dispose() {
    _ctrl.removeListener(_tick);
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    return GestureDetector(
      onTap: widget.onTap,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: RepaintBoundary(
          child: AnimatedBuilder(
            animation: _ctrl,
            builder: (context, _) => CustomPaint(
              painter: _LiquidOrbPainter(
                phase: reduceMotion ? 0.6 : _phase,
                level: _smoothLevel,
                listening: widget.listening,
                paused: widget.paused,
                spectrum: widget.spectrum,
                speakerId: widget.activeSpeakerId,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LiquidOrbPainter extends CustomPainter {
  _LiquidOrbPainter({
    required this.phase,
    required this.level,
    required this.listening,
    required this.paused,
    required this.spectrum,
    required this.speakerId,
  });

  final double phase;
  final double level;
  final bool listening;
  final bool paused;
  final List<double> spectrum;
  final int speakerId;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width * 0.5, size.height * 0.5);
    final baseR = size.shortestSide * 0.375;

    // Extract low / mid / high voice energy bands for organic liquid deformation
    final low = _bandMean(0, 6);
    final mid = _bandMean(6, 15);
    final high = _bandMean(15, 24);
    final energy = listening ? (level * 0.65 + (low + mid + high) * 0.15).clamp(0.0, 1.0) : 0.06;

    // 1. Subtle ambient chromatic aura floating behind the orb
    final auraRect = Rect.fromCircle(center: c, radius: baseR * (1.38 + energy * 0.22));
    final auraColor = speakerId % 2 == 1 && listening
        ? const Color(0xFF9D5CFF)
        : const Color(0xFF3B82F6);
    canvas.drawCircle(
      c,
      baseR * (1.35 + energy * 0.18),
      Paint()
        ..shader = RadialGradient(
          colors: [
            auraColor.withValues(alpha: 0.18 + energy * 0.18),
            const Color(0xFF67E8F9).withValues(alpha: 0.06 + energy * 0.08),
            Colors.transparent,
          ],
          stops: const [0.35, 0.72, 1.0],
        ).createShader(auraRect),
    );

    // Build outer liquid glass membrane path and inner chromatic shell path
    final outerPath = _buildOrganicPath(c, baseR * (1.03 + energy * 0.07), phase, energy, low, mid, high, 0.0);
    final innerPath = _buildOrganicPath(c, baseR * (0.93 + energy * 0.05), phase * 1.15 + 0.9, energy * 0.9, mid, low, high, 1.4);

    // 2. Outer translucent mercury/glass shell silhouette
    canvas.save();
    canvas.clipPath(outerPath);

    // Pitch-black glass interior base
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF04050A));

    // Rim-lit metallic silver-glass halo around the membrane boundary
    final shellRect = Rect.fromCircle(center: c, radius: baseR * 1.12);
    canvas.drawRect(
      shellRect,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.22, -0.18),
          radius: 0.96,
          colors: [
            const Color(0xFF05060B),
            const Color(0xFF0A0D18),
            const Color(0x558B9BB4),
            const Color(0xB8E8EEF8),
          ],
          stops: const [0.0, 0.56, 0.84, 1.0],
        ).createShader(shellRect),
    );

    // 3. Swirling iridescent plasma lobes (blue, violet, cyan, warm coral glint) inside the orb
    canvas.save();
    canvas.clipPath(innerPath);

    // Chromatic sweep ribbon layer (rotates smoothly with phase)
    final sweepRect = Rect.fromCircle(center: c, radius: baseR * 1.1);
    canvas.drawCircle(
      c,
      baseR * 1.05,
      Paint()
        ..shader = SweepGradient(
          transform: GradientRotation(phase * 0.65),
          colors: const [
            Color(0xFF3E7BFA), // electric cobalt blue
            Color(0xFF9F5BFF), // vibrant violet
            Color(0xFF47C1FF), // cyan-sky
            Color(0xFF7CF2E8), // aqua ice
            Color(0xFFFF937E), // warm coral refraction
            Color(0xFF7D52FF), // indigo violet
            Color(0xFF3E7BFA),
          ],
        ).createShader(sweepRect)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
    );

    // Floating iridescent blobs shifting organically in 3D space (Screen blend for glass glow)
    _paintLobe(
      canvas,
      center: Offset(
        c.dx - baseR * 0.34 + math.cos(phase * 0.9) * baseR * (0.14 + low * 0.14),
        c.dy - baseR * 0.18 + math.sin(phase * 0.75) * baseR * (0.16 + mid * 0.12),
      ),
      radius: baseR * (0.64 + mid * 0.18),
      color: const Color(0xFF7DE8F2), // luminous aqua-cyan crescent
      alpha: 0.85,
      blur: 22,
    );

    _paintLobe(
      canvas,
      center: Offset(
        c.dx + baseR * 0.28 + math.sin(phase * 0.82 + 1.4) * baseR * (0.16 + mid * 0.14),
        c.dy + baseR * 0.28 + math.cos(phase * 0.72) * baseR * (0.15 + low * 0.12),
      ),
      radius: baseR * (0.72 + low * 0.22),
      color: const Color(0xFF4F5BFF), // electric blue-violet lower rim
      alpha: 0.90,
      blur: 24,
    );

    _paintLobe(
      canvas,
      center: Offset(
        c.dx - baseR * 0.22 + math.sin(phase * 1.1 + 2.6) * baseR * 0.18,
        c.dy + baseR * 0.26 + math.cos(phase * 0.95 + 0.8) * baseR * 0.14,
      ),
      radius: baseR * (0.58 + high * 0.18),
      color: const Color(0xFFC06BFF), // magenta-violet highlight
      alpha: 0.78,
      blur: 20,
    );

    _paintLobe(
      canvas,
      center: Offset(
        c.dx - baseR * 0.12 + math.cos(phase * 1.25 + 3.2) * baseR * 0.14,
        c.dy + baseR * 0.22 + math.sin(phase * 1.05 + 1.2) * baseR * 0.12,
      ),
      radius: baseR * (0.34 + energy * 0.12),
      color: const Color(0xFFFF8F7A), // subtle warm coral caustic glint
      alpha: 0.62,
      blur: 16,
    );

    // 4. Deep obsidian inner liquid void (creates the signature hollow 3D chrome-glass look!)
    final voidCenter = Offset(
      c.dx + baseR * 0.14 + math.cos(phase * 0.6) * baseR * 0.08,
      c.dy + baseR * 0.02 + math.sin(phase * 0.55) * baseR * 0.07,
    );
    final voidR = baseR * (0.56 - energy * 0.06);
    canvas.drawCircle(
      voidCenter,
      voidR,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color(0xFF010103),
            const Color(0xF003040A),
            const Color(0x99060814),
            Colors.transparent,
          ],
          stops: const [0.0, 0.55, 0.78, 1.0],
        ).createShader(Rect.fromCircle(center: voidCenter, radius: voidR)),
    );

    // Secondary soft inner dark pocket (bottom-left crease)
    final creaseCenter = Offset(
      c.dx - baseR * 0.26 + math.sin(phase * 0.8) * baseR * 0.05,
      c.dy + baseR * 0.22 + math.cos(phase * 0.7) * baseR * 0.05,
    );
    canvas.drawCircle(
      creaseCenter,
      baseR * 0.24,
      Paint()
        ..color = const Color(0xCC06040A)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14),
    );

    // 5. Crisp white liquid-glass caustic streaks along top-left & lower-left curvature
    final specularCenter = Offset(
      c.dx - baseR * 0.34 + math.cos(phase * 0.65) * 4.0,
      c.dy - baseR * 0.12 + math.sin(phase * 0.55) * 4.0,
    );
    canvas.drawOval(
      Rect.fromCenter(center: specularCenter, width: baseR * 0.28, height: baseR * 0.64),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.52 + energy * 0.18)
        ..blendMode = BlendMode.screen
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
    );

    final bottomGlint = Offset(c.dx - baseR * 0.14, c.dy + baseR * 0.38);
    canvas.drawOval(
      Rect.fromCenter(center: bottomGlint, width: baseR * 0.42, height: baseR * 0.18),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.44 + energy * 0.16)
        ..blendMode = BlendMode.screen
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 11),
    );

    canvas.restore(); // innerPath clip

    // 6. Outer glass Fresnel rim stroke & glossy silver contour reflections
    canvas.drawPath(
      outerPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.2
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: 0.65),
            const Color(0xFF9FB8FF).withValues(alpha: 0.25),
            Colors.white.withValues(alpha: 0.58),
            const Color(0xFFA78BFA).withValues(alpha: 0.35),
          ],
        ).createShader(shellRect)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.2),
    );

    canvas.restore(); // outerPath clip

    // 7. Delicate outer glass highlight border + live rotating voice frequency orbit ticks when listening
    canvas.drawPath(
      outerPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.15
        ..shader = SweepGradient(
          transform: GradientRotation(-phase * 0.45),
          colors: [
            Colors.white.withValues(alpha: 0.55),
            Colors.white.withValues(alpha: 0.08),
            const Color(0xFFC4B5FD).withValues(alpha: 0.38),
            Colors.white.withValues(alpha: 0.06),
            Colors.white.withValues(alpha: 0.55),
          ],
        ).createShader(shellRect),
    );

    if (listening && spectrum.isNotEmpty) {
      _paintFrequencyOrbit(canvas, c, baseR * 1.14, phase, spectrum);
    }
  }

  void _paintLobe(
    Canvas canvas, {
    required Offset center,
    required double radius,
    required Color color,
    required double alpha,
    required double blur,
  }) {
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = RadialGradient(
          colors: [
            color.withValues(alpha: alpha),
            color.withValues(alpha: alpha * 0.42),
            Colors.transparent,
          ],
          stops: const [0.0, 0.58, 1.0],
        ).createShader(Rect.fromCircle(center: center, radius: radius))
        ..blendMode = BlendMode.screen
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, blur),
    );
  }

  void _paintFrequencyOrbit(Canvas canvas, Offset center, double orbitR, double phase, List<double> bands) {
    final count = bands.length;
    final tickPaint = Paint()
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < count; i++) {
      final amp = bands[i].clamp(0.0, 1.0);
      if (amp < 0.06) continue;
      final a = (i / count) * math.pi * 2 + phase * 0.55;
      final len = 4.0 + amp * 15.0;
      final p1 = Offset(center.dx + math.cos(a) * orbitR, center.dy + math.sin(a) * orbitR);
      final p2 = Offset(center.dx + math.cos(a) * (orbitR + len), center.dy + math.sin(a) * (orbitR + len));
      tickPaint.color = Color.lerp(const Color(0xFF7DE8F2), const Color(0xFFD4F85A), amp)!
          .withValues(alpha: 0.22 + amp * 0.55);
      canvas.drawLine(p1, p2, tickPaint);
    }
  }

  /// Smooth closed Catmull-Rom / quadratic-midpoint spline over Fourier-perturbed polar points.
  Path _buildOrganicPath(
    Offset c,
    double radius,
    double p,
    double energy,
    double low,
    double mid,
    double high,
    double seed,
  ) {
    const n = 28;
    final pts = <Offset>[];
    for (var i = 0; i < n; i++) {
      final theta = (i / n) * math.pi * 2;
      final specBoost = spectrum.isNotEmpty && listening
          ? spectrum[(i * spectrum.length ~/ n) % spectrum.length] * 0.08
          : 0.0;
      final d = 1.0 +
          (0.042 + low * 0.055) * math.sin(theta * 2.0 + p * 0.9 + seed) +
          (0.036 + mid * 0.052) * math.cos(theta * 3.0 - p * 1.25 + seed * 1.7) +
          (0.022 + high * 0.04) * math.sin(theta * 5.0 + p * 1.8 - seed) +
          (0.015 + energy * 0.03) * math.cos(theta * 4.0 + p * 0.7) +
          specBoost;
      final r = radius * d;
      pts.add(Offset(c.dx + math.cos(theta) * r, c.dy + math.sin(theta) * r));
    }

    final path = Path();
    final firstMid = Offset((pts.last.dx + pts.first.dx) * 0.5, (pts.last.dy + pts.first.dy) * 0.5);
    path.moveTo(firstMid.dx, firstMid.dy);
    for (var i = 0; i < n; i++) {
      final cur = pts[i];
      final next = pts[(i + 1) % n];
      final midPt = Offset((cur.dx + next.dx) * 0.5, (cur.dy + next.dy) * 0.5);
      path.quadraticBezierTo(cur.dx, cur.dy, midPt.dx, midPt.dy);
    }
    path.close();
    return path;
  }

  double _bandMean(int from, int to) {
    if (spectrum.isEmpty) return 0.0;
    final end = math.min(to, spectrum.length);
    if (from >= end) return 0.0;
    var s = 0.0;
    for (var i = from; i < end; i++) {
      s += spectrum[i];
    }
    return s / (end - from);
  }

  @override
  bool shouldRepaint(_LiquidOrbPainter old) =>
      old.phase != phase ||
      old.level != level ||
      old.listening != listening ||
      old.paused != paused ||
      old.speakerId != speakerId ||
      !identical(old.spectrum, spectrum);
}
