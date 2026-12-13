import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../notes/note.dart';
import 'ica.dart';
import 'speech_platform.dart';
import 'summarizer.dart';
import 'transcript.dart';

enum DictationPhase { idle, starting, active, paused, stopping }

enum StartOutcome { started, micDenied, noRecognizer, failed }

/// One dictation at a time: starts the recognizer, tracks real-time FFT voice frequency spectrum,
/// separates multiple speakers via FastICA, and produces a grouped + summarized [Note] on stop.
class DictationController extends ChangeNotifier {
  DictationController(this.platform);

  static const int spectrumBands = 24;
  static const int maxLiveWaveform = 120;

  final SpeechPlatform platform;

  DictationPhase _phase = DictationPhase.idle;
  TranscriptBuilder _transcript = TranscriptBuilder();
  StreamSubscription<SpeechEvent>? _sub;
  Timer? _clockTimer;
  final Stopwatch _stopwatch = Stopwatch();

  String _id = '';
  String _lang = '';
  DateTime _startedAt = DateTime.now();
  bool _speakerSeparation = true;
  int _targetSpeakers = 0;

  bool _keepingAudio = false;
  bool _halted = false;
  double _level = 0;
  List<double> _spectrum = List<double>.filled(spectrumBands, 0.0);
  final List<double> _waveform = [];
  final List<double> _allLevels = [];
  final List<RawUtterance> _utterances = [];
  final List<List<double>> _currentFrames = [];
  final List<double> _currentLevels = [];
  int? _currentUtteranceStartMs;

  List<TranscriptSegment> _liveSegments = const [];
  int _detectedSpeakers = 0;
  int _activeSpeakerId = 0;
  double _icaConfidence = 0.0;
  int _synthPhase = 0;

  String? _errorCode;
  bool _offlineMissing = false;
  String? _notice;
  bool _disposed = false;

  DictationPhase get phase => _phase;
  bool get isActive =>
      _phase == DictationPhase.active || _phase == DictationPhase.starting || _phase == DictationPhase.paused;
  bool get isListening => _phase == DictationPhase.active;
  bool get isPaused => _phase == DictationPhase.paused;
  bool get isBusy => _phase == DictationPhase.starting || _phase == DictationPhase.stopping;

  /// Active recording time in milliseconds (pauses while paused).
  int get elapsedMs => _stopwatch.elapsedMilliseconds;

  /// What has been said so far (finished text plus the words being heard).
  String get text => _transcript.text;

  /// Finished text only.
  String get committedText => _transcript.committed;

  /// The words still being recognized.
  String get partialText => _transcript.partial;

  /// Live speaker-separated utterances as they accumulate during recording.
  List<TranscriptSegment> get liveSegments => _liveSegments;

  /// Number of speakers detected so far by live FastICA.
  int get detectedSpeakers => _detectedSpeakers;

  /// Speaker currently talking (0-based).
  int get activeSpeakerId => _activeSpeakerId;

  /// Audio is being saved next to the text for this note.
  bool get keepingAudio => _keepingAudio;

  /// The recognizer stopped by itself after an error; [stop] still saves what we have.
  bool get halted => _halted;

  /// Microphone loudness, 0..1.
  double get level => _level;

  /// Live 24-band voice frequency spectrum, each 0..1.
  List<double> get spectrum => _spectrum;

  /// Rolling live waveform amplitude bars for the recorder scanner display.
  List<double> get waveform => _waveform;

  String? get errorCode => _errorCode;

  /// The error means a speech pack for the language is missing (or needs internet).
  bool get offlineMissing => _offlineMissing;

