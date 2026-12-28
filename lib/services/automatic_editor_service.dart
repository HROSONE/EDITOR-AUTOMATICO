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

import '../widgets/caption_painter.dart';
import 'caption_fonts.dart';
import 'caption_look.dart';
import 'caption_words.dart';
import 'edit_timeline.dart';
import 'retakes.dart';
import 'speech_engine.dart';
import 'speech_refiner.dart';
import 'transcription_models.dart';

class AutomaticTranscription {
  const AutomaticTranscription({
    required this.cues, required this.audioPath,
    required this.modelPath, required this.timeline, required this.srtPath,
    this.speechRanges = const [], this.pace = CutPace.normal,
    this.refined = false, this.measuredWords = false, this.retakes,
  });

  /// Lê um projeto guardado, desta versão ou das anteriores.
  factory AutomaticTranscription.fromState(Map<String, dynamic> saved) {
    final srt = saved['srt'] as String;
    var cues = SrtCodec.parse(srt);
    if (saved['cues'] case final List<dynamic> list) {
      final stored = [for (final item in list) SubtitleCueData.fromJson(Map<String, dynamic>.from(item as Map))];
      // Se uma versão antiga mexeu no texto, vale o texto.
      if (SrtCodec.write(stored) == srt) cues = stored;
    }
    return AutomaticTranscription(
      cues: cues,
      srtPath: saved['srtPath'] as String,
      audioPath: saved['audioPath'] as String,
      modelPath: saved['modelPath'] as String,
      timeline: EditTimeline.fromJson(Map<String, dynamic>.from(saved['timeline'] as Map)),
      speechRanges: [
        if (saved['speech'] case final List<dynamic> list)
          for (final item in list) TimeRange.fromJson(Map<String, dynamic>.from(item as Map)),
      ],
      pace: CutPace.fromName(saved['pace']),
      refined: saved['refined'] == true,
      measuredWords: saved['measuredWords'] == true,
      retakes: saved['retakes'] == null ? null : Retake.listFromJson(saved['retakes']),
    );
  }

  final List<SubtitleCueData> cues;
  final String audioPath;
  final String modelPath;
  final EditTimeline timeline;
  final String srtPath;

  /// Falas encontradas, guardadas para refazer os cortes sem transcrever de novo.
  final List<TimeRange> speechRanges;
  final CutPace pace;

  /// Falso nos projetos em que [speechRanges] ainda tem respirações dentro.
  final bool refined;

  /// Verdadeiro quando a hora de cada palavra foi medida, e não calculada.
  final bool measuredWords;

  /// As frases faladas de novo. Nulo nos projetos em que elas não foram procuradas.
  final List<Retake>? retakes;

  /// Tira ou traz de volta a repetição [index].
  AutomaticTranscription withRetake(int index, {required bool removed}) {
    final next = switchRetake((timeline: timeline, cues: cues, retakes: retakes ?? const []), index,
      removed: removed, speech: speechRanges, pace: pace);
    return copyWith(timeline: next.timeline, cues: next.cues, retakes: next.retakes);
  }

  AutomaticTranscription copyWith({List<SubtitleCueData>? cues, EditTimeline? timeline,
    List<TimeRange>? speechRanges, CutPace? pace, bool? refined, List<Retake>? retakes}) => AutomaticTranscription(
      cues: cues ?? this.cues, audioPath: audioPath, modelPath: modelPath, srtPath: srtPath,
      timeline: timeline ?? this.timeline, speechRanges: speechRanges ?? this.speechRanges,
      pace: pace ?? this.pace, refined: refined ?? this.refined, measuredWords: measuredWords,
      retakes: retakes ?? this.retakes,
    );
}

class AutomaticEditorService {
  final _engine = SpeechEngine();

  void cancel() => _engine.cancel();

