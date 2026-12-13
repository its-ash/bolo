import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Dictation language, audio recording, and ICA speaker separation preferences.
class BoloSettings extends ChangeNotifier {
  BoloSettings(this.dir);

  final Directory dir;

  /// BCP-47 tag, '' = device default.
  String _lang = 'en-IN';
  bool _keepAudio = true;
  bool _speakerSeparation = true;

  /// `0` = Auto-detect (1..3 speakers), `2` = 2 speakers, `3` = 3 speakers.
  int _speakerCount = 0;

  String get lang => _lang;
  bool get keepAudio => _keepAudio;
  bool get speakerSeparation => _speakerSeparation;
  int get speakerCount => _speakerCount;

  File get _file => File('${dir.path}/settings.json');

  Future<void> load() async {
    try {
      if (await _file.exists()) {
        final j = jsonDecode(await _file.readAsString());
        if (j is Map) {
          _lang = (j['lang'] as String?) ?? _lang;
          _keepAudio = (j['keepAudio'] as bool?) ?? _keepAudio;
          _speakerSeparation = (j['speakerSeparation'] as bool?) ?? _speakerSeparation;
          final sc = (j['speakerCount'] as num?)?.toInt();
          if (sc != null && (sc == 0 || sc == 2 || sc == 3)) _speakerCount = sc;
        }
      }
    } catch (_) {}
    notifyListeners();
  }

  Future<void> setLang(String v) async {
    _lang = v;
    notifyListeners();
    await _save();
  }

  Future<void> setKeepAudio(bool v) async {
    _keepAudio = v;
    notifyListeners();
    await _save();
  }

  Future<void> setSpeakerSeparation(bool v) async {
    _speakerSeparation = v;
    notifyListeners();
    await _save();
  }

  Future<void> setSpeakerCount(int v) async {
    _speakerCount = v;
    notifyListeners();
    await _save();
  }

  Future<void> _save() => _file.writeAsString(
    jsonEncode({
      'lang': _lang,
      'keepAudio': _keepAudio,
      'speakerSeparation': _speakerSeparation,
      'speakerCount': _speakerCount,
    }),
    flush: true,
  );
}
