import 'dart:io';
import 'dart:math';
import 'dart:ui';

import '../services/caption_files.dart';
import '../services/caption_look.dart';
import '../services/edit_timeline.dart';
import '../widgets/caption_painter.dart';
import 'keep_ranges.dart';
import 'motion.dart';
import 'studio_files.dart';
import 'studio_project.dart';

/// Quadros seguidos de um arquivo.
typedef FrameRun = ({int from, int count});

/// Um pedaço do vídeo pronto que sai de uma vez só do FFmpeg.
class RenderPart {
  const RenderPart({required this.from, required this.to, this.motion, this.start = Duration.zero, this.first = 0,
    this.last = 0});

  /// Os quadros do vídeo pronto, com [to] de fora.
  final int from;
  final int to;

  /// Nulo quando não há imagem: fica preto.
  final ClipMotion? motion;
  MainClip? get clip => motion?.clip;

  /// Quando o item começa, e os quadros dele inteiro, com [last] de fora.
  final Duration start;
  final int first;
  final int last;
}

/// Uma conta do FFmpeg que dá o valor certo em cada quadro. Procura pela metade,
/// para uma lista grande não ficar lenta.
String valueByFrame(List<num> values, double rate, [String Function(num value)? write]) {
  final text = write ?? (value) => '$value';
  final steps = <(int, String)>[];
  for (final (index, value) in values.indexed) {
    final now = text(value);
    if (steps.isEmpty || steps.last.$2 != now) steps.add((index, now));
  }
  String half(int from, int to) {
    if (to - from == 1) return steps[from].$2;
    final middle = (from + to) ~/ 2;
    return 'if(lt(t\\,${((steps[middle].$1 - 0.5) / rate).toStringAsFixed(5)})\\,${half(from, middle)}\\,${half(middle, to)})';
  }
  return half(0, steps.length);
}

/// Monta o vídeo pronto. Cada item da faixa principal vira um arquivo com a conta
/// certa de quadros, e no fim eles são só emendados, com o som inteiro por cima.
/// Assim um projeto grande não estoura a memória e a imagem nunca foge do som.
class StudioRender {
  StudioRender(this.project, this.files)
    : rate = project.frameRate, canvas = project.canvas;

  final StudioProject project;
  final StudioFiles files;
  final FrameRate rate;
  final Size canvas;

  /// Cortes demais num pedido só deixam o FFmpeg lento.
  static const _mostRuns = 40;

  /// Com movimento, cada quadro tem a sua conta, então o pedido vai em pedaços.
  static const _mostMoving = 300;

  late final List<ClipMotion> _motions = motionOf(project);

  int frameAt(Duration time) => (time.inMicroseconds * rate.value / Duration.microsecondsPerSecond).round();
  int get totalFrames => max(1, frameAt(project.duration));

  /// De onde saem os quadros [from] até [to] do vídeo pronto, para um item que
  /// começa em [start].
  List<FrameRun> runs(List<TimeRange> keep, Duration start, int from, int to) {
    final result = <FrameRun>[];
    var at = start;
    var used = 0;
    for (final range in keep) {
      final first = frameAt(at);
      at += range.duration;
      final last = frameAt(at);
      final begin = max(first, from);
      final count = min(last, to) - begin;
      if (count <= 0) continue;
      // Nunca volta para um quadro que já saiu.
      final source = max(frameAt(range.start) + begin - first, used);
      used = source + count;
      final previous = result.lastOrNull;
      if (previous != null && previous.from + previous.count == source) {
        result.last = (from: previous.from, count: previous.count + count);
      } else {
        result.add((from: source, count: count));
      }
    }
    return result;
  }

  List<RenderPart> get parts {
    final result = <RenderPart>[];
    for (final (index, placed) in project.placedClips.indexed) {
      final motion = _motions[index];
      final from = frameAt(placed.start);
      final to = frameAt(placed.start + placed.clip.duration);
      if (to <= from) continue;
      final all = runs(placed.clip.shown, placed.start, from, to);
      final ends = <int>[];
      var at = from;
      for (var i = 0; i < all.length; i += _mostRuns) {
        at += all.skip(i).take(_mostRuns).fold(0, (total, run) => total + run.count);
        final begin = ends.lastOrNull ?? from;
        final end = i + _mostRuns >= all.length ? to : at;
        if (motion.moving) {
          final pieces = ((end - begin) / _mostMoving).ceil();
          ends.addAll([for (var k = 1; k < pieces; k++) begin + (end - begin) * k ~/ pieces]);
        }
        ends.add(end);
      }
      // Uma transição sai inteira de uma vez, nunca dividida.
      final join = _joinFrames(motion);
      ends.removeWhere((end) => end != to && (end - from < join || to - end < join));
      var begin = from;
      for (final end in ends) {
        result.add(RenderPart(from: begin, to: end, motion: motion, start: placed.start, first: from, last: to));
        begin = end;
      }
    }
    final covered = result.isEmpty ? 0 : result.last.to;
    if (covered < totalFrames) result.add(RenderPart(from: covered, to: totalFrames));
    return result;
  }

