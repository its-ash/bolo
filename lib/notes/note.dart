/// One diarized utterance inside a voice note.
class TranscriptSegment {
  const TranscriptSegment({
    required this.speakerId,
    required this.text,
    required this.startMs,
    required this.endMs,
    this.features = const [],
  });

  final int speakerId;
  final String text;
  final int startMs;
  final int endMs;

  /// Mean 8-dim vocal acoustic signature (`[f0, centroid, rolloff, zcr, low, mid1, mid2, high]`)
  /// preserved so FastICA can be re-run with a different speaker count later.
  final List<double> features;

  int get durationMs => endMs > startMs ? endMs - startMs : 0;

  TranscriptSegment copyWith({
    int? speakerId,
    String? text,
    int? startMs,
    int? endMs,
    List<double>? features,
  }) {
    return TranscriptSegment(
      speakerId: speakerId ?? this.speakerId,
      text: text ?? this.text,
      startMs: startMs ?? this.startMs,
      endMs: endMs ?? this.endMs,
      features: features ?? this.features,
    );
  }

  Map<String, Object?> toJson() => {
    'speakerId': speakerId,
    'text': text,
    'startMs': startMs,
    'endMs': endMs,
    if (features.isNotEmpty) 'features': [for (final v in features) double.parse(v.toStringAsFixed(4))],
  };

  factory TranscriptSegment.fromJson(Map<String, dynamic> j) => TranscriptSegment(
    speakerId: (j['speakerId'] as num?)?.toInt() ?? 0,
    text: (j['text'] as String?) ?? '',
    startMs: (j['startMs'] as num?)?.toInt() ?? 0,
    endMs: (j['endMs'] as num?)?.toInt() ?? 0,
    features: [for (final v in (j['features'] as List?) ?? const []) (v as num).toDouble()],
  );
}

/// On-device extractive summary & per-speaker digest of a conversation note.
class NoteSummary {
  const NoteSummary({
    required this.overview,
    this.speakerSummaries = const {},
    this.topics = const [],
    this.actionItems = const [],
    this.icaConfidence = 0.0,
  });

  final String overview;
  final Map<int, String> speakerSummaries;
  final List<String> topics;
  final List<String> actionItems;
  final double icaConfidence;

  bool get isEmpty => overview.isEmpty && speakerSummaries.isEmpty && topics.isEmpty && actionItems.isEmpty;

  Map<String, Object?> toJson() => {
    'overview': overview,
    'speakerSummaries': {for (final e in speakerSummaries.entries) '${e.key}': e.value},
    'topics': topics,
    'actionItems': actionItems,
    'icaConfidence': double.parse(icaConfidence.toStringAsFixed(3)),
  };

