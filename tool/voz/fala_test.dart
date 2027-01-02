// A voz do app falando neste computador, com os pacotes do monta.sh:
//   VOZES=<pasta> SAIDA=<pasta> flutter test tool/voz/fala_test.dart
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:editor_automatico/narrator/speech_sound.dart';
import 'package:editor_automatico/narrator/speech_style.dart';
import 'package:editor_automatico/narrator/speech_text.dart';
import 'package:editor_automatico/narrator/voice_catalog.dart';
import 'package:editor_automatico/narrator/voice_engine.dart';
import 'package:editor_automatico/narrator/voice_shelf.dart';
import 'package:flutter_test/flutter_test.dart';

const _text = 'Você sabia que existe um lugar no fundo do mar onde ninguém conseguiu chegar? '
    'Em 1960, dois homens desceram 10.916 metros, dentro de uma bola de ferro. '
    'No meio do caminho, a janela rachou. Eles podiam voltar, mas decidiram continuar. '
    'Lá embaixo, no escuro, uma coisa se mexeu.';

void main() {
  test('os pacotes são os que o app espera', () async {
    for (final file in [for (final voice in narratorVoices) voice.file, if (Platform.environment['SO_PC'] == null) ...voiceEngines.values]) {
      final made = File('${Platform.environment['VOZES']}/${file.name}');
      expect(('${await sha256.bind(made.openRead()).first}', await made.length()), (file.sha256, file.size), reason: file.name);
    }
  }, skip: Platform.environment['VOZES'] == null ? 'faltam os pacotes' : false);

  final from = Platform.environment['VOZES'], to = Platform.environment['SAIDA'] ?? '.';
  for (final voice in narratorVoices) {
    test('${voice.name} fala', () async {
      final root = Directory('$to/aberto')..createSync(recursive: true);
      final engine = '${root.path}/motor', at = '${root.path}/${voice.id}';
      if (!Directory(engine).existsSync()) {
        await openVoicePack('$from/pc/motor-pc.gz', engine);
      }
      await openVoicePack('$from/${voice.file.name}', at);
      final clock = Stopwatch()..start();
      final speaker = await PhoneSpeaker.open(engine: engine, voice: at);
      stdout.writeln('${voice.id}: abriu em ${clock.elapsedMilliseconds} ms');
      for (final (depth, style) in [('normal', 'normal'), ('grave', 'normal'), ('muito', 'normal'), ('grave', 'narrador'), ('grave', 'misterio')]) {
        clock.reset();
        final pieces = speechPieces(_text, speechStyles[style]!), sounds = <(Float32List, double)>[];
        for (final (i, piece) in pieces.indexed) {
          sounds.add((await speaker.speak(piece.text, SpeechTuning.of(piece.style, speechDepths[depth]!, i, pieces.length), bare: false),
            i == pieces.length - 1 ? 0 : piece.style.pause));
        }
        final sound = joinSpeech(sounds, speaker.rate), seconds = sound.length / speaker.rate;
        stdout.writeln('${voice.id} $depth $style: ${seconds.toStringAsFixed(1)} s de fala em ${clock.elapsedMilliseconds} ms');
        expect(seconds, inInclusiveRange(10, 60));
        final raw = File('$to/fala.pcm')..writeAsBytesSync(sound.buffer.asUint8List());
        final made = await Process.run('ffmpeg', ['-y', '-v', 'error', '-f', 's16le', '-ar', '${speaker.rate}', '-ac', '1', '-i', raw.path,
          '$to/${voice.id}-$depth-$style.ogg']);
        expect(made.exitCode, 0, reason: '${made.stderr}');
      }
      await speaker.close();
    }, skip: from == null ? 'faltam os pacotes' : false, timeout: const Timeout(Duration(minutes: 10)));
  }
}
