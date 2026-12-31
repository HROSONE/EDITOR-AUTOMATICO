import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import '../services/edit_timeline.dart';
import 'media_tools.dart';
import 'sound_mix.dart';
import 'studio_project.dart';

/// Onde cada coisa de um projeto fica guardada, e como um arquivo entra nele.
class StudioFiles {
  StudioFiles(this.folder, this.tools);
  final Directory folder;
  final MediaTools tools;

  File get projectFile => File('${folder.path}/studio.json');
  File get mixFile => File('${folder.path}/som_do_video.wav');
  String pathOf(StudioMedia media) => '${folder.path}/midia/${media.file}';
  String wavOf(StudioMedia media) => '${folder.path}/som/${media.id}.wav';
  Directory speechFolder(StudioMedia media) => Directory('${folder.path}/fala/${media.id}');
  Directory thumbsOf(StudioMedia media) => Directory('${folder.path}/miniaturas/${media.id}');

  Future<StudioProject?> load() async {
    if (!await projectFile.exists()) return null;
    return StudioProject.fromJson(Map<String, dynamic>.from(jsonDecode(await projectFile.readAsString()) as Map));
  }

  /// Escreve do lado e troca, para o projeto nunca ficar pela metade.
  Future<void> save(StudioProject project) async {
    await folder.create(recursive: true);
    final temporary = File('${projectFile.path}.tmp');
    await temporary.writeAsString(jsonEncode(project.toJson()), flush: true);
    await temporary.rename(projectFile.path);
  }

  /// Traz um arquivo escolhido para dentro do projeto e prepara o som dele.
  Future<StudioMedia> bring(String path, String name, {bool soundOnly = false}) async {
    final id = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final extension = RegExp(r'\.([a-zA-Z0-9]{1,5})$').firstMatch(name)?.group(1)?.toLowerCase() ??
        RegExp(r'\.([a-zA-Z0-9]{1,5})$').firstMatch(path)?.group(1)?.toLowerCase() ?? 'bin';
    await Directory('${folder.path}/midia').create(recursive: true);
    if (!soundOnly && _photos.contains(extension)) return _bringPhoto(path, name, id);

    final info = await tools.probe(path);
    final streams = [for (final item in (info?['streams'] as List?) ?? const []) item as Map];
    final hasSound = streams.any((stream) => stream['codec_type'] == 'audio');
    final picture = soundOnly ? null : streams.where((stream) => stream['codec_type'] == 'video' &&
        (stream['disposition'] as Map?)?['attached_pic'] != 1).firstOrNull;
    if (picture == null && !hasSound) {
      if (!soundOnly) {
        // Uma foto com um nome diferente dos de costume.
        try {
          return await _bringPhoto(path, name, id);
        } on Object {
          // Não era foto: segue para o aviso.
        }
      }
      throw StateError('Não consegui abrir “$name”. Tente com outro arquivo.');
    }
    final seconds = double.tryParse('${picture?['duration']}') ?? double.tryParse('${(info?['format'] as Map?)?['duration']}');
    if (seconds == null || seconds < 0.1) throw StateError('“$name” é curto demais ou veio com defeito.');

    final size = picture == null ? (0, 0) : await _uprightSize(path, id, picture);
    final file = '$id.$extension';
    await _move(path, '${folder.path}/midia/$file');
    final media = StudioMedia(
      id: id, kind: picture == null ? MediaKind.sound : MediaKind.video, file: file, name: name,
      duration: Duration(milliseconds: (seconds * 1000).floor()), width: size.$1, height: size.$2,
      rate: picture?['avg_frame_rate'] as String?, hasSound: hasSound);
    if (hasSound) {
      final wav = File(wavOf(media));
      await wav.parent.create(recursive: true);
      // O som fica alinhado com a imagem mesmo quando ele começa um pouco depois.
      await tools.ffmpeg(['-i', pathOf(media), '-map', '0:a:0', '-vn', '-af', 'aresample=async=1:first_pts=0',
        '-ac', '2', '-ar', '$soundRate', '-c:a', 'pcm_s16le', '-fflags', '+bitexact', wav.path]);
    }
    return media;
  }

  static const _photos = {'jpg', 'jpeg', 'png', 'webp', 'heic', 'heif', 'gif', 'bmp'};

