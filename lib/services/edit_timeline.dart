import 'caption_words.dart';

class TimeRange {
  const TimeRange(this.start, this.end);
  final Duration start;
  final Duration end;
  Duration get duration => end - start;
  bool contains(Duration at) => at >= start && at < end;

  @override
  bool operator ==(Object other) => other is TimeRange && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);
  Map<String, int> toJson() => {'startMs': start.inMilliseconds, 'endMs': end.inMilliseconds};
  factory TimeRange.fromJson(Map<String, dynamic> json) => TimeRange(
    Duration(milliseconds: json['startMs'] as int),
    Duration(milliseconds: json['endMs'] as int),
  );
}

/// Corrige a unidade do detector de voz. O whisper.cpp devolve os tempos em
/// centésimos de segundo, mas o whisper_cpp_flutter_plus 0.5.1 os lê como
/// segundos, então tudo chega 100 vezes maior. A versão do pacote está travada
/// no pubspec.yaml: ao atualizar, confira se isto ainda é necessário.
TimeRange vadRangeToTimeRange(Duration start, Duration end) =>
    TimeRange(start ~/ 100, end ~/ 100);

/// Quanto de respiro fica em volta de cada fala.
enum CutPace {
  suave('Suave', 'Deixa um respiro maior entre as falas.',
    leadIn: Duration(milliseconds: 120), tail: Duration(milliseconds: 180), minCut: Duration(milliseconds: 120)),
  normal('Normal', 'Tira as pausas e as respirações.',
    leadIn: Duration(milliseconds: 50), tail: Duration(milliseconds: 80), minCut: Duration(milliseconds: 80)),
  rapido('Rápido', 'Uma fala quase colada na outra, como nos Shorts.',
    leadIn: Duration(milliseconds: 30), tail: Duration(milliseconds: 40), minCut: Duration(milliseconds: 70));

  const CutPace(this.label, this.description,
    {required this.leadIn, required this.tail, required this.minCut});
  final String label;
  final String description;
  final Duration leadIn;
  final Duration tail;

  /// Pausas que sobrariam menores que isto não são cortadas: o pulo na imagem
  /// incomodaria mais do que a pausa.
  final Duration minCut;

  static CutPace fromName(Object? name) =>
      values.firstWhere((pace) => pace.name == name, orElse: () => normal);
}

/// Uma legenda como o Whisper entregou, com a confiança que ele deu às palavras.
class RecognizedCue {
  const RecognizedCue({required this.start, required this.end, required this.text, required this.confidence,
    this.words = const []});
  final Duration start;
  final Duration end;
  final String text;
  final double confidence;

  /// Vazio quando o Whisper não deu o tempo de cada palavra.
  final List<CaptionWord> words;

  /// O mesmo, [offset] mais tarde.
  RecognizedCue shifted(Duration offset) => RecognizedCue(
    start: start + offset, end: end + offset, text: text, confidence: confidence, words: [
      for (final word in words) CaptionWord(start: word.start + offset, end: word.end + offset, text: word.text),
    ]);
}

class SpeechPlan {
  const SpeechPlan({required this.speech, required this.cues});
  final List<TimeRange> speech;
  final List<SubtitleCueData> cues;
}

/// Combina o detector de voz com o que o Whisper ouviu.
///
/// O detector diz onde há voz; o Whisper diz o quê, mas às vezes inventa frases
/// no silêncio. Então o texto que fica longe de qualquer voz só vale quando o
/// Whisper tem confiança nele (aí o trecho também é preservado). As palavras que
/// sobram são encaixadas nas falas e agrupadas em legendas.
///
/// [apart] são trechos que ficaram fora de [cues], já transcritos à parte.
SpeechPlan planSpeech(List<TimeRange> vad, List<RecognizedCue> cues, {
  List<TimeRange> apart = const [],
  Duration near = const Duration(milliseconds: 600),
  double minConfidence = 0.6,
}) {
  final voice = speechOutside(vad, apart);
  final found = <TimeRange>[];
  final words = <CaptionWord>[];
  for (final cue in cues) {
    if (vad.isEmpty) {
      found.add(TimeRange(cue.start, cue.end));
    } else {
      final gap = voice.isEmpty ? null
          : voice.map((r) => _distance(r, cue.start, cue.end)).reduce((a, b) => a < b ? a : b);
      if (gap == null || gap > near) {
        if (cue.confidence < minConfidence || apart.any((r) => _distance(r, cue.start, cue.end) == Duration.zero)) continue;
        found.add(TimeRange(cue.start, cue.end));
      }
    }
    words.addAll(cue.words.isNotEmpty ? cue.words
        : spreadWords(splitWords(cue.text), cue.start, cue.end, [...voice, ...found]));
  }
  List<TimeRange> sorted(List<TimeRange> ranges) => [...ranges, ...found]..sort((a, b) => a.start.compareTo(b.start));
  return SpeechPlan(speech: sorted(vad), cues: [
    for (final phrase in groupPhrases(fitWords(words, sorted(voice)))) SubtitleCueData.fromWords(phrase),
  ]);
}