  /// A posição da imagem em cada quadro de [part]. O primeiro quadro depois de um
  /// corte pode cair um triz antes dele: ali vale a hora do corte, que é de onde a
  /// imagem saiu. Sem isso, quem segue um personagem dava um pulo de um quadro.
  List<Pose> posesOf(RenderPart part) {
    final motion = part.motion!;
    final cuts = <(int, Duration)>[];
    var at = Duration.zero;
    for (final range in motion.clip.shown) {
      cuts.add((frameAt(part.start + at), at));
      at += range.duration;
    }
    final poses = <Pose>[];
    var piece = 0;
    for (var frame = part.from; frame < part.to; frame++) {
      while (piece + 1 < cuts.length && cuts[piece + 1].$1 <= frame) {
        piece++;
      }
      final time = Duration(microseconds: (frame * Duration.microsecondsPerSecond / rate.value).round()) - part.start;
      poses.add(motion.poseAt(piece < cuts.length && time < cuts[piece].$2 ? cuts[piece].$2 : time));
    }
    return poses;
  }

  int _joinFrames(ClipMotion motion) => frameAt(motion.joinLength);

  /// A imagem que se mexe: o tamanho e o lugar dela em cada quadro, por cima do
  /// preto, e depois o giro.
  List<String> _moving(RenderPart part, String opened, bool photo) {
    final motion = part.motion!;
    final width = canvas.width.toInt(), height = canvas.height.toInt();
    final fps = rate.expression;
    final media = project.mediaOf(motion.clip);
    final fitted = motion.fitted * canvas.width;
    final poses = posesOf(part);
    // O giro precisa de imagem além das beiradas da tela.
    var across = 1.0, down = 1.0;
    for (final pose in poses) {
      final c = cos(pose.turn).abs(), s = sin(pose.turn).abs();
      across = max(across, c + s * height / width);
      down = max(down, c + s * width / height);
    }
    final turns = poses.any((pose) => pose.turn.abs() > 1e-4);
    final floorWidth = (width * across / 2).ceil() * 2, floorHeight = (height * down / 2).ceil() * 2;
    final widths = <int>[], heights = <int>[], lefts = <int>[], tops = <int>[];
    for (final pose in poses) {
      final w = max(2, (fitted.width * pose.zoom).round()), h = max(2, (fitted.height * pose.zoom).round());
      final c = cos(pose.turn), s = sin(pose.turn);
      widths.add(w);
      heights.add(h);
      lefts.add((floorWidth / 2 + (pose.x * c + pose.y * s) * width - w / 2).round());
      tops.add((floorHeight / 2 + (pose.y * c - pose.x * s) * width - h / 2).round());
    }
    final crop = _cropped(media, widths, heights, lefts, tops, floorWidth, floorHeight);
    final angle = valueByFrame([for (final pose in poses) pose.turn], rate.value, (turn) => turn.toStringAsFixed(5));
    // yuva444p é o formato que o overlay pede. Com outro, o FFmpeg põe sozinho um
    // conversor no meio, que prende a imagem no tamanho do primeiro quadro.
    return [
      '$opened,${photo ? 'tpad=stop=-1:stop_mode=clone,setpts=N/($fps*TB),' : ''}setsar=1,$crop'
          "scale=w='${valueByFrame(widths, rate.value)}':h='${valueByFrame(heights, rate.value)}':flags=bicubic:eval=frame:"
          '${photo ? '' : 'in_color_matrix=bt709:'}out_color_matrix=bt709,format=yuva444p,settb=AVTB,setpts=N/($fps*TB)[moved]',
      'color=black:s=${floorWidth}x$floorHeight:r=$fps,format=yuv444p,setparams=colorspace=bt709,'
          'settb=AVTB,setpts=N/($fps*TB)[floor]',
      "[floor][moved]overlay=x='${valueByFrame(lefts, rate.value)}':y='${valueByFrame(tops, rate.value)}':eval=frame:format=yuv444:"
          'eof_action=repeat,format=yuv420p'
          "${turns ? ",rotate=a='$angle':ow=$width:oh=$height:c=black" : ''}",
    ];
  }

