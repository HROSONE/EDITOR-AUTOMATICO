// Transcreve uma fala com o mesmo motor, modelos e opções do app, e confere o
// texto e a hora de cada palavra. A fala passa de 30 segundos porque o motor ouve
// em janelas desse tamanho.
// Rodado por .github/workflows/modelos.yml, que põe o motor em LD_PRELOAD.
import 'dart:convert';
import 'dart:io';

import 'package:editor_automatico/services/caption_words.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whisper_cpp_flutter_plus/whisper_cpp_flutter_plus.dart';

String plain(String word) => word.toLowerCase().replaceAll(RegExp(r'[^a-zà-ú]'), '');

void main() {
  final truth = [
    for (final item in jsonDecode(File('/tmp/fala.json').readAsStringSync()) as List)
      (word: plain(item['palavra'] as String), ms: item['ms'] as int),
  ];
  for (final (path, heads, expected) in [
    ('ggml-large-v3-turbo-q5_0.bin', 14, ['própria garganta', 'fechou a boca', 'pressão não teve', 'qualquer pessoa']),
    ('ggml-small-q5_1.bin', 8, ['própria garganta', 'fechou a boca', 'qualquer pessoa']),
  ]) {
    test('$path entende português e sabe a hora de cada palavra', () async {
      final engine = await WhisperEngine.load(path, config: WhisperConfig(useDtw: true, dtwModel: heads));
      final samples = await WhisperAudio.readWav(File('/tmp/fala16.wav'));
      final clock = Stopwatch()..start();
      final result = await engine.transcribe(samples, options: const TranscribeOptions(
        language: 'pt', tokenTimestamps: true, threads: 4, noContext: true,
        maxSegmentLength: 42, splitOnWord: true, suppressNonSpeechTokens: true,
      )).result;
      stdout.writeln('$path: ${clock.elapsedMilliseconds} ms para ${samples.length ~/ 16000} s, '
        'memória ${ProcessInfo.maxRss ~/ (1 << 20)} MB');
      final segments = wordsBySegment([
        for (final segment in result.segments)
          (text: segment.text, pieces: [
            for (final token in segment.tokens)
              SpokenPiece(text: token.text, start: token.start, end: token.end, mark: token.dtwTimestamp),
          ]),
      ]);
      expect(segments.every((words) => words.isNotEmpty), isTrue, reason: 'um trecho ficou sem a hora das palavras');

      final errors = <int>[];
      var next = 0;
      for (final word in segments.expand((words) => words)) {
        final at = truth.indexWhere((t) => t.word == plain(word.text), next);
        if (at < 0 || at > next + 4) {
          stdout.writeln('${word.text}: sem par');
          continue;
        }
        next = at + 1;
        errors.add(word.start.inMilliseconds - truth[at].ms);
        stdout.writeln('${word.text}: certo ${truth[at].ms}, diferença ${errors.last}');
      }
      final sorted = [for (final error in errors) error.abs()]..sort();
      stdout.writeln('${errors.length} de ${truth.length} palavras; diferença no meio ${sorted[sorted.length ~/ 2]} ms, '
        'em 9 de cada 10 até ${sorted[sorted.length * 9 ~/ 10]} ms');
      expect(errors.length, greaterThan(truth.length * 0.8));
      expect(sorted[sorted.length ~/ 2], lessThan(120));

      final text = result.segments.map((s) => s.text.trim()).join(' ').toLowerCase();
      for (final words in expected) {
        expect(text, contains(words));
      }
      expect(result.segments.every((s) => s.text.trim().length <= 48), isTrue);
      engine.dispose();
    }, timeout: const Timeout(Duration(minutes: 20)));
  }
}
