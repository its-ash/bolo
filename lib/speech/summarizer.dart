import 'dart:math' as math;

import '../notes/note.dart';

/// Consecutive utterances from the same speaker merged into one conversational turn.
class SpeakerTurn {
  const SpeakerTurn({
    required this.speakerId,
    required this.segments,
    required this.segmentIndices,
    required this.startMs,
    required this.endMs,
    required this.text,
  });

  final int speakerId;
  final List<TranscriptSegment> segments;
  final List<int> segmentIndices;
  final int startMs;
  final int endMs;
  final String text;
}

/// All filtered utterances & stats for one speaker in a conversation.
class SpeakerGroup {
  const SpeakerGroup({
    required this.speakerId,
    required this.label,
    required this.turns,
    required this.wordCount,
    required this.durationMs,
    required this.share,
    required this.summary,
    required this.topics,
  });

  final int speakerId;
  final String label;
  final List<SpeakerTurn> turns;
  final int wordCount;
  final int durationMs;

  /// Share of total words spoken (`0..1`).
  final double share;
  final String summary;
  final List<String> topics;
}

/// Offline, on-device conversation grouper & extractive summarizer supporting English and Hindi.
class ConversationSummarizer {
  const ConversationSummarizer._();

  static const _stopWords = <String>{
    // English
    'a', 'an', 'the', 'and', 'or', 'but', 'if', 'then', 'so', 'as', 'at', 'by', 'for', 'from', 'in', 'into',
    'of', 'on', 'to', 'up', 'with', 'about', 'after', 'before', 'between', 'during', 'over', 'under',
    'is', 'am', 'are', 'was', 'were', 'be', 'been', 'being', 'have', 'has', 'had', 'do', 'does', 'did',
    'will', 'would', 'shall', 'should', 'can', 'could', 'may', 'might', 'must', 'i', 'me', 'my', 'we', 'our',
    'you', 'your', 'he', 'him', 'his', 'she', 'her', 'it', 'its', 'they', 'them', 'their', 'this', 'that',
    'these', 'those', 'there', 'here', 'what', 'which', 'who', 'whom', 'when', 'where', 'why', 'how',
    'all', 'any', 'both', 'each', 'few', 'more', 'most', 'other', 'some', 'such', 'no', 'nor', 'not',
    'only', 'own', 'same', 'than', 'too', 'very', 'just', 'like', 'okay', 'ok', 'yeah', 'yes', 'uh', 'um',
    'well', 'right', 'know', 'think', 'actually', 'basically', 'really', 'going', 'got', 'get', 'let',
    'also', 'still', 'now', 'one', 'two', 'said', 'say', 'tell', 'told', 'want', 'make', 'thing', 'things',
    // Hindi / Hinglish common stop words
    'है', 'हैं', 'था', 'थे', 'थी', 'को', 'की', 'के', 'का', 'में', 'पर', 'से', 'ने', 'और', 'या', 'कि', 'जो',
    'यह', 'वह', 'इस', 'उस', 'हम', 'तुम', 'आप', 'मैं', 'मेरा', 'तेरा', 'उनका', 'भी', 'तो', 'ही', 'नहीं',
    'न', 'एक', 'दो', 'हो', 'गया', 'गई', 'कर', 'किया', 'लिए', 'साथ', 'कुछ', 'सब', 'बहुत', 'क्या', 'क्यों',
    'कब', 'कहां', 'कैसे', 'हां', 'हाँ', 'अच्छा', 'ठीक', 'hai', 'hain', 'tha', 'aur', 'kya', 'mein',
    'nahi', 'haan', 'thik', 'accha', 'kar', 'ke', 'ki', 'ka', 'se', 'ko', 'par', 'bhi', 'toh', 'hum', 'tum',
  };

  static const _actionCues = <String>[
    'will ', 'need to', 'have to', 'should ', 'must ', 'let\'s ', 'lets ', 'going to', 'plan to',
    'remind', 'schedule', 'send ', 'call ', 'email', 'buy ', 'finish', 'complete', 'follow up',
    'tomorrow', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'next week', 'deadline',
    'action', 'decide', 'agreed', 'confirm', 'check ', 'update ', 'share ', 'prepare', 'book ',
    'करना', 'करेंगे', 'भेजना', 'भेज दूंगा', 'कल', 'याद', 'मीटिंग', 'बुक', 'चेक', 'तैयार',
  ];

  /// Merges consecutive utterances from the same speaker into clean timeline turns.
  static List<SpeakerTurn> groupByTurn(List<TranscriptSegment> segments) {
    if (segments.isEmpty) return const [];
    final turns = <SpeakerTurn>[];
    var curSpeaker = segments.first.speakerId;
    var curSegs = <TranscriptSegment>[segments.first];
    var curIdx = <int>[0];

    void flush() {
      turns.add(
        SpeakerTurn(
          speakerId: curSpeaker,
          segments: List<TranscriptSegment>.unmodifiable(curSegs),
          segmentIndices: List<int>.unmodifiable(curIdx),
          startMs: curSegs.first.startMs,
          endMs: curSegs.last.endMs,
          text: curSegs.map((s) => s.text.trim()).where((s) => s.isNotEmpty).join(' '),
        ),
      );
    }

    for (var i = 1; i < segments.length; i++) {
      final seg = segments[i];
      if (seg.speakerId == curSpeaker) {
        curSegs.add(seg);
        curIdx.add(i);
      } else {
        flush();
        curSpeaker = seg.speakerId;
        curSegs = [seg];
        curIdx = [i];
      }
    }
    flush();
    return turns;
  }

