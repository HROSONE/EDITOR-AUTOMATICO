import 'dart:convert';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_video/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/ffmpeg_kit_config.dart';
import 'package:ffmpeg_kit_flutter_new_video/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/return_code.dart';
import 'package:ffmpeg_kit_flutter_new_video/stream_information.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:whisper_cpp_flutter_plus/whisper_cpp_flutter_plus.dart';

import 'caption_fonts.dart';
import 'device_bridge.dart';
import 'edit_timeline.dart';
import 'transcription_models.dart';

class AutomaticTranscription {
  const AutomaticTranscription({
    required this.srt, required this.text, required this.audioPath,
    required this.modelPath, required this.timeline, required this.srtPath,
    this.speechRanges = const [], this.pace = CutPace.normal,
  });
  final String srt;
  final String text;
  final String audioPath;
  final String modelPath;
  final EditTimeline timeline;
  final String srtPath;

  /// Falas encontradas, guardadas para refazer os cortes sem transcrever de novo.
  final List<TimeRange> speechRanges;
  final CutPace pace;
  List<TimeRange> get longPauses => timeline.removedRanges
      .where((r) => r.duration >= const Duration(milliseconds: 1200)).toList();
}

class AutomaticEditorService {
  WhisperTask? _activeWhisperTask;
  bool _cancelRequested = false;

  void cancel() {
    _cancelRequested = true;
    _activeWhisperTask?.cancel();
    FFmpegKit.cancel();
  }

  Future<Directory> _projectDirectory(String projectId) async {
    final support = await getApplicationSupportDirectory();
    final safeId = projectId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final directory = Directory('${support.path}/automatic_editor/$safeId');
    await directory.create(recursive: true);
    return directory;
  }

  Future<AutomaticTranscription> transcribe({
    required String videoPath,
    required String projectId,
    required Duration sourceDuration,
    required void Function(String stage) onStage,
    required void Function(double progress) onProgress,
    TranscriptionModel model = TranscriptionModel.grande,
    CutPace pace = CutPace.normal,
  }) async {
    _cancelRequested = false;
    final video = File(videoPath);
    if (!await video.exists()) throw const FileSystemException('O vídeo original não foi encontrado.');
    if (sourceDuration <= Duration.zero) throw StateError('A duração do vídeo é inválida.');

    final workDir = await _projectDirectory(projectId);
    final wav = File('${workDir.path}/audio_16k_mono.wav');
    onStage('Preparando áudio do vídeo…');
    final extraction = await FFmpegKit.execute([
      '-y', '-i', _quote(video.path), '-vn', '-ac', '1', '-ar', '16000',
      '-c:a', 'pcm_s16le', _quote(wav.path),
    ].join(' '));
    final extractionCode = await extraction.getReturnCode();
    if (_cancelRequested || ReturnCode.isCancel(extractionCode)) throw StateError('Processamento cancelado.');
    if (!ReturnCode.isSuccess(extractionCode) || !await wav.exists() || await wav.length() < 44) {
      throw StateError('Não foi possível extrair o áudio. ${await extraction.getOutput() ?? 'FFmpeg falhou.'}');
    }

    final manager = WhisperModelManager();
    WhisperEngine? engine;
    WhisperVad? vad;
    try {
      final modelFile = await _ensureModel(manager, model, onStage, onProgress);
      onStage('Abrindo o modelo ${model.label.toLowerCase()}…');
      onProgress(0);
      engine = await WhisperEngine.load(modelFile.path);
      final samples = await WhisperAudio.readWav(wav);

      onStage('Preparando o detector de voz…');
      var vadModel = await manager.findCatalogModel(WhisperModelCatalog.sileroVad);
      if (vadModel == null) {
        onStage('Baixando o detector de voz…');
        await for (final item in manager.downloadCatalogModel(WhisperModelCatalog.sileroVad)) {
          if (_cancelRequested) throw StateError('Download cancelado.');
          onProgress((item.fraction ?? 0.0).clamp(0.0, 1.0).toDouble());
        }
        vadModel = await manager.findCatalogModel(WhisperModelCatalog.sileroVad);
      }
      if (vadModel == null) throw StateError('O detector Silero VAD não foi instalado corretamente.');

      onStage('Procurando as pausas…');
      vad = WhisperVad.load(vadModel.path, useGpu: false, threads: 2);
      final speech = vad.segments(samples, threshold: 0.45, minSpeechMs: 120,
        minSilenceMs: 200, speechPadMs: 30);
      final vadSpeechRanges = speech.map((s) => vadRangeToTimeRange(s.start, s.end)).toList();

      if (_cancelRequested) throw StateError('Processamento cancelado.');
      onStage('Transcrevendo em português. Pode levar alguns minutos, deixe o app aberto.');
      final task = engine.transcribe(samples, options: const TranscribeOptions(
        language: 'pt', tokenTimestamps: true, threads: 4, noContext: true,
        // Legendas curtas, que cabem em duas linhas na tela em pé.
        maxSegmentLength: 42, splitOnWord: true, suppressNonSpeechTokens: true,
      ));
      _activeWhisperTask = task;
      final subscription = task.progress.listen((value) {
        if (!_cancelRequested) onProgress((value / 100).clamp(0.0, 1.0).toDouble());
      });
      late final WhisperResult result;
      try {
        result = await task.result;
      } finally {
        await subscription.cancel();
        _activeWhisperTask = null;
      }
      if (_cancelRequested) throw StateError('Transcrição cancelada.');

      final plan = planSpeech(vadSpeechRanges, [
        for (final segment in result.segments)
          if (segment.text.trim().isNotEmpty && segment.end > segment.start)
            RecognizedCue(
              start: segment.start, end: segment.end, text: segment.text.trim(),
              confidence: _confidence(segment),
            ),
      ]);
      if (plan.cues.isEmpty) throw StateError('Não encontrei fala para legendar neste vídeo.');
      final srt = SrtCodec.write(plan.cues);
      final timeline = EditTimeline.fromSpeech(
        sourceDuration: sourceDuration, speechRanges: plan.speech, pace: pace,
      );
      final srtFile = File('${workDir.path}/legendas_originais.srt');
      await srtFile.writeAsString(srt, flush: true);
      final transcription = AutomaticTranscription(
        srt: srt, text: plan.cues.map((cue) => cue.text).join(' '), audioPath: wav.path,
        modelPath: modelFile.path, timeline: timeline, srtPath: srtFile.path,
        speechRanges: plan.speech, pace: pace,
      );
      await saveProjectState(projectId: projectId, transcription: transcription);
      onProgress(1);
      return transcription;
    } finally {
      _activeWhisperTask = null;
      vad?.dispose();
      engine?.dispose();
      manager.close();
    }
  }

