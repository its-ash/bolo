import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:theme/theme.dart';

import '../main.dart';
import '../notes/note.dart';
import '../notes/note_search.dart';
import '../speech/dictation.dart';
import '../speech/languages.dart';
import '../widgets/voice_orb.dart';
import 'format.dart';
import 'note_screen.dart';
import 'settings_screen.dart';

/// Full-screen OLED voice studio with acid-lime accents, floating 3D iridescent morphing orb,
/// live white-to-muted streaming transcript, concentric-ring mic dock, and on-device FastICA
/// multi-speaker separation & summarization.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.services});

  final BoloServices services;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final DictationController _dictation = DictationController(s.platform);
  late final AppLifecycleListener _lifecycle;
  bool _saving = false;

  static const _bg = Color(0xFF050507);
  static const _lime = Color(0xFFD4F85A);
  static const _limeInk = Color(0xFF101114);
  static const _lavenderBtn = Color(0xFF555177);
  static const _darkBtn = Color(0xFF18181D);
  static const _inkBright = Color(0xFFF3F3F7);
  static const _inkMuted = Color(0xFF7B7C88);

  BoloServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onHide: () {
        if (_dictation.isListening || _dictation.isPaused) _stopAndSave(openNote: false);
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _dictation.dispose();
    super.dispose();
  }

  void _openNote(Note note) => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => NoteScreen(services: s, noteId: note.id)),
  );

  void _openSettings() => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => SettingsScreen(services: s)),
  );

  Future<void> _startListening() async {
    await _dictation.start(
      lang: s.settings.lang,
      keepAudio: s.settings.keepAudio,
      speakerSeparation: s.settings.speakerSeparation,
      targetSpeakers: s.settings.speakerCount,
    );
  }

  Future<void> _pauseOrResume() async {
    if (_dictation.isListening) {
      await _dictation.pause();
    } else if (_dictation.isPaused) {
      await _dictation.resume();
    }
  }

  Future<void> _stopAndSave({bool openNote = true}) async {
    if (_saving) return;
    _saving = true;
    final note = await _dictation.stop();
    if (note != null) await s.notes.put(note);
    _saving = false;
    if (!mounted) return;
    if (note == null) {
      context.showToast('Nothing was heard, so no recording was saved.');
      return;
    }
    if (openNote) _openNote(note);
  }

  Future<void> _cancelListening() async {
    if (_dictation.text.trim().isNotEmpty) {
      final ok = await UiDialog.confirm(
        context,
        title: 'Discard recording?',
        message: 'The live transcript and audio from this session will not be saved.',
        confirmLabel: 'Discard',
        destructive: true,
      );
      if (!ok || !mounted) return;
    }
    await _dictation.cancel();
  }

  void _cycleLang() {
    final all = SpeechLanguage.all;
    final idx = all.indexWhere((l) => l.tag == s.settings.lang);
    final next = all[(idx + 1) % all.length];
    s.settings.setLang(next.tag);
    context.showToast('Language: ${next.label}');
  }

  void _cycleSpeakerMode() {
    if (!s.settings.speakerSeparation) {
      s.settings.setSpeakerSeparation(true);
      s.settings.setSpeakerCount(0);
      context.showToast('ICA Speaker Separation: Auto');
      return;
    }
    final next = switch (s.settings.speakerCount) {
      0 => 2,
      2 => 3,
      _ => -1,
    };
    if (next == -1) {
      s.settings.setSpeakerSeparation(false);
      context.showToast('Single-speaker mode');
    } else {
      s.settings.setSpeakerCount(next);
      context.showToast('ICA Speaker Separation: $next speakers');
    }
  }

  void _openRecordingsSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _RecordingsLibrarySheet(
        services: s,
        onOpenNote: (note) {
          Navigator.of(context).pop();
          _openNote(note);
        },
        onOpenSettings: () {
          Navigator.of(context).pop();
          _openSettings();
        },
      ),
    );
  }

  void _openLiveTranscriptSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _LiveTranscriptSheet(dictation: _dictation),
    );
  }

  String _langCode() => switch (s.settings.lang) {
    'en-IN' => 'EN',
    'hi-IN' => 'HI',
    _ => 'AUTO',
  };

  String _pillTitle() {
    if (!s.settings.speakerSeparation) return 'Bolo';
    return switch (s.settings.speakerCount) {
      2 => 'Bolo · 2P',
      3 => 'Bolo · 3P',
      _ => 'Bolo AI',
    };
  }

  String _statusLabel(DictationController d) {
    if (d.phase == DictationPhase.stopping) return 'Analyzing ICA…';
    if (d.phase == DictationPhase.starting) return 'Connecting…';
    if (d.isPaused) return 'Paused · ${formatClockMs(d.elapsedMs)}';
    if (d.isListening) {
      if (d.detectedSpeakers >= 2) {
        return '${d.detectedSpeakers} Speakers · ${formatClockMs(d.elapsedMs)}';
      }
      return 'Listening · ${formatClockMs(d.elapsedMs)}';
    }
    return 'Online';
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarColor: _bg,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
      child: ListenableBuilder(
        listenable: Listenable.merge([s.notes, s.settings, _dictation]),
        builder: (context, _) {
          final d = _dictation;
          final active = d.isActive;
          final busy = d.isBusy;
          final notesCount = s.notes.notes.length;

          return PopScope(
            canPop: !active && !busy,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && (d.isListening || d.isPaused)) {
                _stopAndSave(openNote: false);
              }
            },
            child: Scaffold(
              backgroundColor: _bg,
              body: Stack(
                children: [
                  const Positioned.fill(
                    child: IgnorePointer(
                      child: CustomPaint(painter: ContourBackgroundPainter()),
                    ),
                  ),
                  SafeArea(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final orbSize = math.min(264.0, math.min(constraints.maxWidth * 0.72, constraints.maxHeight * 0.36));
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Top bar: quiet language toggle, centered acid-lime pill, quiet settings
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                              child: SizedBox(
                                height: 40,
                                child: Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: _QuietTopButton(
                                        tooltip: 'Dictation language: ${SpeechLanguage.of(s.settings.lang).label}',
                                        onTap: active || busy ? null : _cycleLang,
                                        child: Text(
                                          _langCode(),
                                          style: UiTypography.mono(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w600,
                                            color: active ? _inkMuted.withValues(alpha: 0.45) : _inkMuted,
                                          ),
                                        ),
                                      ),
                                    ),
                                    // Centered Acid-Lime Hero Pill (exact match to "AI Buddy")
                                    Tooltip(
                                      message: 'Tap to switch ICA speaker separation mode',
                                      child: Material(
                                        color: _lime,
                                        borderRadius: BorderRadius.circular(999),
                                        child: InkWell(
                                          onTap: active || busy ? null : _cycleSpeakerMode,
                                          borderRadius: BorderRadius.circular(999),
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 7),
                                            child: Text(
                                              _pillTitle(),
                                              style: context.text.labelLarge?.copyWith(
                                                color: _limeInk,
                                                fontWeight: FontWeight.w600,
                                                letterSpacing: 0.1,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: _QuietTopButton(
                                        tooltip: 'Settings',
                                        onTap: _openSettings,
                                        child: const Icon(Icons.settings_rounded, size: 19, color: _inkMuted),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),
                            // Status line: glowing lime dot + Online / Listening / Speakers
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: d.isPaused ? const Color(0xFFF9AB00) : _lime,
                                    boxShadow: [
                                      BoxShadow(
                                        color: (d.isPaused ? const Color(0xFFF9AB00) : _lime).withValues(alpha: 0.65),
                                        blurRadius: d.isListening ? 8 : 4,
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  _statusLabel(d),
                                  style: context.text.bodySmall?.copyWith(
                                    color: _inkMuted,
                                    fontSize: 13,
                                    letterSpacing: 0.2,
                                  ),
                                ),
                              ],
                            ),
                            if (d.errorCode != null) ...[
                              Padding(
                                padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                                child: _ErrorBanner(dictation: d, services: s),
                              ),
                            ] else if (d.notice != null) ...[
                              Padding(
                                padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                                child: _NoticeBanner(code: d.notice!),
                              ),
                            ],
                            const Spacer(flex: 2),
                            // Centerpiece 3D Iridescent Liquid Voice Orb
                            Center(
                              child: IridescentVoiceOrb(
                                size: orbSize,
                                listening: d.isListening,
                                paused: d.isPaused,
                                level: d.level,
                                spectrum: d.spectrum,
                                activeSpeakerId: d.activeSpeakerId,
                                onTap: busy
                                    ? null
                                    : active
                                    ? _openLiveTranscriptSheet
                                    : _startListening,
                              ),
                            ),
                            const Spacer(flex: 2),
                            // Centered crisp white + muted gray live transcript display
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 28),
                              child: _TranscriptStage(
                                dictation: d,
                                notesCount: notesCount,
                                onTapLive: active ? _openLiveTranscriptSheet : null,
                                onTapLibrary: !active && notesCount > 0 ? _openRecordingsSheet : null,
                              ),
                            ),
                            const Spacer(flex: 1),
                            // Bottom 3-Button Voice Dock with concentric ripple rings
                            Padding(
                              padding: const EdgeInsets.fromLTRB(28, 4, 28, 18),
                              child: _OrbBottomDock(
                                phase: d.phase,
                                level: d.level,
                                notesCount: notesCount,
                                onPrimary: busy
                                    ? null
                                    : active
                                    ? () => _stopAndSave(openNote: true)
                                    : _startListening,
                                onLeft: active ? _pauseOrResume : _openRecordingsSheet,
                                onRight: active ? _cancelListening : _cycleSpeakerMode,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _QuietTopButton extends StatelessWidget {
  const _QuietTopButton({required this.tooltip, required this.onTap, required this.child});

  final String tooltip;
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(999),
            child: SizedBox(width: 40, height: 40, child: Center(child: child)),
          ),
        ),
      ),
    );
  }
}

/// Centered high-contrast two-tone streaming transcript matching the attached UI's
/// bright white committed words transitioning into muted gray live/trailing words.
class _TranscriptStage extends StatelessWidget {
  const _TranscriptStage({
    required this.dictation,
    required this.notesCount,
    this.onTapLive,
    this.onTapLibrary,
  });

  final DictationController dictation;
  final int notesCount;
  final VoidCallback? onTapLive;
  final VoidCallback? onTapLibrary;

  @override
  Widget build(BuildContext context) {
    final active = dictation.isActive;
    final committed = _tailWords(dictation.committedText, 14);
    final partial = dictation.partialText;

    final baseStyle = context.text.headlineSmall?.copyWith(
      fontSize: 21,
      height: 1.44,
      fontWeight: FontWeight.w400,
      color: _HomeScreenState._inkBright,
      letterSpacing: -0.2,
    );
    final mutedStyle = baseStyle?.copyWith(color: _HomeScreenState._inkMuted);

    Widget content;
    if (active) {
      final hasWords = committed.isNotEmpty || partial.isNotEmpty;
      content = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dictation.detectedSpeakers >= 2) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFF14141A),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: const Color(0xFF262632)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: context.colors.chartColor(dictation.activeSpeakerId),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'Speaker ${dictation.activeSpeakerId + 1} · ICA live',
                    style: UiTypography.mono(fontSize: 10.5, color: _HomeScreenState._inkMuted),
                  ),
                ],
              ),
            ),
          ],
          Text.rich(
            hasWords
                ? TextSpan(
                    style: baseStyle,
                    children: [
                      if (committed.isNotEmpty) TextSpan(text: committed),
                      if (partial.isNotEmpty)
                        TextSpan(
                          text: '${committed.isEmpty ? '' : ' '}$partial',
                          style: mutedStyle,
                        ),
                    ],
                  )
                : TextSpan(
                    style: baseStyle,
                    children: [
                      TextSpan(text: dictation.isPaused ? 'Recording paused ' : 'Listening for voices '),
                      TextSpan(
                        text: dictation.isPaused ? 'tap play to continue' : 'and separating speakers…',
                        style: mutedStyle,
                      ),
                    ],
                  ),
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      );
    } else {
      content = Text.rich(
        notesCount > 0
            ? TextSpan(
                style: baseStyle,
                children: [
                  const TextSpan(text: 'Tap the mic to listen '),
                  TextSpan(
                    text: 'or browse $notesCount saved ${notesCount == 1 ? 'note' : 'notes'}',
                    style: mutedStyle,
                  ),
                ],
              )
            : TextSpan(
                style: baseStyle,
                children: [
                  const TextSpan(text: 'Tap the mic to start '),
                  TextSpan(text: 'multi-speaker ICA notes', style: mutedStyle),
                ],
              ),
        textAlign: TextAlign.center,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
      );
    }

    return GestureDetector(
      onTap: active ? onTapLive : onTapLibrary,
      behavior: HitTestBehavior.opaque,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 88),
        child: Center(child: content),
      ),
    );
  }

  static String _tailWords(String s, int maxWords) {
    final trimmed = s.trim();
    if (trimmed.isEmpty) return '';
    final words = trimmed.split(RegExp(r'\s+'));
    if (words.length <= maxWords) return trimmed;
    return words.sublist(words.length - maxWords).join(' ');
  }
}

