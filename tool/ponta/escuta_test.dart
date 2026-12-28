// Mostra o que sai de cada escuta, com e sem o começo pontuado.
import 'dart:io';
import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/listening.dart';
import 'package:editor_automatico/services/retakes.dart';
import 'package:editor_automatico/services/speech_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whisper_cpp_flutter_plus/whisper_cpp_flutter_plus.dart';

String show(TimeRange r) => '${r.start.inMilliseconds}-${r.end.inMilliseconds}';

void main() {
  const folder = '/tmp/apoio/whisper_models';
  for (final (file, heads) in [('ggml-small-q5_1.bin', 8), ('ggml-large-v3-turbo-q5_0.bin', 14)]) {
    for (final prompt in ['Olá. Tudo bem? Então, vamos lá.']) {
      test('$file $prompt', () async {
        final engine = await WhisperEngine.load('$folder/$file', config: WhisperConfig(useDtw: true, dtwModel: heads));
        for (final wav in ['/tmp/curta16.wav', '/tmp/longa16.wav']) {
          stdout.writeln('######## $file prompt=${prompt != null} $wav');
          final samples = await WhisperAudio.readWav(File(wav));
          final speech = await detectSpeech('$folder/ggml-silero-v6.2.0.bin', wav);
          final restarts = findRestarts(samples, speech);
          for (final r in restarts) {
            stdout.writeln('recomeço ${show(r.first)} de novo ${show(r.again)} pausa ${r.pause.inMilliseconds}');
          }
          for (final l in planListening(samples, speech, clearRestarts(restarts))) {
            stdout.writeln('janela ${l.length.inMilliseconds}: ${l.pieces.map((p) => '${show(p.source)}@${p.at.inMilliseconds}').join(' ')}');
          }
          final clock = Stopwatch()..start();
          final heard = await hear(samples, speech, restarts, onPart: (_, __) {}, onProgress: (_) {},
            listen: (sound, _) async {
              final from = clock.elapsedMilliseconds;
              final result = await engine.transcribe(sound, options: TranscribeOptions(
                language: 'pt', tokenTimestamps: true, threads: 4, noContext: true,
                maxSegmentLength: 42, splitOnWord: true, suppressNonSpeechTokens: true, initialPrompt: prompt)).result;
              stdout.writeln('== escuta de ${sound.length ~/ 16} ms levou ${clock.elapsedMilliseconds - from} ms');
              final words = wordsBySegment([
                for (final s in result.segments)
                  (text: s.text, pieces: [for (final t in s.tokens)
                    SpokenPiece(text: t.text, start: t.start, end: t.end, mark: t.dtwTimestamp)]),
              ]);
              for (final (i, s) in result.segments.indexed) {
                stdout.writeln('   ${s.start.inMilliseconds}-${s.end.inMilliseconds} ${s.text} | ${words[i].map((w) => '${w.text}@${w.start.inMilliseconds}').join(' ')}');
              }
              return [
                for (final (i, s) in result.segments.indexed)
                  if (s.text.trim().isNotEmpty && s.end > s.start)
                    RecognizedCue(start: s.start, end: s.end, text: s.text.trim(), confidence: 1, words: words[i]),
              ];
            });
          stdout.writeln('TOTAL ${clock.elapsedMilliseconds} ms');
          for (final r in heard.retakes) {
            stdout.writeln('tirou ${show(r.range)} certo=${r.sure}: ${r.text} / ${r.again}');
          }
          stdout.writeln('texto: ${heard.cues.map((c) => c.text).join(' ')}');
        }
        engine.dispose();
      }, timeout: const Timeout(Duration(minutes: 20)));
    }
  }
}
