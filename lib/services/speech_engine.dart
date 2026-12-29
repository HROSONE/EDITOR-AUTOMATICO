import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffmpeg_kit_flutter_new_video/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/return_code.dart';
import 'package:path_provider/path_provider.dart';
import 'package:whisper_cpp_flutter_plus/whisper_cpp_flutter_plus.dart';

import 'caption_words.dart';
import 'device_bridge.dart';
import 'edit_timeline.dart';
import 'gemini.dart';
import 'listening.dart';
import 'retakes.dart';
import 'speech_refiner.dart';
import 'transcription_models.dart';

typedef StageCallback = void Function(String stage);
typedef ProgressCallback = void Function(double progress);

/// Aspas para os comandos do FFmpeg.
String quoteArgument(String value) => "'${value.replaceAll("'", "'\\''")}'";

/// Quanto o som some e volta em cada emenda. Sem isto ela dá um estalo.
const audioFade = Duration(milliseconds: 12);

/// Segundos como o FFmpeg quer.
String formatFilterSeconds(Duration duration) =>
    (duration.inMicroseconds / Duration.microsecondsPerSecond).toStringAsFixed(6);

/// O que o vídeo e a narração têm em comum: tirar o som do arquivo, achar onde
/// há fala e transcrever.
class SpeechEngine {
  WhisperTask? _task;
  Gemini? _gemini;

  /// O que a pessoa deve saber sobre a última escuta, como a chave dela não ter
  /// funcionado. Nulo quando tudo correu como ela pediu.
  String? notice;
  bool _cancelled = false;
  bool get cancelled => _cancelled;

  /// Chamado no começo de cada trabalho, para um cancelamento antigo não valer.
  void begin() => _cancelled = false;

  /// Com [sound] falso, o FFmpeg continua: outro trabalho pode estar usando.
  void cancel({bool sound = true}) {
    _cancelled = true;
    _task?.cancel();
    _gemini?.close();
    if (sound) FFmpegKit.cancel();
  }

  /// A pasta de trabalho do projeto. Apagar o projeto apaga esta pasta.
  static Future<Directory> projectDirectory(String projectId) async {
    final support = await getApplicationSupportDirectory();
    final safeId = projectId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final directory = Directory('${support.path}/automatic_editor/$safeId');
    await directory.create(recursive: true);
    return directory;
  }

  /// Modelo que combina com a memória do aparelho.
  static Future<TranscriptionModel> recommendedModel() async {
    final memory = await DeviceBridge.totalMemoryBytes();
    return memory != null && memory < 3000000000 ? TranscriptionModel.leve : TranscriptionModel.grande;
  }

  /// O som em PCM mono de 16 kHz, que é o que o detector e o Whisper ouvem.
  Future<File> extractSound(String mediaPath, Directory folder) async {
    final wav = File('${folder.path}/audio_16k_mono.wav');
    final session = await FFmpegKit.execute([
      '-y', '-i', quoteArgument(mediaPath), '-vn', '-ac', '1', '-ar', '16000',
      '-c:a', 'pcm_s16le', quoteArgument(wav.path),
    ].join(' '));
    final code = await session.getReturnCode();
    if (_cancelled || ReturnCode.isCancel(code)) throw StateError('Processamento cancelado.');
    if (!ReturnCode.isSuccess(code) || !await wav.exists() || await wav.length() < 44) {
      throw StateError('Não foi possível extrair o áudio. ${await session.getOutput() ?? 'FFmpeg falhou.'}');
    }
    return wav;
  }

  /// Os trechos com fala, já sem as respirações. Na primeira vez baixa o
  /// detector de voz, que tem menos de 1 MB.
  Future<List<TimeRange>> findSpeech(File wav, StageCallback onStage, ProgressCallback onProgress) async {
    onStage('Preparando o detector de voz…');
    final model = await _ensureDetector(onStage, onProgress);
    onStage('Procurando as pausas…');
    onProgress(0);
    final speech = await _detectSpeech(model.path, wav.path);
    if (_cancelled) throw StateError('Processamento cancelado.');
    return speech;
  }

