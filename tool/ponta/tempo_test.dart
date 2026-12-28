// Cronometra o app inteiro, do detector ao texto, e confere o que ele tirou.
import 'dart:convert';
import 'dart:io';
import 'package:editor_automatico/services/speech_engine.dart';
import 'package:editor_automatico/services/transcription_models.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

String plain(String word) => word.toLowerCase().replaceAll(RegExp(r'[^a-zà-ú]'), '');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'), (_) async => '/tmp/apoio');
  final truth = jsonDecode(File('/tmp/longa.json').readAsStringSync()) as Map;
  for (final model in [TranscriptionModel.grande, TranscriptionModel.leve]) {
    test(model.label, () async {
      final engine = SpeechEngine()..begin();
      final wav = File('/tmp/longa16.wav');
      final clock = Stopwatch()..start();
      final speech = await engine.findSpeech(wav, (_) {}, (_) {});
      stdout.writeln('pausas: ${clock.elapsedMilliseconds} ms');
      var last = '';
      final result = await engine.recognize(wav, speech, Directory.systemTemp.createTempSync(), model, (s) {
        if (s != last) stdout.writeln('${clock.elapsedMilliseconds} ms: $s');
        last = s;
      }, (_) {});
      stdout.writeln('TEMPO ${model.label}: ${(clock.elapsedMilliseconds / 1000).toStringAsFixed(1)} s');
      for (final r in result.retakes) {
        stdout.writeln('tirou ${r.range.start.inMilliseconds}-${r.range.end.inMilliseconds} certo=${r.sure} removido=${r.removed}: ${r.cues.map((c) => c.text).join(' ')}');
      }
      final text = result.cues.map((c) => c.text).join(' ');
      stdout.writeln(text);
      final words = [for (final t in truth['palavras'] as List) (word: plain(t['palavra'] as String), ms: t['ms'] as int)];
      final errors = <int>[];
      var next = 0;
      for (final word in result.cues.expand((c) => c.words)) {
        final at = words.indexWhere((t) => t.word == plain(word.text), next);
        if (at < 0 || at > next + 4) continue;
        next = at + 1;
        errors.add((word.start.inMilliseconds - words[at].ms).abs());
      }
      errors.sort();
      stdout.writeln('${errors.length} de ${words.length} palavras; meio ${errors[errors.length ~/ 2]} ms; 9 em 10 até ${errors[errors.length * 9 ~/ 10]} ms');
    }, timeout: const Timeout(Duration(minutes: 30)));
  }
}
