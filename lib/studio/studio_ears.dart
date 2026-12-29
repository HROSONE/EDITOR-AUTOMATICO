import '../services/edit_timeline.dart';
import '../services/narration_service.dart';
import '../services/retakes.dart';
import '../services/speech_engine.dart';
import '../services/transcription_models.dart';
import 'studio_files.dart';
import 'studio_project.dart';

/// Quem ouve os arquivos do projeto: acha as pausas e escreve o que foi falado.
abstract class StudioEars {
  Future<Narration> findSpeech(StudioMedia media, CutPace pace, StageCallback onStage, ProgressCallback onProgress);

  /// Escreve a fala e acha as frases repetidas.
  Future<Narration> write(StudioMedia media, Narration heard, TranscriptionModel model, StageCallback onStage,
    ProgressCallback onProgress);
  void cancel();
}

class PhoneEars implements StudioEars {
  PhoneEars(this.files);
  final StudioFiles files;
  final _engine = SpeechEngine();

  @override
  void cancel() => _engine.cancel();

  @override
  Future<Narration> findSpeech(StudioMedia media, CutPace pace, StageCallback onStage,
    ProgressCallback onProgress) async {
    _engine.begin();
    final folder = await files.speechFolder(media).create(recursive: true);
    onStage('Preparando o som…');
    // Sai do som já alinhado com a imagem, para o corte cair no lugar certo.
    final wav = await _engine.extractSound(files.wavOf(media), folder);
    final speech = await _engine.findSpeech(wav, onStage, onProgress);
    return Narration(speech: speech, pace: pace, timeline: speech.isEmpty
        ? EditTimeline(sourceDuration: media.duration, keepRanges: [TimeRange(Duration.zero, media.duration)])
        : EditTimeline.fromSpeech(sourceDuration: media.duration, speechRanges: speech, pace: pace));
  }

  @override
  Future<Narration> write(StudioMedia media, Narration heard, TranscriptionModel model, StageCallback onStage,
    ProgressCallback onProgress) async {
    _engine.begin();
    final folder = await files.speechFolder(media).create(recursive: true);
    onStage('Preparando o som…');
    final wav = await _engine.extractSound(files.wavOf(media), folder);
    return heard.withRecognition(await _engine.recognize(wav, heard.speech, folder, model, onStage, onProgress));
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