  Future<File> _ensureDetector(StageCallback onStage, ProgressCallback onProgress) async {
    final models = WhisperModelManager();
    try {
      final existing = await models.findCatalogModel(WhisperModelCatalog.sileroVad);
      if (existing != null) return existing;
      onStage('Baixando o detector de voz…');
      await for (final item in models.downloadCatalogModel(WhisperModelCatalog.sileroVad)) {
        if (_cancelled) throw StateError('Download cancelado.');
        onProgress((item.fraction ?? 0.0).clamp(0.0, 1.0).toDouble());
      }
      final installed = await models.findCatalogModel(WhisperModelCatalog.sileroVad);
      if (installed == null) throw StateError('O detector de voz não foi instalado corretamente.');
      return installed;
    } on StateError {
      rethrow;
    } on Exception {
      throw StateError('O detector de voz não baixou. Confira a internet e tente de novo. É só na primeira vez.');
    } finally {
      models.close();
    }
  }

  // Fora da tela principal, para ela não travar num áudio longo. É um método
  // separado para a função enviada levar junto só os dois caminhos.
  static Future<List<TimeRange>> _detectSpeech(String modelPath, String wavPath) =>
      Isolate.run(() => detectSpeech(modelPath, wavPath));

  // Também fora da tela principal, e também só com o que precisa.
  static Future<List<Restart>> _findRestarts(Float32List samples, List<TimeRange> speech) =>
      Isolate.run(() => findRestarts(samples, speech));

  /// Só procura as frases faladas de novo.
  ///
  /// O modelo leve acha as mesmas que o grande e escuta umas quatro vezes mais
  /// rápido. O texto dele erra mais, então, para quem escolheu o grande, sai como
  /// rascunho.
  Future<Recognition> findRepeats(File wav, List<TimeRange> speech, Directory folder, TranscriptionModel chosen,
    StageCallback onStage, ProgressCallback onProgress) async {
    if (await _askGemini(wav, speech, folder, onStage, onProgress) case final heard?) return heard;
    var model = TranscriptionModel.leve;
    if (chosen != model) {
      try {
        await ensureModel(model, onStage, onProgress);
      } on StateError {
        // Sem internet ou sem espaço para ele, o que já está no celular serve.
        if (_cancelled || !await _hasModel(chosen)) rethrow;
        model = chosen;
      }
    }
    return _recognize(wav, speech, folder, model, onStage, onProgress, draft: model != chosen,
      careful: model != chosen && await _hasModel(chosen) ? chosen : null);
  }

  /// Transcreve [wav] em português. As frases faladas de novo dentro de [speech]
  /// saem separadas do resto do texto. Se elas já são [known], só o resto é ouvido.
  Future<Recognition> recognize(File wav, List<TimeRange> speech, Directory folder, TranscriptionModel model,
    StageCallback onStage, ProgressCallback onProgress, {List<Retake>? known}) async =>
      await _askGemini(wav, speech, folder, onStage, onProgress, known: known) ??
      await _recognize(wav, speech, folder, model, onStage, onProgress, known: known);

