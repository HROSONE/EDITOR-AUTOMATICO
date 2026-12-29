import 'dart:convert';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_video/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/return_code.dart';
import 'package:flutter/foundation.dart';

import 'edit_timeline.dart';
import 'retakes.dart';
import 'speech_engine.dart';
import 'transcription_models.dart';

/// Uma narração em áudio e o plano de cortes dela.
class Narration {
  const Narration({required this.speech, required this.timeline, required this.pace,
    this.cues = const [], this.measuredWords = false, this.finishedPath, this.retakes, this.draft = false});

  factory Narration.fromJson(Map<String, dynamic> json) => Narration(
    speech: [
      for (final item in json['speech'] as List) TimeRange.fromJson(Map<String, dynamic>.from(item as Map)),
    ],
    timeline: EditTimeline.fromJson(Map<String, dynamic>.from(json['timeline'] as Map)),
    pace: CutPace.fromName(json['pace']),
    cues: [
      for (final item in json['cues'] as List) SubtitleCueData.fromJson(Map<String, dynamic>.from(item as Map)),
    ],
    measuredWords: json['measuredWords'] == true,
    finishedPath: json['finishedPath'] as String?,
    retakes: json['retakes'] == null ? null : Retake.listFromJson(json['retakes']),
    draft: json['draft'] == true,
  );

  final List<TimeRange> speech;
  final EditTimeline timeline;
  final CutPace pace;

  /// O texto, com os tempos do áudio original. Vazio enquanto não for transcrito.
  final List<SubtitleCueData> cues;
  final bool measuredWords;

  /// O áudio já cortado.
  final String? finishedPath;

  /// As frases faladas de novo. Nulo enquanto elas não foram procuradas.
  final List<Retake>? retakes;

  /// Verdadeiro quando [cues] é só o rascunho de quem procurou as repetições.
  final bool draft;

  Map<String, Object?> toJson() => {
    'version': 1,
    'speech': [for (final range in speech) range.toJson()],
    'timeline': timeline.toJson(),
    'pace': pace.name,
    'cues': [for (final cue in cues) cue.toJson()],
    'measuredWords': measuredWords,
    'finishedPath': finishedPath,
    if (retakes case final retakes?) 'retakes': [for (final retake in retakes) retake.toJson()],
    if (draft) 'draft': true,
  };

  Narration copyWith({EditTimeline? timeline, CutPace? pace, List<TimeRange>? speech,
    List<SubtitleCueData>? cues, bool? measuredWords, String? finishedPath, List<Retake>? retakes,
    bool? draft}) => Narration(
      speech: speech ?? this.speech, timeline: timeline ?? this.timeline, pace: pace ?? this.pace,
      cues: cues ?? this.cues, measuredWords: measuredWords ?? this.measuredWords,
      finishedPath: finishedPath ?? this.finishedPath, retakes: retakes ?? this.retakes, draft: draft ?? this.draft,
    );

  Narration withPace(CutPace pace) => copyWith(pace: pace, timeline: planCuts(
    sourceDuration: timeline.sourceDuration, speech: speech, pace: pace, retakes: retakes ?? const []));

  /// Tira ou traz de volta a repetição [index].
  Narration withRetake(int index, {required bool removed}) {
    final next = switchRetake((timeline: timeline, cues: cues, retakes: retakes ?? const []), index,
      removed: removed, speech: speech, pace: pace);
    return copyWith(timeline: next.timeline, cues: next.cues, retakes: next.retakes);
  }

  /// Junta o que o Whisper ouviu. Se ele ouviu com clareza uma fala que o
  /// detector tinha perdido, ela volta para o áudio.
  Narration withRecognition(Recognition heard) {
    final retakes = keepChoices(heard.retakes, this.retakes ?? const []);
    final plan = planSpeech(speech, heard.cues, apart: [for (final retake in retakes) retake.range]);
    var timeline = this.timeline;
    // As pausas que a pessoa trouxe de volta ficam; as repetições são refeitas.
    for (final retake in this.retakes ?? const <Retake>[]) {
      if (retake.removed) timeline = timeline.withRetake(retake.range, speech, pace);
    }
    for (final range in plan.speech) {
      if (speech.contains(range)) continue;
      final start = range.start - pace.leadIn;
      final end = range.end + pace.tail;
      timeline = timeline.keeping(TimeRange(start.isNegative ? Duration.zero : start,
        end > timeline.sourceDuration ? timeline.sourceDuration : end));
    }
    for (final retake in retakes) {
      if (retake.removed) timeline = timeline.withoutRetake(retake.range, plan.speech, pace);
    }
    return copyWith(speech: plan.speech, timeline: timeline, cues: visibleCues(plan.cues, retakes),
      measuredWords: heard.measuredWords, retakes: retakes, draft: heard.draft);
  }

