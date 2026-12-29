import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import '../services/edit_timeline.dart';
import '../services/speech_engine.dart';
import 'studio_project.dart';

/// Todo som do projeto é guardado assim: 48 mil amostras por segundo, em estéreo,
/// com 16 bits. Juntar tudo vira uma soma, sem depender do FFmpeg.
const soundRate = 48000;
const _frameBytes = 4;

/// Um trecho de um som e a hora em que ele toca.
class SoundPiece {
  const SoundPiece({required this.path, required this.from, required this.length, required this.at,
    required this.volume, required this.fadeIn, required this.fadeOut});
  final String path;

  /// Em amostras.
  final int from;
  final int length;
  final int at;
  final double volume;

  /// Falso quando o trecho continua o anterior: aí não há emenda para suavizar.
  final bool fadeIn;
  final bool fadeOut;
}

int _samples(Duration value) => (value.inMicroseconds * soundRate / Duration.microsecondsPerSecond).round();

/// O som de um arquivo já na velocidade do vídeo, com a voz no tom de sempre. Ele
/// é feito em blocos de meio minuto, para puxar uma borda não refazer nada.
class Stretch {
  const Stretch._(this.source, this.path, this.speed, this.from, this.to);

  factory Stretch.of(StudioItem item, String wav) {
    final from = item.keep.first.start.inSeconds ~/ _block * _block;
    final to = (item.keep.last.end.inMilliseconds / (_block * 1000)).ceil() * _block;
    final file = File(wav);
    final name = file.uri.pathSegments.last.replaceAll('.wav', '');
    return Stretch._(wav, '${file.parent.parent.path}/$stretchFolder/$name-${(item.speed * 1000).round()}-$from-$to.wav',
      item.speed, from, to);
  }

  static const _block = 30;
  final String source;
  final String path;
  final double speed;

  /// Em segundos do arquivo de origem.
  final int from;
  final int to;

  Duration get start => Duration(seconds: from) * (1 / speed);

  /// O FFmpeg estica de uma vez só até o dobro ou a metade.
  List<double> get _steps => speed > 2 || speed < 0.5 ? [sqrt(speed), sqrt(speed)] : [speed];

  /// Esticado, o som sai um pouquinho adiantado. Isto põe ele no lugar.
  int get _delay {
    var late = 0.0;
    for (final step in _steps) {
      late = (late + 21) / step;
    }
    return late.round();
  }

  List<String> arguments(String output) => [
    '-ss', '$from', '-t', '${to - from}', '-i', source,
    '-af', [for (final step in _steps) 'atempo=${step.toStringAsFixed(6)}', 'adelay=$_delay:all=1'].join(','),
    '-ac', '2', '-ar', '$soundRate', '-c:a', 'pcm_s16le', '-fflags', '+bitexact', '-f', 'wav', output,
  ];
}

const stretchFolder = 'ritmo';

/// Os sons esticados de que o projeto precisa.
List<Stretch> stretchesOf(StudioProject project, String Function(StudioMedia media) wavOf) => {
  for (final item in <StudioItem>[...project.clips, ...project.layers])
    if (item.speed != 1 && item.volume > 0 && project.mediaOf(item).hasSound)
      if (Stretch.of(item, wavOf(project.mediaOf(item))) case final stretch) stretch.path: stretch,
}.values.toList();

/// Os sons do projeto, na ordem em que tocam.
List<SoundPiece> planSound(StudioProject project, String Function(StudioMedia media) wavOf) {
  final pieces = <SoundPiece>[];
  void add(StudioItem item, Duration start) {
    final media = project.mediaOf(item);
    if (!media.hasSound || item.volume <= 0) return;
    final stretch = item.speed == 1 ? null : Stretch.of(item, wavOf(media));
    final path = stretch?.path ?? wavOf(media);
    final zero = stretch?.start ?? Duration.zero;
    var at = start;
    for (final TimeRange range in item.shown) {
      final from = _samples(range.start - zero);
      final begins = _samples(at);
      at += range.duration;
      final length = _samples(at) - begins;
      if (length <= 0) continue;
      final last = pieces.lastOrNull;
      final continues = last != null && last.path == path && last.volume == item.volume &&
          (last.from + last.length - from).abs() <= 2 && (last.at + last.length - begins).abs() <= 2;
      if (continues) {
        pieces.last = SoundPiece(path: path, from: last.from, length: begins + length - last.at, at: last.at,
          volume: item.volume, fadeIn: true, fadeOut: true);
      } else {
        pieces.add(SoundPiece(path: path, from: from, length: length, at: begins,
          volume: item.volume, fadeIn: true, fadeOut: true));
      }
    }
  }
  for (final placed in project.placedClips) {
    add(placed.clip, placed.start);
  }
  for (final item in <FloatingItem>[...project.sounds, ...project.layers]) {
    add(item, item.start);
  }
  return pieces;
}

/// Soma os trechos num WAV com a duração do vídeo.
Future<void> mixSound(List<SoundPiece> pieces, Duration total, String output) =>
    Isolate.run(() => _mix(pieces, _samples(total), output));

