import 'dart:io';
import 'dart:math';

import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/studio/motion.dart';
import 'package:editor_automatico/studio/studio_files.dart';
import 'package:editor_automatico/studio/studio_project.dart';
import 'package:editor_automatico/studio/studio_render.dart';
import 'package:flutter_test/flutter_test.dart';

import 'host_tools.dart';

Duration ms(int value) => Duration(milliseconds: value);
TimeRange range(int start, int end) => TimeRange(ms(start), ms(end));
const tall = 16 / 9;

/// Um ponto da imagem, em larguras a partir do meio, depois da posição.
Offset placed(Pose pose, Offset point) {
  final c = cos(pose.turn) * pose.zoom, s = sin(pose.turn) * pose.zoom;
  return Offset(point.dx * c - point.dy * s + pose.x, point.dx * s + point.dy * c + pose.y);
}

/// A tela inteira tem imagem?
bool covers(Pose pose) {
  for (final corner in const [Offset(-0.5, -tall / 2), Offset(0.5, -tall / 2), Offset(-0.5, tall / 2), Offset(0.5, tall / 2)]) {
    final d = corner - Offset(pose.x, pose.y);
    final c = cos(pose.turn), s = sin(pose.turn);
    final x = (d.dx * c + d.dy * s) / pose.zoom, y = (d.dy * c - d.dx * s) / pose.zoom;
    if (x.abs() > 0.5 + 1e-6 || y.abs() > tall / 2 + 1e-6) return false;
  }
  return true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('nenhum movimento pronto mostra a beirada nem pula', () {
    for (final kind in MoveKind.values) {
      for (final focus in const [Offset(0.5, 0.5), Offset(0.1, 0.9), Offset(1, 0)]) {
        final move = ClipMove(kind: kind, span: range(0, 2000), focus: focus);
        Pose? last;
        for (var t = 0; t <= 2000; t += 10) {
          final pose = move.poseAt(ms(t), ms(2000), tall);
          expect(covers(pose), isTrue, reason: '$kind $focus $t');
          if (last != null) expect((pose.zoom - last.zoom).abs(), lessThan(kind == MoveKind.spin ? 0.25 : 0.12), reason: '$kind $t');
          last = pose;
        }
      }
    }
  });

  test('o zoom não tira o alvo do lugar', () {
    const focus = Offset(0.8, 0.3);
    final point = Offset(focus.dx - 0.5, (focus.dy - 0.5) * tall);
    final moved = placed(Pose.toward(1.5, focus, tall), point);
    expect((moved - point).distance, lessThan(1e-9));
  });

  test('uma posição depois da outra é a mesma conta', () {
    const a = Pose(zoom: 1.3, turn: 0.4, x: 0.1, y: -0.2), b = Pose(zoom: 0.8, turn: -0.9, x: -0.3, y: 0.05);
    const point = Offset(0.21, -0.33);
    expect((placed(b.after(a), point) - placed(b, placed(a, point))).distance, lessThan(1e-9));
  });

  test('os pontos marcados levam a imagem de um até o outro', () {
    final motion = ClipMotion(MainClip(id: 'a', media: 'm', keep: [range(0, 1000), range(2000, 3000)], points: [
      Keyframe(ms(500), Pose.still), Keyframe(ms(1500), const Pose(zoom: 9)), Keyframe(ms(2500), const Pose(zoom: 2))]), tall: tall);
    // O ponto que caiu num pedaço cortado não conta.
    expect(motion.points.map((point) => point.at), [ms(500), ms(1500)]);
    expect(motion.poseAt(ms(100)).zoom, 1);
    expect(motion.poseAt(ms(1000)).zoom, closeTo(1.5, 1e-6));
    expect(motion.poseAt(ms(1900)).zoom, 2);
    expect(motion.pointNear(ms(540))?.index, 0);
    expect(motion.pointNear(ms(700)), isNull);
  });

  test('o que foi salvo volta igual, e projeto antigo não ganha nada', () {
    final clip = MainClip(id: 'a', media: 'm', keep: [range(0, 1000)], join: JoinKind.flash,
      moves: [ClipMove(kind: MoveKind.spin, span: range(100, 900), focus: const Offset(0.2, 0.7))],
      points: [Keyframe(ms(500), const Pose(zoom: 1.5, turn: 0.1, x: 0.2, y: -0.1))]);
    final back = MainClip.fromJson(clip.toJson());
    expect(back.toJson(), clip.toJson());
    expect(back.join, JoinKind.flash);
    expect(MainClip(id: 'a', media: 'm', keep: [range(0, 1000)]).toJson().keys, isNot(contains('moves')));
  });

  test('a conta por quadro dá o valor certo em cada um', () {
    final text = valueByFrame([5, 5, 6, 7, 7, 7, 9]);
    int read(String text, int n) {
      final match = RegExp(r'^if\(lt\(n\\,(\d+)\)\\,').firstMatch(text);
      if (match == null) return int.parse(text);
      var depth = 0, cut = 0;
      final rest = text.substring(match.end, text.length - 1);
      for (var i = 0; i < rest.length; i++) {
        if (rest[i] == '(') depth++;
        if (rest[i] == ')') depth--;
        if (rest[i] == ',' && depth == 0) { cut = i; break; }
      }
      return read(n < int.parse(match[1]!) ? rest.substring(0, cut - 1) : rest.substring(cut + 1), n);
    }
    expect([for (var n = 0; n < 7; n++) read(text, n)], [5, 5, 6, 7, 7, 7, 9]);
  });

  if (!HostMediaTools.available) return;
  group('no vídeo pronto', () {
    late Directory folder;
    late StudioFiles files;
    setUp(() {
      folder = Directory.systemTemp.createTempSync('movimento');
      files = StudioFiles(folder, HostMediaTools());
    });
    tearDown(() => folder.deleteSync(recursive: true));

    /// Fundo azul com um quadrado branco no meio de cada quarto da tela.
    Future<StudioMedia> bring({String size = '540x960', int seconds = 6}) async {
      final result = await Process.run('ffmpeg', ['-v', 'error', '-y', '-f', 'lavfi', '-i',
        'color=0x2040a0:s=$size:r=30:d=$seconds,format=yuv444p,drawbox=x=iw*0.75-20:y=ih*0.25-20:w=40:h=40:c=white:t=fill',
        '-c:v', 'mpeg4', '-q:v', '2', '${folder.path}/x.mp4']);
      if (result.exitCode != 0) fail('${result.stderr}');
      return files.bring('${folder.path}/x.mp4', 'x.mp4');
    }

    /// O meio do que está branco em cada quadro, em larguras a partir do meio da
    /// tela, e quantos pontos são pretos.
    Future<List<({Offset? at, int black, int bright})>> look(StudioProject project) async {
      final out = await StudioRender(project, files).render(File('${folder.path}/s.mp4'), onProgress: (_) {});
      final width = 180, height = (180 * project.canvas.height / project.canvas.width).round();
      final result = Process.runSync('ffmpeg', ['-v', 'error', '-i', out.path, '-vf', 'scale=$width:$height:flags=area',
        '-pix_fmt', 'gray', '-f', 'rawvideo', '-'], stdoutEncoding: null);
      final bytes = result.stdout as List<int>;
      final frame = width * height;
      return [for (var at = 0; at + frame <= bytes.length; at += frame) () {
        var x = 0.0, y = 0.0, count = 0, black = 0, sum = 0;
        for (var i = 0; i < frame; i++) {
          final v = bytes[at + i];
          sum += v;
          if (v < 25) black++;
          if (v < 170) continue;
          x += i % width + 0.5;
          y += i ~/ width + 0.5;
          count++;
        }
        return (at: count == 0 ? null : Offset(x / count / width - 0.5, (y / count - height / 2) / width),
          black: black, bright: sum ~/ frame);
      }()];
    }

    test('a imagem vai exatamente para onde a prévia mostra', () => TestWidgetsFlutterBinding.instance.runAsync(() async {
      final v = await bring();
      final points = [Keyframe(ms(0), Pose.still), Keyframe(ms(1000), const Pose(zoom: 1.4, turn: 0.3, x: -0.1, y: 0.2)),
        Keyframe(ms(2000), const Pose(zoom: 0.7, turn: -0.5, x: 0.05))];
      final project = StudioProject(media: {v.id: v}, clips: [
        MainClip(id: 'a', media: v.id, keep: [range(0, 2000)], points: points)]);
      final frames = await look(project);
      expect(frames.length, 60);
      final motion = motionOf(project).single;
      for (var n = 0; n < 60; n += 5) {
        final want = placed(motion.poseAt(Duration(microseconds: n * 1000000 ~/ 30)), const Offset(0.25, -0.25 * tall));
        expect((frames[n].at! - want).distance, lessThan(0.012), reason: 'quadro $n: ${frames[n].at} $want');
      }
    }));

    test('cada movimento sai sem beirada preta e com todos os quadros', () => TestWidgetsFlutterBinding.instance.runAsync(() async {
      final v = await bring(seconds: 16);
      final kinds = MoveKind.values;
      final project = StudioProject(media: {v.id: v}, clips: [MainClip(id: 'a', media: v.id, keep: [range(0, 16000)],
        moves: [for (final (i, kind) in kinds.indexed) ClipMove(kind: kind, span: range(i * 2000, i * 2000 + 1500), focus: const Offset(0.8, 0.2))])]);
      expect(StudioRender(project, files).parts.length, 2);
      final frames = await look(project);
      expect(frames.length, 480);
      expect([for (final (i, frame) in frames.indexed) if (frame.black > 60) (i, frame.black)], isEmpty);
    }));

    test('transições: clarão, escuro e giro bem na emenda', () => TestWidgetsFlutterBinding.instance.runAsync(() async {
      final v = await bring();
      MainClip clip(String id, JoinKind? join) => MainClip(id: id, media: v.id, keep: [range(0, 1000)], join: join);
      final project = StudioProject(media: {v.id: v}, clips: [clip('a', JoinKind.flash), clip('b', JoinKind.dark),
        clip('c', JoinKind.spin), clip('d', null)]);
      final frames = await look(project);
      expect(frames.length, 120);
      expect(frames[15].bright, inInclusiveRange(50, 100));
      expect(frames[30].bright, greaterThan(220));
      expect(frames[45].bright, inInclusiveRange(50, 100));
      expect(frames[60].bright, lessThan(20));
      expect(frames[59].bright, lessThan(45));
      expect(frames[75].bright, inInclusiveRange(50, 100));
      expect([for (var i = 80; i < 120; i++) frames[i].black], everyElement(lessThan(60)));
      expect((frames[89].at ?? const Offset(9, 9) - const Offset(0.25, -0.44)).distance, greaterThan(0.1));
    }));

    test('foto parada e vídeo deitado também se mexem', () => TestWidgetsFlutterBinding.instance.runAsync(() async {
      final v = await bring(size: '640x360');
      final photo = '${folder.path}/f.png';
      Process.runSync('ffmpeg', ['-v', 'error', '-y', '-f', 'lavfi', '-i',
        'color=0x2040a0:s=540x960,format=rgb24,drawbox=x=385:y=220:w=40:h=40:c=white:t=fill', '-frames:v', '1', photo]);
      final f = await files.bring(photo, 'f.png');
      final project = StudioProject(media: {v.id: v, f.id: f}, format: CanvasFormat.emPe, clips: [
        MainClip(id: 'b', media: f.id, keep: [range(0, 1000)], points: [Keyframe(ms(0), const Pose(zoom: 1.5, x: -0.1))]),
        MainClip(id: 'a', media: v.id, keep: [range(0, 1000)], fill: true, points: [Keyframe(ms(0), const Pose(zoom: 1.2))])]);
      final frames = await look(project);
      expect(frames.length, 60);
      for (final n in [0, 12, 29]) {
        expect((frames[n].at! - const Offset(0.25 * 1.5 - 0.1, -0.25 * tall * 1.5)).distance, lessThan(0.015), reason: '$n ${frames[n].at}');
      }
      expect(frames[45].black, lessThan(60));
    }));
  });
}
