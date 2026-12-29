import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:editor_automatico/pages/record_page.dart';
import 'package:editor_automatico/services/voice_recorder.dart';
import 'package:editor_automatico/studio/palette.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'studio/host_tools.dart';

/// Um microfone que ouve um apito: cada pergunta da tela vale meio segundo de som.
class _Whistle extends Microphone {
  MicrophoneStart answer = MicrophoneStart.recording;
  bool quiet = false, broken = false;
  File? file;
  int starts = 0;

  @override
  Future<MicrophoneStart> start(String path) async {
    if (answer == MicrophoneStart.recording) { file = File(path); starts++; }
    return answer;
  }
  @override
  Future<void> stop() async => file = null;
  @override
  Future<double?> level() async {
    if (broken || file == null) return null;
    file!.writeAsBytesSync(Int16List.fromList([for (var i = 0; i < 22050; i++) quiet ? 0 : (9000 * sin(i * .06)).round()])
      .buffer.asUint8List(), mode: FileMode.append);
    return quiet ? 0 : 9000 / 32768;
  }
}

void main() {
  late Directory folder;
  late VoiceTake take;
  setUp(() async {
    folder = await Directory.systemTemp.createTemp('gravacao');
    take = VoiceTake(folder, HostMediaTools());
  });
  tearDown(() => folder.delete(recursive: true));

  ({dynamic value, bool back}) result = (value: null, back: false);
  Future<void> open(WidgetTester tester, Microphone microphone) async {
    result = (value: null, back: false);
    tester.view.physicalSize = const Size(720, 1560);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: Palette.theme, home: Builder(builder: (context) => TextButton(
      child: const Text('abrir'), onPressed: () async {
        final value = await Navigator.of(context).push<Object>(MaterialPageRoute(
          builder: (_) => RecordPage(tools: HostMediaTools(), microphone: microphone, take: Future.value(take))));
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

  testWidgets('grava, pausa, continua, fecha e devolve um áudio comum', (tester) => tester.runAsync(() async {
    final microphone = _Whistle();
    await open(tester, microphone);
    await live(tester, () => shows('Pode errar'));
    await tester.tap(find.byKey(const Key('gravar')));
    await live(tester, () => shows('0:02'));
    expect(find.text('Gravando'), findsOneWidget);
    await tester.tap(find.byKey(const Key('gravar')));
    await live(tester, () => shows('Pausado'));
    final before = await take.length();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await take.length(), before);
    await tester.tap(find.byKey(const Key('gravar')));
    await live(tester, () => shows('0:05'));
    expect(microphone.starts, 2);
    await tester.tap(find.text('Pronto'));
    await live(tester, () => shows('Usar esta gravação'));
    final length = await take.length();
    await tester.tap(find.text('Usar esta gravação'));
    await live(tester, () => result.back);
    final file = result.value.file as ({String path, String name});
    expect(file.name, matches(RegExp(r'^Gravação \d\d-\d\d \d\dh\d\d\.m4a$')));
    final info = await HostMediaTools().probe(file.path);
    expect((info!['streams'] as List).single['codec_name'], 'aac');
    expect(double.parse('${info['format']['duration']}'), closeTo(length.inMilliseconds / 1000, 0.1));
  }), skip: !HostMediaTools.available);

  testWidgets('o app fechou no meio: a gravação volta, e dá para jogar fora', (tester) => tester.runAsync(() async {
    File(take.path).writeAsBytesSync(Uint8List(88200 * 65));
    await open(tester, _Whistle());
    await live(tester, () => shows('Achei uma gravação'));
    expect(find.text('1:05'), findsOneWidget);
    await tester.pageBack();
    await live(tester, () => shows('Sair sem usar'));
    expect(find.text('Você vai perder 1:05 de gravação.'), findsOneWidget);
    await tester.tap(find.text('Jogar fora'));
    await live(tester, () => result.back);
    expect(result.value, isNull);
    expect(File(take.path).existsSync(), isFalse);
  }));

  testWidgets('sem permissão, mudo e parada sozinha avisam sem perder nada', (tester) => tester.runAsync(() async {
    final microphone = _Whistle()..answer = MicrophoneStart.denied;
    await open(tester, microphone);
    await live(tester, () => shows('Pode errar'));
    await tester.tap(find.byKey(const Key('gravar')));
    await live(tester, () => shows('Liberar microfone'));
    microphone..answer = MicrophoneStart.recording..quiet = true;
    await tester.tap(find.byKey(const Key('gravar')));
    await live(tester, () => shows('Não estou ouvindo nada'));
    expect(find.text('Liberar microfone'), findsNothing);
    microphone.quiet = false;
    await live(tester, () => !shows('Não estou ouvindo nada'));
    microphone.broken = true;
    await live(tester, () => shows('A gravação parou'));
    expect(await take.length(), greaterThan(const Duration(seconds: 5)));
    // Sair do app no meio pausa.
    microphone.broken = false;
    await tester.tap(find.byKey(const Key('gravar')));
    await live(tester, () => shows('Gravando'));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await live(tester, () => shows('Pausei porque você saiu'));
  }));
}