void _mix(List<SoundPiece> pieces, int total, String output) {
  final temporary = File('$output.tmp');
  final out = temporary.openSync(mode: FileMode.write);
  final sources = <String, _Wav>{};
  try {
    out.writeFromSync(wavHeader(total * _frameBytes, rate: soundRate, channels: 2));
    const block = soundRate;
    final fade = _samples(audioFade);
    final sum = Float32List(block * 2);
    for (var start = 0; start < total; start += block) {
      final size = min(block, total - start);
      sum.fillRange(0, sum.length, 0);
      for (final piece in pieces) {
        final from = max(piece.at, start);
        final to = min(piece.at + piece.length, start + size);
        if (to <= from) continue;
        final source = sources.putIfAbsent(piece.path, () => _Wav(piece.path));
        final data = source.read(piece.from + from - piece.at, to - from);
        final edge = min(fade, piece.length ~/ 2);
        for (var i = 0; i < data.length ~/ 2; i++) {
          final inside = from + i - piece.at;
          var gain = piece.volume / 32768;
          if (piece.fadeIn && inside < edge) gain *= inside / edge;
          final left = piece.length - 1 - inside;
          if (piece.fadeOut && left < edge) gain *= left / edge;
          final at = (from - start + i) * 2;
          sum[at] += data[i * 2] * gain;
          sum[at + 1] += data[i * 2 + 1] * gain;
        }
      }
      final result = Int16List(size * 2);
      for (var i = 0; i < result.length; i++) {
        result[i] = (_soft(sum[i]) * 32767).round();
      }
      out.writeFromSync(result.buffer.asUint8List());
    }
  } finally {
    out.closeSync();
    for (final source in sources.values) {
      source.close();
    }
  }
  temporary.renameSync(output);
}

/// Dois sons altos juntos passariam do máximo e chiariam. Perto do teto o volume
/// vai subindo cada vez menos.
double _soft(double value) {
  const knee = 0.85;
  final size = value.abs();
  if (size <= knee) return value;
  final pressed = knee + (1 - knee) * (1 - exp(-(size - knee) / (1 - knee)));
  return value.isNegative ? -pressed : pressed;
}

class _Wav {
  _Wav(String path) : _file = File(path).openSync() {
    final head = _file.readSync(min(4096, _file.lengthSync()));
    var at = 12;
    final view = ByteData.sublistView(head);
    while (at + 8 <= head.length && String.fromCharCodes(head, at, at + 4) != 'data') {
      at += 8 + view.getUint32(at + 4, Endian.little);
    }
    _data = at + 8;
  }
  final RandomAccessFile _file;
  late final int _data;

  Int16List read(int from, int count) {
    _file.setPositionSync(_data + from * _frameBytes);
    final bytes = _file.readSync(count * _frameBytes);
    final whole = bytes.length ~/ _frameBytes * _frameBytes;
    return Uint8List.fromList(bytes.sublist(0, whole)).buffer.asInt16List();
  }

  void close() => _file.closeSync();
}

Uint8List wavHeader(int bytes, {required int rate, required int channels}) {
  final view = ByteData(44);
  void text(int at, String value) {
    for (final (i, code) in value.codeUnits.indexed) {
      view.setUint8(at + i, code);
    }
  }
  text(0, 'RIFF');
  view.setUint32(4, 36 + bytes, Endian.little);
  text(8, 'WAVEfmt ');
  view.setUint32(16, 16, Endian.little);
  view.setUint16(20, 1, Endian.little);
  view.setUint16(22, channels, Endian.little);
  view.setUint32(24, rate, Endian.little);
  view.setUint32(28, rate * channels * 2, Endian.little);
  view.setUint16(32, channels * 2, Endian.little);
  view.setUint16(34, 16, Endian.little);
  text(36, 'data');
  view.setUint32(40, bytes, Endian.little);
  return view.buffer.asUint8List();
}

/// Quantas barrinhas do desenho do som cabem em um segundo.
const wavesPerSecond = 40;

/// O desenho do som: o ponto mais alto de cada pedacinho, de 0 a 255.
Future<Uint8List> soundWave(String wav) => Isolate.run(() {
  final source = _Wav(wav);
  try {
    const step = soundRate ~/ wavesPerSecond;
    final result = BytesBuilder();
    for (var at = 0;; at += step * wavesPerSecond) {
      final data = source.read(at, step * wavesPerSecond);
      for (var i = 0; i < data.length; i += step * 2) {
        var top = 0;
        for (var j = i; j < min(i + step * 2, data.length); j += 2) {
          final size = data[j].abs();
          if (size > top) top = size;
        }
        // A raiz deixa a fala baixa aparecer no desenho.
        result.addByte((sqrt(min(top, 32767) / 32767) * 255).round());
      }
      if (data.length < step * wavesPerSecond * 2) break;
    }
    return result.takeBytes();
  } finally {
    source.close();
  }
});
