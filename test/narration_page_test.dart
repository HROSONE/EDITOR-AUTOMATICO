import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:editor_automatico/pages/narration_page.dart';
import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/narration_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages, o video_player já traz este pacote
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

Duration ms(int value) => Duration(milliseconds: value);

/// Um player que só diz que abriu.
class _QuietPlayer extends VideoPlayerPlatform {
  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async => 1;
  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => Stream.value(VideoEvent(
    eventType: VideoEventType.initialized, duration: ms(2140), size: Size.zero));
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> dispose(int playerId) async {}
}

/// Com uma pasta em DESENHOS, guarda uma imagem da tela.
final drawings = Platform.environment['DESENHOS'];

void main() {
  testWidgets('abre uma narração pronta e copia o texto com os tempos', (tester) async {
    final folder = Directory.systemTemp.createTempSync();
    addTearDown(() => folder.deleteSync(recursive: true));
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => folder.path);
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    SharedPreferences.setMockInitialValues({'transcription_model': 'leve'});

    final speech = [TimeRange(ms(1000), ms(2000)), TimeRange(ms(4000), ms(5000))];
    final finished = File('${folder.path}/fala - pronta.m4a')..writeAsStringSync('');
    final narration = Narration(speech: speech, pace: CutPace.rapido, measuredWords: true, finishedPath: finished.path,
      timeline: EditTimeline.fromSpeech(sourceDuration: ms(6000), speechRanges: speech, pace: CutPace.rapido),
      cues: [
        SubtitleCueData.fromWords([
          CaptionWord(text: 'Um', start: ms(1000), end: ms(1300)),
          CaptionWord(text: 'homem.', start: ms(1300), end: ms(2000)),
        ]),
        SubtitleCueData.fromWords([CaptionWord(text: 'Espirrou.', start: ms(4000), end: ms(5000))]),
      ]);
    File('${folder.path}/automatic_editor/7/narracao.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(jsonEncode(narration.toJson()));

    if (drawings != null) {
      final fonts = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
      for (final (family, file) in [('Roboto', 'Roboto-Regular.ttf'), ('MaterialIcons', 'MaterialIcons-Regular.otf')]) {
        final bytes = File('$fonts/$file').readAsBytesSync();
        await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(bytes)))).load();
      }
    }
    tester.view.physicalSize = const Size(1080, 3000);
    tester.view.devicePixelRatio = 2.6;
    addTearDown(tester.view.reset);
    VideoPlayerPlatform.instance = _QuietPlayer();
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF8B6CFF), brightness: Brightness.dark)),
      home: const NarrationPage(audioPath: '/nada.m4a', projectId: '7', title: 'fala.m4a'),
    )));
    for (var i = 0; i < 20 && find.text('Narração pronta').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }

    expect(find.text('Tinha 6,0 s e ficou com 2,1 s.'), findsOneWidget);
    // Uma narração salva por uma versão anterior ainda não procurou repetições.
    expect(find.text('Procurar repetições'), findsOneWidget);
    await tester.tap(find.text('Copiar transcrição'));
    await tester.pump();
    expect(copied, '00:00,03 - 00:01,03  Um homem.\n00:01,10 - 00:02,10  Espirrou.');
    await tester.tap(find.text('Por palavra'));
    await tester.pump();
    await tester.tap(find.text('Copiar transcrição'));
    await tester.pump(const Duration(seconds: 1));
    expect(copied, '00:00,03  Um\n00:00,33  homem.\n00:01,10  Espirrou.');

    if (drawings != null) {
      await tester.pump(const Duration(seconds: 5));
      await tester.runAsync(() async {
        final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1.5);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$drawings/narracao.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
}
