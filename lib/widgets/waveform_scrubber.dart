import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:theme/theme.dart';

import '../notes/note.dart';

/// Interactive hardware-style waveform scrubber with speaker timeline color markers and red playhead.
class WaveformScrubber extends StatelessWidget {
  const WaveformScrubber({
    super.key,
    required this.waveform,
    required this.segments,
    required this.positionMs,
    required this.durationMs,
    required this.onSeek,
    this.highlightedSpeakerId,
  });

  final List<double> waveform;
  final List<TranscriptSegment> segments;
  final int positionMs;
  final int durationMs;
  final ValueChanged<int> onSeek;
  final int? highlightedSpeakerId;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final dur = math.max(1, durationMs);
    final progress = (positionMs / dur).clamp(0.0, 1.0);
    final speakerPalette = [for (var i = 0; i < 6; i++) colors.chartColor(i)];

    void handleOffset(Offset localPosition, double width) {
      if (width <= 0) return;
      final ratio = (localPosition.dx / width).clamp(0.0, 1.0);
      onSeek((ratio * dur).round());
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => handleOffset(d.localPosition, width),
          onHorizontalDragUpdate: (d) => handleOffset(d.localPosition, width),
          child: SizedBox(
            height: 52,
            width: double.infinity,
            child: CustomPaint(
              painter: _WaveformScrubberPainter(
                waveform: waveform,
                segments: segments,
                durationMs: dur,
                progress: progress,
                speakerPalette: speakerPalette,
                highlightedSpeakerId: highlightedSpeakerId,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _WaveformScrubberPainter extends CustomPainter {
  _WaveformScrubberPainter({
    required this.waveform,
    required this.segments,
    required this.durationMs,
    required this.progress,
    required this.speakerPalette,
    required this.highlightedSpeakerId,
  });

  final List<double> waveform;
  final List<TranscriptSegment> segments;
  final int durationMs;
  final double progress;
  final List<Color> speakerPalette;
  final int? highlightedSpeakerId;

  @override
  void paint(Canvas canvas, Size size) {
    // Subtle scanlines
    final scan = Paint()
      ..color = const Color(0x0AFFFFFF)
      ..strokeWidth = 1;
    for (var y = 2.0; y < size.height; y += 4.0) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), scan);
    }

    final barCount = math.max(32, (size.width / 4.8).floor());
    final step = size.width / barCount;
    final centerY = (size.height - 6) * 0.5;
    final maxHalf = (size.height - 16) * 0.5;
    final playX = size.width * progress;

    final barPaint = Paint()
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;

    for (var i = 0; i < barCount; i++) {
      final x = i * step + step * 0.5;
      final t = i / math.max(1, barCount - 1);
      final amp = _sampleAt(t);
      final halfH = math.max(2.0, math.pow(amp.clamp(0.05, 1.0), 0.72) * maxHalf);
      final played = x <= playX;
      barPaint.color = played ? const Color(0xFFF3F3F6) : const Color(0x4DFFFFFF);
      canvas.drawLine(Offset(x, centerY - halfH), Offset(x, centerY + halfH), barPaint);
    }

    // Speaker segment ribbons along the bottom edge
    if (segments.isNotEmpty && durationMs > 0) {
      final trackY = size.height - 3.0;
      for (final seg in segments) {
        final sX = ((seg.startMs / durationMs).clamp(0.0, 1.0)) * size.width;
        final eX = ((seg.endMs / durationMs).clamp(0.0, 1.0)) * size.width;
        final dim = highlightedSpeakerId != null && seg.speakerId != highlightedSpeakerId;
        final color = speakerPalette[seg.speakerId % speakerPalette.length];
        canvas.drawLine(
          Offset(sX, trackY),
          Offset(math.max(sX + 3, eX), trackY),
          Paint()
            ..color = color.withValues(alpha: dim ? 0.18 : 0.9)
            ..strokeWidth = 3.0
            ..strokeCap = StrokeCap.round,
        );
      }
    }

    // Acid-lime playhead line + top dot harmonizing with the OLED voice studio
    const lime = Color(0xFFD4F85A);
    canvas.drawLine(
      Offset(playX, 5),
      Offset(playX, size.height - 6),
      Paint()
        ..color = lime
        ..strokeWidth = 1.8,
    );
    canvas.drawCircle(Offset(playX, 5), 3.4, Paint()..color = lime);
  }

  double _sampleAt(double t) {
    if (waveform.isEmpty) {
      return 0.18 + 0.52 * (0.5 + 0.5 * math.sin(t * 28.0) * math.cos(t * 11.0));
    }
    final idx = (t * (waveform.length - 1)).round().clamp(0, waveform.length - 1);
    return waveform[idx];
  }

  @override
  bool shouldRepaint(_WaveformScrubberPainter old) =>
      old.progress != progress ||
      old.highlightedSpeakerId != highlightedSpeakerId ||
      old.waveform.length != waveform.length ||
      old.segments.length != segments.length;
}