  /// Modelo que combina com a memória do aparelho.
  static Future<TranscriptionModel> recommendedModel() async {
    final memory = await DeviceBridge.totalMemoryBytes();
    return memory != null && memory < 3000000000 ? TranscriptionModel.leve : TranscriptionModel.grande;
  }

  Future<File> _ensureModel(
    WhisperModelManager manager, TranscriptionModel model,
    void Function(String stage) onStage, void Function(double progress) onProgress,
  ) async {
    // O arquivo só ganha o nome final depois de conferido, então o tamanho basta
    // aqui. Conferir 574 MB a cada vídeo só faria esperar.
    final existing = await manager.find(model.fileName);
    if (existing != null && await existing.length() == model.bytes) return existing;

    final partial = File('${(await manager.directory).path}/${model.fileName}.part');
    final already = await partial.exists() ? await partial.length() : 0;
    if (already >= model.bytes) await partial.delete();
    final free = await DeviceBridge.freeStorageBytes();
    if (free != null && free < model.bytes - already + 200000000) {
      throw StateError('Falta espaço no celular. Libere uns ${model.megabytes + 200} MB e tente de novo.');
    }
    final watch = Stopwatch()..start();
    var last = -1000;
    try {
      await for (final item in manager.download(model.uri, model.fileName, sha256Hex: model.sha256)) {
        if (_cancelRequested) throw StateError('Download pausado. Ele continua de onde parou.');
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
    final installed = await manager.find(model.fileName);
    if (installed == null) throw StateError('O modelo não foi instalado corretamente. Tente de novo.');
    return installed;
  }

  static double _confidence(WhisperSegment segment) {
    final words = segment.tokens.where((token) => !token.text.startsWith('[')).toList();
    if (words.isEmpty) return 0;
    return words.fold<double>(0, (sum, token) => sum + token.probability) / words.length;
  }

  Future<void> saveProjectState({
    required String projectId,
    required AutomaticTranscription transcription,
    String? renderedVideoPath,
  }) async {
    final directory = await _projectDirectory(projectId);
    final file = File('${directory.path}/project_state.json');
    await file.writeAsString(jsonEncode({
      'version': 1, 'srt': transcription.srt, 'text': transcription.text,
      'audioPath': transcription.audioPath, 'modelPath': transcription.modelPath,
      'srtPath': transcription.srtPath, 'timeline': transcription.timeline.toJson(),
      'speech': [for (final range in transcription.speechRanges) range.toJson()],
      'pace': transcription.pace.name,
      'renderedVideoPath': renderedVideoPath,
      'updatedAt': DateTime.now().toIso8601String(),
    }), flush: true);
  }

  Future<Map<String, dynamic>?> loadProjectState(String projectId) async {
    final directory = await _projectDirectory(projectId);
    final file = File('${directory.path}/project_state.json');
    if (!await file.exists()) return null;
    try {
      final value = jsonDecode(await file.readAsString());
      return value is Map ? Map<String, dynamic>.from(value) : null;
    } on Object {
      return null;
    }
  }

  Future<File> renderEditedMp4({
    required String videoPath,
    required String originalSrt,
    required String projectId,
    required EditTimeline timeline,
    required void Function(String stage) onStage,
    CaptionFont font = CaptionFont.limpa,
  }) async {
    _cancelRequested = false;
    if (timeline.keepRanges.isEmpty) throw StateError('O plano de edição não contém trechos de vídeo.');
    final source = File(videoPath);
    if (!await source.exists()) throw const FileSystemException('O vídeo original não foi encontrado.');
    final directory = await _projectDirectory(projectId);
    onStage('Verificando faixas de áudio e vídeo…');
    final probe = await FFprobeKit.getMediaInformation(videoPath);
    final media = probe.getMediaInformation();
    if (media == null) {
      throw StateError('Não foi possível ler as faixas do vídeo original.');
    }
    final streams = media.getStreams();
    final hasAudio = streams.any((stream) => stream.getType() == 'audio');
    final videoStreams = streams.where((stream) => stream.getType() == 'video').toList();
    if (videoStreams.isEmpty) {
      throw StateError('O arquivo não contém uma faixa de vídeo reconhecida.');
    }
    final rate = pickFrameRate(videoStreams.first.getAverageFrameRate());
    timeline = timeline.snappedToFrames(rate.value);
    final retimedCues = timeline.retimeCues(SrtCodec.parse(originalSrt));
    final retimedSrt = File('${directory.path}/legendas_editadas.srt');
    await retimedSrt.writeAsString(SrtCodec.write(retimedCues), flush: true);

    final graph = StringBuffer();
    final segmentCount = timeline.keepRanges.length;
    final videoSplitLabels = List.generate(segmentCount, (i) => '[vsrc$i]').join();
    // Celular grava com ritmo de quadros irregular; aqui ele fica constante.
    graph.write('[0:v:0]fps=${rate.expression},split=$segmentCount$videoSplitLabels;');
    if (hasAudio) {
      final audioSplitLabels = List.generate(segmentCount, (i) => '[asrc$i]').join();
      graph.write('[0:a:0]asplit=$segmentCount$audioSplitLabels;');
    }
    for (var i = 0; i < segmentCount; i++) {
      final range = timeline.keepRanges[i];
      // Um oitavo de quadro antes da borda, para o arredondamento nunca comer
      // nem repetir um quadro.
      final nudge = Duration(microseconds: (Duration.microsecondsPerSecond / rate.value / 8).round());
      final from = range.start > nudge ? range.start - nudge : Duration.zero;
      final start = _seconds(from);
      final end = _seconds(range.end - nudge);
      // Sem isto o som dá um estalo em cada emenda.
      final fadeOut = _seconds(range.end - nudge - from - _audioFade);
      graph.write('[vsrc$i]trim=start=$start:end=$end,setpts=PTS-STARTPTS[v$i];');
      if (hasAudio) {
        graph.write('[asrc$i]atrim=start=$start:end=$end,asetpts=PTS-STARTPTS,'
          'afade=t=in:d=${_seconds(_audioFade)},afade=t=out:st=$fadeOut:d=${_seconds(_audioFade)}[a$i];');
      }
    }
    if (hasAudio) {
      final inputs = List.generate(timeline.keepRanges.length, (i) => '[v$i][a$i]').join();
      graph.write('$inputs'
          'concat=n=${timeline.keepRanges.length}:v=1:a=1[vcat][acat];');
    } else {
      final inputs = List.generate(timeline.keepRanges.length, (i) => '[v$i]').join();
      graph.write('$inputs'
          'concat=n=${timeline.keepRanges.length}:v=1:a=0[vcat];');
    }
    if (retimedCues.isEmpty) {
      // O FFmpeg recusa um arquivo de legendas vazio e derruba o vídeo inteiro.
      graph.write('[vcat]null[vout]');
    } else {
      final fonts = await _installFont(font);
      final portrait = _isPortrait(videoStreams.first);
      graph.write('[vcat]subtitles=filename=\'${_escapeFilterPath(retimedSrt.path)}\':charenc=UTF-8'
          ':fontsdir=\'${_escapeFilterPath(fonts.path)}\''
          ':force_style=\'${font.forceStyle(portrait: portrait)}\'[vout]');
    }

    final filterScript = File('${directory.path}/render_filter.txt');
    await filterScript.writeAsString(graph.toString(), flush: true);
    final temporary = File('${directory.path}/video_final_tmp.mp4');
    final output = File('${directory.path}/video_final.mp4');
    if (await temporary.exists()) await temporary.delete();

    onStage('Aplicando cortes e sincronizando legendas…');
    final command = [
      '-y', '-i', _quote(source.path), '-filter_complex_script', _quote(filterScript.path),
      '-map', '[vout]',
      if (hasAudio) ...['-map', '[acat]', '-c:a', 'aac', '-b:a', '160k'],
      '-c:v', 'mpeg4', '-q:v', '3', '-pix_fmt', 'yuv420p',
      '-movflags', '+faststart', _quote(temporary.path),
    ].join(' ');
    final session = await FFmpegKit.execute(command);
    final code = await session.getReturnCode();
    if (_cancelRequested || ReturnCode.isCancel(code)) {
      if (await temporary.exists()) await temporary.delete();
      throw StateError('Renderização cancelada.');
    }
    if (!ReturnCode.isSuccess(code) || !await temporary.exists() || await temporary.length() < 1024) {
      final logs = await session.getOutput();
      if (await temporary.exists()) await temporary.delete();
      throw StateError('Falha ao renderizar o MP4 editado. ${logs ?? 'FFmpeg falhou.'}');
    }

    if (await output.exists()) await output.delete();
    await temporary.rename(output.path);
    onStage('Validando arquivo MP4 final…');
    final validation = await FFprobeKit.getMediaInformation(output.path);
    final validatedMedia = validation.getMediaInformation();
    if (validatedMedia == null) {
      await output.delete();
      throw StateError('O FFprobe não conseguiu ler o MP4 renderizado.');
    }
    final outputStreams = validatedMedia.getStreams();
    final outputDurationSeconds = double.tryParse(validatedMedia.getDuration() ?? '');
    final expectedDurationSeconds = timeline.outputDuration.inMilliseconds / 1000;
    final toleranceSeconds = expectedDurationSeconds < 10 ? 2.0 : expectedDurationSeconds * 0.05;
    final hasVideoOutput = outputStreams.any((stream) => stream.getType() == 'video');
    final hasAudioOutput = outputStreams.any((stream) => stream.getType() == 'audio');
    if (outputDurationSeconds == null ||
        !hasVideoOutput ||
        (hasAudio && !hasAudioOutput) ||
        (outputDurationSeconds - expectedDurationSeconds).abs() > toleranceSeconds) {
      await output.delete();
      throw StateError('O MP4 foi criado, mas falhou na validação de faixas ou duração.');
    }
    onStage('Vídeo editado e validado.');
    return output;
  }

  static const _audioFade = Duration(milliseconds: 12);

  /// Copia a fonte escolhida para uma pasta de onde o FFmpeg consegue ler. As
  /// do Android ficam de reserva, para os sinais que a fonte não tem.
  Future<Directory> _installFont(CaptionFont font) async {
    if (Platform.isAndroid) await FFmpegKitConfig.setFontDirectory('/system/fonts');
    final support = await getApplicationSupportDirectory();
    final directory = Directory('${support.path}/fontes');
    await directory.create(recursive: true);
    final data = await rootBundle.load(font.asset);
    final file = File('${directory.path}/${font.fileName}');
    if (!await file.exists() || await file.length() != data.lengthInBytes) {
      await file.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
    }
    return directory;
  }

  /// O celular costuma gravar deitado e só anotar no arquivo que é para girar.
  bool _isPortrait(StreamInformation stream) {
    final width = stream.getWidth() ?? 0;
    final height = stream.getHeight() ?? 0;
    var rotation = 0.0;
    final sideData = stream.getProperty('side_data_list');
    if (sideData is List) {
      for (final item in sideData) {
        if (item is Map && item['rotation'] is num) rotation = (item['rotation'] as num).toDouble();
      }
    }
    final sideways = (rotation.abs() % 180 - 90).abs() < 1;
    return sideways ? width > height : height > width;
  }

  String _seconds(Duration duration) =>
      (duration.inMicroseconds / Duration.microsecondsPerSecond).toStringAsFixed(6);

  String _escapeFilterPath(String path) => path
      .replaceAll(r'\', r'\\').replaceAll(':', r'\:').replaceAll("'", r"\'");

  String _quote(String value) => "'${value.replaceAll("'", "'\\''")}'";
}
