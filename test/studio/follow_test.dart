import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/studio/follow.dart';
import 'package:editor_automatico/studio/follow_search.dart';
import 'package:editor_automatico/studio/media_tools.dart';
import 'package:editor_automatico/studio/motion.dart';
import 'package:editor_automatico/studio/studio_files.dart';
import 'package:editor_automatico/studio/studio_project.dart';
import 'package:editor_automatico/studio/studio_render.dart';
import 'package:editor_automatico/studio/tracker.dart';
import 'package:flutter_test/flutter_test.dart';

import 'host_tools.dart';

Duration ms(int value) => Duration(milliseconds: value);
TimeRange range(int from, int to) => TimeRange(ms(from), ms(to));

/// Alguém que anda de um lado ao outro, tremendo um pouco.
Follow walk(int from, int to, {double zoom = 1.5, TrackStop? stop}) => Follow(span: range(from, to), zoom: zoom, stop: stop, path: [
  for (var i = 0; i <= ((to - from) * Follow.rate / 1000).ceil(); i++)
    Offset(0.5 + 0.45 * sin(i / 14) + (i.isEven ? 0.004 : -0.004), 0.5 + 0.3 * cos(i / 20))]);

StudioProject projectOf(MainClip clip, {int width = 540, int height = 960}) => StudioProject(
  format: CanvasFormat.emPe,
  media: {'m': StudioMedia(id: 'm', kind: MediaKind.video, file: 'm.mp4', name: 'm', duration: ms(10000),
    width: width, height: height, rate: '30/1', hasSound: false)}, clips: [clip]);

