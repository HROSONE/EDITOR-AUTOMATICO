import 'package:flutter_test/flutter_test.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:editor_automatico/studio/media_tools.dart';

/// O FFmpeg do computador, para testar a montagem sem um celular.
class HostMediaTools extends MediaTools {
  static final available = () {
    try {
      return Process.runSync('ffmpeg', ['-version']).exitCode == 0;
    } on ProcessException {
      return false;
    }
  }();

  @override
  Future<void> ffmpeg(List<String> arguments, {void Function(int frames)? onFrames}) async {
    final result = await Process.run('ffmpeg', ['-hide_banner', '-nostdin', '-y', '-v', 'error', ...arguments]);
    if (result.exitCode != 0) throw StateError('${result.stderr}\n${arguments.join(' ')}');
  }

  @override
  Future<Map<dynamic, dynamic>?> probe(String path) async {
    final result = await Process.run('ffprobe', ['-v', 'error', '-of', 'json', '-show_format', '-show_streams', path]);
    return result.exitCode == 0 ? jsonDecode('${result.stdout}') as Map : null;
  }

  @override
  void cancel() {}

  /// A cor média de cada quadro num pedaço da tela, de 0 a 1.
  static List<List<int>> colors(String path, {double x = 0.5, double y = 0.5, double size = 0.04}) {
    final result = Process.runSync('ffmpeg', ['-v', 'error', '-i', path, '-vf',
      'crop=iw*$size:ih*$size:(iw-ow)*$x:(ih-oh)*$y,scale=1:1:flags=area', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-'],
      stdoutEncoding: null);
    final bytes = result.stdout as List<int>;
    return [for (var i = 0; i + 2 < bytes.length; i += 3) bytes.sublist(i, i + 3)];
  }

  static Int16List samples(String path) {
    final result = Process.runSync('ffmpeg', ['-v', 'error', '-i', path, '-ac', '1', '-ar', '48000',
      '-f', 's16le', '-'], stdoutEncoding: null);
    return Uint8List.fromList(result.stdout as List<int>).buffer.asInt16List();
  }
}

/// Um teste que usa os programas do computador. O `runAsync` sozinho engole a
/// falha de um `test` comum; aqui ela volta para quem está testando.
Future<void> Function() onMachine(Future<void> Function() body) => () async {
  Object? error;
  StackTrace? stack;
  await TestWidgetsFlutterBinding.instance.runAsync(() async {
    try {
      await body();
    } catch (caught, trace) {
      error = caught;
      stack = trace;
    }
  });
  if (error case final failure?) Error.throwWithStackTrace(failure, stack!);
};