  Future<AutomaticTranscription> transcribe({
    required String videoPath,
    required String projectId,
    required Duration sourceDuration,
    required void Function(String stage) onStage,
    required void Function(double progress) onProgress,
    TranscriptionModel model = TranscriptionModel.grande,
    CutPace pace = CutPace.normal,
  }) async {
    _engine.begin();
    final video = File(videoPath);
    if (!await video.exists()) throw const FileSystemException('O vídeo original não foi encontrado.');
    if (sourceDuration <= Duration.zero) throw StateError('A duração do vídeo é inválida.');

    final workDir = await SpeechEngine.projectDirectory(projectId);
    onStage('Preparando áudio do vídeo…');
    final wav = await _engine.extractSound(video.path, workDir);
    await _engine.ensureModel(model, onStage, onProgress);
    final speechRanges = await _engine.findSpeech(wav, onStage, onProgress);
    final heard = await _engine.recognize(wav, speechRanges, workDir, model, onStage, onProgress);

    final plan = planSpeech(speechRanges, heard.cues, apart: [for (final retake in heard.retakes) retake.range]);
    final cues = visibleCues(plan.cues, heard.retakes);
    if (cues.isEmpty) throw StateError('Não encontrei fala para legendar neste vídeo.');
    final srtFile = File('${workDir.path}/legendas_originais.srt');
    await srtFile.writeAsString(SrtCodec.write(cues), flush: true);
    final transcription = AutomaticTranscription(
      cues: cues, audioPath: wav.path, modelPath: heard.modelPath, srtPath: srtFile.path,
      timeline: planCuts(
        sourceDuration: sourceDuration, speech: plan.speech, pace: pace, retakes: heard.retakes),
      speechRanges: plan.speech, pace: pace, refined: true, measuredWords: heard.measuredWords,
      retakes: heard.retakes,
    );
    await saveProjectState(projectId: projectId, transcription: transcription);
    onProgress(1);
    return transcription;
  }

  /// Refaz os cortes de um projeto antigo com o som que ficou guardado, sem
  /// transcrever de novo. O texto corrigido continua.
  Future<AutomaticTranscription> refineCuts(AutomaticTranscription project,
    {required Duration sourceDuration, required CutPace pace}) async {
    final wav = File(project.audioPath);
    if (project.speechRanges.isEmpty || !await wav.exists()) {
      throw StateError('O som deste projeto não ficou guardado. Toque em Refazer análise automática.');
    }
    final speech = refineSpeech(await WhisperAudio.readWav(wav), project.speechRanges);
    final words = [
      for (final cue in project.cues)
        ...(cue.words.isNotEmpty ? cue.words : spreadWords(splitWords(cue.text), cue.start, cue.end, speech)),
    ];
    return project.copyWith(
      cues: [for (final phrase in groupPhrases(fitWords(words, speech))) SubtitleCueData.fromWords(phrase)],
      speechRanges: speech, pace: pace, refined: true,
      timeline: EditTimeline.fromSpeech(sourceDuration: sourceDuration, speechRanges: speech, pace: pace),
    );
  }

  Future<void> saveProjectState({
    required String projectId,
    required AutomaticTranscription transcription,
    String? renderedVideoPath,
    CaptionLook? look,
  }) async {
    final directory = await SpeechEngine.projectDirectory(projectId);
    final file = File('${directory.path}/project_state.json');
    await file.writeAsString(jsonEncode({
      // O texto simples continua indo junto, para as versões antigas lerem.
      'version': 1, 'srt': SrtCodec.write(transcription.cues),
      'text': transcription.cues.map((cue) => cue.text).join(' '),
      'cues': [for (final cue in transcription.cues) cue.toJson()],
      'refined': transcription.refined, 'measuredWords': transcription.measuredWords,
      if (look != null) ...{
        'captionFont': look.font.name, 'captionStyle': look.style.name, 'captionPlace': look.place?.toText(),
      },
      'audioPath': transcription.audioPath, 'modelPath': transcription.modelPath,
      'srtPath': transcription.srtPath, 'timeline': transcription.timeline.toJson(),
      'speech': [for (final range in transcription.speechRanges) range.toJson()],
      'pace': transcription.pace.name,
      if (transcription.retakes case final retakes?) 'retakes': [for (final retake in retakes) retake.toJson()],
      'renderedVideoPath': renderedVideoPath,
      'updatedAt': DateTime.now().toIso8601String(),
    }), flush: true);
  }

