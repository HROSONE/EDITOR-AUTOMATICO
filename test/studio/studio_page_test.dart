import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/gallery.dart';
import 'package:editor_automatico/services/narration_service.dart';
import 'package:editor_automatico/services/speech_engine.dart';
import 'package:editor_automatico/services/transcription_models.dart';
import 'package:editor_automatico/studio/effect_list.dart';
import 'package:editor_automatico/studio/effect_pack.dart';
import 'package:editor_automatico/studio/motion.dart';
import 'package:editor_automatico/studio/palette.dart';
import 'package:editor_automatico/studio/studio_controller.dart';
import 'package:editor_automatico/studio/studio_ears.dart';
import 'package:editor_automatico/studio/studio_files.dart';
import 'package:editor_automatico/studio/studio_page.dart';
import 'package:editor_automatico/studio/studio_project.dart';
import 'package:editor_automatico/studio/studio_stage.dart';
import 'package:editor_automatico/studio/timeline_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages, o video_player já traz este pacote
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'host_tools.dart';

Duration ms(int value) => Duration(milliseconds: value);
TimeRange range(int from, int to) => TimeRange(ms(from), ms(to));

/// Vídeos que não abrem: a prévia fica nas miniaturas, que são imagens de verdade.
class _NoPlayer extends VideoPlayerPlatform {
  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async => throw PlatformException(code: 'sem player');
}

class _Ears implements StudioEars {
  @override
  String? notice;
  int written = 0;
  Completer<void>? hold;
  double? Function()? bar;
  final bars = <double?>[];
  @override
  void cancel() {}
  @override
  Future<Narration> findSpeech(StudioMedia media, CutPace pace, StageCallback onStage, ProgressCallback onProgress) async {
    final speech = [range(200, 1400), range(2400, 3600)];
    return Narration(speech: speech, pace: pace,
      timeline: EditTimeline.fromSpeech(sourceDuration: media.duration, speechRanges: speech, pace: pace));
  }

  @override
  Future<Recognition> write(StudioMedia media, Narration heard, TranscriptionModel model, StageCallback onStage,
    ProgressCallback onProgress, {required bool repeatsOnly}) async {
    written++;
    onStage('Baixando: 10 de 190 MB');
    onProgress(.1);
    onStage('Baixando: 20 de 190 MB');
    bars.add(bar?.call());
    onStage('Transcrevendo');
    bars.add(bar?.call());
    await hold?.future;
    return Recognition(measuredWords: true, modelPath: '', draft: repeatsOnly, retakes: const [], cues: [
      RecognizedCue(start: ms(200), end: ms(1400), text: 'O espirro', confidence: 1, words: [
        CaptionWord(text: 'O', start: ms(200), end: ms(400)), CaptionWord(text: 'espirro', start: ms(400), end: ms(1400))]),
      RecognizedCue(start: ms(2400), end: ms(3600), text: 'rasgou tudo.', confidence: 1, words: [
        CaptionWord(text: 'rasgou', start: ms(2400), end: ms(3000)), CaptionWord(text: 'tudo.', start: ms(3000), end: ms(3600))]),
    ]);
  }
}

class _Picker extends StudioPicker {
  List<PickedFile> next = const [];
  List<PickedFile> inFiles = const [];
  @override
  Future<List<PickedFile>> pictures() async => next;
  @override
  Future<List<PickedFile>> pictureFiles() async => inFiles;
  @override
  Future<PickedFile?> sound() async => next.firstOrNull;
}

/// Com uma pasta em DESENHOS, guarda imagens das telas. Com CENAS, usa os
/// arquivos de lá em vez dos coloridos.
final drawings = Platform.environment['DESENHOS'];
final scenes = Platform.environment['CENAS'];

