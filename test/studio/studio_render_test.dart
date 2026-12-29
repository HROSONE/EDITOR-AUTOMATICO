import 'dart:io';
import 'dart:math';
import 'dart:ui';

import 'package:editor_automatico/services/caption_look.dart';
import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/narration_service.dart';
import 'package:editor_automatico/studio/studio_files.dart';
import 'package:editor_automatico/studio/studio_project.dart';
import 'package:editor_automatico/studio/studio_render.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'host_tools.dart';

Duration ms(int value) => Duration(milliseconds: value);
TimeRange range(int start, int end) => TimeRange(ms(start), ms(end));

/// Um vídeo em que a cor conta o quadro: vermelho nos segundos pares, azul nos
/// ímpares, com um apito só nos ímpares.
Future<void> _video(String path, {String size = '320x568', String rate = '30', int seconds = 6}) async {
  final result = await Process.run('ffmpeg', ['-v', 'error', '-y',
    '-f', 'lavfi', '-i', 'color=red:s=$size:r=$rate:d=$seconds',
    '-f', 'lavfi', '-i', 'color=blue:s=$size:r=$rate:d=$seconds',
    '-f', 'lavfi', '-i', "aevalsrc='0.4*sin(2*PI*440*t)*gte(mod(t,2),1)':s=44100:d=$seconds",
    '-filter_complex', "[0][1]overlay=enable='gte(mod(t,2),1)'[v]", '-map', '[v]', '-map', '2',
    '-c:v', 'mpeg4', '-q:v', '2', '-g', '40', '-c:a', 'aac', path]);
  if (result.exitCode != 0) fail('${result.stderr}');
}

String name(List<int> color) => color[0] > 150 && color[2] < 110 ? 'r' : color[2] > 150 && color[0] < 110 ? 'b'
    : color[1] > 90 && color[0] < 110 && color[2] < 110 ? 'g' : color.every((v) => v < 40) ? 'k' : '?';

