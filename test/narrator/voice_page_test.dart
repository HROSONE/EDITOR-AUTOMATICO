import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:editor_automatico/narrator/speech_style.dart';
import 'package:editor_automatico/narrator/voice_catalog.dart';
import 'package:editor_automatico/narrator/voice_engine.dart';
import 'package:editor_automatico/narrator/voice_shelf.dart';
import 'package:editor_automatico/pages/voice_page.dart';
import 'package:editor_automatico/studio/palette.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../studio/host_tools.dart';

/// Fala um apito de meio segundo por frase.
class _Whistler implements Speaker {
  final said = <String>[];
  Completer<void>? hold;
  bool closed = false;
  @override
  int get rate => 22050;
  @override
  Future<Float32List> speak(String sentence, SpeechTuning tuning, {required bool bare}) async {
    said.add(sentence);
    await hold?.future;
    return Float32List.fromList([for (var i = 0; i < 11025; i++) .3 * sin(i * .1)]);
  }
  @override
  Future<void> close() async => closed = true;
}

/// Uma estante em que baixar é na hora.
class _Shelf extends VoiceShelf {
  _Shelf(this.here) : super(address: '');
  final Set<String> here;
  String? trouble;
  @override
  Future<void> look() async {}
  @override
  bool has(NarratorVoice voice) => here.contains(voice.id);
  @override
  int missing(NarratorVoice voice) => has(voice) ? 0 : 51200000;
  @override
  Future<bool> fetch(NarratorVoice voice) async {
    if (trouble != null) { problem = trouble; return false; }
    here.add(voice.id);
    notifyListeners();
    return true;
  }
}

NarratorVoice _voice(String id, String about) =>
    NarratorVoice(id: id, name: id, about: about, credit: 'Crédito de $id', file: VoiceFile('voz-$id.gz', 1, '0123456789'));

void main() {
  late Directory folder;
  late _Whistler speaker;
  late _Shelf shelf;
  final opened = <String>[];
  ({Object? value, bool back}) result = (value: null, back: false);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    folder = await Directory.systemTemp.createTemp('narracao');
    speaker = _Whistler();
    shelf = _Shelf({});
    opened.clear();
    result = (value: null, back: false);
  });
  tearDown(() => folder.delete(recursive: true));

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(720, 1560);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: Palette.theme, home: Builder(builder: (context) => TextButton(
      child: const Text('abrir'), onPressed: () async {
        final value = await Navigator.of(context).push<Object>(MaterialPageRoute(builder: (_) => VoicePage(tools: HostMediaTools(),
          voices: [_voice('um', 'Homem'), _voice('dois', 'Mulher')], shelf: shelf, folder: folder,
          open: (voice) async { opened.add(voice.id); return speaker; })));
        result = (value: value, back: true);
      }))));
    await tester.tap(find.text('abrir'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }
  Future<void> live(WidgetTester tester, bool Function() ready) async {
    for (var i = 0; i < 400 && !ready(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 15));
      await tester.pump(const Duration(milliseconds: 15));
    }
    expect(ready(), isTrue, reason: 'esperou demais');
    await tester.pump(const Duration(milliseconds: 400));
  }
  bool shows(String text) => find.textContaining(text).evaluate().isNotEmpty;

  testWidgets('baixa, fala, refaz só a frase que mudou e devolve um áudio comum', (tester) => tester.runAsync(() async {
    await open(tester);
    await tester.tap(find.text('Baixar a voz e falar (52 MB)'));
    await live(tester, () => shows('Escreva primeiro'));
    await tester.enterText(find.byType(TextField), 'Ninguém sabia o que tinha ali. A porta se abriu devagar demais.');
    await tester.pump();
    expect(shows('Mais ou menos 0:0'), isTrue);
    await tester.tap(find.text('Baixar a voz e falar (52 MB)'));
    await live(tester, () => shows('Usar esta narração'));
    expect(speaker.said, ['Ninguém sabia o que tinha ali.', 'A porta se abriu devagar demais.']);
    await tester.enterText(find.byType(TextField), 'Ninguém sabia o que tinha ali. A janela se abriu devagar demais.');
    await tester.pump();
    expect(shows('Usar esta narração'), isFalse);
    await tester.tap(find.text('Fazer a voz'));
    await live(tester, () => shows('Usar esta narração'));
    expect(speaker.said.skip(2), ['A janela se abriu devagar demais.']);
    expect(opened, ['um']);
    await tester.tap(find.text('Usar esta narração'));
    await live(tester, () => result.back);
    final file = result.value! as ({String path, String name});
    expect(file.name, 'Ninguém sabia o que tinha ali.….m4a');
    final info = await HostMediaTools().probe(file.path);
    expect((info!['streams'] as List).single['codec_name'], 'aac');
    expect(double.parse('${info['format']['duration']}'), closeTo(1.48, .1));
    await live(tester, () => speaker.closed);
    expect(folder.listSync().where((f) => f.path.endsWith('.pcm')), isEmpty);
  }), skip: !HostMediaTools.available);

  testWidgets('parar no meio, sem internet e o rascunho que volta', (tester) => tester.runAsync(() async {
    shelf.trouble = 'Não deu para baixar a voz. Confira a internet e tente de novo.';
    await open(tester);
    await tester.enterText(find.byType(TextField), 'triste: Ele esperou a noite inteira na estrada.');
    await tester.tap(find.byKey(const Key('voz-dois')));
    await tester.pump();
    await tester.tap(find.textContaining('Baixar a voz e falar'));
    await live(tester, () => shows('Confira a internet'));
    shelf.trouble = null;
    speaker.hold = Completer();
    await tester.tap(find.textContaining('Baixar a voz e falar'));
    await live(tester, () => shows('Falando a frase 1 de 1'));
    await tester.tap(find.text('Parar'));
    await tester.pump();
    speaker.hold!.complete();
    speaker.hold = null;
    await Future<void>.delayed(const Duration(milliseconds: 700));
    await tester.pump();
    expect(shows('Fazer a voz'), isTrue);
    expect(shows('Usar esta narração'), isFalse);
    expect(opened, ['dois']);
    await tester.pageBack();
    await live(tester, () => result.back);
    expect(result.value, isNull);
    await tester.pumpWidget(const SizedBox());
    await open(tester);
    await live(tester, () => shows('Ele esperou a noite'));
    await tester.tap(find.byTooltip('De quem são as vozes'));
    await live(tester, () => shows('Crédito de dois'));
    expect(shows('eSpeak'), isTrue);
  }), skip: !HostMediaTools.available);
}