void main() {
  testWidgets('monta um vídeo do começo ao fim com o dedo', skip: !HostMediaTools.available, (tester) async {
    final folder = Directory.systemTemp.createTempSync();
    addTearDown(() => folder.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({'transcription_model': 'leve'});
    VideoPlayerPlatform.instance = _NoPlayer();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'), (call) async => folder.path);
    if (drawings != null) {
      final fonts = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
      final loader = FontLoader('Roboto');
      for (final weight in ['Regular', 'Medium', 'Bold']) {
        loader.addFont(Future.value(ByteData.sublistView(File('$fonts/Roboto-$weight.ttf').readAsBytesSync())));
      }
      await loader.load();
      await (FontLoader('MaterialIcons')..addFont(Future.value(
        ByteData.sublistView(File('$fonts/MaterialIcons-Regular.otf').readAsBytesSync())))).load();
      for (final (family, file) in [('Poppins', 'Poppins-Bold'), ('Anton', 'Anton-Regular')]) {
        await (FontLoader(family)..addFont(Future.value(
          ByteData.sublistView(File('assets/fontes/$file.ttf').readAsBytesSync())))).load();
      }
    }

    PickedFile make(String name, List<String> how) {
      final path = '${folder.path}/$name';
      if (scenes != null && File('$scenes/$name').existsSync()) {
        File('$scenes/$name').copySync(path);
      } else {
        final result = Process.runSync('ffmpeg', ['-v', 'error', ...how, path]);
        if (result.exitCode != 0) throw StateError('${result.stderr}');
      }
      return (path: path, name: name);
    }
    List<String> video(int seconds, String source) => ['-f', 'lavfi', '-i', '$source=s=360x640:r=30:d=$seconds',
      '-f', 'lavfi', '-i', 'sine=300:d=$seconds', '-g', '15', '-shortest', '-pix_fmt', 'yuv420p'];
    final first = make('um.mp4', video(4, 'testsrc2'));
    final second = make('dois.mp4', video(3, 'smptebars'));
    final photo = make('foto.jpg', ['-f', 'lavfi', '-i', 'mandelbrot=s=640x480', '-frames:v', '1']);
    final overlay = make('camada.jpg', ['-f', 'lavfi', '-i', 'color=orange:s=400x400', '-frames:v', '1']);
    final voice = make('voz.m4a', ['-f', 'lavfi', '-i', 'sine=200:d=4']);
    final music = make('musica.m4a', ['-f', 'lavfi', '-i', 'sine=500:d=30']);

    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final files = StudioFiles(Directory('${folder.path}/projeto'), HostMediaTools());
    Directory('${folder.path}/efeitos').createSync();
    File('efeitos/$effectPackFile').copySync('${folder.path}/efeitos/$effectPackFile');
    final ears = _Ears();
    final picker = _Picker();
    final galleryFolder = Directory('${folder.path}/Movies/Editor Automático');
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(
      debugShowCheckedModeBanner: false, theme: Palette.theme,
      home: StudioPage(files: files, title: 'O espirro', picker: picker, ears: ears,
        saveToDevice: (file, name) => const PhoneGallery().saveVideo(file, name: name, fallbackFolders: [galleryFolder.path]),
        effects: EffectPack(directory: Directory('${folder.path}/efeitos')), picked: [first, second, photo]))));

    StudioController c() => tester.widget<StudioStage>(find.byType(StudioStage)).controller;
    Future<void> settle([int times = 6]) async {
      for (var i = 0; i < times; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        await tester.pump(const Duration(milliseconds: 60));
      }
    }
    Future<void> until(bool Function() ready, {int times = 400}) async {
      for (var i = 0; i < times && !ready(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(ready(), isTrue, reason: '${[for (final text in tester.widgetList<Text>(find.byType(Text))) text.data]}');
    }
    Future<void> draw(String name) async {
      if (drawings == null) return;
      await settle(15);
      await tester.runAsync(() async {
        final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 2.5);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$drawings/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }
    Offset timeline(double x, double y) => tester.getTopLeft(find.byType(TimelineView)) + Offset(x, y);

    await until(() => find.byType(StudioStage).evaluate().isNotEmpty && c().project.clips.length == 3 && c().job == null);
    expect(c().project.duration, ms(10000));
    expect(find.text('0:00  /  0:10', findRichText: true), findsOneWidget);
    await draw('a-tres-cenas');

    // Arrastar para a esquerda anda no vídeo.
    await tester.timedDragFrom(timeline(300, 200), const Offset(-120, 0), const Duration(milliseconds: 600));
    await settle(12);
    expect(c().position, greaterThan(ms(1200)));

    // Tocar no clipe do meio do risco e dividir.
    await tester.tapAt(timeline(180, 28 + 27));
    await settle(2);
    expect(c().selected, isA<MainClip>());
    expect(find.text('Dividir'), findsOneWidget);
    await tester.tap(find.text('Dividir'));
    await settle(2);
    expect(c().project.clips.length, 4);
    expect(c().project.duration, ms(10000));
    await draw('b-clipe-tocado');

    // Puxar a borda do começo da segunda metade tira um pedaço, e a borda segue o dedo.
    final before = c().project.duration;
    final grip = await tester.startGesture(timeline(178, 28 + 27));
    for (var i = 0; i < 10; i++) {
      await grip.moveBy(const Offset(6, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await draw('c-puxando');
    await grip.up();
    await settle(8);
    expect(c().project.duration, lessThan(before - ms(500)));
    await tester.tap(find.byTooltip('Desfazer'));
    await settle(2);
    expect(c().project.duration, before);
    await tester.tap(find.byTooltip('Desfazer'));
    await settle(2);
    expect(c().project.clips.length, 3);

    // Seguir: um toque põe o círculo, e a imagem passa a acompanhar dali em diante.
    final followed = c().project.clips.first;
    c().select(followed.id);
    c().player.seek(ms(300));
    await settle(2);
    await tester.drag(find.text('Velocidade'), const Offset(-160, 0));
    await settle(2);
    await tester.tap(find.text('Seguir'));
    await settle(3);
    expect(find.textContaining('Toque no vídeo, em cima'), findsOneWidget);
    final stage = tester.getRect(find.byType(StudioStage));
    await tester.tapAt(stage.center + const Offset(0, -20));
    await settle(3);
    expect(c().mark, isNotNull);
    await draw('c3-seguir-marcar');
    // O dedo leva o círculo.
    final spot = c().mark!.place;
    await tester.dragFrom(stage.center, const Offset(0, 40));
    await settle(2);
    expect(c().mark!.place.dy, greaterThan(spot.dy));
    await tester.runAsync(() async {
      await tester.tap(find.text('Seguir a partir daqui'));
      for (var i = 0; i < 200 && (i < 3 || c().job != null); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    await settle(4);
    final path = (c().project.clips.first).follows.single;
    expect(path.span.start, followed.sourceOf(ms(300)));
    expect(c().player.playing, isFalse);
    expect(find.byType(SnackBar), findsNothing);
    await draw('c4-seguindo');
    await tester.drag(find.byType(Slider), const Offset(60, 0));
    await settle(2);
    expect(c().project.clips.first.follows.single.zoom, isNot(path.zoom));
    await tester.tap(find.byTooltip('Desfazer'));
    await settle(2);
    expect(c().project.clips.first.follows.single.zoom, path.zoom);
    await tester.tap(find.text('Parar de seguir'));
    await settle(2);
    expect(c().project.clips.first.follows, isEmpty);
    await tester.tap(find.text('Pronto'));
    c().player.seek(Duration.zero);
    await settle(3);

    // A velocidade: um toque deixa o vídeo mais curto, e a barra é uma edição só.
    c().select(c().project.clips.first.id);
    await settle(2);
    await tester.ensureVisible(find.text('Velocidade'));
    await settle(2);
    await tester.tap(find.text('Velocidade'));
    await settle(3);
    await tester.tap(find.text('2x'));
    await settle(3);
    expect(c().project.clips.first.speed, 2);
    expect(c().project.duration, ms(8000));
    expect(find.textContaining('Este vídeo fica com 2,0 s.'), findsOneWidget);
    await draw('c2-velocidade');
    await tester.drag(find.byType(Slider), const Offset(-60, 0));
    await settle(3);
    expect(c().project.clips.first.speed, lessThan(2));
    await tester.tap(find.byTooltip('Desfazer'));
    await settle(2);
    expect(c().project.clips.first.speed, 2);
    await tester.tap(find.byTooltip('Desfazer'));
    await settle(2);
    expect(c().project.clips.first.speed, 1);
    await tester.tap(find.text('Pronto'));
    await settle(2);

    // Segurar e levar o segundo para antes do primeiro.
    c().select(null);
    c().player.seek(ms(4100));
    await settle(2);
    final firstId = c().project.clips.first.id;
    final hold = await tester.startGesture(timeline(200, 28 + 27));
    await tester.pump(const Duration(milliseconds: 700));
    for (var i = 0; i < 20; i++) {
      await hold.moveBy(const Offset(-10, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await draw('d-trocando-de-lugar');
    await hold.up();
    await settle(8);
    expect(c().project.clips[1].id, firstId);
    await tester.tap(find.byTooltip('Desfazer'));
    c().select(null);
    c().player.seek(Duration.zero);
    await settle(3);

    // Narração: entra escolhida, com as pausas em vermelho, e um toque corta.
    picker.next = [voice];
    await tester.tap(find.text('Música ou voz'));
    await settle(12);
    await tester.tap(find.text('Narração pronta'));
    await until(() => c().project.sounds.length == 1 && c().job == null);
    await until(() => c().toCut(c().project.sounds.first).isNotEmpty);
    c().player.seek(ms(1500));
    await draw('e-narracao-tocada');
    await tester.tap(find.text('Cortar narração'));
    await until(() => c().project.sounds.first.keep.length == 2);
    await settle();
    expect(find.text('Pausas cortadas.'), findsOneWidget);
    await draw('f-narracao-cortada');
    // Mudar o ritmo refaz o corte.
    final normal = c().project.sounds.first.duration;
    await tester.tap(find.text('Suave'));
    await settle(3);
    expect(c().project.sounds.first.duration, greaterThan(normal));
    await tester.tap(find.text('Normal'));
    await settle(3);
    await tester.tap(find.text('Pronto'));
    await settle(3);

    // A legenda sai da narração, não dos vídeos.
    c().select(null);
    await settle(2);
    await tester.tap(find.text('Legenda'));
    await settle(3);
    expect(find.text('O texto sai do que é falado na narração.'), findsOneWidget);
    ears.bar = () => c().search?.progress;
    await tester.tap(find.text('Criar legenda'));
    await until(() => c().project.captions && c().search == null);
    expect(ears.written, 1);
    expect(ears.bars, [.1, null]);
    await settle();
    await tester.tap(find.text('Karaokê'));
    await settle(2);
    await draw('g-legenda');
    await tester.tap(find.text('Pronto'));
    await settle(3);

    // Tocar na legenda amarela corrige o texto.
    c().player.seek(ms(700));
    await settle(2);
    await tester.tapAt(timeline(182, 28 + 54 + 8 + 13));
    await settle(12);
    expect(find.text('Corrigir legenda'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'O grande espirro');
    await tester.tap(find.text('Salvar'));
    await settle(12);
    expect(c().project.placedCues.first.cue.text, 'O grande espirro');

    // Uma imagem por cima, arrastada na prévia.
    c().player.seek(ms(4500));
    c().select(null);
    // A galeria fecha sem escolha, e o aviso leva aos arquivos.
    picker.next = const [];
    picker.inFiles = [overlay];
    await tester.tap(find.text('Camada'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Abrir arquivos'));
    await until(() => c().project.layers.length == 1 && c().job == null);
    expect(c().project.layers.single.start, ms(4500));
    await settle(4);
    await tester.timedDrag(find.byType(StudioStage), const Offset(0, -60), const Duration(milliseconds: 300));
    await settle(3);
    expect(c().project.layers.single.y, lessThan(0.45));

    // Música embaixo da fala, mais baixa e até o fim do vídeo.
    c().player.seek(Duration.zero);
    c().select(null);
    await settle(80);
    picker.next = [music];
    await tester.tap(find.text('Música ou voz'));
    await settle(12);
    await tester.tap(find.text('Música'));
    await until(() => c().project.sounds.length == 2 && c().job == null);
    expect(c().project.sounds.last.volume, lessThan(0.5));
    expect(c().project.sounds.last.end, c().project.duration);

    // Dois efeitos: escuta, põe na hora do risco branco, e o mesmo som de novo.
    c().player.seek(ms(3000));
    c().select(null);
    await settle(2);
    await tester.tap(find.text('Efeitos sonoros'));
    await until(() => find.byTooltip('Escutar Rápido').evaluate().isNotEmpty && find.textContaining('Baixando').evaluate().isEmpty);
    await draw('h1-efeitos');
    await tester.tap(find.byTooltip('Escutar Rápido'));
    await settle(4);
    await tester.tap(find.text('Soco'));
    await settle(3);
    expect(find.text('Curto e leve'), findsNothing);
    final punch = soundEffects.firstWhere((effect) => effect.category == 'Soco');
    await tester.tap(find.text('Pôr aqui').first);
    await until(() => c().project.sounds.length == 3 && c().job == null);
    final effect = c().project.sounds.last;
    expect((effect.effect, effect.voice, effect.start, effect.volume), (true, false, ms(3000), 1));
    expect(c().project.mediaOf(effect).name, 'Soco: ${punch.name}');
    expect(c().selected?.id, effect.id);
    await draw('h2-efeito-colocado');
    c().player.seek(c().project.duration);
    await settle(2);
    await tester.tap(find.text('Outro efeito'));
    await settle(3);
    // Volta no mesmo tipo.
    expect(find.text(punch.name), findsOneWidget);
    await tester.tap(find.text('Pôr aqui').first);
    await until(() => c().project.sounds.length == 4 && c().job == null);
    expect(c().project.sounds.last.media, effect.media);
    expect(c().project.sounds.last.end, c().project.duration);
    await tester.tap(find.byTooltip('Desfazer'));
    await settle(2);
    expect(c().project.sounds.length, 3);
    c().player.seek(ms(4800));
    c().select(null);
    await draw('h-tudo-junto');
    c().select(c().project.layers.single.id);
    await settle(2);
    await draw('i-camada-tocada');
    await tester.tap(find.text('Tamanho e lugar'));
    await settle(3);
    await draw('j-tamanho');
    await tester.tap(find.text('Pronto'));
    c().select(null);
    await settle(2);
    await tester.drag(find.text('Música ou voz'), const Offset(-320, 0));
    await settle(3);
    await tester.tap(find.text('Formato'));
    await settle(3);
    await draw('k-formato');
    await tester.tap(find.text('Pronto'));
    await settle(2);

    // Zoom e giro no vídeo todo, e outro só na hora do risco branco.
    await tester.drag(find.text('Formato'), const Offset(-200, 0));
    await settle(3);
    await draw('k2-fim-da-barra');
    await tester.tap(find.text('Zoom e giro'));
    await settle(3);
    await tester.tap(find.text('Pôr no vídeo todo'));
    await settle(3);
    final kinds = [for (final clip in c().project.clips) for (final move in clip.moves) move.kind];
    expect(kinds.length, greaterThan(2));
    for (var i = 1; i < kinds.length; i++) {
      expect(kinds[i], isNot(kinds[i - 1]));
    }
    c().player.seek(ms(1000));
    await settle(2);
    await draw('l-zoom-e-giro');
    await tester.ensureVisible(find.text('Volta inteira'));
    await settle(2);
    await tester.tap(find.text('Volta inteira'));
    await settle(2);
    expect(c().moveHere!.move.kind, MoveKind.spin);
    await tester.tap(find.text('Pronto'));
    await settle(2);
    await draw('m-movimentos-na-linha');

    // Uma transição diferente em cada troca, e uma escolhida.
    await tester.tap(find.text('Transição'));
    await settle(3);
    await tester.tap(find.text('Pôr em todas as trocas'));
    await settle(2);
    expect([for (final clip in c().project.clips) clip.join], [JoinKind.zoom, JoinKind.slide, null]);
    expect(find.text('Do 1º para o 2º'), findsOneWidget);
    await tester.ensureVisible(find.text('Clarão'));
    await settle(2);
    await tester.tap(find.text('Clarão'));
    await settle(3);
    expect(c().project.clips.first.join, JoinKind.flash);
    unawaited(c().player.pause());
    await settle(2);
    await draw('n-transicao');
    await tester.tap(find.text('Pronto'));
    await settle(2);

    // O keyframe só aparece com um vídeo tocado, e dois dedos mudam o ponto.
    expect(find.text('Keyframe'), findsNothing);
    c().player.seek(ms(4050));
    c().select(c().project.clips[1].id);
    await settle(2);
    final held = c().selected!.id;
    MainClip clip() => c().project.find(held)! as MainClip;
    await tester.tap(find.text('Keyframe'));
    await settle(2);
    expect(clip().points.length, 1);
    expect(find.text('Ponto marcado. Agora mude o tamanho com dois dedos.'), findsOneWidget);
    c().player.seek(ms(4400));
    await settle(80);
    final middle = tester.getCenter(find.byType(StudioStage));
    final one = await tester.startGesture(middle - const Offset(30, 0), pointer: 7);
    final two = await tester.startGesture(middle + const Offset(30, 0), pointer: 8);
    for (var i = 0; i < 10; i++) {
      await one.moveBy(const Offset(-5, 0));
      await two.moveBy(const Offset(5, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await one.up();
    await two.up();
    await settle(2);
    expect(clip().points.length, 2);
    expect(clip().points.last.pose.zoom, greaterThan(1.5));
    expect(clip().points.first.pose.zoom, closeTo(1, .3));
    await draw('o-keyframe');
    await tester.tap(find.bySemanticsLabel('Tirar keyframe'));
    await settle(2);
    expect(clip().points.length, 1);
    await tester.tap(find.byTooltip('Desfazer'));
    await settle(2);
    expect(clip().points.length, 2);
    c().select(null);
    await settle(80);

    // Fica guardado, e sai um vídeo do tamanho certo.
    await settle(12);
    final saved = await tester.runAsync(files.load);
    expect(saved!.layers.length, 1);
    expect([for (final sound in saved.sounds) sound.effect], [false, false, true]);
    await tester.tap(find.text('Salvar vídeo'));
    await until(() => find.text('Vídeo pronto').evaluate().isNotEmpty, times: 3000);
    expect(find.text('Salvo na Galeria do celular'), findsOneWidget);
    expect(File('${galleryFolder.path}/O espirro.mp4').existsSync(), isTrue);
    final done = File('${files.folder.path}/pronto/O espirro.mp4');
    expect(done.existsSync(), isTrue);
    final info = await tester.runAsync(() => HostMediaTools().probe(done.path));
    expect(double.parse('${(info!['format'] as Map)['duration']}'), closeTo(10, 0.1));
    // O soco sai no vídeo, na hora em que foi posto.
    final heard = (await tester.runAsync(() => Process.run('ffmpeg', ['-v', 'error', '-i', done.path, '-ac', '1', '-ar', '16000',
      '-f', 's16le', '-'], stdoutEncoding: null)))!.stdout as List<int>;
    final wave = Int16List.sublistView(Uint8List.fromList(heard));
    int loudest(int from, int to) => wave.sublist(from * 16, to * 16).fold(0, (top, value) => max(top, value.abs()));
    expect(loudest(3000, 3300), greaterThan(loudest(2700, 2950) * 1.3));

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