/// As falas fora de [cut].
List<TimeRange> speechOutside(List<TimeRange> speech, Iterable<TimeRange> cut) {
  var left = [...speech];
  for (final hole in cut) {
    left = [
      for (final range in left)
        if (range.end <= hole.start || range.start >= hole.end) range else ...[
          if (range.start < hole.start) TimeRange(range.start, hole.start),
          if (range.end > hole.end) TimeRange(hole.end, range.end),
        ],
    ];
  }
  return left;
}

/// Põe as palavras em ordem e dentro das falas.
///
/// O fim de cada palavra é certeiro, mas o começo é só o fim da anterior. Quando
/// há uma pausa entre as duas, a palavra começa depois dela.
List<CaptionWord> fitWords(List<CaptionWord> words, List<TimeRange> speech) {
  const minimum = Duration(milliseconds: 80);
  const ms90 = Duration(milliseconds: 90);
  const ms150 = Duration(milliseconds: 150);
  const ms250 = Duration(milliseconds: 250);
  final starts = <Duration>[];
  for (final word in words) {
    var start = word.start;
    if (speech.isNotEmpty && start < speech.first.start) start = speech.first.start;
    for (var i = 0; i + 1 < speech.length; i++) {
      final pause = TimeRange(speech[i].end, speech[i + 1].start);
      if (pause.end <= start || pause.duration < const Duration(milliseconds: 60)) continue;
      if (pause.start >= word.end) break;
      final before = pause.start - start;
      final spokenAfter = word.end - pause.end >= const Duration(milliseconds: 40);
      if (spokenAfter && (before <= ms90 || (before <= ms250 && pause.duration >= ms150))) {
        start = pause.end;
      } else if (start > pause.start && pause.end - start < start - pause.start) {
        start = pause.end;
      }
    }
    if (starts.isNotEmpty && start < starts.last + minimum) start = starts.last + minimum;
    starts.add(start);
  }
  return [
    for (var i = 0; i < words.length; i++)
      CaptionWord(text: words[i].text, start: starts[i], end: _wordEnd(
        starts[i], words[i].end, i + 1 < words.length ? starts[i + 1] : null, speech, minimum)),
  ];
}

/// A palavra fica até a próxima começar ou até a voz parar, o que vier antes.
Duration _wordEnd(Duration start, Duration end, Duration? next, List<TimeRange> speech, Duration minimum) {
  var limit = next ?? end;
  for (var i = 0; i < speech.length; i++) {
    if (speech[i].end <= start) continue;
    // Um buraquinho no meio da palavra não a encerra.
    var last = i;
    while (last + 1 < speech.length &&
        (speech[last + 1].start - speech[last].end < const Duration(milliseconds: 120) || speech[last].end < end - const Duration(milliseconds: 60))) {
      last++;
    }
    if (speech[last].end < limit) limit = speech[last].end;
    break;
  }
  return limit < start + minimum ? start + minimum : limit;
}

Duration _distance(TimeRange range, Duration start, Duration end) {
  if (end < range.start) return range.start - end;
  if (start > range.end) return start - range.end;
  return Duration.zero;
}

class SubtitleCueData {
  const SubtitleCueData({required this.start, required this.end, required this.text, this.words = const []});
  SubtitleCueData.fromWords(List<CaptionWord> words) : this(
    start: words.first.start, end: words.last.end, text: words.map((word) => word.text).join(' '), words: words);
  final Duration start;
  final Duration end;
  final String text;

  /// O tempo de cada palavra. Vazio nos projetos de versões antigas.
  final List<CaptionWord> words;

  Map<String, Object> toJson() => {
    'startMs': start.inMilliseconds, 'endMs': end.inMilliseconds, 'text': text,
    'words': [for (final word in words) word.toJson()],
  };
  factory SubtitleCueData.fromJson(Map<String, dynamic> json) => SubtitleCueData(
    start: Duration(milliseconds: json['startMs'] as int),
    end: Duration(milliseconds: json['endMs'] as int),
    text: json['text'] as String,
    words: [
      for (final word in json['words'] as List) CaptionWord.fromJson(Map<String, dynamic>.from(word as Map)),
    ],
  );
}