  /// O texto para copiar, com os tempos do áudio já cortado.
  String transcript(TranscriptStyle style) {
    final cues = timeline.retimeCues(this.cues);
    return switch (style) {
      TranscriptStyle.frase => [
        for (final cue in cues) '${formatHundredths(cue.start)} - ${formatHundredths(cue.end)}  ${cue.text}',
      ],
      TranscriptStyle.palavra => [
        for (final cue in cues)
          for (final word in cue.words) '${formatHundredths(word.start)}  ${word.text}',
      ],
    }.join('\n');
  }
}

enum TranscriptStyle {
  frase('Por frase'),
  palavra('Por palavra');

  const TranscriptStyle(this.label);
  final String label;
}

/// 02:07,34
String formatHundredths(Duration value) {
  final hundredths = (value.inMilliseconds / 10).round();
  String two(int number) => number.toString().padLeft(2, '0');
  return '${two(hundredths ~/ 6000)}:${two(hundredths ~/ 100 % 60)},${two(hundredths % 100)}';
}

/// O nome do arquivo pronto: "Espirro.m4a" vira "Espirro - pronta.m4a".
String finishedName(String title) {
  final dot = title.lastIndexOf('.');
  final base = (dot > 0 ? title.substring(0, dot) : title)
    .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), ' ').trim();
  // O Android não aceita nome de arquivo com mais de 255 bytes.
  final short = base.length > 60 ? base.substring(0, 60).trim() : base;
  return '${short.isEmpty || short.startsWith('.') ? 'Narração' : short} - pronta.m4a';
}

/// O filtro do FFmpeg que tira as pausas do som.
///
/// Os trechos vão em grupos: com todos ligados direto na entrada, cada pedaço do
/// som passaria por todos eles, e uma narração longa levaria o triplo do tempo.
String soundCutFilter(EditTimeline timeline, {int groupSize = 25}) {
  final ranges = timeline.keepRanges;
  final groups = [for (var i = 0; i < ranges.length; i += groupSize) ranges.skip(i).take(groupSize).toList()];
  final fade = formatFilterSeconds(audioFade);
  String trim(Duration start, Duration end) =>
      'atrim=start=${formatFilterSeconds(start)}:end=${formatFilterSeconds(end)}';
  // O relógio passa a contar as amostras, como no WAV em que a fala foi achada.
  // Sem isto, um arquivo com falhas na marcação do tempo cortaria no lugar errado.
  final graph = StringBuffer('[0:a:0]asetpts=N/SR/TB,asplit=${groups.length}');
  graph.writeAll([for (final (g, _) in groups.indexed) '[g$g]']);
  graph.write(';');
  for (final (g, group) in groups.indexed) {
    graph.write('[g$g]${trim(group.first.start, group.last.end)},asplit=${group.length}');
    graph.writeAll([for (final (i, _) in group.indexed) '[s${g}_$i]']);
    graph.write(';');
    for (final (i, range) in group.indexed) {
      graph.write('[s${g}_$i]${trim(range.start, range.end)},asetpts=PTS-STARTPTS,afade=t=in:d=$fade,'
        'afade=t=out:st=${formatFilterSeconds(range.duration - audioFade)}:d=$fade[a${g}_$i];');
    }
  }
  for (final (g, group) in groups.indexed) {
    graph.writeAll([for (final (i, _) in group.indexed) '[a${g}_$i]']);
  }
  graph.write('concat=n=${ranges.length}:v=0:a=1[pronta]');
  return graph.toString();
}

/// Corta as pausas de um arquivo de áudio e transcreve a narração.
class NarrationService {
  final _engine = SpeechEngine();

  /// O que a pessoa deve saber sobre a última escuta.
  String? get notice => _engine.notice;
  void cancel() => _engine.cancel();

  /// Acha as pausas e já deixa o áudio pronto.
  Future<Narration> cut({required String audioPath, required String projectId, required String title,
    required CutPace pace, required StageCallback onStage, required ProgressCallback onProgress}) async {
    _engine.begin();
    final folder = await SpeechEngine.projectDirectory(projectId);
    onStage('Abrindo a narração…');
    final info = (await FFprobeKit.getMediaInformation(audioPath)).getMediaInformation();
    if (info == null || !info.getStreams().any((stream) => stream.getType() == 'audio')) {
      throw StateError('Não consegui ler o som desse arquivo. Tente com outro, como MP3, M4A ou WAV.');
    }
    final wav = await _engine.extractSound(audioPath, folder);
    // 16 mil amostras de 2 bytes por segundo, depois de um cabeçalho curto.
    final duration = Duration(milliseconds: (await wav.length() - 44) ~/ 32);
    final speech = await _engine.findSpeech(wav, onStage, onProgress);
    if (speech.isEmpty) throw StateError('Não encontrei nenhuma fala nesse áudio.');
    return finish(
      Narration(speech: speech, pace: pace,
        timeline: EditTimeline.fromSpeech(sourceDuration: duration, speechRanges: speech, pace: pace)),
      audioPath: audioPath, projectId: projectId, title: title, onStage: onStage,
    );
  }

