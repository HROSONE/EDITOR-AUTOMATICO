import 'dart:io';
import 'dart:typed_data';

import '../studio/media_tools.dart';
import 'speech_sound.dart';
import 'speech_style.dart';
import 'speech_text.dart';
import 'voice_catalog.dart';
import 'voice_engine.dart';

typedef OpenSpeaker = Future<Speaker> Function(NarratorVoice voice);

/// Transforma o texto num áudio comum. Frase que não mudou não é falada de novo.
class Narrator {
  Narrator(this.tools, this.open);
  final MediaTools tools;
  final OpenSpeaker open;

  Speaker? _speaker;
  NarratorVoice? _voice;
  var _said = <String, Float32List>{};
  int _turn = 0;

  /// Nulo quando [stop] foi chamado no meio ou o texto não tem nada para falar.
  Future<File?> make(String text, {required NarratorVoice voice, required SpeechStyle style, required SpeechDepth depth,
      required File to, required void Function(int done, int count) onStep}) async {
    final turn = ++_turn;
    final pieces = speechPieces(text, style);
    if (pieces.isEmpty) return null;
    onStep(0, pieces.length);
    if (_voice != voice) {
      await _drop();
      final speaker = await open(voice);
      if (turn != _turn) { await speaker.close(); return null; }
      _speaker = speaker;
      _voice = voice;
    }
    final speaker = _speaker!, bare = withoutAccents(text);
    final used = <String, Float32List>{}, sounds = <(Float32List, double)>[];
    for (final (index, piece) in pieces.indexed) {
      final tuning = SpeechTuning.of(piece.style, depth, index, pieces.length);
      final key = '$bare $tuning ${piece.text}';
      final sound = used[key] ?? _said[key] ?? await speaker.speak(piece.text, tuning, bare: bare);
      if (turn != _turn) return null;
      used[key] = _said[key] = sound;
      sounds.add((sound, index == pieces.length - 1 ? 0 : piece.style.pause));
      onStep(index + 1, pieces.length);
    }
    _said = used;
    final sound = joinSpeech(sounds, speaker.rate);
    if (sound.isEmpty) return null;
    final raw = File('${to.path}.pcm');
    try {
      await raw.parent.create(recursive: true);
      await raw.writeAsBytes(sound.buffer.asUint8List(sound.offsetInBytes, sound.lengthInBytes));
      await tools.ffmpeg(['-f', 's16le', '-ar', '${speaker.rate}', '-ac', '1', '-i', raw.path,
        '-ar', '44100', '-c:a', 'aac', '-b:a', '160k', to.path]);
    } finally {
      if (await raw.exists()) await raw.delete();
    }
    return turn == _turn ? to : null;
  }

  /// Para depois da frase que está sendo falada. O que já saiu fica guardado.
  void stop() => _turn++;

  Future<void> _drop() async {
    final speaker = _speaker;
    _speaker = null;
    _voice = null;
    _said = {};
    await speaker?.close();
  }

  Future<void> close() {
    stop();
    return _drop();
  }
}
