import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../studio/media_tools.dart';
import 'device_bridge.dart';

enum MicrophoneStart { recording, denied, failed }

/// O microfone. No celular quem grava é o Android; nos testes, um de mentira.
abstract class Microphone {
  const Microphone();

  /// Começa a gravar no fim de [path]. Pede a permissão se ainda não tiver.
  Future<MicrophoneStart> start(String path);
  Future<void> stop();

  /// A altura do som agora, de 0 a 1, ou nulo se a gravação parou sozinha.
  Future<double?> level();
}

class PhoneMicrophone extends Microphone {
  const PhoneMicrophone();

  @override
  Future<MicrophoneStart> start(String path) async => switch (await DeviceBridge.startRecording(path)) {
    'gravando' => MicrophoneStart.recording,
    'negada' => MicrophoneStart.denied,
    _ => MicrophoneStart.failed,
  };

  @override
  Future<void> stop() => DeviceBridge.stopRecording();

  @override
  Future<double?> level() async {
    final value = await DeviceBridge.recordingLevel();
    return value == null || value < 0 ? null : (value / 32768).clamp(0, 1).toDouble();
  }
}

/// A gravação que está sendo feita. A voz crua fica guardada até a pessoa usar
/// ou jogar fora, mesmo se o app fechar no meio.
class VoiceTake {
  VoiceTake(this.folder, this.tools);
  final Directory folder;
  final MediaTools tools;

  /// 44100 amostras por segundo, de 2 bytes, como em VoiceRecorder.kt.
  static const _bytesPerSecond = 88200;

  static Future<VoiceTake> open(MediaTools tools) async =>
      VoiceTake(await Directory('${(await getApplicationSupportDirectory()).path}/gravacao').create(recursive: true), tools);

  File get _raw => File('${folder.path}/voz.pcm');
  String get path => _raw.path;

  Future<Duration> length() async => await _raw.exists()
      ? Duration(milliseconds: await _raw.length() * 1000 ~/ _bytesPerSecond) : Duration.zero;

  /// Fecha a gravação num arquivo comum, que o resto do app já sabe abrir.
  Future<File> finish() async {
    final file = File('${folder.path}/voz.m4a');
    await tools.ffmpeg(['-f', 's16le', '-ar', '44100', '-ac', '1', '-i', path, '-c:a', 'aac', '-b:a', '160k', file.path]);
    return file;
  }

  Future<void> discard() async {
    for (final file in [_raw, File('${folder.path}/voz.m4a')]) {
      if (await file.exists()) await file.delete();
    }
  }
}
