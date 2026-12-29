import 'dart:io';

import '../services/edit_timeline.dart';
import '../services/narration_service.dart';
import '../services/retakes.dart';
import '../services/speech_engine.dart';
import '../services/transcription_models.dart';
import 'media_tools.dart';
import 'studio_files.dart';
import 'studio_project.dart';

/// Quem ouve os arquivos do projeto: acha as pausas e escreve o que foi falado.
abstract class StudioEars {
  Future<Narration> findSpeech(StudioMedia media, CutPace pace, StageCallback onStage, ProgressCallback onProgress);

  /// Escreve a fala e acha as frases repetidas. Com [repeatsOnly], só acha as
  /// repetidas, que é bem mais rápido, e o texto fica de rascunho.
  Future<Recognition> write(StudioMedia media, Narration heard, TranscriptionModel model, StageCallback onStage,
    ProgressCallback onProgress, {required bool repeatsOnly});

  /// O que a pessoa deve saber sobre a última escuta.
  String? get notice;
  void cancel();
}

class PhoneEars implements StudioEars {
  PhoneEars(this.files);
  final StudioFiles files;
  final _engine = SpeechEngine();
  // Separado do resto do editor: parar de ouvir não para um vídeo sendo montado.
  final _tools = PhoneMediaTools();

  @override
  String? get notice => _engine.notice;

  @override
  void cancel() {
    _engine.cancel(sound: false);
    _tools.cancel();
  }

  /// Sai do som já alinhado com a imagem, para o corte cair no lugar certo.
  Future<File> _sound(StudioMedia media, Directory folder) async {
    final wav = File('${folder.path}/audio_16k_mono.wav');
    await _tools.ffmpeg(['-i', files.wavOf(media), '-vn', '-ac', '1', '-ar', '16000', '-c:a', 'pcm_s16le', wav.path]);
    return wav;
  }

  @override
  Future<Narration> findSpeech(StudioMedia media, CutPace pace, StageCallback onStage,
    ProgressCallback onProgress) async {
    _engine.begin();
    final folder = await files.speechFolder(media).create(recursive: true);
    onStage('Preparando o som…');
    final wav = await _sound(media, folder);
    final speech = await _engine.findSpeech(wav, onStage, onProgress);
    return Narration(speech: speech, pace: pace, timeline: speech.isEmpty
        ? EditTimeline(sourceDuration: media.duration, keepRanges: [TimeRange(Duration.zero, media.duration)])
        : EditTimeline.fromSpeech(sourceDuration: media.duration, speechRanges: speech, pace: pace));
  }

  @override
  Future<Recognition> write(StudioMedia media, Narration heard, TranscriptionModel model, StageCallback onStage,
    ProgressCallback onProgress, {required bool repeatsOnly}) async {
    _engine.begin();
    final folder = await files.speechFolder(media).create(recursive: true);
    onStage('Preparando o som…');
    final wav = await _sound(media, folder);
    return repeatsOnly
        ? _engine.findRepeats(wav, heard.speech, folder, model, onStage, onProgress)
        : _engine.recognize(wav, heard.speech, folder, model, onStage, onProgress,
            known: heard.draft ? heard.retakes : null);
  }
}

/// Tira ou mantém todas as frases repetidas.
extension AllRetakes on Narration {
  Narration withAllRetakes({required bool removed}) {
    var result = this;
    for (final (index, Retake retake) in (retakes ?? const <Retake>[]).indexed) {
      if (retake.removed != removed) result = result.withRetake(index, removed: removed);
    }
    return result;
  }
}
