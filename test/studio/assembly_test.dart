import 'dart:convert';
import 'dart:io';

import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/gemini.dart' show Focus, GeminiProblem;
import 'package:editor_automatico/services/narration_service.dart';
import 'package:editor_automatico/services/retakes.dart';
import 'package:editor_automatico/services/speech_engine.dart';
import 'package:editor_automatico/services/transcription_models.dart';
import 'package:editor_automatico/studio/assembly.dart';
import 'package:editor_automatico/studio/assembly_sheets.dart';
import 'package:editor_automatico/studio/effect_list.dart';
import 'package:editor_automatico/studio/effect_pack.dart';
import 'package:editor_automatico/studio/motion.dart';
import 'package:editor_automatico/studio/studio_controller.dart';
import 'package:editor_automatico/studio/studio_ears.dart';
import 'package:editor_automatico/studio/studio_eyes.dart';
import 'package:editor_automatico/studio/studio_files.dart';
import 'package:editor_automatico/studio/studio_project.dart';
import 'package:editor_automatico/studio/studio_render.dart';
import 'package:editor_automatico/studio/style_plan.dart';
import 'package:editor_automatico/pages/settings_page.dart';
import 'package:editor_automatico/widgets/gemini_consent.dart';
import 'package:flutter/material.dart' hide Focus;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'host_tools.dart';

Duration ms(int value) => Duration(milliseconds: value);
TimeRange range(int start, int end) => TimeRange(ms(start), ms(end));

class _NoPlayer extends VideoPlayerPlatform {
  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async => throw PlatformException(code: 'sem player');
}

RecognizedCue _cue(int start, int end, String text) {
  final words = text.split(' ');
  final each = (end - start) ~/ words.length;
  return RecognizedCue(start: ms(start), end: ms(end), text: text, confidence: 1, words: [
    for (final (i, word) in words.indexed) CaptionWord(start: ms(start + each * i), end: ms(start + each * (i + 1)), text: word)]);
}

class _Ears implements StudioEars {
  @override
  String? notice;
  bool silent = false;
  final asked = <bool>[];

  @override
  void cancel() {}

  @override
  Future<Narration> findSpeech(StudioMedia media, CutPace pace, StageCallback onStage, ProgressCallback onProgress) async {
    final speech = silent ? <TimeRange>[] : [range(500, 2500), range(3500, 5500), range(6500, 7500)];
    return Narration(speech: speech, pace: pace,
      timeline: EditTimeline.fromSpeech(sourceDuration: media.duration, speechRanges: speech, pace: pace));
  }

  @override
  Future<Recognition> write(StudioMedia media, Narration heard, TranscriptionModel model, StageCallback onStage,
    ProgressCallback onProgress, {required bool repeatsOnly}) async {
    asked.add(repeatsOnly);
    return Recognition(modelPath: '', measuredWords: true, draft: repeatsOnly, retakes: [
      Retake(range: range(500, 3500), cues: [_said(500, 2500, 'o gato caiu')], again: 'de novo', sure: true, removed: true),
    ], cues: [_cue(500, 2500, 'o gato caiu'), _cue(3500, 5500, 'o gato caiu'), _cue(6500, 7500, 'e a Joana riu')]);
  }
}

class _Eyes implements StudioEyes {
  @override
  Future<bool> open = Future.value(true);
  Object? fails;
  final photos = <Uint8List>[];
  final watched = <({int bytes, double fps, String? style})>[];

  @override
  Future<List<Focus?>> look(List<Uint8List> photos) async {
    this.photos.addAll(photos);
    if (fails case final problem?) throw problem;
    return [for (var i = 0; i < photos.length; i++) i.isEven ? (x: 0.25, y: 0.75) : null];
  }

  @override
  Future<List<PlannedSound>> directSounds(File video, {required StudioProject project, required double fps, String? style}) async {
    watched.add((bytes: await video.length(), fps: fps, style: style));
    if (fails case final problem?) throw problem;
    SoundEffect byId(String id) => soundEffects.firstWhere((e) => e.id == id);
    return [
      (effect: byId('whoosh-rapido'), start: ms(200), length: ms(520), volume: 0.30),
      (effect: byId('soco-forte'), start: ms(300), length: ms(630), volume: 0.80),
      (effect: byId('impacto-boom'), start: ms(300), length: ms(900), volume: 0.42),
      (effect: byId('queda-corpo-no-chao'), start: ms(650), length: ms(590), volume: 0.65),
    ];
  }