/// Bottom 3-button dock matching the attached UI:
/// left lavender circle, center acid-lime mic/stop button inside 3 concentric hairline rings,
/// right dark charcoal circle.
class _OrbBottomDock extends StatelessWidget {
  const _OrbBottomDock({
    required this.phase,
    required this.level,
    required this.notesCount,
    required this.onPrimary,
    required this.onLeft,
    required this.onRight,
  });

  final DictationPhase phase;
  final double level;
  final int notesCount;
  final VoidCallback? onPrimary;
  final VoidCallback onLeft;
  final VoidCallback onRight;

  @override
  Widget build(BuildContext context) {
    final active = phase == DictationPhase.active || phase == DictationPhase.paused;
    final listening = phase == DictationPhase.active;
    final paused = phase == DictationPhase.paused;
    final busy = phase == DictationPhase.starting || phase == DictationPhase.stopping;

    return SizedBox(
      height: 146,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Left lavender-slate circular button (Recordings when idle; Pause/Resume when recording)
          _SideDockCircle(
            color: _HomeScreenState._lavenderBtn,
            tooltip: active ? (paused ? 'Resume listening' : 'Pause listening') : 'Recordings & summaries',
            badgeCount: !active && notesCount > 0 ? notesCount : null,
            onTap: busy ? null : onLeft,
            icon: active
                ? (paused ? Icons.play_arrow_rounded : Icons.pause_rounded)
                : Icons.subtitles_outlined,
            iconColor: _HomeScreenState._inkBright,
          ),
          // Center Acid-Lime Mic/Stop Button with 3 concentric ripple rings
          SizedBox(
            width: 146,
            height: 146,
            child: CustomPaint(
              painter: _ConcentricRingsPainter(
                level: listening ? level : 0.0,
                active: listening,
              ),
              child: Center(
                child: Semantics(
                  button: true,
                  label: active ? 'Stop and save' : 'Start listening',
                  child: Tooltip(
                    message: active ? 'Stop and save' : 'Start listening',
                    child: Material(
                      color: _HomeScreenState._lime,
                      shape: const CircleBorder(),
                      elevation: 0,
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: onPrimary,
                        child: SizedBox(
                          width: 74,
                          height: 74,
                          child: Center(
                            child: busy
                                ? const UiSpinner(size: 26, color: _HomeScreenState._limeInk)
                                : Icon(
                                    active ? Icons.stop_rounded : Icons.mic_none_rounded,
                                    size: 32,
                                    color: _HomeScreenState._limeInk,
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          // Right dark circular button (Cancel X when recording; ICA speaker mode when idle)
          _SideDockCircle(
            color: _HomeScreenState._darkBtn,
            tooltip: active ? 'Cancel recording' : 'Switch ICA speaker mode',
            onTap: busy ? null : onRight,
            icon: active ? Icons.close_rounded : Icons.groups_rounded,
            iconColor: _HomeScreenState._inkMuted,
          ),
        ],
      ),
    );
  }
}

class _SideDockCircle extends StatelessWidget {
  const _SideDockCircle({
    required this.color,
    required this.tooltip,
    required this.onTap,
    required this.icon,
    required this.iconColor,
    this.badgeCount,
  });

  final Color color;
  final String tooltip;
  final VoidCallback? onTap;
  final IconData icon;
  final Color iconColor;
  final int? badgeCount;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Material(
              color: color,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onTap,
                child: SizedBox(
                  width: 50,
                  height: 50,
                  child: Icon(icon, size: 22, color: iconColor),
                ),
              ),
            ),
            if (badgeCount != null)
              Positioned(
                top: -2,
                right: -2,
                child: IgnorePointer(
                  child: Container(
                    constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    decoration: BoxDecoration(
                      color: _HomeScreenState._lime,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: _HomeScreenState._bg, width: 2),
                    ),
                    child: Center(
                      child: Text(
                        badgeCount! > 99 ? '99+' : '$badgeCount',
                        style: UiTypography.mono(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          color: _HomeScreenState._limeInk,
                        ),
                      ),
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

class _ConcentricRingsPainter extends CustomPainter {
  const _ConcentricRingsPainter({required this.level, required this.active});

  final double level;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width * 0.5, size.height * 0.5);
    final boost = active ? level * 7.0 : 0.0;
    final radii = [46.0 + boost * 0.4, 58.0 + boost * 0.75, 70.0 + boost];
    final alphas = [0.13, 0.08, 0.045];

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    for (var i = 0; i < radii.length; i++) {
      paint.color = (active && i == 0 ? _HomeScreenState._lime : Colors.white)
          .withValues(alpha: alphas[i] + (active ? level * 0.12 : 0.0));
      canvas.drawCircle(c, radii[i].clamp(40.0, size.shortestSide * 0.5), paint);
    }
  }

  @override
  bool shouldRepaint(_ConcentricRingsPainter old) => old.level != level || old.active != active;
}

/// Sleek modal sheet listing all saved voice recordings, searchable by text, topics, or speaker names.
class _RecordingsLibrarySheet extends StatefulWidget {
  const _RecordingsLibrarySheet({
    required this.services,
    required this.onOpenNote,
    required this.onOpenSettings,
  });

  final BoloServices services;
  final ValueChanged<Note> onOpenNote;
  final VoidCallback onOpenSettings;

  @override
  State<_RecordingsLibrarySheet> createState() => _RecordingsLibrarySheetState();
}

class _RecordingsLibrarySheetState extends State<_RecordingsLibrarySheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return DraggableScrollableSheet(
      initialChildSize: 0.74,
      minChildSize: 0.45,
      maxChildSize: 0.94,
      builder: (ctx, scroll) => Container(
        decoration: BoxDecoration(
          color: colors.background,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          border: Border.all(color: colors.border),
        ),
        child: ListenableBuilder(
          listenable: widget.services.notes,
          builder: (context, _) {
            final notes = widget.services.notes.search(_query);
            final searching = searchTerms(_query).isNotEmpty;

            return Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(color: colors.gray(4), borderRadius: BorderRadius.circular(99)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 12, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text('Recordings', style: context.text.titleLarge),
                      ),
                      UiIconButton(
                        Icons.settings_rounded,
                        tooltip: 'Settings',
                        onPressed: widget.onOpenSettings,
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: UiSearchField(
                    hint: 'Search recordings, speakers, topics',
                    onChanged: (v) => setState(() => _query = v),
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: notes.isEmpty
                      ? UiEmptyState(
                          icon: searching ? Icons.search_off_rounded : Icons.mic_none_rounded,
                          title: searching ? 'No recordings match' : 'No recordings yet',
                          message: searching
                              ? 'Try fewer or different words.'
                              : 'Tap the lime mic button to record and separate speakers with ICA.',
                        )
                      : ListView.separated(
                          controller: scroll,
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                          itemCount: notes.length,
                          separatorBuilder: (_, _) => const UiDivider(),
                          itemBuilder: (_, i) => _RecordingRow(
                            note: notes[i],
                            query: _query,
                            onTap: () => widget.onOpenNote(notes[i]),
                          ),
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _RecordingRow extends StatelessWidget {
  const _RecordingRow({required this.note, required this.query, required this.onTap});

  final Note note;
  final String query;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final searching = searchTerms(query).isNotEmpty;
    final preview = searching
        ? snippet(note.text, query, length: 96)
        : (note.summary != null && note.summary!.overview.isNotEmpty && note.summary!.overview != note.title
            ? note.summary!.overview
            : '');
    final metaStyle = context.text.bodySmall?.copyWith(color: colors.textSubtle);

    return InkWell(
      onTap: onTap,
      borderRadius: UiRadius.all(UiRadius.md),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (note.pinned) ...[
                  Icon(Icons.push_pin_rounded, size: 14, color: colors.accent),
                  const SizedBox(width: UiSpace.xs),
                ],
                Expanded(
                  child: UiHighlightText(
                    note.title,
                    query,
                    style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (note.isMultiSpeaker) ...[
                  const SizedBox(width: UiSpace.sm),
                  UiTag('${note.speakerCount}P ICA', icon: Icons.groups_rounded, status: UiStatus.accent),
                ],
              ],
            ),
            if (preview.isNotEmpty) ...[
              const SizedBox(height: 3),
              UiHighlightText(
                preview,
                query,
                style: context.text.bodySmall?.copyWith(color: colors.textMuted),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
            const SizedBox(height: 5),
            Row(
              children: [
                Text(formatDateShort(note.createdAt), style: metaStyle),
                if (note.summary != null && note.summary!.topics.isNotEmpty) ...[
                  Text(' · ', style: metaStyle),
                  Expanded(
                    child: Text(
                      note.summary!.topics.take(2).join(', '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: metaStyle,
                    ),
                  ),
                ] else
                  const Spacer(),
                const SizedBox(width: UiSpace.sm),
                Text(
                  formatClockHms(note.durationMs),
                  style: UiTypography.mono(fontSize: 12, color: colors.textSubtle),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _LiveTranscriptSheet extends StatelessWidget {
  const _LiveTranscriptSheet({required this.dictation});

  final DictationController dictation;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return DraggableScrollableSheet(
      initialChildSize: 0.62,
      minChildSize: 0.35,
      maxChildSize: 0.9,
      builder: (ctx, scroll) => Container(
        decoration: BoxDecoration(
          color: colors.surfaceRaised,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          border: Border.all(color: colors.border),
        ),
        child: ListenableBuilder(
          listenable: dictation,
          builder: (context, _) {
            final segs = dictation.liveSegments;
            final partial = dictation.partialText;
            return Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(color: colors.gray(4), borderRadius: BorderRadius.circular(99)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 16, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Live ICA Transcript', style: context.text.titleMedium),
                            Text(
                              dictation.detectedSpeakers >= 2
                                  ? '${dictation.detectedSpeakers} speakers separated in real time'
                                  : 'Listening and analyzing voice frequencies…',
                              style: context.text.bodySmall?.copyWith(color: colors.textMuted),
                            ),
                          ],
                        ),
                      ),
                      UiStatusPill(
                        dictation.isPaused ? 'Paused' : 'Live',
                        status: dictation.isPaused ? UiStatus.warning : UiStatus.success,
                        pulse: dictation.isListening,
                      ),
                    ],
                  ),
                ),
                const UiDivider(),
                Expanded(
                  child: segs.isEmpty && partial.isEmpty
                      ? const UiEmptyState(
                          icon: Icons.graphic_eq_rounded,
                          title: 'Listening…',
                          message: 'Start speaking. Sentences will separate by speaker here.',
                        )
                      : ListView(
                          controller: scroll,
                          padding: const EdgeInsets.all(16),
                          children: [
                            for (final seg in segs)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: _LiveSegmentBubble(
                                  speakerId: seg.speakerId,
                                  text: seg.text,
                                  timestamp: formatClockMs(seg.startMs),
                                  isPartial: false,
                                ),
                              ),
                            if (partial.isNotEmpty)
                              _LiveSegmentBubble(
                                speakerId: dictation.activeSpeakerId,
                                text: partial,
                                timestamp: formatClockMs(dictation.elapsedMs),
                                isPartial: true,
                              ),
                          ],
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _LiveSegmentBubble extends StatelessWidget {
  const _LiveSegmentBubble({
    required this.speakerId,
    required this.text,
    required this.timestamp,
    required this.isPartial,
  });

  final int speakerId;
  final String text;
  final String timestamp;
  final bool isPartial;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final tint = colors.chartColor(speakerId);
    return UiCard(
      variant: UiCardVariant.outlined,
      padding: const EdgeInsets.all(UiSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(shape: BoxShape.circle, color: tint),
              ),
              const SizedBox(width: 6),
              Text(
                'Speaker ${speakerId + 1}',
                style: context.text.labelMedium?.copyWith(color: tint, fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              Text(timestamp, style: UiTypography.mono(fontSize: 11, color: colors.textSubtle)),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            text,
            style: context.text.bodyMedium?.copyWith(
              color: isPartial ? colors.textMuted : colors.text,
              fontStyle: isPartial ? FontStyle.italic : FontStyle.normal,
            ),
          ),
        ],
      ),
    );
  }
}

class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner({required this.code});

  final String code;

  @override
  Widget build(BuildContext context) {
    final message = switch (code) {
      'audio_unsupported' =>
        'This phone\'s speech service cannot share the microphone, so Bolo saves text only for this note.',
      'audio_needs_13' => 'Keeping audio needs Android 13 or later. Saving text only.',
      'audio_unavailable' => 'Could not start the audio recording. Saving text only.',
      _ => code,
    };
    return UiAlert(message, status: UiStatus.info);
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.dictation, required this.services});

  final DictationController dictation;
  final BoloServices services;

  @override
  Widget build(BuildContext context) {
    final code = dictation.errorCode ?? '';
    final lang = services.settings.lang;
    final name = SpeechLanguage.of(lang).label;
    String message;
    String? action;
    VoidCallback? onAction;
    if (dictation.offlineMissing) {
      message =
          'No offline speech pack for $name is installed, and there is no internet. '
          'Download the language pack, then try again.';
      action = 'Download language';
      onAction = () => services.platform.openLanguageSettings(lang);
    } else {
      switch (code) {
        case 'mic_denied':
          message = 'Bolo needs the microphone to hear you.';
          action = 'Open settings';
          onAction = services.platform.openAppSettings;
        case 'permission':
          message = 'The speech service was not allowed to use the microphone.';
          action = 'Open settings';
          onAction = services.platform.openAppSettings;
        case 'no_recognizer':
          message = 'This phone has no speech recognition service. Install or enable Speech Services by Google.';
          action = 'Open settings';
          onAction = () => services.platform.openLanguageSettings(lang);
        case 'busy':
          message = 'The speech service is busy. Close other apps that use the microphone and try again.';
        default:
          message = 'Speech recognition stopped ($code). Tap the mic to try again.';
      }
    }
    return UiAlert(
      message,
      status: UiStatus.warning,
      action: action == null
          ? null
          : UiButton(action, size: UiSize.sm, variant: UiButtonVariant.secondary, onPressed: onAction),
    );
  }
}