  /// Groups and filters the conversation per speaker with speaking share, summary, and top topics.
  static List<SpeakerGroup> groupBySpeaker(Note note) {
    final turns = groupByTurn(note.segments);
    if (turns.isEmpty) return const [];
    final bySpeaker = <int, List<SpeakerTurn>>{};
    final wordsBySpeaker = <int, int>{};
    final durBySpeaker = <int, int>{};
    var totalWords = 0;

    for (final t in turns) {
      bySpeaker.putIfAbsent(t.speakerId, () => []).add(t);
      final w = _wordCount(t.text);
      wordsBySpeaker[t.speakerId] = (wordsBySpeaker[t.speakerId] ?? 0) + w;
      durBySpeaker[t.speakerId] = (durBySpeaker[t.speakerId] ?? 0) + math.max(0, t.endMs - t.startMs);
      totalWords += w;
    }

    final ids = bySpeaker.keys.toList()..sort();
    return [
      for (final id in ids)
        SpeakerGroup(
          speakerId: id,
          label: note.speakerLabel(id),
          turns: bySpeaker[id]!,
          wordCount: wordsBySpeaker[id] ?? 0,
          durationMs: durBySpeaker[id] ?? 0,
          share: totalWords > 0 ? (wordsBySpeaker[id] ?? 0) / totalWords : 1.0 / ids.length,
          summary: note.summary?.speakerSummaries[id] ?? summarizeTexts([for (final t in bySpeaker[id]!) t.text], maxSentences: 2),
          topics: extractTopics(bySpeaker[id]!.map((t) => t.text).join(' '), limit: 4),
        ),
    ];
  }

  /// Builds a complete [NoteSummary] (overall digest, per-speaker digests, topics, and action items).
  static NoteSummary summarize({
    required String fullText,
    required List<TranscriptSegment> segments,
    Map<int, String> speakerNames = const {},
    double icaConfidence = 0.0,
  }) {
    final cleanFull = fullText.trim();
    if (cleanFull.isEmpty && segments.isEmpty) {
      return NoteSummary(overview: '', icaConfidence: icaConfidence);
    }

    final turns = groupByTurn(segments);
    final texts = turns.isNotEmpty
        ? [for (final t in turns) t.text]
        : _splitSentences(cleanFull);

    final overview = summarizeTexts(texts, maxSentences: texts.length >= 6 ? 3 : 2);
    final topics = extractTopics(cleanFull.isNotEmpty ? cleanFull : texts.join(' '), limit: 5);
    final actions = extractActionItems(turns.isNotEmpty ? turns : null, cleanFull);

    final perSpeaker = <int, String>{};
    if (turns.isNotEmpty) {
      final grouped = <int, List<String>>{};
      for (final t in turns) {
        grouped.putIfAbsent(t.speakerId, () => []).add(t.text);
      }
      final ids = grouped.keys.toList()..sort();
      for (final id in ids) {
        perSpeaker[id] = summarizeTexts(grouped[id]!, maxSentences: 2);
      }
    }

    return NoteSummary(
      overview: overview,
      speakerSummaries: perSpeaker,
      topics: topics,
      actionItems: actions,
      icaConfidence: icaConfidence,
    );
  }

