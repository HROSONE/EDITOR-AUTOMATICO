import 'dart:io';
import 'package:editor_automatico/services/speech_engine.dart';
import 'package:editor_automatico/services/transcription_models.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'), (_) async => '/tmp/apoio');
  test('longa', () async {
    final engine = SpeechEngine()..begin();
    final wav = File('/tmp/vozes/longa.wav');
    final folder = Directory.systemTemp.createTempSync();
    final speech = await engine.findSpeech(wav, (_) {}, (_) {});
    void show(String what, Recognition result, Stopwatch clock, Set<String> parts) {
      stdout.writeln('SAIDA $what: ${clock.elapsed.inSeconds} s, ${wav.lengthSync() ~/ 32000} s de audio, ${parts.where((p) => p.contains('parte')).length} avisos, ultimo: ${parts.last}, ${result.retakes.length} repetidas');
      for (final r in result.retakes) {
        stdout.writeln('SAIDA   ${r.range.start.inMilliseconds}-${r.range.end.inMilliseconds} ${r.text} >> ${r.again}');
      }
      stdout.writeln('SAIDA   texto: ${result.cues.map((c) => c.text).join(' ')}');
    }
    await engine.ensureModel(TranscriptionModel.grande, (_) {}, (_) {});
    await engine.ensureModel(TranscriptionModel.leve, (_) {}, (_) {});
    final parts = <String>{};
    final clock = Stopwatch()..start();
    final found = await engine.findRepeats(wav, speech, folder, TranscriptionModel.grande, parts.add, (_) {});
    show('agora, so repetidas', found, clock, parts);
    parts.clear();
    clock.reset();
    final written = await engine.recognize(wav, speech, folder, TranscriptionModel.grande, parts.add, (_) {}, known: found.retakes);
    show('depois, texto da legenda', written, clock, parts);
  }, timeout: const Timeout(Duration(minutes: 190)));
}
