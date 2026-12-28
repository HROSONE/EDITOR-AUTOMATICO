// Transcreve uma fala com o mesmo motor, modelos e opções do app.
// Rodado por .github/workflows/modelos.yml, que põe o motor em LD_PRELOAD.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whisper_cpp_flutter_plus/whisper_cpp_flutter_plus.dart';

void main() {
  for (final (path, expected) in [
    ('ggml-large-v3-turbo-q5_0.bin', ['própria garganta', 'fechou a boca', 'pressão não teve', 'qualquer pessoa']),
    ('ggml-small-q5_1.bin', ['própria garganta', 'fechou a boca', 'qualquer pessoa']),
  ]) {
    test('$path entende português', () async {
      final engine = await WhisperEngine.load(path);
      final samples = await WhisperAudio.readWav(File('/tmp/fala16.wav'));
      final clock = Stopwatch()..start();
      final result = await engine.transcribe(samples, options: const TranscribeOptions(
        language: 'pt', tokenTimestamps: true, threads: 4, noContext: true,
        maxSegmentLength: 42, splitOnWord: true, suppressNonSpeechTokens: true,
      )).result;
      for (final segment in result.segments) {
        stdout.writeln('${segment.start} ${segment.end} ${segment.text}');
      }
      stdout.writeln('$path: ${clock.elapsed.inSeconds} s, memória ${ProcessInfo.maxRss ~/ (1 << 20)} MB');
      final text = result.segments.map((s) => s.text.trim()).join(' ').toLowerCase();
      for (final words in expected) {
        expect(text, contains(words));
      }
      expect(result.segments.every((s) => s.text.trim().length <= 48), isTrue);
      engine.dispose();
    }, timeout: const Timeout(Duration(minutes: 20)));
  }
}