  /// Extractive summary via TF-IDF + TextRank similarity centrality + MMR redundancy filtering.
  static String summarizeTexts(List<String> chunks, {int maxSentences = 2}) {
    final sentences = <String>[];
    for (final c in chunks) {
      for (final s in _splitSentences(c)) {
        final t = s.trim();
        if (t.isNotEmpty) sentences.add(t);
      }
    }
    if (sentences.isEmpty) return '';
    if (sentences.length <= maxSentences) return sentences.join(' ');

    final n = sentences.length;
    final tokenLists = [for (final s in sentences) _contentTokens(s)];

    // Term frequency + inverse document frequency
    final df = <String, int>{};
    for (final toks in tokenLists) {
      for (final w in toks.toSet()) {
        df[w] = (df[w] ?? 0) + 1;
      }
    }
    final tfidf = <Map<String, double>>[];
    for (final toks in tokenLists) {
      final tf = <String, int>{};
      for (final w in toks) {
        tf[w] = (tf[w] ?? 0) + 1;
      }
      final vec = <String, double>{};
      final denom = math.max(1, toks.length);
      for (final e in tf.entries) {
        final idf = math.log((n + 1.0) / ((df[e.key] ?? 1) + 0.5)) + 1.0;
        vec[e.key] = (e.value / denom) * idf;
      }
      tfidf.add(vec);
    }

    // Cosine similarity matrix & TextRank centrality
    final scores = List<double>.filled(n, 0.0);
    for (var i = 0; i < n; i++) {
      var centrality = 0.0;
      for (var j = 0; j < n; j++) {
        if (i == j) continue;
        centrality += _cosine(tfidf[i], tfidf[j]);
      }
      // Favor opening/closing context, meaningful length, and action/decision cues
      final posBonus = (i == 0 || i == n - 1) ? 0.22 : 0.0;
      final wc = _wordCount(sentences[i]);
      final lenFactor = wc < 4 ? 0.55 : (wc > 32 ? 0.85 : 1.0);
      final cueBonus = _hasActionCue(sentences[i]) ? 0.28 : 0.0;
      final infoDensity = tokenLists[i].isEmpty ? 0.0 : tokenLists[i].toSet().length / math.max(1, wc);
      scores[i] = (centrality / math.max(1, n - 1) + infoDensity * 0.45 + posBonus + cueBonus) * lenFactor;
    }

    // Maximal Marginal Relevance (MMR) selection to avoid duplicate sentences
    final picked = <int>[];
    final available = List<int>.generate(n, (i) => i);
    while (picked.length < maxSentences && available.isNotEmpty) {
      var bestIdx = available.first;
      var bestVal = -double.infinity;
      for (final cand in available) {
        var maxSim = 0.0;
        for (final p in picked) {
          final sim = _cosine(tfidf[cand], tfidf[p]);
          if (sim > maxSim) maxSim = sim;
        }
        final mmr = 0.72 * scores[cand] - 0.28 * maxSim;
        if (mmr > bestVal) {
          bestVal = mmr;
          bestIdx = cand;
        }
      }
      picked.add(bestIdx);
      available.remove(bestIdx);
    }

    // Preserve chronological order of picked sentences
    picked.sort();
    return [for (final i in picked) _ensurePunctuation(sentences[i])].join(' ');
  }

  static List<String> extractTopics(String text, {int limit = 5}) {
    final toks = _contentTokens(text);
    if (toks.isEmpty) return const [];
    final counts = <String, int>{};
    for (final t in toks) {
      if (t.length < 3) continue;
      counts[t] = (counts[t] ?? 0) + 1;
    }
    final ranked = counts.entries.toList()
      ..sort((a, b) {
        if (b.value != a.value) return b.value.compareTo(a.value);
        return b.key.length.compareTo(a.key.length);
      });
    return [for (final e in ranked.take(limit)) _capitalize(e.key)];
  }

  static List<String> extractActionItems(List<SpeakerTurn>? turns, String fallbackText, {int limit = 4}) {
    final items = <String>[];
    final seen = <String>{};

    void scan(String raw) {
      for (final s in _splitSentences(raw)) {
        final t = s.trim();
        if (t.length < 8) continue;
        if (_hasActionCue(t) || t.endsWith('?')) {
          final norm = t.toLowerCase();
          if (seen.add(norm)) items.add(_ensurePunctuation(t));
        }
      }
    }

    if (turns != null && turns.isNotEmpty) {
      for (final turn in turns) {
        scan(turn.text);
      }
    } else {
      scan(fallbackText);
    }
    return items.take(limit).toList();
  }

  static bool _hasActionCue(String sentence) {
    final lower = sentence.toLowerCase();
    for (final cue in _actionCues) {
      if (lower.contains(cue)) return true;
    }
    return false;
  }

  static List<String> _splitSentences(String text) {
    final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (clean.isEmpty) return const [];
    // Split on English & Devanagari (।) sentence boundaries
    final parts = clean.split(RegExp(r'(?<=[.!?।])\s+|\n+'));
    return [
      for (final p in parts)
        if (p.trim().isNotEmpty) p.trim(),
    ];
  }

  static List<String> _contentTokens(String text) {
    final matches = RegExp(r'[\p{L}\p{N}]+', unicode: true).allMatches(text.toLowerCase());
    return [
      for (final m in matches)
        if (!_stopWords.contains(m.group(0)) && (m.group(0)?.length ?? 0) >= 2) m.group(0)!,
    ];
  }

  static int _wordCount(String text) =>
      text.trim().isEmpty ? 0 : text.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;

  static double _cosine(Map<String, double> a, Map<String, double> b) {
    if (a.isEmpty || b.isEmpty) return 0.0;
    var dot = 0.0;
    var na = 0.0;
    var nb = 0.0;
    for (final e in a.entries) {
      na += e.value * e.value;
      final bv = b[e.key];
      if (bv != null) dot += e.value * bv;
    }
    for (final v in b.values) {
      nb += v * v;
    }
    final denom = math.sqrt(na * nb);
    return denom > 1e-12 ? dot / denom : 0.0;
  }

  static String _ensurePunctuation(String s) {
    if (s.isEmpty) return s;
    final last = s[s.length - 1];
    if (last == '.' || last == '!' || last == '?' || last == '।') return s;
    return '$s.';
  }

  static String _capitalize(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';
}
