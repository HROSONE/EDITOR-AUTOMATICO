import 'dart:io';

import 'package:editor_automatico/services/old_voice.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  setUp(() async {
    folder = await Directory.systemTemp.createTemp('voz');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'), (_) async => folder.path);
  });
  tearDown(() => folder.delete(recursive: true));

  test('a voz baixada pela versão antiga sai do celular, e só ela', () async {
    final voice = await File('${folder.path}/vozes/motor-arm64-12345678/dados/voz.onnx').create(recursive: true);
    final others = [
      for (final path in ['models/ggml.bin', 'narracao/voz-a.m4a', 'projetos/1/studio.json', 'vozes.txt'])
        await File('${folder.path}/$path').create(recursive: true),
    ];
    await removeOldVoice();
    expect(voice.parent.parent.parent.existsSync(), isFalse);
    expect(others.every((file) => file.existsSync()), isTrue);
    // Quem nunca baixou, ou já limpou, não vê nada.
    await removeOldVoice();
  });
}