  /// Num enquadramento bem fechado, tira antes o que fica fora da tela, para o
  /// celular não aumentar uma imagem enorme à toa. Acerta as medidas para o que sobra.
  String _cropped(StudioMedia media, List<int> widths, List<int> heights, List<int> lefts, List<int> tops,
    int floorWidth, int floorHeight) {
    if (media.width < 64 || media.height < 64) return '';
    if (widths.reduce(max) * heights.reduce(max) < floorWidth * floorHeight * 1.6) return '';

    /// O começo e o tamanho do que aparece num lado da imagem, em pontos do arquivo.
    (int, List<int>) side(int source, List<int> sizes, List<int> starts, int floor) {
      final froms = <int>[];
      var most = 2;
      for (var i = 0; i < sizes.length; i++) {
        final scale = source / sizes[i];
        final from = max(0, ((-starts[i]) * scale).floor() - 4) ~/ 2 * 2;
        final to = min(source, ((floor - starts[i]) * scale).ceil() + 4);
        froms.add(from);
        most = max(most, to - from);
      }
      final kept = min(source, (most + 1) ~/ 2 * 2);
      return (kept, [for (final from in froms) from.clamp(0, (source - kept) ~/ 2 * 2)]);
    }

    final (wide, across) = side(media.width, widths, lefts, floorWidth);
    final (high, down) = side(media.height, heights, tops, floorHeight);
    if (wide * high > media.width * media.height * 0.8) return '';
    for (var i = 0; i < widths.length; i++) {
      final sx = widths[i] / media.width, sy = heights[i] / media.height;
      lefts[i] += (across[i] * sx).round();
      tops[i] += (down[i] * sy).round();
      widths[i] = max(2, (wide * sx).round());
      heights[i] = max(2, (high * sy).round());
    }
    return "crop=w=$wide:h=$high:x='${valueByFrame(across, rate.value)}':y='${valueByFrame(down, rate.value)}',";
  }

  /// O clarão ou o escuro de uma transição, no começo e no fim do item.
  String _light(RenderPart part) {
    final motion = part.motion!;
    final frames = _joinFrames(motion);
    String fade(JoinKind? join, String way, int start) => join == null || join.light == 0 || frames < 1 ? ''
        : ',fade=t=$way:s=$start:n=$frames:c=${join.light > 0 ? 'white' : 'black'}';
    return [
      if (part.from == part.first) fade(motion.before, 'in', 0),
      if (part.to == part.last) fade(motion.after, 'out', part.to - part.from - frames),
    ].join();
  }

  /// O pedido ao FFmpeg para um pedaço.
  List<String> argumentsFor(RenderPart part, String output, {String? captions, String? fonts}) {
    final width = canvas.width.toInt(), height = canvas.height.toInt();
    final fps = rate.expression;
    final inputs = <String>[];
    final graph = <String>[];
    var count = 0;

    /// Liga um arquivo e devolve o começo do filtro dele, já com os quadros certos.
    String open(StudioItem item, Duration start, int from, int to, int shift) {
      final media = project.mediaOf(item);
      final index = count++;
      if (media.kind == MediaKind.photo) {
        inputs.addAll(['-framerate', fps, '-i', files.pathOf(media)]);
        return '[$index:v:0]setpts=(N+$shift)/($fps*TB)';
      }
      final picked = runs(item.shown, start, from, to);
      // Procura um quadro antes, para o primeiro nunca ficar de fora por um triz.
      // Em câmera lenta, um quadro do arquivo ocupa vários do vídeo pronto.
      final speed = item.speed;
      final lead = speed == 1 ? 1 : 1 + (rate.value / (pickFrameRate(media.rate).value * speed)).ceil();
      final base = picked.isEmpty ? 0 : max(0, picked.first.from - lead);
      if (base > 0) inputs.addAll(['-ss', ((base - 0.25) / rate.value * speed).toStringAsFixed(6)]);
      inputs.addAll(['-i', files.pathOf(media)]);
      final chosen = [
        for (final run in picked) 'between(n\\,${run.from - base}\\,${run.from - base + run.count - 1})',
      ].join('+');
      return "[$index:v:0]${speed == 1 ? '' : 'setpts=PTS/$speed,'}fps=$fps:start_time=0,select='${chosen.isEmpty ? 1 : chosen}',"
          'setpts=(N+$shift)/($fps*TB)';
    }

    if (part.clip case final clip?) {
      final photo = project.mediaOf(clip).kind == MediaKind.photo;
      final shape = clip.fill
          ? 'force_original_aspect_ratio=increase,crop=$width:$height'
          : 'force_original_aspect_ratio=decrease:force_divisible_by=2,pad=$width:$height:(ow-iw)/2:(oh-ih)/2:black';
      final opened = open(clip, part.start, part.from, part.to, 0);
      if (part.motion!.moving) {
        graph.addAll(_moving(part, opened, photo));
      } else {
        graph.add('$opened,scale=$width:$height:flags=bicubic${photo ? ':out_color_matrix=bt709' : ''}:$shape,setsar=1,'
            'format=yuv420p,tpad=stop=-1:stop_mode=clone');
      }
      graph.last += '${_light(part)}[base]';
    } else {
      inputs.addAll(['-f', 'lavfi', '-i', 'color=black:s=${width}x$height:r=$fps']);
      count++;
      graph.add('[0:v:0]setsar=1,format=yuv420p[base]');
    }

    var under = 'base';
    // Pelo tempo, porque o FFmpeg muda de versão para versão se conta os quadros do 0 ou do 1.
    String moment(double frame) => (frame / rate.value).toStringAsFixed(5);
    for (final (number, layer) in project.layers.indexed) {
      final from = max(frameAt(layer.start), part.from), to = min(frameAt(layer.end), part.to);
      if (to <= from) continue;
      final media = project.mediaOf(layer);
      final rect = layer.rectOn(canvas, media.aspect);
      final w = max(2, (rect.width / 2).round() * 2), h = max(2, (rect.height / 2).round() * 2);
      final shift = from - part.from;
      graph.add('${open(layer, layer.start, from, to, shift)},'
          'scale=$w:$h:flags=bicubic${media.kind == MediaKind.photo ? ':out_color_matrix=bt709' : ''},setsar=1,'
          'format=yuva420p[layer$number]');
      graph.add('[$under][layer$number]overlay=x=${rect.left.round()}:y=${rect.top.round()}:'
          "eof_action=repeat:enable='between(t\\,${moment(shift - 0.5)}\\,${moment(to - part.from - 0.5)})'[over$number]");
      under = 'over$number';
    }
    // A legenda conta o tempo do vídeo inteiro, não o deste pedaço.
    graph.add(captions == null ? '[$under]null[out]'
        : '[$under]setpts=(N+${part.from})/($fps*TB),'
          "subtitles=filename='${escapeFilterPath(captions)}':fontsdir='${escapeFilterPath(fonts!)}',"
          'setpts=N/($fps*TB)[out]');
    return [
      ...inputs, '-filter_complex', graph.join(';'), '-map', '[out]', '-an', '-frames:v', '${part.to - part.from}',
      '-r', fps, '-c:v', 'mpeg4', '-q:v', '3', '-pix_fmt', 'yuv420p', output,
    ];
  }