  Future<Map<String, dynamic>?> loadProjectState(String projectId) async {
    final directory = await SpeechEngine.projectDirectory(projectId);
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
    required List<SubtitleCueData> cues,
    required String projectId,
    required EditTimeline timeline,
    required void Function(String stage) onStage,
    CaptionLook look = const CaptionLook(),
    List<TimeRange> speech = const [],
  }) async {
    _engine.begin();
    if (timeline.keepRanges.isEmpty) throw StateError('O plano de edição não contém trechos de vídeo.');
    final source = File(videoPath);
    if (!await source.exists()) throw const FileSystemException('O vídeo original não foi encontrado.');
    final directory = await SpeechEngine.projectDirectory(projectId);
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
    final size = _displaySize(videoStreams.first);
    final blocks = layoutCaptions(
      cues: timeline.retimeCues([
        for (final cue in cues)
          cue.words.isNotEmpty ? cue : SubtitleCueData(start: cue.start, end: cue.end, text: cue.text,
            words: spreadWords(splitWords(cue.text), cue.start, cue.end, speech)),
      ]),
      look: look, video: size, measure: measureCaption,
    );
    final captions = File('${directory.path}/legendas_editadas.ass');
    await captions.writeAsString(writeAss(blocks, look, size), flush: true);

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
      final start = formatFilterSeconds(from);
      final end = formatFilterSeconds(range.end - nudge);
      // Sem isto o som dá um estalo em cada emenda.
      final fade = formatFilterSeconds(audioFade);
      final fadeOut = formatFilterSeconds(range.end - nudge - from - audioFade);
      graph.write('[vsrc$i]trim=start=$start:end=$end,setpts=PTS-STARTPTS[v$i];');
      if (hasAudio) {
        graph.write('[asrc$i]atrim=start=$start:end=$end,asetpts=PTS-STARTPTS,'
          'afade=t=in:d=$fade,afade=t=out:st=$fadeOut:d=$fade[a$i];');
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
    if (blocks.isEmpty) {
      graph.write('[vcat]null[vout]');
    } else {
      final fonts = await _installFont(look.font);
      graph.write('[vcat]subtitles=filename=\'${_escapeFilterPath(captions.path)}\''
          ':fontsdir=\'${_escapeFilterPath(fonts.path)}\'[vout]');
    }

    final filterScript = File('${directory.path}/render_filter.txt');
    await filterScript.writeAsString(graph.toString(), flush: true);
    final temporary = File('${directory.path}/video_final_tmp.mp4');
    final output = File('${directory.path}/video_final.mp4');
    if (await temporary.exists()) await temporary.delete();

    onStage('Aplicando cortes e sincronizando legendas…');
    final command = [
      '-y', '-i', quoteArgument(source.path), '-filter_complex_script', quoteArgument(filterScript.path),
      '-map', '[vout]',
      if (hasAudio) ...['-map', '[acat]', '-c:a', 'aac', '-b:a', '160k'],
      '-c:v', 'mpeg4', '-q:v', '3', '-pix_fmt', 'yuv420p',
      '-movflags', '+faststart', quoteArgument(temporary.path),
    ].join(' ');
    final session = await FFmpegKit.execute(command);
    final code = await session.getReturnCode();
    if (_engine.cancelled || ReturnCode.isCancel(code)) {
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
  Size _displaySize(StreamInformation stream) {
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
    if (width <= 0 || height <= 0) return const Size(720, 1280);
    return sideways ? Size(height.toDouble(), width.toDouble()) : Size(width.toDouble(), height.toDouble());
  }

  String _escapeFilterPath(String path) => path
      .replaceAll(r'\', r'\\').replaceAll(':', r'\:').replaceAll("'", r"\'");
}
