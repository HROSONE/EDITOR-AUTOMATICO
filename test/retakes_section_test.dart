import 'dart:io';
import 'dart:ui' as ui;

import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/retakes.dart';
import 'package:editor_automatico/widgets/retakes_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages, o video_player já traz este pacote
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

Duration ms(int value) => Duration(milliseconds: value);

/// Um player que anota o que mandaram tocar e anda no tempo quando pedem.
class _Player extends VideoPlayerPlatform {
  final log = <String>[];
  Duration position = Duration.zero;
  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async => 1;
  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => Stream.value(VideoEvent(
    eventType: VideoEventType.initialized, duration: ms(60000), size: Size.zero));
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async {
    this.position = position;
    log.add('vai para ${position.inMilliseconds}');
  }
  @override
  Future<Duration> getPosition(int playerId) async => position;
  @override
  Future<void> play(int playerId) async => log.add('toca');
  @override
  Future<void> pause(int playerId) async => log.add('para');
  @override
  Future<void> dispose(int playerId) async {}
}

/// Com uma pasta em DESENHOS, guarda uma imagem da tela.
final drawings = Platform.environment['DESENHOS'];

Retake retake(int start, int end, String text, String again, {bool sure = true}) => Retake(
  range: TimeRange(ms(start), ms(end)), again: again, sure: sure, removed: true,
  cues: [SubtitleCueData.fromWords(spreadWords(splitWords(text), ms(start), ms(end), const []))]);

void main() {
  testWidgets('mostra o que saiu e o que ficou, toca só o trecho e troca com um toque', (tester) async {
    final player = _Player();
    VideoPlayerPlatform.instance = player;
    if (drawings != null) {
      final fonts = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
      for (final (family, file) in [('Roboto', 'Roboto-Regular.ttf'), ('MaterialIcons', 'MaterialIcons-Regular.otf')]) {
        final bytes = File('$fonts/$file').readAsBytesSync();
        await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(bytes)))).load();
      }
    }
    tester.view.physicalSize = const Size(1080, 1500);
    tester.view.devicePixelRatio = 2.6;
    addTearDown(tester.view.reset);

    var retakes = [
      retake(5670, 7660, 'Ele tapou o nariz.', 'Ele tapou o nariz e fechou a boca.'),
      retake(34760, 37610, 'Foram mais ou menos 7.', 'Foram sete dias no barco remando contra o vento.', sure: false),
    ];
    final taps = <(int, bool)>[];
    var others = 0;
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF8B6CFF), brightness: Brightness.dark)),
      home: Scaffold(body: StatefulBuilder(builder: (context, setState) => SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: RetakesSection(retakes: retakes, mediaPath: '/fala.m4a', onListen: () => others++,
          onChanged: (index, removed) {
            taps.add((index, removed));
            setState(() => retakes = [
              for (final (i, item) in retakes.indexed) i == index ? item.copyWith(removed: removed) : item,
            ]);
          }),
      ))),
    )));

    expect(find.textContaining('Tirei 2 frases'), findsOneWidget);
    expect(find.textContaining('Em 1 delas fiquei na dúvida'), findsOneWidget);
    expect(find.textContaining('Cortada na dúvida. Ficou'), findsOneWidget);
    expect(find.textContaining('Cortada. Ficou: “Ele tapou o nariz e fechou a boca.”'), findsOneWidget);
    if (drawings != null) {
      await tester.runAsync(() async {
        final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 2);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$drawings/repeticoes.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }

    // Toca a tentativa e para sozinho no fim dela.
    await tester.tap(find.byTooltip('Ouvir').first);
    await tester.pump(ms(50));
    expect(player.log, containsAllInOrder(['vai para 5670', 'toca']));
    expect(others, 1);
    expect(find.byTooltip('Parar'), findsOneWidget);
    player.position = ms(7700);
    await tester.pump(ms(600));
    await tester.pump(ms(50));
    expect(player.log.last, 'para');
    expect(find.byTooltip('Parar'), findsNothing);

    await tester.tap(find.text('Manter').first);
    await tester.pump();
    expect(taps.last, (0, false));
    expect(find.textContaining('Mantida. Depois vem'), findsOneWidget);
    await tester.tap(find.text('Manter'));
    await tester.pump();
    expect(taps.last, (1, false));
    expect(find.textContaining('Todas foram mantidas'), findsOneWidget);
    await tester.tap(find.text('Tirar').last);
    await tester.pump();
    expect(taps.last, (1, true));
    expect(find.text('Manter'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('diz quando não achou nenhuma', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: RetakesSection(retakes: const [], mediaPath: '', onChanged: (index, removed) {}))));
    expect(find.text('Não achei nenhuma frase falada de novo.'), findsOneWidget);
  });
}