/// Junta os iguais: "r30 b15".
String runsOf(List<List<int>> frames) {
  final result = <String>[];
  var last = '', count = 0;
  for (final now in [...frames.map(name), '']) {
    if (now == last) {
      count++;
    } else {
      if (count > 0) result.add('$last$count');
      last = now;
      count = 1;
    }
  }
  return result.join(' ');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!HostMediaTools.available) {
    test('montagem', () {}, skip: 'sem FFmpeg neste computador');
    return;
  }
  late Directory folder;
  late StudioFiles files;
  setUp(() {
    folder = Directory.systemTemp.createTempSync('montagem');
    files = StudioFiles(folder, HostMediaTools());
  });
  tearDown(() => folder.deleteSync(recursive: true));

  Future<StudioMedia> bring({String size = '320x568', String rate = '30'}) async {
    await _video('${folder.path}/x.mp4', size: size, rate: rate);
    return files.bring('${folder.path}/x.mp4', 'x.mp4');
  }
  Future<StudioMedia> photo() async {
    final recorder = PictureRecorder();
    Canvas(recorder).drawRect(const Rect.fromLTWH(0, 0, 400, 400), Paint()..color = const Color(0xFF009600));
    final image = await recorder.endRecording().toImage(400, 400);
    final bytes = await image.toByteData(format: ImageByteFormat.png);
    final file = File('${folder.path}/f.png')..writeAsBytesSync(bytes!.buffer.asUint8List());
    return files.bring(file.path, 'f.png');
  }
  Future<File> render(StudioProject project) => StudioRender(project, files).render(
    File('${folder.path}/pronto/v.mp4'), onProgress: (_) {}, fonts: () async => Directory('assets/fontes'));

  for (final rate in ['30', '30000/1001', '25']) {
    test('cortes caem no quadro certo a $rate', () => TestWidgetsFlutterBinding.instance.runAsync(() async {
      final v = await bring(rate: rate);
      expect((v.width, v.height, v.hasSound), (320, 568, true));
      // 0,5 s de vermelho, 1 s de azul e 0,5 s de vermelho, tirando o que há no meio.
      final project = StudioProject(media: {v.id: v}, clips: [
        MainClip(id: 'a', media: v.id, keep: [range(500, 1000), range(1000, 1500), range(3500, 4500)])]);
      final frames = HostMediaTools.colors((await render(project)).path);
      final fps = StudioRender(project, files).rate.value;
      expect(frames.length, (2 * fps).round());
      final runs = [for (final part in runsOf(frames).split(' ')) (part[0], int.parse(part.substring(1)))];
      expect([for (final run in runs) run.$1].join(), 'rbr');
      expect(runs[0].$2, closeTo(fps / 2, 1));
      expect(runs[1].$2, closeTo(fps, 1.5));
    }));
  }

  test('vídeo, foto, narração mais longa, camada e som no lugar', () => TestWidgetsFlutterBinding.instance.runAsync(() async {
    final v = await bring(), f = await photo();
    final n = await bring(size: '64x64');
    final project = StudioProject(media: {v.id: v, f.id: f, n.id: n}, clips: [
      MainClip(id: 'a', media: v.id, keep: [range(1000, 2000)], volume: 0),
      MainClip(id: 'b', media: f.id, keep: [range(0, 1000)], fill: true),
      MainClip(id: 'c', media: v.id, keep: [range(2000, 3000)]),
    ], sounds: [SoundItem(id: 's', media: n.id, keep: [range(0, 4000)], start: ms(0), voice: true)],
    layers: [LayerItem(id: 'l', media: f.id, keep: [range(0, 1000)], start: ms(500), x: 0.25, y: 0.25, size: 0.3),
      LayerItem(id: 'm', media: v.id, keep: [range(1000, 2000)], start: ms(2500), x: 0.75, y: 0.25, size: 0.2)]);
    final file = await render(project);
    expect(runsOf(HostMediaTools.colors(file.path)), 'b30 g30 r30 k30');
    expect(runsOf(HostMediaTools.colors(file.path, x: 0.25, y: 0.25)), 'b15 g45 r30 k30');
    expect(runsOf(HostMediaTools.colors(file.path, x: 0.76, y: 0.25)), 'b30 g30 r15 b30 k15');
    // O apito da narração toca nos segundos ímpares.
    final sound = HostMediaTools.samples(file.path);
    int loud(int from, int to) => sound.sublist(from * 48, to * 48).map((v) => v.abs()).reduce(max);
    expect(loud(100, 900), lessThan(300));
    expect(loud(1100, 1900), greaterThan(8000));
    expect(loud(2100, 2900), lessThan(300));
    expect(loud(3100, 3900), greaterThan(8000));
    // Quem liga e desliga o som cai na mesma hora da imagem.
    expect(sound.indexWhere((v) => v.abs() > 4000) / 48, closeTo(1000, 25));
  }));

  test('muitos cortes não somem com quadros', () => TestWidgetsFlutterBinding.instance.runAsync(() async {
    final v = await bring();
    final project = StudioProject(media: {v.id: v}, clips: [MainClip(id: 'a', media: v.id,
      keep: [for (var i = 0; i < 55; i++) range(i * 100 + 7, i * 100 + 60)])]);
    final render_ = StudioRender(project, files);
    expect(render_.parts.length, 2);
    expect(HostMediaTools.colors((await render(project)).path).length, render_.totalFrames);
  }));

  test('a legenda aparece na hora dela, mesmo no segundo vídeo', () => TestWidgetsFlutterBinding.instance.runAsync(() async {
    for (final font in ['Poppins-Bold.ttf']) {
      final loader = FontLoader('Poppins')..addFont(rootBundle.load('assets/fontes/$font'));
      await loader.load();
    }
    final v = await bring();
    final cue = SubtitleCueData.fromWords([CaptionWord(start: ms(4200), end: ms(4800), text: 'MMMM')]);
    final project = StudioProject(media: {v.id: v}, clips: [
      MainClip(id: 'a', media: v.id, keep: [range(0, 1000)]),
      MainClip(id: 'b', media: v.id, keep: [range(4000, 5000)]),
    ], captions: true, look: const CaptionLook(place: CaptionPlace.middle, style: CaptionStyle.uma), heard: {v.id: Narration(
      speech: const [], pace: CutPace.normal, cues: [cue],
      timeline: EditTimeline(sourceDuration: ms(6000), keepRanges: [range(0, 6000)]))});
    final frames = HostMediaTools.colors((await render(project)).path, size: 0.3);
    final lit = [for (final (i, color) in frames.indexed) if (color[1] > 60) i];
    expect(lit.first, closeTo(36, 3));
    expect(lit.last, closeTo(54, 4));
  }));
}
