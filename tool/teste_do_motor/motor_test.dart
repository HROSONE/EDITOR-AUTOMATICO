// Transcreve uma fala com o mesmo motor, modelos e opções do app.
// Rodado por .github/workflows/modelos.yml, que põe o motor em LD_PRELOAD.
import 'dart:convert';
import 'dart:io';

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
    for (final dtw in [false, true]) {
      test('$path entende português, dtw $dtw', () async {
        final engine = await WhisperEngine.load(path, config: WhisperConfig(useDtw: dtw, dtwModel: heads));
        final samples = await WhisperAudio.readWav(File('/tmp/fala16.wav'));
        final clock = Stopwatch()..start();
        final result = await engine.transcribe(samples, options: const TranscribeOptions(
          language: 'pt', tokenTimestamps: true, threads: 4, noContext: true,
          maxSegmentLength: 42, splitOnWord: true, suppressNonSpeechTokens: true,
        )).result;
        stdout.writeln('$path dtw=$dtw: ${clock.elapsedMilliseconds} ms, memória ${ProcessInfo.maxRss ~/ (1 << 20)} MB');
        final words = <({String word, int t0, int t1, int dtw})>[];
        for (final segment in result.segments) {
          stdout.writeln('${segment.start} ${segment.end} ${segment.text}');
          for (final token in segment.tokens) {
            stdout.write('[${token.text}|${token.start.inMilliseconds}|${token.end.inMilliseconds}|${token.dtwTimestamp.inMilliseconds}]');
            if (token.text.startsWith('[_')) continue;
            if (token.text.startsWith(' ') || words.isEmpty) {
              words.add((word: token.text, t0: token.start.inMilliseconds, t1: token.end.inMilliseconds,
                dtw: token.dtwTimestamp.inMilliseconds));
            } else {
              final last = words.removeLast();
              words.add((word: last.word + token.text, t0: last.t0, t1: token.end.inMilliseconds, dtw: last.dtw));
            }
          }
          stdout.writeln();
        }
        var next = 0;
        for (final word in words) {
          final at = truth.indexWhere((t) => t.word == plain(word.word), next);
          if (at < 0 || at > next + 4) {
            stdout.writeln('${word.word}: sem par');
            continue;
          }
          next = at + 1;
          stdout.writeln('${word.word}: certo ${truth[at].ms}  t0 ${word.t0 - truth[at].ms}  dtw ${word.dtw - truth[at].ms}');
        }
        final text = result.segments.map((s) => s.text.trim()).join(' ').toLowerCase();
        for (final words in expected) {
          expect(text, contains(words));
        }
        expect(result.segments.every((s) => s.text.trim().length <= 48), isTrue);
        engine.dispose();
      }, timeout: const Timeout(Duration(minutes: 20)));
    }
  }
}