  /// O mesmo pelo Gemini, ou nulo se a pessoa não usa ou se ele não pôde ajudar.
  /// Aí o celular escuta sozinho, como sempre.
  Future<Recognition?> _askGemini(File wav, List<TimeRange> speech, Directory folder, StageCallback onStage,
    ProgressCallback onProgress, {List<Retake>? known}) async {
    notice = null;
    final settings = await GeminiSettings.load();
    if (!settings.hasKey || settings.sound != true) return null;
    final gemini = _gemini = Gemini(settings.key);
    try {
      onStage('Preparando a fala para o Gemini…');
      onProgress(0);
      final samples = await WhisperAudio.readWav(wav);
      final restarts = known != null ? const <Restart>[] : await _findRestarts(samples, speech);
      if (_cancelled) throw StateError('Processamento cancelado.');
      final heard = await hear(samples, speech, restarts, known: known, longest: _geminiListens, onProgress: onProgress,
        onPart: (part, parts) => onStage('O Gemini está escutando a fala${parts > 1 ? ', parte $part de $parts' : ''}…'),
        listen: (sound, _) async {
          final (bytes, type) = await _packSound(sound, folder);
          if (_cancelled) throw StateError('Processamento cancelado.');
          return gemini.transcribe(bytes, type);
        });
      if (heard.cues.isEmpty && heard.retakes.isEmpty) throw const GeminiProblem('O Gemini não entendeu nenhuma palavra.');
      return Recognition(modelPath: 'gemini', measuredWords: true, cues: heard.cues, retakes: heard.retakes);
    } on GeminiProblem catch (problem) {
      if (_cancelled) throw StateError('Processamento cancelado.');
      notice = '${problem.message} Escutei só com o celular.';
      return null;
    } finally {
      gemini.close();
      _gemini = null;
    }
  }

  // Cabe folgado num pedido, e uma gravação de dez minutos vai em três ou quatro.
  static const _geminiListens = Duration(minutes: 4);

  /// O som encolhido sem perder nada, para gastar menos internet.
  Future<(Uint8List, String)> _packSound(Float32List sound, Directory folder) async {
    final wav = File('${folder.path}/para_o_gemini.wav'), flac = File('${folder.path}/para_o_gemini.flac');
    try {
      await wav.writeAsBytes(wavBytes(sound), flush: true);
      final session = await FFmpegKit.execute(
        '-y -i ${quoteArgument(wav.path)} -c:a flac ${quoteArgument(flac.path)}');
      return ReturnCode.isSuccess(await session.getReturnCode()) && await flac.exists()
          ? (await flac.readAsBytes(), 'audio/flac') : (await wav.readAsBytes(), 'audio/wav');
    } finally {
      for (final file in [wav, flac]) {
        if (await file.exists()) await file.delete();
      }
    }
  }

  /// O modelo [careful] tira a dúvida onde [model] pode ter entendido mal.
  Future<Recognition> _recognize(File wav, List<TimeRange> speech, Directory folder, TranscriptionModel model,
    StageCallback onStage, ProgressCallback onProgress, {List<Retake>? known, bool draft = false,
    TranscriptionModel? careful}) async {
    // A hora fina das palavras usa uma parte do motor que, em casos raros, fecha
    // o app. Se isso acontecer duas vezes neste projeto, a próxima vai sem ela.
    final attempts = File('${folder.path}/tentativas.txt');
    final unfinished = await attempts.exists() ? int.tryParse(await attempts.readAsString()) ?? 0 : 0;
    final precise = unfinished < 2;

    final modelFile = await ensureModel(model, onStage, onProgress);
    onStage('Abrindo o modelo ${model.label.toLowerCase()}…');
    onProgress(0);
    WhisperEngine? engine;
    try {
      engine = await WhisperEngine.load(modelFile.path,
        config: WhisperConfig(useDtw: precise, dtwModel: model.alignmentPreset));
      final samples = await WhisperAudio.readWav(wav);
      if (_cancelled) throw StateError('Processamento cancelado.');
      if (precise) await attempts.writeAsString('${unfinished + 1}', flush: true);
      final Heard heard;
      try {
        onStage('Procurando frases faladas de novo…');
        final restarts = known != null ? const <Restart>[] : await _findRestarts(samples, speech);
        if (_cancelled) throw StateError('Processamento cancelado.');
        Future<WhisperEngine>? better;
        Future<WhisperEngine> open(TranscriptionModel model) async {
          final file = await ensureModel(model, onStage, onProgress);
          // Um de cada vez, para caber na memória.
          engine?.dispose();
          engine = null;
          return engine = await WhisperEngine.load(file.path,
            config: WhisperConfig(useDtw: precise, dtwModel: model.alignmentPreset));
        }
        final clock = Stopwatch()..start();
        heard = await hear(samples, speech, restarts, known: known, onProgress: onProgress,
          onPart: (part, parts) => onStage(listeningStage(part, parts, clock.elapsed)),
          listen: (sound, onProgress) => _listen(engine!, sound, onProgress),
          careful: careful == null ? null
              : (sound, onProgress) async => _listen(await (better ??= open(careful)), sound, onProgress));
      } finally {
        if (precise && await attempts.exists()) await attempts.delete();
      }
      return Recognition(modelPath: modelFile.path, measuredWords: precise,
        cues: heard.cues, retakes: heard.retakes, draft: draft);
    } finally {
      engine?.dispose();
    }
  }