  /// A non-fatal message, e.g. the audio copy was dropped.
  String? get notice => _notice;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<StartOutcome> start({
    required String lang,
    required bool keepAudio,
    bool speakerSeparation = true,
    int targetSpeakers = 0,
  }) async {
    if (_disposed || _phase != DictationPhase.idle) return StartOutcome.failed;
    _phase = DictationPhase.starting;
    _transcript = TranscriptBuilder();
    _halted = false;
    _level = 0;
    _spectrum = List<double>.filled(spectrumBands, 0.0);
    _waveform.clear();
    _allLevels.clear();
    _utterances.clear();
    _currentFrames.clear();
    _currentLevels.clear();
    _currentUtteranceStartMs = null;
    _liveSegments = const [];
    _detectedSpeakers = 0;
    _activeSpeakerId = 0;
    _icaConfidence = 0.0;
    _errorCode = null;
    _offlineMissing = false;
    _notice = null;
    _keepingAudio = false;
    _lang = lang;
    _speakerSeparation = speakerSeparation;
    _targetSpeakers = targetSpeakers;
    _stopwatch
      ..stop()
      ..reset();
    _clockTimer?.cancel();
    _notify();

    final status = await platform.status();
    if (_disposed) return StartOutcome.failed;
    if (!status.available) {
      _fail('no_recognizer');
      return StartOutcome.noRecognizer;
    }
    if (!status.mic) {
      final granted = await platform.requestMic();
      if (_disposed) return StartOutcome.failed;
      if (!granted) {
        _phase = DictationPhase.idle;
        _errorCode = 'mic_denied';
        _notify();
        return StartOutcome.micDenied;
      }
    }

    _startedAt = DateTime.now();
    _id = _startedAt.millisecondsSinceEpoch.toString();
    _sub = platform.events.listen(_onEvent);
    try {
      _keepingAudio = await platform.start(id: _id, lang: lang, keepAudio: keepAudio);
    } catch (_) {
      await _sub?.cancel();
      _sub = null;
      if (_disposed) return StartOutcome.failed;
      _fail('start_failed');
      return StartOutcome.failed;
    }
    if (_disposed) {
      await _sub?.cancel();
      _sub = null;
      try {
        await platform.stop();
      } catch (_) {}
      return StartOutcome.failed;
    }
    _phase = DictationPhase.active;
    _stopwatch.start();
    _startClock();
    _notify();
    return StartOutcome.started;
  }

  Future<void> pause() async {
    if (_disposed || _phase != DictationPhase.active) return;
    _phase = DictationPhase.paused;
    _stopwatch.stop();
    _clockTimer?.cancel();
    _clockTimer = null;
    _level = 0.0;
    _spectrum = List<double>.filled(spectrumBands, 0.0);
    _commitPendingPartial();
    _notify();
    try {
      await platform.pause();
    } catch (_) {}
  }

  Future<void> resume() async {
    if (_disposed || _phase != DictationPhase.paused) return;
    _phase = DictationPhase.active;
    _stopwatch.start();
    _startClock();
    _notify();
    try {
      await platform.resume();
    } catch (_) {}
  }

  /// Stops listening and discards the current recording without saving.
  Future<void> cancel() async {
    if (_disposed || (_phase != DictationPhase.active && _phase != DictationPhase.paused)) return;
    _phase = DictationPhase.stopping;
    _stopwatch.stop();
    _clockTimer?.cancel();
    _clockTimer = null;
    _notify();
    try {
      final res = await platform.stop();
      final path = res.audioPath;
      if (path != null) {
        final f = File(path);
        if (await f.exists()) await f.delete();
      }
    } catch (_) {}
    await _sub?.cancel();
    _sub = null;
    _transcript = TranscriptBuilder();
    _utterances.clear();
    _currentFrames.clear();
    _currentLevels.clear();
    _currentUtteranceStartMs = null;
    _liveSegments = const [];
    _waveform.clear();
    _allLevels.clear();
    _detectedSpeakers = 0;
    _activeSpeakerId = 0;
    _resetIdle();
  }

  void clearFeedback() {
    if (_errorCode == null && _notice == null) return;
    _errorCode = null;
    _offlineMissing = false;
    _notice = null;
    _notify();
  }