  /// A foto é guardada em pé e num tamanho que o celular aguenta. Quem lê é o
  /// próprio Android, que entende também os formatos que o FFmpeg não entende.
  Future<StudioMedia> _bringPhoto(String path, String name, String id) async {
    const largest = 2160;
    final buffer = await ui.ImmutableBuffer.fromFilePath(path);
    final codec = await ui.instantiateImageCodecWithSize(buffer, getTargetSize: (width, height) {
      final scale = largest / (width > height ? width : height);
      return scale >= 1 ? ui.TargetImageSize(width: width, height: height)
          : ui.TargetImageSize(width: (width * scale).round(), height: (height * scale).round());
    });
    final image = (await codec.getNextFrame()).image;
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final media = StudioMedia(id: id, kind: MediaKind.photo, file: '$id.png', name: name,
      duration: const Duration(minutes: 10), width: image.width, height: image.height);
    await File(pathOf(media)).writeAsBytes(png!.buffer.asUint8List(), flush: true);
    image.dispose();
    codec.dispose();
    return media;
  }

  /// O celular costuma gravar deitado e só anotar no arquivo que é para girar.
  /// Nem todo aparelho conta essa anotação, então a medida vem de um quadro já
  /// girado pelo FFmpeg, que é como o vídeo pronto vai sair.
  Future<(int, int)> _uprightSize(String path, String id, Map<dynamic, dynamic> stream) async {
    final frame = File('${folder.path}/midia/$id-medida.jpg');
    try {
      await tools.ffmpeg(['-i', path, '-map', '0:v:0', '-frames:v', '1', '-q:v', '10', frame.path]);
      final streams = (await tools.probe(frame.path))?['streams'] as List?;
      final seen = streams?.firstOrNull as Map?;
      final width = (seen?['width'] as num?)?.toInt() ?? 0, height = (seen?['height'] as num?)?.toInt() ?? 0;
      if (width > 0 && height > 0) return (width, height);
    } on StateError {
      // Fica a medida anotada no arquivo.
    } finally {
      if (await frame.exists()) await frame.delete();
    }
    return ((stream['width'] as num?)?.toInt() ?? 0, (stream['height'] as num?)?.toInt() ?? 0);
  }

  /// O arquivo escolhido chega como uma cópia temporária: basta mudar de pasta.
  static Future<void> _move(String from, String to) async {
    try {
      await File(from).rename(to);
    } on FileSystemException {
      await File(from).copy(to);
    }
  }

  /// O desenho do som, feito uma vez e guardado.
  Future<Uint8List> waveOf(StudioMedia media) async {
    final file = File('${folder.path}/ondas/${media.id}');
    if (await file.exists()) return file.readAsBytes();
    final wave = await soundWave(wavOf(media));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(wave);
    return wave;
  }

  /// De quanto em quanto tempo há uma imagem do vídeo na linha do tempo.
  static Duration thumbStep(StudioMedia media) =>
      Duration(seconds: (media.duration.inSeconds / 90).ceil().clamp(1, 3600).toInt());

  /// As imagens pequenas de um vídeo ou de uma foto.
  Future<List<File>> thumbs(StudioMedia media) async {
    final folder = thumbsOf(media);
    final ready = File('${folder.path}/pronto');
    if (!await ready.exists()) {
      await folder.create(recursive: true);
      if (media.kind == MediaKind.photo) {
        await tools.ffmpeg(['-i', pathOf(media), '-vf', 'scale=-2:160', '-frames:v', '1', '-q:v', '5',
          '${folder.path}/0001.jpg']);
      } else {
        // Só os quadros completos do arquivo: dezenas de vezes mais rápido. Há vídeo
        // com um só, no começo, e a última imagem se repete até o fim.
        final step = thumbStep(media).inSeconds, seconds = (media.duration.inMilliseconds / 1000).ceil();
        await tools.ffmpeg(['-skip_frame', 'nokey', '-i', pathOf(media), '-an', '-sn',
          '-vf', 'scale=-2:160,tpad=stop_mode=clone:stop_duration=$seconds,fps=1/$step:start_time=0:round=near',
          '-frames:v', '${(seconds / step).ceil()}', '-q:v', '5',
          '${folder.path}/%04d.jpg']);
      }
      await ready.writeAsString('');
    }
    return [
      await for (final item in folder.list())
        if (item is File && item.path.endsWith('.jpg')) item,
    ]..sort((a, b) => a.path.compareTo(b.path));
  }