  /// Gera de novo o áudio pronto, com os cortes que estão em [narration].
  Future<Narration> finish(Narration narration, {required String audioPath, required String projectId,
    required String title, required StageCallback onStage}) async {
    _engine.begin();
    onStage('Gerando o áudio pronto…');
    final folder = await SpeechEngine.projectDirectory(projectId);
    final script = File('${folder.path}/corte_do_som.txt');
    await script.writeAsString(soundCutFilter(narration.timeline), flush: true);
    final temporary = File('${folder.path}/narracao_tmp.m4a');
    final session = await FFmpegKit.execute([
      '-y', '-i', quoteArgument(audioPath), '-filter_complex_script', quoteArgument(script.path),
      '-map', '[pronta]', '-c:a', 'aac', '-b:a', '192k', '-movflags', '+faststart', quoteArgument(temporary.path),
    ].join(' '));
    final code = await session.getReturnCode();
    try {
      if (_engine.cancelled || ReturnCode.isCancel(code)) throw StateError('Processamento cancelado.');
      if (!ReturnCode.isSuccess(code) || !await temporary.exists()) {
        throw StateError('Não foi possível gerar o áudio. ${await session.getOutput() ?? 'FFmpeg falhou.'}');
      }
      final media = (await FFprobeKit.getMediaInformation(temporary.path)).getMediaInformation();
      final seconds = double.tryParse(media?.getDuration() ?? '');
      final expected = narration.timeline.outputDuration.inMilliseconds / 1000;
      if (seconds == null || (seconds - expected).abs() > 0.3) {
        throw StateError('O áudio saiu com o tamanho errado e foi descartado. Tente de novo.');
      }
      final output = File('${folder.path}/pronta/${finishedName(title)}');
      await output.parent.create(recursive: true);
      if (await output.exists()) await output.delete();
      await temporary.rename(output.path);
      final finished = narration.copyWith(finishedPath: output.path);
      await save(projectId, finished);
      return finished;
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  /// Escreve o texto e acha as frases repetidas. Com [repeatsOnly], só acha as
  /// repetidas, que é bem mais rápido, e o texto fica de rascunho.
  Future<Narration> transcribe(Narration narration, {required String audioPath, required String projectId,
    bool repeatsOnly = false,
    required String title, required TranscriptionModel model, required StageCallback onStage,
    required ProgressCallback onProgress}) async {
    _engine.begin();
    final folder = await SpeechEngine.projectDirectory(projectId);
    var wav = File('${folder.path}/audio_16k_mono.wav');
    if (!await wav.exists()) wav = await _engine.extractSound(audioPath, folder);
    final heard = repeatsOnly
        ? await _engine.findRepeats(wav, narration.speech, folder, model, onStage, onProgress)
        : await _engine.recognize(wav, narration.speech, folder, model, onStage, onProgress,
            known: narration.draft ? narration.retakes : null);
    final result = narration.withRecognition(heard);
    if (result.cues.isEmpty) throw StateError('Não entendi nenhuma palavra nesse áudio.');
    if (!listEquals(result.timeline.keepRanges, narration.timeline.keepRanges)) {
      return finish(result, audioPath: audioPath, projectId: projectId, title: title, onStage: onStage);
    }
    await save(projectId, result);
    return result;
  }

  Future<void> save(String projectId, Narration narration) async {
    final folder = await SpeechEngine.projectDirectory(projectId);
    await File('${folder.path}/narracao.json').writeAsString(jsonEncode(narration.toJson()), flush: true);
  }

  Future<Narration?> load(String projectId) async {
    final folder = await SpeechEngine.projectDirectory(projectId);
    final file = File('${folder.path}/narracao.json');
    if (!await file.exists()) return null;
    try {
      return Narration.fromJson(Map<String, dynamic>.from(jsonDecode(await file.readAsString()) as Map));
    } on Object {
      // Um arquivo cortado no meio não pode impedir de abrir: o app corta de novo.
      return null;
    }
  }
}