  factory NoteSummary.fromJson(Map<String, dynamic> j) {
    final rawMap = (j['speakerSummaries'] as Map?) ?? const {};
    final perSpeaker = <int, String>{};
    for (final e in rawMap.entries) {
      final k = int.tryParse('${e.key}');
      if (k != null && e.value is String) perSpeaker[k] = e.value as String;
    }
    return NoteSummary(
      overview: (j['overview'] as String?) ?? '',
      speakerSummaries: perSpeaker,
      topics: [for (final t in (j['topics'] as List?) ?? const []) '$t'],
      actionItems: [for (final a in (j['actionItems'] as List?) ?? const []) '$a'],
      icaConfidence: (j['icaConfidence'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

/// One voice note: the transcript, ICA-separated speaker segments, summary, waveform, and optional WAV.
class Note {
  const Note({
    required this.id,
    required this.text,
    required this.createdAt,
    required this.updatedAt,
    this.lang = '',
    this.pinned = false,
    this.audioPath,
    this.durationMs = 0,
    this.segments = const [],
    this.speakerNames = const {},
    this.summary,
    this.waveform = const [],
    this.icaApplied = false,
  });

  /// Epoch milliseconds when recording started, as text. Also the audio file name.
  final String id;
  final String text;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// BCP-47 tag used for dictation ('' = device default).
  final String lang;
  final bool pinned;
  final String? audioPath;
  final int durationMs;
  final List<TranscriptSegment> segments;
  final Map<int, String> speakerNames;
  final NoteSummary? summary;
  final List<double> waveform;
  final bool icaApplied;

  bool get hasAudio => audioPath != null;

  List<int> get speakerIds {
    final seen = <int>{};
    final out = <int>[];
    for (final s in segments) {
      if (seen.add(s.speakerId)) out.add(s.speakerId);
    }
    out.sort();
    return out;
  }

  int get speakerCount => speakerIds.length;
  bool get isMultiSpeaker => speakerCount >= 2;

  String speakerLabel(int id) {
    final custom = speakerNames[id]?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    return 'Speaker ${id + 1}';
  }

  /// First line of the transcript, for list rows.
  String get title {
    final line = text.trim().split('\n').first.trim();
    if (line.isEmpty) return hasAudio ? 'Audio memo' : 'Empty note';
    return line.length > 80 ? '${line.substring(0, 80).trimRight()}…' : line;
  }

  /// Formatted text suitable for sharing, including speaker labels & summary when present.
  String get shareableText {
    if (!isMultiSpeaker) return text;
    final b = StringBuffer();
    if (summary != null && summary!.overview.isNotEmpty) {
      b.writeln('Summary:');
      b.writeln(summary!.overview);
      if (summary!.speakerSummaries.isNotEmpty) {
        b.writeln();
        for (final id in speakerIds) {
          final s = summary!.speakerSummaries[id];
          if (s != null && s.isNotEmpty) b.writeln('${speakerLabel(id)}: $s');
        }
      }
      b.writeln();
      b.writeln('Conversation:');
    }
    for (final seg in segments) {
      b.writeln('${speakerLabel(seg.speakerId)}: ${seg.text}');
    }
    return b.toString().trim();
  }

  Note copyWith({
    String? text,
    DateTime? updatedAt,
    bool? pinned,
    String? audioPath,
    int? durationMs,
    List<TranscriptSegment>? segments,
    Map<int, String>? speakerNames,
    NoteSummary? summary,
    List<double>? waveform,
    bool? icaApplied,
  }) {
    return Note(
      id: id,
      text: text ?? this.text,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      lang: lang,
      pinned: pinned ?? this.pinned,
      audioPath: audioPath ?? this.audioPath,
      durationMs: durationMs ?? this.durationMs,
      segments: segments ?? this.segments,
      speakerNames: speakerNames ?? this.speakerNames,
      summary: summary ?? this.summary,
      waveform: waveform ?? this.waveform,
      icaApplied: icaApplied ?? this.icaApplied,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'text': text,
    'createdAt': createdAt.millisecondsSinceEpoch,
    'updatedAt': updatedAt.millisecondsSinceEpoch,
    'lang': lang,
    'pinned': pinned,
    'audioPath': audioPath,
    'durationMs': durationMs,
    if (segments.isNotEmpty) 'segments': [for (final s in segments) s.toJson()],
    if (speakerNames.isNotEmpty) 'speakerNames': {for (final e in speakerNames.entries) '${e.key}': e.value},
    if (summary != null && !summary!.isEmpty) 'summary': summary!.toJson(),
    if (waveform.isNotEmpty) 'waveform': [for (final w in waveform) double.parse(w.toStringAsFixed(3))],
    if (icaApplied) 'icaApplied': true,
  };

  factory Note.fromJson(Map<String, dynamic> j) {
    final created = DateTime.fromMillisecondsSinceEpoch((j['createdAt'] as num?)?.toInt() ?? 0);
    final rawNames = (j['speakerNames'] as Map?) ?? const {};
    final names = <int, String>{};
    for (final e in rawNames.entries) {
      final k = int.tryParse('${e.key}');
      if (k != null && e.value is String) names[k] = e.value as String;
    }
    return Note(
      id: j['id'] as String,
      text: (j['text'] as String?) ?? '',
      createdAt: created,
      updatedAt: j['updatedAt'] == null
          ? created
          : DateTime.fromMillisecondsSinceEpoch((j['updatedAt'] as num).toInt()),
      lang: (j['lang'] as String?) ?? '',
      pinned: (j['pinned'] as bool?) ?? false,
      audioPath: j['audioPath'] as String?,
      durationMs: (j['durationMs'] as num?)?.toInt() ?? 0,
      segments: [
        for (final s in (j['segments'] as List?) ?? const [])
          if (s is Map<String, dynamic>) TranscriptSegment.fromJson(s),
      ],
      speakerNames: names,
      summary: j['summary'] is Map<String, dynamic> ? NoteSummary.fromJson(j['summary'] as Map<String, dynamic>) : null,
      waveform: [for (final w in (j['waveform'] as List?) ?? const []) (w as num).toDouble()],
      icaApplied: (j['icaApplied'] as bool?) ?? false,
    );
  }
}
