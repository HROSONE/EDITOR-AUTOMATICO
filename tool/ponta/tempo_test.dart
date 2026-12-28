// Cronometra o app inteiro em cada voz de robô e escreve o que ele tirou.
import 'dart:convert';
import 'dart:io';
import 'package:editor_automatico/services/speech_engine.dart';
import 'package:editor_automatico/services/transcription_models.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'), (_) async => '/tmp/apoio');
  for (final model in [TranscriptionModel.grande, TranscriptionModel.leve]) {
    for (final name in ['ilha0', 'ilha1', 'raio0', 'raio1', 'limpob0']) {
      test('${model.label} $name', () async {
        final engine = SpeechEngine()..begin();
        final wav = File('/tmp/vozes/$name.wav');
        final clock = Stopwatch()..start();
        final speech = await engine.findSpeech(wav, (_) {}, (_) {});
        final parts = <String>{};
        final result = await engine.recognize(wav, speech, Directory.systemTemp.createTempSync(), model,
          (s) => parts.add(s), (_) {});
        stdout.writeln('SAIDA ${model.name} $name ${jsonEncode({
          'seg': clock.elapsedMilliseconds / 1000, 'len': [for (final p in parts) if (p.startsWith('Transcrevendo')) 0],
          'retakes': [for (final r in result.retakes) [r.range.start.inMilliseconds, r.range.end.inMilliseconds, r.text, r.again, r.sure]],
          'text': [for (final c in result.cues) [c.start.inMilliseconds, c.end.inMilliseconds, c.text]],
        })}');
      }, timeout: const Timeout(Duration(minutes: 40)));
    }
  }
}