  Future<List<RecognizedCue>> _listen(WhisperEngine engine, Float32List samples, ProgressCallback onProgress) async {
    final task = engine.transcribe(samples, options: const TranscribeOptions(
      language: 'pt', tokenTimestamps: true, threads: 4, noContext: true,
      // Trechos curtos, que cabem em duas linhas na tela em pé.
      maxSegmentLength: 42, splitOnWord: true, suppressNonSpeechTokens: true,
      // Um começo bem pontuado: sem ele, o Whisper às vezes escreve a escuta
      // inteira sem maiúscula, vírgula nem ponto.
      initialPrompt: 'Olá. Tudo bem? Então, vamos lá.',
    ));
    _task = task;
    final subscription = task.progress.listen((value) {
      if (!_cancelled) onProgress((value / 100).clamp(0.0, 1.0).toDouble());
    });
    final WhisperResult result;
    try {
      result = await task.result;
    } finally {
      await subscription.cancel();
      _task = null;
    }
    if (_cancelled) throw StateError('Transcrição cancelada.');

    final words = wordsBySegment([
      for (final segment in result.segments)
        (text: segment.text, pieces: [
          for (final token in segment.tokens)
            SpokenPiece(text: token.text, start: token.start, end: token.end, mark: token.dtwTimestamp),
        ]),
    ]);
    return [
      for (final (index, segment) in result.segments.indexed)
        if (segment.text.trim().isNotEmpty && segment.end > segment.start)
          RecognizedCue(
            start: segment.start, end: segment.end, text: segment.text.trim(),
            confidence: _confidence(segment), words: words[index],
          ),
    ];
  }

  static double _confidence(WhisperSegment segment) {
    final words = segment.tokens.where((token) => !token.text.startsWith('[')).toList();
    if (words.isEmpty) return 0;
    return words.fold<double>(0, (sum, token) => sum + token.probability) / words.length;
  }

  static Future<bool> _hasModel(TranscriptionModel model) async {
    final models = WhisperModelManager();
    try {
      final file = await models.find(model.fileName);
      return file != null && await file.length() == model.bytes;
    } finally {
      models.close();
    }
  }

  /// O arquivo do modelo de transcrição, baixado se ainda não estiver aqui.
  Future<File> ensureModel(TranscriptionModel model, StageCallback onStage, ProgressCallback onProgress) async {
    final models = WhisperModelManager();
    try {
      return await _install(models, model, onStage, onProgress);
    } finally {
      models.close();
    }
  }

