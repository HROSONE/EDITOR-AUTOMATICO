import 'dart:async';

import 'package:ffmpeg_kit_flutter_new_video/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/return_code.dart';

/// Quem roda o FFmpeg. No celular é o do app; nos testes, o do computador.
abstract class MediaTools {
  const MediaTools();

  /// [onFrames] recebe quantos quadros já saíram.
  Future<void> ffmpeg(List<String> arguments, {void Function(int frames)? onFrames});

  /// As faixas do arquivo, ou nulo se ele não abrir.
  Future<Map<dynamic, dynamic>?> probe(String path);

  /// Para o que estiver rodando por aqui.
  void cancel();
}

class CanceledWork implements Exception {
  const CanceledWork();
}

class PhoneMediaTools extends MediaTools {
  final _running = <int>{};
  bool _canceled = false;

  @override
  Future<void> ffmpeg(List<String> arguments, {void Function(int frames)? onFrames}) async {
    _canceled = false;
    final done = Completer<void>();
    final session = await FFmpegKit.executeWithArgumentsAsync(['-hide_banner', '-nostdin', '-y', ...arguments],
      (session) async {
        final code = await session.getReturnCode();
        if (_canceled || ReturnCode.isCancel(code)) {
          done.completeError(const CanceledWork());
        } else if (ReturnCode.isSuccess(code)) {
          done.complete();
        } else {
          final log = (await session.getOutput() ?? '').trim();
          done.completeError(StateError(log.length > 600 ? log.substring(log.length - 600) : log));
        }
      }, null, onFrames == null ? null : (statistics) => onFrames(statistics.getVideoFrameNumber()));
    final id = session.getSessionId();
    if (id != null) _running.add(id);
    try {
      await done.future;
    } finally {
      _running.remove(id);
    }
  }

  @override
  Future<Map<dynamic, dynamic>?> probe(String path) async =>
      (await FFprobeKit.getMediaInformation(path)).getMediaInformation()?.getAllProperties();

  @override
  void cancel() {
    _canceled = true;
    for (final id in _running) {
      FFmpegKit.cancel(id);
    }
  }
}
