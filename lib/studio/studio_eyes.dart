import 'dart:io';
import 'dart:typed_data';

import '../services/gemini.dart';
import 'assembly.dart';
import 'sound_director.dart';
import 'studio_project.dart';

/// Quem olha o vídeo: acha o assunto das fotos e dirige os efeitos sonoros pelas cenas.
/// Nos testes, alguém de mentira.
abstract class StudioEyes {
  /// Verdadeiro se a pessoa tem a chave e deixou mandar imagens do vídeo.
  Future<bool> get open;
  Future<List<Focus?>> look(List<Uint8List> photos);

  /// Assiste ao [video] já cortado em alta taxa de quadros ([fps]) e escolhe os
  /// efeitos sonoros com tempo exato, camadas e volume equilibrado.
  Future<List<PlannedSound>> directSounds(
    File video, {
    required StudioProject project,
    required double fps,
    String? style,
  });

  void cancel();
}

/// O Gemini, com a chave da pessoa.
class GeminiEyes implements StudioEyes {
  Gemini? _gemini;

  @override
  Future<bool> get open async {
    final settings = await GeminiSettings.load();
    return settings.hasKey && settings.pictures == true;
  }

  @override
  Future<List<Focus?>> look(List<Uint8List> photos) async {
    final gemini = _gemini = Gemini((await GeminiSettings.load()).key);
    try {
      return await gemini.look(photos);
    } finally {
      gemini.close();
      _gemini = null;
    }
  }

  @override
  Future<List<PlannedSound>> directSounds(
    File video, {
    required StudioProject project,
    required double fps,
    String? style,
  }) async {
    final gemini = _gemini = Gemini((await GeminiSettings.load()).key);
    try {
      final answers = await gemini.watchVideoWindows(
        video,
        duration: project.duration,
        fps: fps,
        promptFor: (from, to, window, total) => soundDirectionPrompt(
          project,
          from: from,
          to: to,
          window: window,
          totalWindows: total,
          fps: fps,
          style: style,
        ),
        schema: soundDirectionSchema,
      );
      return plannedSoundsFromAi(
        answers,
        project.duration,
        windows: Gemini.videoWindows(project.duration),
      );
    } finally {
      gemini.close();
      _gemini = null;
    }
  }

  @override
  void cancel() => _gemini?.close();
}