  Future<File> _install(WhisperModelManager models, TranscriptionModel model,
    StageCallback onStage, ProgressCallback onProgress) async {
    // O arquivo só ganha o nome final depois de conferido, então o tamanho basta
    // aqui. Conferir 574 MB a cada vídeo só faria esperar.
    final existing = await models.find(model.fileName);
    if (existing != null && await existing.length() == model.bytes) return existing;

    final partial = File('${(await models.directory).path}/${model.fileName}.part');
    final already = await partial.exists() ? await partial.length() : 0;
    if (already >= model.bytes) await partial.delete();
    final free = await DeviceBridge.freeStorageBytes();
    if (free != null && free < model.bytes - already + 200000000) {
      throw StateError('Falta espaço no celular. Libere uns ${model.megabytes + 200} MB e tente de novo.');
    }
    final watch = Stopwatch()..start();
    var last = -1000;
    try {
      await for (final item in models.download(model.uri, model.fileName, sha256Hex: model.sha256)) {
        if (_cancelled) throw StateError('Download pausado. Ele continua de onde parou.');
        if (watch.elapsedMilliseconds - last < 200 && item.received < model.bytes) continue;
        last = watch.elapsedMilliseconds;
        onProgress((item.received / model.bytes).clamp(0.0, 1.0).toDouble());
        onStage(item.received >= model.bytes
            ? 'Conferindo o modelo baixado…'
            : 'Baixando o modelo ${model.label.toLowerCase()}, só desta vez: '
              '${item.received ~/ 1000000} de ${model.megabytes} MB');
      }
    } on FormatException {
      throw StateError('O modelo chegou com defeito e foi descartado. Tente de novo.');
    } on StateError {
      rethrow;
    } on Exception {
      throw StateError('O download do modelo parou. Confira a internet e toque de novo: ele continua de onde parou.');
    }
    final installed = await models.find(model.fileName);
    if (installed == null) throw StateError('O modelo não foi instalado corretamente. Tente de novo.');
    return installed;
  }
}

/// O som mono de 16 kHz num arquivo WAV comum.
Uint8List wavBytes(Float32List samples) {
  final data = ByteData(44 + samples.length * 2);
  void text(int at, String value) {
    for (var i = 0; i < value.length; i++) {
      data.setUint8(at + i, value.codeUnitAt(i));
    }
  }
  text(0, 'RIFF');
  data.setUint32(4, 36 + samples.length * 2, Endian.little);
  text(8, 'WAVEfmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, 16000, Endian.little);
  data.setUint32(28, 32000, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  text(36, 'data');
  data.setUint32(40, samples.length * 2, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    data.setInt16(44 + i * 2, (samples[i] * 32767).round().clamp(-32768, 32767), Endian.little);
  }
  return data.buffer.asUint8List();
}

/// O que dizer enquanto escuta. Todas as partes demoram parecido, então o tempo
/// das que já foram diz quanto falta.
String listeningStage(int part, int parts, Duration spent) {
  final done = part - 1;
  final String left;
  if (done == 0) {
    left = 'Pode levar alguns minutos.';
  } else {
    final minutes = (spent.inSeconds * (parts - done) / done / 60).ceil();
    left = minutes <= 1 ? 'Falta menos de 1 minuto.' : 'Faltam uns $minutes minutos.';
  }
  return 'Escutando a fala${parts > 1 ? ', parte $part de $parts' : ''}. $left Deixe o app aberto.';
}

/// O que o Whisper ouviu.
class Recognition {
  const Recognition({required this.cues, required this.modelPath, required this.measuredWords,
    this.retakes = const [], this.draft = false});

  /// Verdadeiro quando só as repetições interessavam: o texto ainda deve ser
  /// escrito pelo modelo que a pessoa escolheu.
  final bool draft;

  /// O texto sem o que está em [retakes].
  final List<RecognizedCue> cues;
  final List<Retake> retakes;
  final String modelPath;

  /// Verdadeiro quando a hora de cada palavra foi medida, e não calculada.
  final bool measuredWords;
}

/// Passa o detector de voz e depois acerta as bordas pelo volume.
Future<List<TimeRange>> detectSpeech(String modelPath, String wavPath) async {
  final samples = await WhisperAudio.readWav(File(wavPath));
  final vad = WhisperVad.load(modelPath, useGpu: false, threads: 2);
  try {
    final speech = vad.segments(samples, threshold: 0.45, minSpeechMs: 120, minSilenceMs: 200, speechPadMs: 30);
    return refineSpeech(samples, [for (final s in speech) vadRangeToTimeRange(s.start, s.end)]);
  } finally {
    vad.dispose();
  }
}