  /// Uma foto pequena de como o arquivo está em [at].
  Future<Uint8List> glimpse(StudioMedia media, Duration at) async {
    final file = File('${folder.path}/olhada.jpg');
    try {
      await tools.ffmpeg([
        if (media.kind == MediaKind.video) ...['-ss', (at.inMilliseconds / 1000).toStringAsFixed(3)],
        '-i', pathOf(media), '-map', '0:v:0', '-frames:v', '1',
        '-vf', 'scale=512:512:force_original_aspect_ratio=decrease', '-q:v', '6', file.path]);
      return await file.readAsBytes();
    } finally {
      if (await file.exists()) await file.delete();
    }
  }

  /// Faz um vídeo leve e fiel à linha do tempo já cortada (com a imagem a [fps]
  /// quadros por segundo e o som limpo sincronizado), para o Gemini enxergar cada
  /// ação no instante exato. Quem chamou deve apagar o arquivo quando terminar.
  Future<File> watchVideo(
    StudioProject project, {
    required double fps,
    String? excludeSoundPrefix,
    void Function(double progress)? onProgress,
  }) async {
    if (project.duration <= Duration.zero) throw StateError('O vídeo está vazio.');
    int frameAt(Duration time) => (time.inMicroseconds * fps / Duration.microsecondsPerSecond).round();
    final totalFrames = max(1, frameAt(project.duration));
    final canvas = project.canvas;
    final scale = 288 / min(canvas.width, canvas.height);
    final width = max(64, (canvas.width * scale / 2).round() * 2);
    final height = max(64, (canvas.height * scale / 2).round() * 2);
    final fpsStr = fps == fps.roundToDouble() ? '${fps.round()}' : fps.toStringAsFixed(3);

    final work = Directory('${folder.path}/olhada_tmp_${DateTime.now().microsecondsSinceEpoch}');
    await work.create(recursive: true);
    try {
      final clean = excludeSoundPrefix == null ? project : project.copyWith(sounds: [
        for (final sound in project.sounds) if (!sound.id.startsWith(excludeSoundPrefix)) sound,
      ]);
      final soundPath = '${work.path}/som.wav';
      await mix(clean, soundPath);

      final list = StringBuffer();
      var partIndex = 0;
      var covered = 0;

      List<({int from, int count})> runsOf(List<TimeRange> keep, Duration start, int from, int to) {
        final result = <({int from, int count})>[];
        var at = start;
        var used = 0;
        for (final range in keep) {
          final first = frameAt(at);
          at += range.duration;
          final last = frameAt(at);
          final begin = max(first, from);
          final count = min(last, to) - begin;
          if (count <= 0) continue;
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

      for (final placed in project.placedClips) {
        final clip = placed.clip;
        final media = project.mediaOf(clip);
        final from = frameAt(placed.start);
        final to = frameAt(placed.start + clip.duration);
        if (to <= from) continue;
        final shape = clip.fill
            ? 'force_original_aspect_ratio=increase,crop=$width:$height'
            : 'force_original_aspect_ratio=decrease:force_divisible_by=2,pad=$width:$height:(ow-iw)/2:(oh-ih)/2:black';

        if (media.kind == MediaKind.photo) {
          final partPath = '${work.path}/p_${partIndex++}.mp4';
          final count = to - from;
          await tools.ffmpeg([
            '-loop', '1', '-framerate', fpsStr, '-i', pathOf(media),
            '-vf', 'scale=$width:$height:flags=bilinear:out_color_matrix=bt709:$shape,setsar=1,format=yuv420p',
            '-an', '-frames:v', '$count', '-r', fpsStr, '-c:v', 'mpeg4', '-q:v', '8', '-pix_fmt', 'yuv420p', partPath,
          ]);
          list.writeln("file '$partPath'");
          covered = to;
          onProgress?.call((0.92 * covered / totalFrames).clamp(0.0, 0.92));
          continue;
        }

        final allRuns = runsOf(clip.shown, placed.start, from, to);
        var chunkFrom = from;
        for (var i = 0; i < allRuns.length; i += 40) {
          final chunkRuns = allRuns.skip(i).take(40).toList();
          final chunkCount = chunkRuns.fold(0, (sum, run) => sum + run.count);
          final chunkTo = i + 40 >= allRuns.length ? to : chunkFrom + chunkCount;
          final count = chunkTo - chunkFrom;
          if (count <= 0) continue;
          final speed = clip.speed;
          final lead = speed == 1 ? 1 : 1 + (fps / (pickFrameRate(media.rate).value * speed)).ceil();
          final base = max(0, chunkRuns.first.from - lead);
          final chosen = [
            for (final run in chunkRuns) 'between(n\\,${run.from - base}\\,${run.from - base + run.count - 1})',
          ].join('+');
          final partPath = '${work.path}/p_${partIndex++}.mp4';
          await tools.ffmpeg([
            if (base > 0) ...['-ss', ((base - 0.25) / fps * speed).toStringAsFixed(6)],
            '-i', pathOf(media),
            '-vf', "${speed == 1 ? '' : 'setpts=PTS/$speed,'}fps=$fpsStr:start_time=0,"
                "select='${chosen.isEmpty ? 1 : chosen}',setpts=N/($fpsStr*TB),"
                'scale=$width:$height:flags=bilinear:$shape,setsar=1,format=yuv420p,tpad=stop=-1:stop_mode=clone',
            '-an', '-frames:v', '$count', '-r', fpsStr, '-c:v', 'mpeg4', '-q:v', '8', '-pix_fmt', 'yuv420p', partPath,
          ]);
          list.writeln("file '$partPath'");
          chunkFrom = chunkTo;
          covered = chunkTo;
          onProgress?.call((0.92 * covered / totalFrames).clamp(0.0, 0.92));
        }
      }

      if (covered < totalFrames) {
        final partPath = '${work.path}/p_${partIndex++}.mp4';
        await tools.ffmpeg([
          '-f', 'lavfi', '-i', 'color=black:s=${width}x$height:r=$fpsStr',
          '-an', '-frames:v', '${totalFrames - covered}', '-r', fpsStr, '-c:v', 'mpeg4', '-q:v', '8', '-pix_fmt', 'yuv420p',
          partPath,
        ]);
        list.writeln("file '$partPath'");
      }

      final listFile = File('${work.path}/partes.txt');
      await listFile.writeAsString('$list');
      final outFile = File('${folder.path}/olhada_${DateTime.now().microsecondsSinceEpoch}.mp4');
      await tools.ffmpeg([
        '-f', 'concat', '-safe', '0', '-i', listFile.path, '-i', soundPath,
        '-map', '0:v:0', '-map', '1:a:0', '-c:v', 'copy', '-c:a', 'aac', '-b:a', '64k', '-ac', '1',
        '-shortest', '-movflags', '+faststart', outFile.path,
      ]);
      onProgress?.call(1);
      return outFile;
    } finally {
      if (await work.exists()) await work.delete(recursive: true);
    }
  }

  /// O som do vídeo inteiro, igual na prévia e no vídeo pronto.
  Future<void> mix(StudioProject project, String output) async {
    await _stretch(project);
    await mixSound(planSound(project, wavOf), project.duration, output);
  }

  Future<void> _stretching = Future.value();

  /// Faz os sons que mudaram de velocidade e apaga os que ninguém usa mais.
  Future<void> _stretch(StudioProject project) {
    final work = _stretching.then((_) async {
      final home = Directory('${folder.path}/$stretchFolder');
      final wanted = stretchesOf(project, wavOf);
      if (await home.exists()) {
        final paths = {for (final stretch in wanted) stretch.path};
        await for (final old in home.list()) {
          if (!paths.contains(old.path)) await old.delete();
        }
      } else if (wanted.isEmpty) {
        return;
      }
      await home.create(recursive: true);
      for (final stretch in wanted) {
        if (await File(stretch.path).exists()) continue;
        final making = '${stretch.path}.fazendo';
        await tools.ffmpeg(stretch.arguments(making));
        await File(making).rename(stretch.path);
      }
    });
    _stretching = work.then((_) {}, onError: (_) {});
    return work;
  }
}
