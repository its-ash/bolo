import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../speech/ica.dart';
import '../speech/summarizer.dart';
import 'note.dart';
import 'note_search.dart';

/// Notes saved as one JSON file (`notes.json`) in the app's files folder.
/// Writes go to a temp file first, then replace the real one, so a crash never loses the list.
class NoteStore extends ChangeNotifier {
  NoteStore(this.dir);

  final Directory dir;
  final List<Note> _notes = [];
  Future<void> _writing = Future.value();

  File get _file => File('${dir.path}/notes.json');

  /// Every note, pinned first then newest first.
  List<Note> get notes => sortNotes(_notes);

  Note? byId(String id) {
    for (final n in _notes) {
      if (n.id == id) return n;
    }
    return null;
  }

  List<Note> search(String query) => searchNotes(_notes, query);

  Future<void> load() async {
    _notes.clear();
    try {
      if (await _file.exists()) {
        final data = jsonDecode(await _file.readAsString());
        if (data is List) {
          for (final e in data) {
            if (e is Map<String, dynamic>) _notes.add(Note.fromJson(e));
          }
        }
      }
    } catch (_) {
      // A damaged file: start with what we could not read ignored.
    }
    notifyListeners();
  }

  /// Adds a note, or replaces the one with the same id.
  Future<void> put(Note note) async {
    final i = _notes.indexWhere((n) => n.id == note.id);
    if (i >= 0) {
      _notes[i] = note;
    } else {
      _notes.add(note);
    }
    notifyListeners();
    await _save();
  }

  Future<void> updateText(String id, String text) async {
    final n = byId(id);
    if (n == null || n.text == text) return;
    final nextSummary = ConversationSummarizer.summarize(
      fullText: text,
      segments: n.segments,
      speakerNames: n.speakerNames,
      icaConfidence: n.summary?.icaConfidence ?? 0.0,
    );
    await put(n.copyWith(text: text, summary: nextSummary, updatedAt: DateTime.now()));
  }

  Future<void> renameSpeaker(String id, int speakerId, String name) async {
    final n = byId(id);
    if (n == null) return;
    final trimmed = name.trim();
    final nextNames = Map<int, String>.from(n.speakerNames);
    if (trimmed.isEmpty) {
      nextNames.remove(speakerId);
    } else {
      nextNames[speakerId] = trimmed;
    }
    await put(n.copyWith(speakerNames: nextNames, updatedAt: DateTime.now()));
  }

  Future<void> reassignSegmentSpeaker(String id, int segmentIndex, int newSpeakerId) async {
    final n = byId(id);
    if (n == null || segmentIndex < 0 || segmentIndex >= n.segments.length) return;
    final segs = List<TranscriptSegment>.from(n.segments);
    segs[segmentIndex] = segs[segmentIndex].copyWith(speakerId: newSpeakerId);
    final summary = ConversationSummarizer.summarize(
      fullText: n.text,
      segments: segs,
      speakerNames: n.speakerNames,
      icaConfidence: n.summary?.icaConfidence ?? 0.0,
    );
    await put(n.copyWith(segments: segs, summary: summary, updatedAt: DateTime.now()));
  }

  /// Re-runs FastICA on saved segment acoustic features (or sentence splits for legacy notes).
  Future<void> rerunIca(String id, {int targetSpeakers = 2}) async {
    final n = byId(id);
    if (n == null) return;
    final sourceSegs = n.segments.isNotEmpty ? n.segments : _segmentsFromPlainText(n);
    if (sourceSegs.length < 2) return;

    final rawMaps = [
      for (final s in sourceSegs)
        RawUtterance(
          text: s.text,
          startMs: s.startMs,
          endMs: s.endMs,
          frames: s.features.isNotEmpty ? [s.features] : const [],
          meanLevel: s.features.isNotEmpty ? 0.5 : 0.35,
        ).toMap(),
    ];
    final res = await Isolate.run(() => SpeakerSeparator.separateFromMaps(rawMaps, targetSpeakers));
    final updatedSegs = [
      for (var i = 0; i < sourceSegs.length; i++)
        sourceSegs[i].copyWith(speakerId: i < res.speakerIds.length ? res.speakerIds[i] : 0),
    ];
    final summary = ConversationSummarizer.summarize(
      fullText: n.text,
      segments: updatedSegs,
      speakerNames: n.speakerNames,
      icaConfidence: res.confidence,
    );
    await put(
      n.copyWith(
        segments: updatedSegs,
        summary: summary,
        icaApplied: true,
        updatedAt: DateTime.now(),
      ),
    );
  }

  List<TranscriptSegment> _segmentsFromPlainText(Note n) {
    final parts = n.text
        .trim()
        .split(RegExp(r'(?<=[.!?।])\s+|\n+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (parts.isEmpty) return const [];
    final step = n.durationMs > 0 ? n.durationMs ~/ parts.length : 3000;
    return [
      for (var i = 0; i < parts.length; i++)
        TranscriptSegment(
          speakerId: 0,
          text: parts[i],
          startMs: i * step,
          endMs: (i + 1) * step,
        ),
    ];
  }

  Future<void> togglePin(String id) async {
    final n = byId(id);
    if (n != null) await put(n.copyWith(pinned: !n.pinned));
  }

  /// Removes the note and its audio file.
  Future<void> delete(String id) async {
    final n = byId(id);
    if (n == null) return;
    _notes.remove(n);
    notifyListeners();
    final audio = n.audioPath;
    if (audio != null) {
      try {
        final f = File(audio);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    await _save();
  }

  Future<void> _save() {
    final json = jsonEncode([for (final n in _notes) n.toJson()]);
    _writing = _writing.catchError((_) {}).then((_) async {
      final tmp = File('${_file.path}.tmp');
      await tmp.writeAsString(json, flush: true);
      await tmp.rename(_file.path);
    });
    return _writing;
  }
}
