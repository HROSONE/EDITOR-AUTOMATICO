import 'dart:io';
import 'dart:typed_data';

import 'package:editor_automatico/narrator/voice_catalog.dart';
import 'package:editor_automatico/pages/voice_page.dart';
import 'package:editor_automatico/services/gemini.dart';
import 'package:editor_automatico/services/gemini_tts.dart';
import 'package:editor_automatico/studio/palette.dart';
import 'package:editor_automatico/studio/studio_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeGemini extends Gemini {
  _FakeGemini() : super('fake-key');

  String? lastText;
  String? lastVoice;
  String? lastStyle;

  @override
  Future<Uint8List> speak(String text, {required String voice, String style = ''}) async {
    lastText = text;
    lastVoice = voice;
    lastStyle = style;
    final header = ByteData(48);
    header.setUint8(0, 0x52);
    header.setUint8(1, 0x49);
    header.setUint8(2, 0x46);
    header.setUint8(3, 0x46);
    header.setUint32(4, 40, Endian.little);
    header.setUint8(8, 0x57);
    header.setUint8(9, 0x41);
    header.setUint8(10, 0x56);
    header.setUint8(11, 0x45);
    header.setUint8(12, 0x66);
    header.setUint8(13, 0x6D);
    header.setUint8(14, 0x74);
    header.setUint8(15, 0x20);
    header.setUint32(16, 16, Endian.little);
    header.setUint16(20, 1, Endian.little);
    header.setUint16(22, 1, Endian.little);
    header.setUint32(24, 24000, Endian.little);
    header.setUint32(28, 48000, Endian.little);
    header.setUint16(32, 2, Endian.little);
    header.setUint16(34, 16, Endian.little);
    header.setUint8(36, 0x64);
    header.setUint8(37, 0x61);
    header.setUint8(38, 0x74);
    header.setUint8(39, 0x61);
    header.setUint32(40, 4, Endian.little);
    return header.buffer.asUint8List();
  }

  @override
  Future<List<TtsVoice>> listVoices({String languageCode = 'pt-BR'}) async => const [
        TtsVoice(id: 'voice_extra', name: 'Clara BR', trait: 'Natural', fromLibrary: true),
      ];
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('mostra aviso quando falta a chave do Gemini', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: Palette.theme,
      home: const VoicePage(hasKeyOverride: false),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Configure sua chave grátis do Gemini'), findsOneWidget);
    expect(find.text('Abrir Ajustes'), findsOneWidget);
  });

  testWidgets('gera narração, escolhe voz/estilo e devolve o arquivo WAV', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('voice_page_test_');
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });
    final fakeGemini = _FakeGemini();
    PickedFile? result;

    await tester.pumpWidget(MaterialApp(
      theme: Palette.theme,
      home: Builder(
        builder: (context) => Scaffold(
          body: ElevatedButton(
            onPressed: () async {
              result = await Navigator.of(context).push<PickedFile>(MaterialPageRoute(
                builder: (_) => VoicePage(
                  hasKeyOverride: true,
                  folder: tempDir,
                  geminiFactory: (_) => fakeGemini,
                ),
              ));
            },
            child: const Text('Abrir'),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('Abrir'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'Fala galera, hoje tem vídeo novo!');
    await tester.pump();

    // Abre a lista de vozes, filtra pela categoria Firmes e seleciona Kore.
    await tester.tap(find.text('30 vozes'));
    await tester.pumpAndSettle();
    final firmes = find.widgetWithText(ChoiceChip, 'Firmes');
    await tester.ensureVisible(firmes);
    await tester.pumpAndSettle();
    await tester.tap(firmes);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Kore'));
    await tester.pumpAndSettle();

    // Escolhe o estilo Animado.
    await tester.tap(find.widgetWithText(ChoiceChip, 'Animado'));
    await tester.pump();

    // Rola o ListView até o botão aparecer.
    final generateButton = find.text('Gerar narração');
    await tester.scrollUntilVisible(generateButton, 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(generateButton);
    await tester.pumpAndSettle();
    await tester.tap(generateButton);
    await tester.pump();
    for (var i = 0; i < 40; i++) {
      if (find.text('Narração pronta (Kore)').evaluate().isNotEmpty) break;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump();
    }

    expect(fakeGemini.lastText, 'Fala galera, hoje tem vídeo novo!');
    expect(fakeGemini.lastVoice, 'Kore');
    expect(fakeGemini.lastStyle, contains('energetic'));
    expect(find.text('Narração pronta (Kore)'), findsOneWidget);

    final useButton = find.text('Usar no projeto');
    await tester.scrollUntilVisible(useButton, 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(useButton);
    await tester.pumpAndSettle();
    await tester.tap(useButton);
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.name, 'Narracao - Kore.wav');
    expect(File(result!.path).existsSync(), isTrue);
  });

  testWidgets('seção Offline (Vozes) mostra as 4 vozes PT-BR sem precisar de chave Gemini', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: Palette.theme,
      home: const VoicePage(hasKeyOverride: false),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Offline (Vozes)'));
    await tester.pumpAndSettle();

    expect(find.text('Configure sua chave grátis do Gemini'), findsNothing);
    expect(find.text('Voz offline (${narratorVoices.length} em português)'), findsOneWidget);
    for (final voice in narratorVoices) {
      expect(find.byKey(Key('voz-${voice.id}')), findsOneWidget);
    }
    expect(find.text('Tom'), findsOneWidget);
    expect(find.text('Jeito de falar'), findsOneWidget);
  });
}