  List<CaptionBlock> get captionBlocks => !project.captions ? const [] : layoutCaptions(
    cues: [for (final placed in project.placedCues) placed.cue], look: project.look, video: canvas,
    measure: measureCaption);

  /// Faz o vídeo em [output]. [onProgress] vai de 0 a 1.
  Future<File> render(File output, {required void Function(double progress) onProgress,
    Future<Directory> Function()? fonts}) async {
    if (project.duration < shortestPiece) throw StateError('Coloque um vídeo, uma foto ou um áudio primeiro.');
    final work = Directory('${files.folder.path}/montagem');
    if (await work.exists()) await work.delete(recursive: true);
    await work.create(recursive: true);
    try {
      String? captions, fontFolder;
      final blocks = captionBlocks;
      if (blocks.isNotEmpty) {
        captions = '${work.path}/legendas.ass';
        await File(captions).writeAsString(writeAss(blocks, project.look, canvas));
        fontFolder = (await (fonts ?? () => installCaptionFont(project.look.font))()).path;
      }
      final sound = '${work.path}/som.wav';
      await files.mix(project, sound);

      final list = StringBuffer();
      for (final (index, part) in parts.indexed) {
        final path = '${work.path}/parte_$index.mp4';
        await files.tools.ffmpeg(argumentsFor(part, path, captions: captions, fonts: fontFolder),
          onFrames: (frames) => onProgress((0.97 * (part.from + min(frames, part.to - part.from)) / totalFrames).clamp(0, 0.97)));
        list.writeln("file '$path'");
        onProgress(0.97 * part.to / totalFrames);
      }
      final listFile = File('${work.path}/partes.txt');
      await listFile.writeAsString('$list');
      final joined = File('${work.path}/pronto.mp4');
      await files.tools.ffmpeg(['-f', 'concat', '-safe', '0', '-i', listFile.path, '-i', sound,
        '-map', '0:v:0', '-map', '1:a:0', '-c:v', 'copy', '-c:a', 'aac', '-b:a', '192k',
        '-movflags', '+faststart', joined.path]);

      final info = await files.tools.probe(joined.path);
      final seconds = double.tryParse('${(info?['format'] as Map?)?['duration']}');
      if (seconds == null || (seconds - totalFrames / rate.value).abs() > 0.5) {
        throw StateError('O vídeo saiu com o tamanho errado.');
      }
      await output.parent.create(recursive: true);
      await joined.rename(output.path);
      onProgress(1);
      return output;
    } finally {
      if (await work.exists()) await work.delete(recursive: true);
    }
  }
}
