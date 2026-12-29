import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/narration_service.dart';
import 'package:editor_automatico/studio/keep_ranges.dart';
import 'package:editor_automatico/studio/motion.dart';
import 'package:editor_automatico/studio/studio_files.dart';
import 'package:editor_automatico/studio/studio_project.dart';
import 'package:editor_automatico/studio/studio_render.dart';
import 'package:flutter_test/flutter_test.dart';

import 'host_tools.dart';
import 'studio_render_test.dart' show ms, name, range, runsOf, video;

StudioMedia media(String id, int length) => StudioMedia(id: id, kind: MediaKind.video, file: id, name: id,
  duration: ms(length), width: 1080, height: 1920, rate: '30/1', hasSound: true);

SubtitleCueData cue(int from, int to, String text) =>
  SubtitleCueData.fromWords([CaptionWord(start: ms(from), end: ms(to), text: text)]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final a = MainClip(id: 'a', media: 'v', keep: [range(1000, 2000), range(3000, 4000)]);

  test('o pedaço encolhe ou estica, e o que vem depois acompanha', () {
    final project = StudioProject(media: {'v': media('v', 9000)}, clips: [a.withSpeed(2) as MainClip, a.copyWith(id: 'b')]);
    expect(project.clips.first.duration, ms(1000));
    expect(project.startOf(project.clips.last), ms(1000));
    expect(project.duration, ms(3000));
    expect(a.withSpeed(0.5).duration, ms(4000));
    // Ida e volta entre a linha do tempo e o arquivo, passando pelo corte.
    final fast = project.clips.first;
    expect(fast.sourceOf(ms(250)), ms(1500));
    expect(fast.sourceOf(ms(750)), ms(3500));
    expect(fast.placeOf(ms(3500)), ms(750));
  });

  test('dividir e puxar as bordas respeitam a velocidade', () {
    final fast = a.withSpeed(2);
    final (left, right) = fast.splitAt(ms(600))!;
    expect([left.last.end, right.first.start], [ms(3200), ms(3200)]);
    expect(keptDuration(fast.cutStart(ms(300))), ms(1400));
    expect(keptDuration(fast.cutEnd(ms(-500), ms(9000))), ms(3000));
  });

  test('a legenda acompanha', () {
    final heard = [cue(1200, 1800, 'um'), cue(3200, 3800, 'dois')];
    StudioProject at(double speed) => StudioProject(captions: true, media: {'v': media('v', 9000)},
      clips: [a.withSpeed(speed) as MainClip],
      heard: {'v': Narration(speech: const [], pace: CutPace.normal, cues: heard,
        timeline: EditTimeline.fromSpeech(sourceDuration: ms(9000), speechRanges: [range(1000, 2000), range(3000, 4000)]))});
    final normal = at(1).placedCues, fast = at(2).placedCues;
    expect([for (final cue in fast) cue.cue.text], ['um', 'dois']);
    for (var i = 0; i < normal.length; i++) {
      expect(fast[i].cue.start.inMicroseconds, closeTo(normal[i].cue.start.inMicroseconds / 2, 2));
      expect(fast[i].cue.end.inMicroseconds, closeTo(normal[i].cue.end.inMicroseconds / 2, 2));
    }
  });

  test('guarda, lê e abre projeto antigo', () {
    final project = StudioProject(media: {'v': media('v', 9000)}, clips: [a.withSpeed(1.5) as MainClip],
      layers: [LayerItem(id: 'l', media: 'v', keep: [range(0, 2000)], start: ms(100), speed: 0.5)]);
    final saved = StudioProject.fromJson(jsonDecode(jsonEncode(project.toJson())) as Map<String, dynamic>);
    expect([saved.clips.single.speed, saved.layers.single.speed], [1.5, 0.5]);
    final old = jsonDecode(jsonEncode(StudioProject(media: {'v': media('v', 9000)}, clips: [a]).toJson())) as Map<String, dynamic>;
    expect(jsonEncode(old).contains('speed'), isFalse);
    expect(StudioProject.fromJson(old).clips.single.speed, 1);
    expect([speedText(1), speedText(1.5), speedText(0.25), speedText(4)], ['1x', '1,5x', '0,25x', '4x']);
  });

  if (!HostMediaTools.available) return;
  late Directory folder;
  late StudioFiles files;
  setUp(() {
    folder = Directory.systemTemp.createTempSync('ritmo');
    files = StudioFiles(folder, HostMediaTools());
  });
  tearDown(() => folder.deleteSync(recursive: true));
  Future<StudioMedia> bring() async {
    await video('${folder.path}/x.mp4');
    return files.bring('${folder.path}/x.mp4', 'x.mp4');
  }
  Future<File> render(StudioProject project) => StudioRender(project, files).render(
    File('${folder.path}/pronto/v.mp4'), onProgress: (_) {}, fonts: () async => Directory('assets/fontes'));

  for (final (speed, wanted) in [(2.0, [15, 15, 15, 15]), (0.5, [60, 60, 60, 60]), (1.5, [20, 20, 20, 20]), (4.0, [7.5, 7.5, 7.5, 7.5]), (0.25, [120, 120, 120, 120])]) {
    test('imagem e som andam juntos a ${speedText(speed)}', onMachine(() async {
      final v = await bring();
      final file = await render(StudioProject(media: {v.id: v}, clips: [
        MainClip(id: 'a', media: v.id, keep: [range(0, 4000)], speed: speed)]));
      final frames = HostMediaTools.colors(file.path);
      expect(frames.length, closeTo(120 / speed, 1));
      final runs = [for (final part in runsOf(frames).split(' ')) (part[0], int.parse(part.substring(1)))];
      expect([for (final run in runs) run.$1].join(), 'rbrb');
      for (var i = 0; i < 4; i++) {
        expect(runs[i].$2, closeTo(wanted[i], 1.1));
      }
      // O apito começa com o azul, no mesmo tom de antes.
      final sound = HostMediaTools.samples(file.path);
      final starts = sound.indexWhere((v) => v.abs() > 4000) / 48;
      expect(starts, closeTo(1000 / speed, 25));
      final from = ((1000 / speed + 40) * 48).round(), to = ((2000 / speed - 40) * 48).round();
      var turns = 0;
      for (var i = from + 1; i < to; i++) {
        if (sound[i - 1] < 0 && sound[i] >= 0) turns++;
      }
      expect(turns / ((to - from) / 48000), closeTo(440, 12));
      expect(Directory('${folder.path}/ritmo').listSync().length, 1);
    }));
  }

  test('com corte, zoom, camada e vizinhos, cada um no lugar', onMachine(() async {
    final v = await bring();
    final project = StudioProject(media: {v.id: v}, clips: [
      MainClip(id: 'a', media: v.id, keep: [range(0, 1000)], volume: 0),
      MainClip(id: 'b', media: v.id, keep: [range(1000, 1500), range(3500, 4000), range(4000, 5000)], speed: 2,
        moves: [ClipMove(kind: MoveKind.zoomIn, span: range(1000, 1500))]),
      MainClip(id: 'c', media: v.id, keep: [range(1000, 2000)]),
    ], layers: [LayerItem(id: 'l', media: v.id, keep: [range(1000, 3000)], start: ms(0), x: 0.25, y: 0.25, size: 0.2,
      speed: 2, volume: 0)]);
    final file = await render(project);
    expect(runsOf(HostMediaTools.colors(file.path)), 'r30 b15 r15 b30');
    expect(runsOf(HostMediaTools.colors(file.path, x: 0.25, y: 0.25)).split(' ').first, 'b15');
    final sound = HostMediaTools.samples(file.path);
    int loud(int from, int to) => sound.sublist(from * 48, to * 48).map((v) => v.abs()).reduce(max);
    expect(loud(100, 900), lessThan(300));
    expect(loud(1050, 1450), greaterThan(8000));
    expect(loud(1550, 1950), lessThan(300));
    expect(loud(2050, 2900), greaterThan(8000));
    // O som refeito é jogado fora quando ninguém usa mais.
    final file2 = await render(project.replacing('b', [project.clips[1].withSpeed(1)]));
    expect(file2.existsSync(), isTrue);
    expect(Directory('${folder.path}/ritmo').listSync(), isEmpty);
    expect(name(const [255, 0, 0]), 'r');
  }));
}