  @override
  void cancel() {}
}

/// Responde o plano de mentira e guarda o que recebeu.
class _Stylist implements StudioStylist {
  @override
  Future<String?> style = Future.value(null);
  Future<StylePlan> Function(StyleScript script)? answer;
  final read = <String>[];

  @override
  Future<StylePlan> plan(String style, StyleScript script) {
    read.add(StylePlan.promptFor(style, script.text));
    return answer!(script);
  }

  @override
  void cancel() {}
}

StudioMedia _video(String id, int length, {double aspect = 9 / 16}) => StudioMedia(id: id, kind: MediaKind.video,
  file: '$id.mp4', name: id, duration: ms(length), width: (1000 * aspect).round(), height: 1000, hasSound: true);

SubtitleCueData _said(int start, int end, String text) {
  final cue = _cue(start, end, text);
  return SubtitleCueData(start: cue.start, end: cue.end, text: cue.text, words: cue.words);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('vem como no desenho e mantém junto o que só funciona junto', () {
      const usual = AssemblyStep.usual;
      expect(usual, isNot(contains(AssemblyStep.retakes)));
      expect(usual, hasLength(7));
      final none = AssemblyStep.toggle(usual, AssemblyStep.pauses);
      expect(none, isNot(contains(AssemblyStep.pauses)));
      final both = AssemblyStep.toggle(none, AssemblyStep.retakes);
      expect(both, containsAll([AssemblyStep.pauses, AssemblyStep.retakes]));
      expect(AssemblyStep.toggle(both, AssemblyStep.pauses), isNot(contains(AssemblyStep.retakes)));
      // Desligar zoom mantém o olhar ativo se os efeitos ainda estiverem ligados.
      final noMoves = AssemblyStep.toggle(usual, AssemblyStep.moves);
      expect(noMoves, contains(AssemblyStep.eyes));
      // Desligar os dois desliga o olhar; religar o olhar acende ambos.
      final blind = AssemblyStep.toggle(noMoves, AssemblyStep.effects);
      expect(blind, isNot(contains(AssemblyStep.eyes)));
      expect(AssemblyStep.toggle(blind, AssemblyStep.eyes), containsAll([AssemblyStep.moves, AssemblyStep.effects]));
  });

  test('o lugar visto na foto vira o lugar na tela', () {
    // Um vídeo deitado numa tela em pé: com tarjas, o assunto fica perto do meio.
    Offset at(bool fill) => onScreen((x: 0.0, y: 1.0), media: 16 / 9, screen: 9 / 16, fill: fill);
    expect(at(false).dx, 0);
    expect(at(false).dy, closeTo(0.5 + 0.5 * (81 / 256), 1e-9));
    // Enchendo a tela, a beirada fica de fora e o zoom vai até onde dá.
    expect(at(true), const Offset(0, 1));
    expect(onScreen((x: 0.4, y: 0.5), media: 16 / 9, screen: 9 / 16, fill: true).dx, closeTo(0.5 - 0.1 * 256 / 81, 1e-9));
    expect(onScreen((x: 0.3, y: 0.6), media: 0.5625, screen: 0.5625, fill: false), const Offset(0.3, 0.6));
  });

  group('os efeitos da montagem', () {
    final media = {'a': _video('a', 20000), 'b': _video('b', 20000)};
    StudioProject project(List<SubtitleCueData> cues, {JoinKind? join, List<ClipMove> moves = const []}) => StudioProject(
      media: media, captions: true,
      clips: [
        MainClip(id: '1', media: 'a', keep: [range(0, 20000)], moves: moves).withJoin(join),
        MainClip(id: '2', media: 'b', keep: [range(0, 20000)]),
      ],
      heard: {'a': Narration(speech: [range(0, 20000)], pace: CutPace.values.first,
        timeline: EditTimeline.fromSpeech(sourceDuration: ms(20000), speechRanges: [range(0, 20000)]), cues: cues)});
    Duration peak(PlannedSound sound) {
      final wave = sound.effect.wave;
      final top = [for (var i = 0; i < wave.length; i++) wave.codeUnitAt(i)].reduce((a, b) => a > b ? a : b);
      return sound.start + ms(sound.effect.milliseconds) * (wave.indexOf(String.fromCharCode(top)) / wave.length);
    }

    test('o sopro chega ao auge bem na troca', () {
      final sounds = planSounds(project(const [], join: JoinKind.zoom));
      expect(sounds.single.effect.id, startsWith('whoosh-'));
      expect(peak(sounds.single), ms(20000));
    });

    test('palavras com som ganham o som, sem repetir nem amontoar', () {
      final sounds = planSounds(project([
        _said(1000, 2000, 'ele caiu'), _said(2100, 3000, 'caiu feio'), _said(12000, 13000, 'Caíram todos,'),
        _said(15000, 16000, 'explosão enorme'), _said(17000, 18000, 'nada demais'),
      ]));
      expect([for (final sound in sounds) sound.effect.category], ['Queda', 'Queda', 'Impacto']);
      expect(sounds.map((sound) => sound.effect.id).toSet(), hasLength(3));
      expect([for (final sound in sounds) sound.start], [ms(1500), ms(12000), ms(15000)]);
      expect(sounds.every((sound) => sound.length <= ms(2400)), isTrue);
    });

    test('sem troca, sem fala e com zoom manso não entra nada', () {
      expect(planSounds(project(const [], moves: [ClipMove(kind: MoveKind.zoomIn, span: range(0, 3000))])), isEmpty);
      final sudden = planSounds(project(const [], moves: [ClipMove(kind: MoveKind.punch, span: range(3000, 5000))]));
      expect((peak(sudden.single) - ms(3100)).abs(), lessThan(ms(1)));
    });

    test('todo efeito escolhido existe no pacote', () {
      final ids = {for (final effect in soundEffects) effect.id};
      final used = RegExp("'([a-z]+-[a-z-]*[a-z])'").allMatches(File('lib/studio/assembly.dart').readAsStringSync())
          .map((match) => match[1]!).toSet();
      expect(used, hasLength(greaterThan(50)));
      expect(used.difference(ids), isEmpty);
    });
  });

  group('montar tudo', () {
    late Directory folder;
    late _Ears ears;
    late _Eyes eyes;
    late _Stylist stylist;
    late StudioController c;
    late EffectPack effects;

    setUp(() async {
      folder = Directory.systemTemp.createTempSync();
      SharedPreferences.setMockInitialValues({'transcription_model': 'leve'});
      VideoPlayerPlatform.instance = _NoPlayer();
      Directory('${folder.path}/efeitos').createSync();
      File('efeitos/$effectPackFile').copySync('${folder.path}/efeitos/$effectPackFile');
      effects = EffectPack(directory: Directory('${folder.path}/efeitos'));
      (ears, eyes, stylist) = (_Ears(), _Eyes(), _Stylist());
      c = StudioController(StudioFiles(Directory('${folder.path}/p'), HostMediaTools()), const TestVSync(), ears: ears, eyes: eyes, stylist: stylist);
      await c.load();
      final picked = <({String path, String name})>[];
      for (final (name, source, seconds) in [('um', 'testsrc2', 8), ('dois', 'smptebars', 5)]) {
        final path = '${folder.path}/$name.mp4';
        final made = Process.runSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', '$source=s=180x320:r=30:d=$seconds',
          '-f', 'lavfi', '-i', 'sine=300:d=$seconds', '-g', '15', '-shortest', '-pix_fmt', 'yuv420p', path]);
        expect(made.exitCode, 0, reason: '${made.stderr}');
        picked.add((path: path, name: name));
      }
      expect(await c.addClips(picked), isNull);
    });
    tearDown(() async {
      c.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      try {
        folder.deleteSync(recursive: true);
      } on FileSystemException {
        // O som da prévia ainda estava sendo guardado.
      }
    });
    final skip = !HostMediaTools.available;

    test('faz tudo o que foi marcado, e um toque em desfazer volta', skip: skip, () async {
      String now() => jsonEncode([c.project.clips, c.project.sounds, c.project.captions]);
      final before = now();
      expect(await c.assemble({...AssemblyStep.values}, effects), 'Montei o vídeo. Confira e mude o que quiser.');
      final project = c.project;
      expect((c.job, c.search), (null, null));
      expect(ears.asked, everyElement(isFalse));
      // A primeira das duas frases iguais saiu, com as pausas.
      expect(project.clips.first.keep.first.start, greaterThan(ms(2500)));
      expect(project.duration, lessThan(ms(9000)));
      expect(project.captions, isTrue);
      final moves = [for (final clip in project.clips) ...clip.moves];
      expect(moves.length, greaterThanOrEqualTo(2));
      for (var i = 1; i < moves.length; i++) {
        expect(moves[i].kind, isNot(moves[i - 1].kind));
      }
      expect(project.clips.first.join, isNotNull);
      // Uma foto por movimento, e o zoom foi para onde o Gemini apontou.
      expect(eyes.photos, hasLength(moves.where((move) => move.kind != MoveKind.slide).length));
      expect(eyes.photos.every((photo) => photo[0] == 0xFF && photo[1] == 0xD8), isTrue);
      expect(moves.where((move) => move.focus != const Offset(0.5, 0.5)), isNotEmpty);
      // O Gemini assistiu ao vídeo já cortado a 12 qps e colocou efeitos em camadas com volumes próprios.
      expect(eyes.watched, hasLength(1));
      expect(eyes.watched.single.bytes, greaterThan(1000));
      expect(eyes.watched.single.fps, 12);
      // O vídeo temporário de análise é apagado depois de usado.
      expect(c.files.folder.listSync().where((e) => e.path.contains('olhada_')), isEmpty);
      final sounds = project.sounds;
      expect(sounds, hasLength(4));
      expect(sounds.every((sound) => sound.effect && !sound.voice && sound.id.startsWith(assemblyMark)), isTrue);
      expect(sounds.map((s) => s.volume).toSet(), {0.30, 0.80, 0.42, 0.65});

      c.undo();
      expect(now(), before);
      c.redo();

      // Montar de novo troca os efeitos, sem empilhar, e o vídeo sai.
      expect(await c.assemble({...AssemblyStep.values}, effects), startsWith('Montei'));
      expect(c.project.sounds.map((sound) => sound.id).toSet(), hasLength(c.project.sounds.length));
      expect(c.project.sounds.length, lessThanOrEqualTo(sounds.length + 1));
      final video = await StudioRender(c.project, c.files).render(File('${folder.path}/fim.mp4'),
        onProgress: (_) {}, fonts: () async => Directory('assets/fontes'));
      expect(HostMediaTools.colors(video.path).length, closeTo(c.project.duration.inMilliseconds / 1000 * 30, 3));
    });

    test('efeitos com olhar e estilo funcionam mesmo sem zoom e recebem o vídeo cortado', skip: skip, () async {
      stylist.style = Future.value('Ação pesada com vários impactos em camada.');
      final said = await c.assemble({AssemblyStep.style, AssemblyStep.effects, AssemblyStep.eyes}, effects);
      expect(said, contains('Segui o seu estilo.'));
      expect(eyes.watched, hasLength(1));
      expect(eyes.watched.single.style, 'Ação pesada com vários impactos em camada.');
      expect(stylist.read, isEmpty, reason: 'sem cortes/zoom/transição não precisa chamar stylist.plan');
      expect(c.project.sounds, hasLength(4));
    });

    test('só faz o que ficou marcado', skip: skip, () async {
      expect(await c.assemble({AssemblyStep.joins}, effects), startsWith('Montei'));
      expect(ears.asked, isEmpty);
      expect(c.project.clips.first.join, isNotNull);
      expect(c.project.clips.first.keep, [TimeRange(Duration.zero, c.project.media[c.project.clips.first.media]!.duration)]);
      expect(c.project.captions, isFalse);
      expect(c.project.sounds, isEmpty);
      expect(c.project.clips.first.moves, isEmpty);
      expect(await c.assemble({}, effects), contains('Marque'));
    });

    test('sem marcar as repetidas, elas ficam', skip: skip, () async {
      expect(await c.assemble({AssemblyStep.pauses, AssemblyStep.captions}, effects), startsWith('Montei'));
      expect(c.project.clips.first.keep.first.start, lessThan(ms(600)));
      expect(c.project.captions, isTrue);
    });

    test('sem fala e com o Gemini fora do ar, o resto sai e ela fica sabendo', skip: skip, () async {
      ears.silent = true;
      eyes.fails = const GeminiProblem('O Gemini não respondeu.');
      final said = await c.assemble({...AssemblyStep.values}, effects);
      expect(said, startsWith('Montei'));
      expect(said, contains('Não achei fala'));
      expect(said, contains('O Gemini não respondeu. O zoom ficou no meio.'));
      expect(said, contains('O Gemini não respondeu. Os efeitos ficaram no jeito simples.'));
      expect(c.project.clips.first.moves, isNotEmpty);
      expect(c.project.captions, isFalse);
    });

    String said() => [for (final placed in c.project.placedCues) placed.cue.text].join(' ');

    test('o estilo da pessoa manda nos cortes, e um toque desfaz tudo', skip: skip, () async {
      const steps = {AssemblyStep.style, AssemblyStep.pauses, AssemblyStep.captions, AssemblyStep.moves, AssemblyStep.joins};
      String now() => jsonEncode([c.project.clips, c.project.captions]);
      final before = now();
      stylist.style = Future.value('Rápido, sem enrolação.');
      stylist.answer = (script) async => StylePlan.fromJson({'ritmo': 'rapido', 'tirar': [{'de': 4, 'ate': 6}], 'pausas': [],
        'imagem': 'agitado', 'movimentos': ['punch', 'zoomOut'], 'destaques': [{'palavra': 8, 'movimento': 'punch'}],
        'transicoes': ['flash']}, script.words.length);
      expect(await c.assemble(steps, effects), 'Montei o vídeo. Confira e mude o que quiser. Segui o seu estilo e tirei 1 trecho da fala.');
      expect(stylist.read.single, allOf(contains('Rápido, sem enrolação.'), contains('4:o 5:gato 6:caiu')));
      expect(ears.asked, everyElement(isFalse));
      final fast = c.project;
      expect(fast.clips.first.keep.every((kept) => kept.end <= ms(3400) || kept.start >= ms(5000)), isTrue);
      expect({for (final move in fast.clips.first.moves) move.kind}, everyElement(isIn([MoveKind.punch, MoveKind.zoomOut])));
      expect(fast.clips.first.join, JoinKind.flash);
      c.undo();
      expect(now(), before);
      expect(c.project.heard.values.expand((heard) => heard.retakes!).where((retake) => retake.style), isEmpty);

      // Outro estilo, outro vídeo.
      stylist.style = Future.value('Calmo, com pausas longas, câmera parada.');
      stylist.answer = (script) async => StylePlan.fromJson({'ritmo': 'semCortes', 'tirar': [], 'pausas': [], 'imagem': 'parado',
        'movimentos': [], 'destaques': [], 'transicoes': []}, script.words.length);
      expect(await c.assemble(steps, effects), contains('Segui o seu estilo.'));
      expect(c.project.duration, greaterThan(fast.duration * 1.5));
      expect([for (final clip in c.project.clips) ...clip.moves], isEmpty);
      expect(c.project.clips.first.join, isNull);
    });

    test('montar de novo com outro estilo traz de volta o começo que tinha saído', skip: skip, () async {
      const steps = {AssemblyStep.style, AssemblyStep.pauses, AssemblyStep.captions};
      stylist.style = Future.value('x');
      Map<String, Object?> plan(List<Object?> gone) => {'ritmo': 'normal', 'tirar': gone, 'pausas': [], 'imagem': 'normal',
        'movimentos': [], 'destaques': [], 'transicoes': []};
      stylist.answer = (script) async => StylePlan.fromJson(plan([{'de': 1, 'ate': 3}]), script.words.length);
      await c.assemble(steps, effects);
      final short = said();
      expect(c.project.clips.first.keep.first.start, greaterThan(ms(2500)));
      stylist.answer = (script) async => StylePlan.fromJson(plan([]), script.words.length);
      await c.assemble(steps, effects);
      expect(c.project.clips.first.keep.first.start, lessThan(ms(600)));
      expect(said().length, greaterThan(short.length));
    });

    test('sem o Gemini, monta do jeito de sempre e avisa', skip: skip, () async {
      const steps = {AssemblyStep.pauses, AssemblyStep.captions, AssemblyStep.moves, AssemblyStep.joins};
      await c.assemble(steps, effects);
      String now() => jsonEncode([for (final clip in c.project.clips) [clip.keep.length, clip.duration.inMilliseconds,
        for (final move in clip.moves) move.kind.name, clip.join?.name]]);
      final usual = now();
      c.undo();
      // Marcado, mas sem texto ou sem chave: igual a hoje, sem recado.
      expect(await c.assemble({...steps, AssemblyStep.style}, effects), 'Montei o vídeo. Confira e mude o que quiser.');
      expect(now(), usual);
      expect(stylist.read, isEmpty);
      c.undo();
      stylist.style = Future.value('x');
      stylist.answer = (_) async => throw const GeminiProblem('O Gemini não respondeu.');
      expect(await c.assemble({...steps, AssemblyStep.style}, effects), contains('O Gemini não respondeu. Montei do jeito de sempre.'));
      expect(now(), usual);
      c.undo();
      // Um plano que tiraria tudo não esvazia o vídeo.
      stylist.answer = (script) async => StylePlan(gone: {for (var i = 1; i <= script.words.length; i++) i});
      expect(await c.assemble({...steps, AssemblyStep.style}, effects), contains('nada da fala ficaria'));
      expect(said(), isNotEmpty);
    });

    test('cancelar não mexe no vídeo', skip: skip, () async {
      final before = jsonEncode(c.project.clips);
      eyes.open = Future.delayed(ms(300), () => true);
      final done = c.assemble({AssemblyStep.moves, AssemblyStep.eyes}, effects);
      for (var i = 0; i < 100 && c.job == null; i++) {
        await Future<void>.delayed(ms(10));
      }
      c.cancelJob();
      expect(await done, 'Cancelado.');
      expect(jsonEncode(c.project.clips), before);
      expect((c.job, c.search), (null, null));
    });
  });

  group('as telas', () {
    late Directory folder;
    setUp(() {
      folder = Directory.systemTemp.createTempSync();
      SharedPreferences.setMockInitialValues({});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), (call) async => '${folder.path}/files');
    });
    tearDown(() => folder.deleteSync(recursive: true));

    Future<void> settle(WidgetTester tester, {bool Function()? until}) async {
      final limit = until == null ? 12 : 120;
      for (var i = 0; i < limit; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
        await tester.pump(const Duration(milliseconds: 60));
        if (until != null && i >= 2 && until()) break;
      }
    }
    void saveKey({bool? sound, bool? pictures, bool? style}) {
      Directory('${folder.path}/no_backup').createSync(recursive: true);
      File('${folder.path}/no_backup/gemini.json')
          .writeAsStringSync(jsonEncode({'key': 'chave-de-mentira', 'sound': sound, 'pictures': pictures, 'style': style}));
    }
    Future<Object? Function()> open(WidgetTester tester, Future<Object?> Function(BuildContext) show) async {
      Object? result = 'aberta';
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) => TextButton(
        onPressed: () async => result = await show(context), child: const Text('abrir'))))));
      await tester.tap(find.text('abrir'));
      await settle(tester);
      return () => result;
    }

    testWidgets('a lista guarda o que ela escolheu, e o Gemini pede a chave', (tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      Future<Object?> show(BuildContext context) => showModalBottomSheet<Set<AssemblyStep>>(context: context,
        isScrollControlled: true, builder: (_) => const AssemblySheet());
      final list = find.descendant(of: find.byType(AssemblySheet), matching: find.byType(Scrollable));
      Future<void> down() => tester.drag(list, const Offset(0, -400)).then((_) => tester.pump());
      var result = await open(tester, show);
      expect(find.text('Toque para escrever como são os seus vídeos'), findsOneWidget);
      await tester.tap(find.text('Tirar frases repetidas'));
      await down();
      await tester.tap(find.text('Transições'));
      expect(find.text('Toque para pôr a sua chave do Gemini'), findsOneWidget);
      await tester.tap(find.text('Enxergar o vídeo'));
      await settle(tester);
      expect(find.text('Ajustes'), findsOneWidget);
      await tester.pageBack();
      await settle(tester);
      await tester.tap(find.text('Montar meu vídeo'));
      await settle(tester);
      const chosen = {AssemblyStep.pauses, AssemblyStep.retakes, AssemblyStep.captions, AssemblyStep.moves, AssemblyStep.effects};
      expect(result(), chosen);

      // Na próxima vez vem igual, e com a chave o Gemini entra.
      saveKey();
      result = await open(tester, show);
      await down();
      expect(find.text('O Gemini vê o vídeo para o zoom e os efeitos'), findsOneWidget);
      await tester.tap(find.text('Montar meu vídeo'));
      await settle(tester);
      expect((result()! as Set).difference(chosen), {AssemblyStep.eyes});
      expect((result()! as Set).contains(AssemblyStep.joins), isFalse);
    });

    testWidgets('a pessoa escreve o estilo dela e ele fica guardado', (tester) async {
      tester.view.physicalSize = const Size(1080, 4200);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      Future<Object?> page(BuildContext context) => Navigator.of(context).push(MaterialPageRoute<Object>(builder: (_) => const SettingsPage()));
      await open(tester, page);
      final field = find.ancestor(of: find.textContaining('Exemplo: meus vídeos'), matching: find.byType(TextField));
      expect(field, findsOneWidget);
      expect(find.textContaining('ponha a sua chave do Gemini aqui em cima'), findsOneWidget);
      await tester.enterText(field, 'Rápido e com suspense.');
      await settle(tester);
      expect(await tester.runAsync(VideoStyle.load), 'Rápido e com suspense.');
      await tester.pageBack();
      await settle(tester);
      saveKey();
      // Quem já tinha a lista guardada recebe o estilo marcado.
      await (await SharedPreferences.getInstance()).setStringList('assembly_steps', ['pauses']);
      await open(tester, page);
      expect(find.text('Rápido e com suspense.'), findsOneWidget);
      expect(find.text('Seguir o meu estilo'), findsOneWidget);
      await tester.pageBack();
      await settle(tester);
      Future<Object?> list(BuildContext context) => showModalBottomSheet<Set<AssemblyStep>>(context: context,
        isScrollControlled: true, builder: (_) => const AssemblySheet());
      var result = await open(tester, list);
      await tester.tap(find.text('Seguir o meu estilo'));
      await tester.tap(find.text('Montar meu vídeo'));
      await settle(tester);
      expect(result(), {AssemblyStep.pauses});
      result = await open(tester, list);
      await tester.tap(find.text('Seguir o meu estilo'));
      await tester.tap(find.text('Montar meu vídeo'));
      await settle(tester);
      expect(result(), {AssemblyStep.style, AssemblyStep.pauses});
    });

    testWidgets('avisa que o texto e a fala vão para o Google', (tester) async {
      saveKey(sound: true, pictures: true);
      final result = await open(tester, (context) => askGemini(context, GeminiUse.style));
      expect(find.textContaining('por escrito'), findsWidgets);
      await tester.tap(find.text('Montar do jeito de sempre'));
      await settle(tester, until: () => result() != 'aberta');
      expect(result(), isTrue);
      expect((jsonDecode(File('${folder.path}/no_backup/gemini.json').readAsStringSync()) as Map)['style'], isFalse);
      expect(await tester.runAsync(() => GeminiStylist().style), isNull);
    });

    testWidgets('avisa antes do primeiro envio, e só do que falta responder', (tester) async {
      Future<Object?> show(BuildContext context) => askGemini(context, GeminiUse.pictures);
      // Sem chave nada vai para fora, então não há o que perguntar.
      expect((await open(tester, show))(), isTrue);
      saveKey(sound: true);
      var result = await open(tester, show);
      expect(find.textContaining('vão para o Google'), findsOneWidget);
      expect(find.textContaining('Na chave grátis'), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await settle(tester, until: () => result() != 'aberta');
      expect(result(), isFalse);
      result = await open(tester, show);
      await tester.tap(find.text('Sem enxergar o vídeo'));
      await settle(tester, until: () => result() != 'aberta');
      expect(result(), isTrue);
      final saved = jsonDecode(File('${folder.path}/no_backup/gemini.json').readAsStringSync()) as Map;
      expect((saved['sound'], saved['pictures']), (true, false));
      expect((await open(tester, show))(), isTrue);
      expect(find.byType(AlertDialog), findsNothing);
    });
  });
}