/// O que falta de imagem em cada lado da tela. Zero ou menos é tela cheia.
double gap(ClipMotion motion, Pose pose) => max(pose.x.abs() + 0.5 - motion.fitted.width * pose.zoom / 2,
  pose.y.abs() + motion.tall / 2 - motion.fitted.height * pose.zoom / 2);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('o caminho fica guardado no projeto', () {
    final clip = MainClip(id: 'a', media: 'm', keep: [range(0, 9000)], follows: [walk(1000, 4000, stop: TrackStop.lost)]);
    final back = MainClip.fromJson(jsonDecode(jsonEncode(clip.toJson())) as Map<String, dynamic>).follows.single;
    expect(back.span.end, ms(4000));
    expect(back.stop, TrackStop.lost);
    expect((back.path[20] - clip.follows.single.path[20]).distance, lessThan(1e-4));
    expect(clip.withJoin(JoinKind.dark).withSpeed(2).withKeep([range(0, 100)]).follows, clip.follows);
    expect(MainClip(id: 'a', media: 'm', keep: [range(0, 9000)]).toJson().containsKey('follows'), isFalse);
  });

  test('marcar de novo troca o caminho dali em diante', () {
    final first = walk(0, 5000, stop: TrackStop.lost);
    final next = walk(3000, 9000);
    final both = withFollow([first], next);
    expect([for (final item in both) (item.span.start, item.span.end)], [(ms(0), ms(3000)), (ms(3000), ms(9000))]);
    expect(both.first.stop, isNull);
    expect(both.first.path.length, 46);
    expect(withFollow(both, walk(0, 9000)).length, 1);
    expect(withFollow([walk(6000, 8000)], walk(0, 5000)).length, 2);
  });

  test('a imagem acompanha sem tremer, sem pular e sem mostrar a beirada', () {
    for (final (width, height, fill) in [(540, 960, false), (1920, 1080, false), (1920, 1080, true), (400, 1200, false)]) {
      for (final zoom in [1.0, 1.5, 3.0]) {
        for (final speed in [1.0, 2.0]) {
          final clip = MainClip(id: 'a', media: 'm', keep: [range(0, 3000), range(3400, 9000)], speed: speed, fill: fill,
            follows: [walk(0, 5000, zoom: zoom), walk(5000, 9000, zoom: zoom)]);
          final motion = motionOf(projectOf(clip, width: width, height: height)).single;
          Pose? last, before;
          for (var t = 0; t <= motion.duration.inMilliseconds; t += 20) {
            final pose = motion.poseAt(ms(t));
            final why = '$width $height $fill $zoom $speed $t';
            expect(gap(motion, pose), lessThan(0), reason: why);
            final seam = (t - 3000 / speed).abs() < 40;
            if (last != null && before != null && !seam) {
              // Quanto o passo muda de um instante para o outro.
              expect(((pose.x - last.x) - (last.x - before.x)).abs(), lessThan(0.006 * speed * motion.fitted.width * pose.zoom), reason: why);
            }
            before = last;
            last = pose;
          }
        }
      }
    }
  });

  test('entra e sai devagar, e some de uma vez quando a cena muda', () {
    ClipMotion of(TrackStop? stop) => motionOf(projectOf(MainClip(id: 'a', media: 'm', keep: [range(0, 9000)],
      follows: [walk(2000, 5000, stop: stop)]))).single;
    final lost = of(TrackStop.lost);
    expect(lost.poseAt(ms(1900)).isStill, isTrue);
    expect(lost.poseAt(ms(2020)).zoom, lessThan(1.02));
    expect(lost.poseAt(ms(2600)).zoom, closeTo(1.5, 0.01));
    expect(lost.poseAt(ms(5100)).zoom, inExclusiveRange(1.3, 1.5));
    expect(lost.poseAt(ms(5600)).isStill, isTrue);
    expect(of(TrackStop.scene).poseAt(ms(5000)).isStill, isTrue);
    expect(lost.followAt(ms(1000)), isNull);
    expect(lost.followAt(ms(3000)), isNotNull);
  });

  test('o toque na tela cai no lugar certo da imagem', () {
    final motion = motionOf(projectOf(MainClip(id: 'a', media: 'm', keep: [range(0, 9000)], follows: [walk(0, 9000)],
      points: [Keyframe(ms(0), const Pose(zoom: 1.2, turn: 0.3, x: 0.1, y: -0.2))]), width: 1920, height: 1080)).single;
    const place = Offset(0.62, 0.41);
    expect((motion.placeUnder(motion.screenOf(place, ms(2500)), ms(2500)) - place).distance, lessThan(1e-9));
    // Quem é seguido fica no meio enquanto cabe.
    final still = motionOf(projectOf(MainClip(id: 'a', media: 'm', keep: [range(0, 9000)], follows: [
      Follow(span: range(0, 9000), path: const [Offset(0.4, 0.55)], zoom: 2)]))).single;
    expect(still.screenOf(const Offset(0.4, 0.55), ms(1000)).distance, lessThan(1e-6));
  });

  test('nenhum quadro do vídeo salvo usa o enquadramento do outro lado do corte', () {
    final files = StudioFiles(Directory.systemTemp, HostMediaTools());
    for (final speed in [1.0, 1.5, 2.0, 0.5]) {
      final keep = [for (var i = 0; i < 12; i++) range(i * 800 + i * 7, i * 800 + i * 7 + 431 + i * 3)];
      final clip = MainClip(id: 'a', media: 'm', keep: keep, speed: speed, follows: [walk(0, 9600, zoom: 2)]);
      final render = StudioRender(projectOf(clip), files);
      final motion = motionOf(render.project).single;
      var checked = 0;
      for (final part in render.parts) {
        final poses = render.posesOf(part);
        final sources = [for (final run in render.runs(clip.shown, part.start, part.from, part.to))
          for (var i = 0; i < run.count; i++) run.from + i];
        expect(poses.length, sources.length);
        for (final (n, pose) in poses.indexed) {
          // A mesma hora do arquivo, sem corte nenhum.
          final source = Duration(microseconds: (sources[n] / 30 * speed * 1e6).round());
          final want = motionOf(projectOf(MainClip(id: 'a', media: 'm', keep: [range(0, 9600)], follows: clip.follows)))
            .single.poseAt(source);
          expect((Offset(pose.x, pose.y) - Offset(want.x, want.y)).distance, lessThan(0.05 * speed), reason: '$speed quadro ${part.from + n}');
          checked++;
        }
      }
      expect(checked, render.frameAt(motion.duration));
    }
  });

  if (!HostMediaTools.available) return;
  group('num vídeo de verdade', () {
    late Directory folder;
    late StudioFiles files;
    setUp(() {
      folder = Directory.systemTemp.createTempSync('seguir');
      files = StudioFiles(folder, HostMediaTools());
    });
    tearDown(() => folder.deleteSync(recursive: true));

    double left(double t) => 0.5 + 0.3 * sin(t * 1.3);
    double top(double t) => 0.5 + 0.2 * cos(t * 0.9);

    /// Um quadrado colorido, com um miolo branco, andando num fundo rajado.
    Future<StudioMedia> bring({String size = '640x360', double? gone, double? scene}) async {
      final side = size.split('x').map(int.parse).reduce(min) ~/ 5;
      final result = await Process.run('ffmpeg', ['-v', 'error', '-y',
        '-f', 'lavfi', '-i', 'color=0x506070:s=$size:r=30:d=6,noise=alls=70:all_seed=7,boxblur=3:1',
        '-f', 'lavfi', '-i', 'color=0xc04020:s=${side}x$side:r=30:d=6,drawbox=x=0:y=0:w=iw/2:h=ih/3:c=0x20c040:t=fill,'
            'drawbox=x=iw/2:y=ih*2/3:w=iw/2:h=ih/3:c=0x2030d0:t=fill,drawbox=x=iw/2-iw/8:y=ih/2-ih/8:w=iw/4:h=ih/4:c=white:t=fill',
        '-filter_complex', "[0][1]overlay=x='W*(0.5+0.3*sin(t*1.3))-w/2':y='H*(0.5+0.2*cos(t*0.9))-h/2'"
            "${gone == null ? '' : ":enable='lt(t,$gone)'"}"
            "${scene == null ? '' : ",negate=enable='gte(t,$scene)',hflip=enable='gte(t,$scene)'"},format=yuv420p",
        '-c:v', 'mpeg4', '-q:v', '2', '${folder.path}/x.mp4']);
      if (result.exitCode != 0) fail('${result.stderr}');
      return files.bring('${folder.path}/x.mp4', 'x.mp4');
    }

    FollowMark markAt(double t, StudioMedia media) => FollowMark(clip: 'a', source: ms((t * 1000).round()),
      place: Offset(left(t), top(t)), size: min(media.width, media.height) / 5 / media.width);

    test('acha o caminho inteiro, e o vídeo salvo sai igual à prévia', onMachine(() async {
      for (final (size, zoom) in [('640x360', 1.0), ('640x360', 2.0), ('360x640', 1.5), ('360x640', 3.0)]) {
        final media = await bring(size: size);
        final steps = <double>[];
        final found = (await FollowSearch(files, media, markAt(1, media), ms(6000)).run(zoom: zoom, onProgress: steps.add))!;
        expect(found.stop, isNull);
        expect(found.span.end, ms(6000));
        expect(steps.last, greaterThan(0.8));
        expect(Directory('${folder.path}/seguir').existsSync(), isFalse);
        for (final (i, place) in found.path.indexed) {
          final t = 1 + i / Follow.rate;
          expect((place - Offset(left(t), top(t))).distance, lessThan(0.03), reason: '$size $t');
        }

        final project = StudioProject(media: {media.id: media}, format: CanvasFormat.emPe, clips: [
          MainClip(id: 'a', media: media.id, keep: [range(1000, 2981), range(3500, 6000)], follows: [found])]);
        final motion = motionOf(project).single;
        final out = await StudioRender(project, files).render(File('${folder.path}/s.mp4'), onProgress: (_) {});
        const width = 180;
        final height = (width * motion.tall / 2).round() * 2;
        final raw = Process.runSync('ffmpeg', ['-v', 'error', '-i', out.path, '-vf', 'scale=$width:$height:flags=area',
          '-f', 'rawvideo', '-pix_fmt', 'gray', '-'], stdoutEncoding: null).stdout as List<int>;
        final frame = width * height;
        final frames = raw.length ~/ frame;
        expect(frames, 134);
        for (var n = 0; n < frames; n += n > 55 && n < 63 ? 1 : 7) {
          var x = 0.0, y = 0.0, count = 0, black = 0;
          for (var i = 0; i < frame; i++) {
            final value = raw[n * frame + i];
            if (value < 12) black++;
            if (value < 215) continue;
            x += i % width + 0.5;
            y += i ~/ width + 0.5;
            count++;
          }
          // O quadro 59 já é do outro lado do corte, que fica 14 ms depois dele.
          final at = ms(n == 59 ? 1981 : (n * 1000 / 30).round());
          final t = motion.clip.sourceOf(at).inMicroseconds / 1e6;
          final want = motion.screenOf(Offset(left(t), top(t)), at);
          expect(black, 0, reason: '$size quadro $n');
          expect((Offset(x / count / width - 0.5, (y / count - height / 2) / width) - want).distance, lessThan(0.03),
            reason: '$size $zoom quadro $n');
        }
      }
    }), timeout: const Timeout(Duration(minutes: 3)));

    test('para onde ele some e onde a cena muda', onMachine(() async {
      final media = await bring(gone: 3.5);
      final lost = (await FollowSearch(files, media, markAt(0, media), ms(6000)).run(zoom: 1.5))!;
      expect(lost.stop, TrackStop.lost);
      expect(lost.span.end.inMilliseconds, inInclusiveRange(3200, 3700));
      final other = await bring(scene: 2.5);
      final cut = (await FollowSearch(files, other, markAt(0, other), ms(6000)).run(zoom: 1.5))!;
      expect(cut.stop, TrackStop.scene);
      expect(cut.span.end.inMilliseconds, inInclusiveRange(2350, 2550));
    }));

    test('cancelar para tudo e não deixa nada para trás', onMachine(() async {
      final media = await bring();
      final search = FollowSearch(files, media, markAt(0, media), ms(6000));
      await expectLater(search.run(zoom: 1.5, onProgress: (_) => search.cancel()), throwsA(isA<CanceledWork>()));
      expect(Directory('${folder.path}/seguir').existsSync(), isFalse);
    }));
  });
}