class EditTimeline {
  const EditTimeline({required this.sourceDuration, required this.keepRanges});
  final Duration sourceDuration;
  final List<TimeRange> keepRanges;

  Duration get outputDuration => keepRanges.fold(Duration.zero, (total, range) => total + range.duration);
  Duration get removedDuration => sourceDuration - outputDuration;

  List<TimeRange> get removedRanges {
    final removed = <TimeRange>[];
    var cursor = Duration.zero;
    for (final range in keepRanges) {
      if (range.start > cursor) removed.add(TimeRange(cursor, range.start));
      cursor = range.end;
    }
    if (cursor < sourceDuration) removed.add(TimeRange(cursor, sourceDuration));
    return removed;
  }

  factory EditTimeline.fromSpeech({
    required Duration sourceDuration,
    required List<TimeRange> speechRanges,
    CutPace pace = CutPace.normal,
  }) {
    final leadIn = pace.leadIn;
    final tail = pace.tail;
    final mergeGap = pace.minCut;
    if (sourceDuration <= Duration.zero || speechRanges.isEmpty) {
      return EditTimeline(sourceDuration: sourceDuration,
        keepRanges: sourceDuration > Duration.zero ? [TimeRange(Duration.zero, sourceDuration)] : const []);
    }
    final joined = <TimeRange>[];
    for (final range in [...speechRanges]..sort((a, b) => a.start.compareTo(b.start))) {
      if (joined.isNotEmpty && range.start - joined.last.end <= const Duration(milliseconds: 60)) {
        final previous = joined.removeLast();
        joined.add(TimeRange(previous.start, range.end > previous.end ? range.end : previous.end));
      } else {
        joined.add(range);
      }
    }
    final sorted = joined
      .where((r) => r.end > Duration.zero && r.start < sourceDuration && r.duration >= const Duration(milliseconds: 40))
      .map((r) {
        final start = r.start - leadIn;
        final end = r.end + tail;
        return TimeRange(start < Duration.zero ? Duration.zero : start,
          end > sourceDuration ? sourceDuration : end);
      })
      .toList();
    if (sorted.isEmpty) {
      return EditTimeline(sourceDuration: sourceDuration, keepRanges: [TimeRange(Duration.zero, sourceDuration)]);
    }
    final merged = <TimeRange>[];
    var current = sorted.first;
    for (final next in sorted.skip(1)) {
      if (next.start - current.end <= mergeGap) {
        current = TimeRange(current.start, next.end > current.end ? next.end : current.end);
      } else {
        merged.add(current);
        current = next;
      }
    }
    merged.add(current);
    final kept = merged.fold(Duration.zero, (sum, r) => sum + r.duration);
    if (kept < const Duration(milliseconds: 500) || kept.inMilliseconds / sourceDuration.inMilliseconds < 0.08) {
      return EditTimeline(sourceDuration: sourceDuration, keepRanges: [TimeRange(Duration.zero, sourceDuration)]);
    }
    return EditTimeline(sourceDuration: sourceDuration, keepRanges: merged);
  }

  /// O mesmo plano, com [extra] de volta.
  EditTimeline keeping(TimeRange extra) {
    final merged = <TimeRange>[];
    for (final range in [...keepRanges, extra]..sort((a, b) => a.start.compareTo(b.start))) {
      if (merged.isEmpty || range.start > merged.last.end) {
        merged.add(range);
      } else {
        final previous = merged.removeLast();
        merged.add(TimeRange(previous.start, range.end > previous.end ? range.end : previous.end));
      }
    }
    return EditTimeline(sourceDuration: sourceDuration, keepRanges: merged);
  }

  Duration mapToOutput(Duration sourceTime) {
    if (keepRanges.isEmpty) return Duration.zero;
    var offset = Duration.zero;
    for (final range in keepRanges) {
      if (sourceTime <= range.start) return offset;
      if (sourceTime <= range.end) return offset + (sourceTime - range.start);
      offset += range.duration;
    }
    return outputDuration;
  }

  List<SubtitleCueData> retimeCues(List<SubtitleCueData> cues) {
    final result = <SubtitleCueData>[];
    for (final cue in cues) {
      final start = mapToOutput(cue.start);
      final end = mapToOutput(cue.end);
      if (end - start < const Duration(milliseconds: 80)) continue;
      result.add(SubtitleCueData(start: start, end: end, text: cue.text, words: [
        for (final word in cue.words)
          CaptionWord(start: mapToOutput(word.start), end: mapToOutput(word.end), text: word.text),
      ]));
    }
    result.sort((a, b) => a.start.compareTo(b.start));
    return result;
  }