  void _startClock() {
    _clockTimer?.cancel();
    _clockTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (_disposed || _phase != DictationPhase.active) return;
      _notify();
    });
  }

  void _fail(String code) {
    _phase = DictationPhase.idle;
    _stopwatch.stop();
    _clockTimer?.cancel();
    _clockTimer = null;
    _errorCode = code;
    _notify();
  }

  void _onEvent(SpeechEvent e) {
    if (_disposed) return;
    switch (e.type) {
      case 'partial':
        final trimmed = e.text.trim();
        if (trimmed.isNotEmpty && _currentUtteranceStartMs == null) {
          _currentUtteranceStartMs = elapsedMs;
        }
        _transcript.onPartial(e.text);
      case 'final':
        final before = _transcript.committed;
        _transcript.onFinal(e.text);
        if (_transcript.committed != before) {
          _recordUtterance(e.text.trim());
        }
      case 'spectrum':
        if (_phase != DictationPhase.active) return;
        final lv = e.level.clamp(0.0, 1.0);
        _level = lv;
        _pushWaveformSample(lv);
        if (e.bands.length == spectrumBands) {
          _spectrum = [
            for (var i = 0; i < spectrumBands; i++)
              (_spectrum[i] * 0.25 + e.bands[i].clamp(0.0, 1.0) * 0.75).clamp(0.0, 1.0),
          ];
        }
        if (e.features.length >= 8 && _hasSignal(e.features)) {
          _currentFrames.add(e.features.sublist(0, 8));
          if (_currentFrames.length > 240) _currentFrames.removeAt(0);
        }
        _currentLevels.add(lv);
      case 'level':
        if (_phase != DictationPhase.active) return;
        final lv = e.level.clamp(0.0, 1.0);
        _level = lv;
        _pushWaveformSample(lv);
        _spectrum = _synthesizeBands(lv);
        _currentLevels.add(lv);
      case 'error':
        _errorCode = e.code;
        _offlineMissing = e.offlineMissing;
        _halted = true;
        _stopwatch.stop();
        _clockTimer?.cancel();
        _clockTimer = null;
      case 'notice':
        _notice = e.code;
        if (e.code == 'audio_unsupported') _keepingAudio = false;
      default:
        return;
    }
    _notify();
  }

  void _pushWaveformSample(double lv) {
    _allLevels.add(lv);
    _waveform.add(lv);
    if (_waveform.length > maxLiveWaveform) {
      _waveform.removeAt(0);
    }
  }

  List<double> _synthesizeBands(double lv) {
    _synthPhase++;
    final out = List<double>.filled(spectrumBands, 0.0);
    for (var i = 0; i < spectrumBands; i++) {
      final norm = i / (spectrumBands - 1);
      // Human voice envelope peaks around bands 4..15
      final envelope = math.exp(-math.pow((norm - 0.38) / 0.34, 2));
      final wave = 0.65 + 0.35 * math.sin(_synthPhase * 0.45 + i * 0.72);
      final target = (lv * envelope * wave * 1.15).clamp(0.0, 1.0);
      out[i] = (_spectrum[i] * 0.3 + target * 0.7).clamp(0.0, 1.0);
    }
    return out;
  }

  void _commitPendingPartial() {
    if (_transcript.partial.isEmpty) return;
    final partial = _transcript.partial;
    final before = _transcript.committed;
    _transcript.flush();
    if (_transcript.committed != before) {
      _recordUtterance(partial);
    }
  }

  void _recordUtterance(String text) {
    if (text.isEmpty) return;
    final endMs = elapsedMs;
    final startMs = _currentUtteranceStartMs ?? math.max(0, endMs - 1400);
    final meanLv = _currentLevels.isEmpty
        ? _level
        : _currentLevels.reduce((a, b) => a + b) / _currentLevels.length;
    _utterances.add(
      RawUtterance(
        text: text,
        startMs: startMs,
        endMs: math.max(startMs, endMs),
        frames: List<List<double>>.from(_currentFrames),
        meanLevel: meanLv,
      ),
    );
    _currentFrames.clear();
    _currentLevels.clear();
    _currentUtteranceStartMs = null;

    if (!_speakerSeparation) {
      _liveSegments = [
        for (final u in _utterances)
          TranscriptSegment(
            speakerId: 0,
            text: u.text,
            startMs: u.startMs,
            endMs: u.endMs,
            features: _meanFeature(u.frames),
          ),
      ];
      _detectedSpeakers = 1;
      _activeSpeakerId = 0;
      return;
    }

    // Fast incremental live ICA speaker assignment so users see speaker tags in real time
    final sep = SpeakerSeparator.separate(_utterances, targetSpeakers: _targetSpeakers);
    _detectedSpeakers = sep.speakerCount;
    _icaConfidence = sep.confidence;
    _liveSegments = [
      for (var i = 0; i < _utterances.length; i++)
        TranscriptSegment(
          speakerId: i < sep.speakerIds.length ? sep.speakerIds[i] : 0,
          text: _utterances[i].text,
          startMs: _utterances[i].startMs,
          endMs: _utterances[i].endMs,
          features: _meanFeature(_utterances[i].frames),
        ),
    ];
    if (_liveSegments.isNotEmpty) {
      _activeSpeakerId = _liveSegments.last.speakerId;
    }
  }

  /// Stops listening, runs final FastICA + grouping + summarization, and returns the [Note] to save.
  Future<Note?> stop() async {
    if (_phase != DictationPhase.active && _phase != DictationPhase.paused) return null;
    _phase = DictationPhase.stopping;
    _stopwatch.stop();
    _clockTimer?.cancel();
    _clockTimer = null;
    _notify();

    StopResult result;
    try {
      result = await platform.stop();
    } catch (_) {
      result = const StopResult();
    }
    // The last text arrives on the event stream just before the stop result.
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await _sub?.cancel();
    _sub = null;
    _commitPendingPartial();

    final text = _transcript.text;
    final audio = result.audioPath;
    final durationMs = result.durationMs > 0 ? result.durationMs : _stopwatch.elapsedMilliseconds;

    if (text.isEmpty && audio == null) {
      _resetIdle();
      return null;
    }

    List<TranscriptSegment> segments = const [];
    bool icaApplied = false;
    double icaConfidence = _icaConfidence;

    if (_utterances.isNotEmpty) {
      if (_speakerSeparation && _utterances.length >= 2) {
        final rawMaps = [for (final u in _utterances) u.toMap()];
        final target = _targetSpeakers;
        final sep = rawMaps.length >= 4
            ? await Isolate.run(() => SpeakerSeparator.separateFromMaps(rawMaps, target))
            : SpeakerSeparator.separate(_utterances, targetSpeakers: target);
        icaApplied = sep.icaApplied;
        icaConfidence = sep.confidence;
        segments = [
          for (var i = 0; i < _utterances.length; i++)
            TranscriptSegment(
              speakerId: i < sep.speakerIds.length ? sep.speakerIds[i] : 0,
              text: _utterances[i].text,
              startMs: _utterances[i].startMs,
              endMs: _utterances[i].endMs,
              features: _meanFeature(_utterances[i].frames),
            ),
        ];
      } else {
        segments = [
          for (final u in _utterances)
            TranscriptSegment(
              speakerId: 0,
              text: u.text,
              startMs: u.startMs,
              endMs: u.endMs,
              features: _meanFeature(u.frames),
            ),
        ];
      }
    }

    final summary = text.isEmpty
        ? null
        : ConversationSummarizer.summarize(
            fullText: text,
            segments: segments,
            icaConfidence: icaConfidence,
          );
    final savedWave = _downsample(_allLevels, 72);
    final note = Note(
      id: _id,
      text: text,
      createdAt: _startedAt,
      updatedAt: DateTime.now(),
      lang: _lang,
      audioPath: audio,
      durationMs: durationMs,
      segments: segments,
      summary: summary,
      waveform: savedWave,
      icaApplied: icaApplied,
    );

    _resetIdle();
    return note;
  }

  void _resetIdle() {
    _phase = DictationPhase.idle;
    _level = 0;
    _spectrum = List<double>.filled(spectrumBands, 0.0);
    _stopwatch.reset();
    _notify();
  }

  static bool _hasSignal(List<double> features) {
    for (final v in features) {
      if (v > 1e-4) return true;
    }
    return false;
  }

  static List<double> _meanFeature(List<List<double>> frames) {
    if (frames.isEmpty) return const [];
    final dim = frames.first.length;
    final acc = List<double>.filled(dim, 0.0);
    for (final f in frames) {
      for (var i = 0; i < dim && i < f.length; i++) {
        acc[i] += f[i];
      }
    }
    final inv = 1.0 / frames.length;
    return [for (final v in acc) v * inv];
  }

  static List<double> _downsample(List<double> samples, int target) {
    if (samples.isEmpty) return const [];
    if (samples.length <= target) return List<double>.from(samples);
    final out = List<double>.filled(target, 0.0);
    final step = samples.length / target;
    for (var i = 0; i < target; i++) {
      final start = (i * step).floor();
      final end = math.min(samples.length, ((i + 1) * step).ceil());
      var peak = 0.0;
      for (var j = start; j < end; j++) {
        if (samples[j] > peak) peak = samples[j];
      }
      out[i] = peak;
    }
    return out;
  }

  @override
  void dispose() {
    _disposed = true;
    _clockTimer?.cancel();
    _stopwatch.stop();
    _sub?.cancel();
    _sub = null;
    super.dispose();
  }
}