  /// Encaixa cada corte na borda de um quadro. Sem isso cada emenda ganha uma
  /// fração de quadro e, num vídeo com muitos cortes, a legenda vai atrasando.
  EditTimeline snappedToFrames(double fps) {
    final frame = Duration.microsecondsPerSecond / fps;
    Duration snap(Duration value) =>
        Duration(microseconds: ((value.inMicroseconds / frame).round() * frame).round());
    return EditTimeline(sourceDuration: sourceDuration, keepRanges: [
      for (final range in keepRanges)
        if (snap(range.end) > snap(range.start)) TimeRange(snap(range.start), snap(range.end)),
    ]);
  }

  Map<String, Object?> toJson() => {
    'sourceDurationMs': sourceDuration.inMilliseconds,
    'keepRanges': keepRanges.map((r) => r.toJson()).toList(),
  };

  factory EditTimeline.fromJson(Map<String, dynamic> json) => EditTimeline(
    sourceDuration: Duration(milliseconds: json['sourceDurationMs'] as int),
    keepRanges: (json['keepRanges'] as List<dynamic>)
      .map((item) => TimeRange.fromJson(Map<String, dynamic>.from(item as Map))).toList(),
  );
}

class FrameRate {
  const FrameRate(this.expression, this.value);

  /// Como o FFmpeg quer: "30" ou "30000/1001".
  final String expression;
  final double value;
}

const _commonFrameRates = [
  FrameRate('24000/1001', 24000 / 1001), FrameRate('24', 24), FrameRate('25', 25),
  FrameRate('30000/1001', 30000 / 1001), FrameRate('30', 30), FrameRate('50', 50),
  FrameRate('60000/1001', 60000 / 1001), FrameRate('60', 60),
];

/// O ritmo comum mais próximo do que o arquivo informa, como "2997/100".
FrameRate pickFrameRate(String? average) {
  final parts = (average ?? '').split('/').map(double.tryParse).toList();
  var fps = parts.isEmpty ? null : parts.first;
  if (fps != null && parts.length == 2 && (parts[1] ?? 0) > 0) fps = fps / parts[1]!;
  if (fps == null || !fps.isFinite || fps <= 0) return _commonFrameRates[4];
  final target = fps;
  return _commonFrameRates.reduce((a, b) => (a.value - target).abs() <= (b.value - target).abs() ? a : b);
}

class SrtCodec {
  static Duration parseTimestamp(String value) {
    final normalized = value.trim().replaceAll('.', ',');
    final match = RegExp(r'^(\d{2,}):(\d{2}):(\d{2}),(\d{3})$').firstMatch(normalized);
    if (match == null) throw FormatException('Timestamp SRT inválido: $value');
    return Duration(hours: int.parse(match.group(1)!), minutes: int.parse(match.group(2)!),
      seconds: int.parse(match.group(3)!), milliseconds: int.parse(match.group(4)!));
  }

  static String formatTimestamp(Duration value) {
    final safe = value.isNegative ? Duration.zero : value;
    final h = safe.inHours.toString().padLeft(2, '0');
    final m = (safe.inMinutes % 60).toString().padLeft(2, '0');
    final s = (safe.inSeconds % 60).toString().padLeft(2, '0');
    final ms = (safe.inMilliseconds % 1000).toString().padLeft(3, '0');
    return '$h:$m:$s,$ms';
  }

  static List<SubtitleCueData> parse(String source) {
    final cues = <SubtitleCueData>[];
    final normalized = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
    if (normalized.isEmpty) return cues;
    for (final block in normalized.split(RegExp(r'\n\s*\n'))) {
      final lines = block.split('\n');
      final timingLine = lines.indexWhere((line) => line.contains('-->'));
      if (timingLine < 0 || timingLine + 1 >= lines.length) continue;
      final times = lines[timingLine].split('-->');
      if (times.length != 2) continue;
      final text = lines.skip(timingLine + 1).join('\n').trim();
      if (text.isEmpty) continue;
      try {
        final start = parseTimestamp(times[0]);
        final end = parseTimestamp(times[1]);
        if (end > start) cues.add(SubtitleCueData(start: start, end: end, text: text));
      } on FormatException {
        continue;
      }
    }
    cues.sort((a, b) => a.start.compareTo(b.start));
    return cues;
  }

  static String write(List<SubtitleCueData> cues) {
    final out = StringBuffer();
    for (var i = 0; i < cues.length; i++) {
      final cue = cues[i];
      out.writeln(i + 1);
      out.writeln('${formatTimestamp(cue.start)} --> ${formatTimestamp(cue.end)}');
      out.writeln(cue.text);
      out.writeln();
    }
    return out.toString();
  }
}
