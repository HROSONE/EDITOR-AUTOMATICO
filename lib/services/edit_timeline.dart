class TimeRange {
  const TimeRange(this.start, this.end);
  final Duration start;
  final Duration end;
  Duration get duration => end - start;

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
    leadIn: Duration(milliseconds: 200), tail: Duration(milliseconds: 300), minCut: Duration(milliseconds: 300)),
  normal('Normal', 'Tira as pausas e deixa um respiro curto.',
    leadIn: Duration(milliseconds: 110), tail: Duration(milliseconds: 170), minCut: Duration(milliseconds: 150)),
  rapido('Rápido', 'Uma fala quase colada na outra, como nos Shorts.',
    leadIn: Duration(milliseconds: 50), tail: Duration(milliseconds: 90), minCut: Duration(milliseconds: 100));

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
  const RecognizedCue({required this.start, required this.end, required this.text, required this.confidence});
  final Duration start;
  final Duration end;
  final String text;
  final double confidence;
}

class SpeechPlan {
  const SpeechPlan({required this.speech, required this.cues});
  final List<TimeRange> speech;
  final List<SubtitleCueData> cues;
}

/// Combina o detector de voz com as legendas.
///
/// O detector diz onde há voz; o Whisper diz o quê, mas com tempos frouxos, que
/// invadem as pausas, e às vezes inventa frases no silêncio. Então as legendas
/// são encaixadas nas falas, e as que ficam longe de qualquer voz só valem
/// quando o Whisper tem confiança nelas (aí o trecho também é preservado).
SpeechPlan planSpeech(List<TimeRange> vad, List<RecognizedCue> cues, {
  Duration near = const Duration(milliseconds: 600),
  double minConfidence = 0.6,
}) {
  if (vad.isEmpty) {
    return SpeechPlan(
      speech: [for (final c in cues) TimeRange(c.start, c.end)],
      cues: [for (final c in cues) SubtitleCueData(start: c.start, end: c.end, text: c.text)],
    );
  }
  final speech = [...vad];
  final accepted = <RecognizedCue>[];
  for (final cue in cues) {
    final gap = vad.map((r) => _distance(r, cue.start, cue.end)).reduce((a, b) => a < b ? a : b);
    if (gap > near) {
      if (cue.confidence < minConfidence) continue;
      speech.add(TimeRange(cue.start, cue.end));
    }
    accepted.add(cue);
  }
  speech.sort((a, b) => a.start.compareTo(b.start));

  const minimum = Duration(milliseconds: 500);
  final aligned = <SubtitleCueData>[];
  for (final cue in accepted) {
    final touching = speech.where((r) => r.start < cue.end && cue.start < r.end).toList();
    var start = cue.start;
    var end = cue.end;
    if (touching.isEmpty) {
      final nearest = speech.reduce((a, b) =>
        _distance(a, cue.start, cue.end) <= _distance(b, cue.start, cue.end) ? a : b);
      if (nearest.start >= cue.end) {
        start = nearest.start;
        end = nearest.start + minimum;
      } else {
        start = nearest.end - minimum;
        end = nearest.end;
      }
    } else {
      if (start < touching.first.start) start = touching.first.start;
      if (end > touching.last.end) end = touching.last.end;
    }
    if (start.isNegative) start = Duration.zero;
    if (aligned.isNotEmpty && start < aligned.last.end) {
      final previous = aligned.last;
      // Duas legendas disputando o mesmo pedaço de fala dividem o tempo.
      if (end <= previous.end || end - previous.end < minimum) {
        final total = (end > previous.end ? end : previous.end) - previous.start;
        final middle = previous.start + total * (previous.text.length / (previous.text.length + cue.text.length));
        aligned[aligned.length - 1] = SubtitleCueData(start: previous.start, end: middle, text: previous.text);
        start = middle;
        if (end < previous.end) end = previous.end;
      } else {
        start = previous.end;
      }
    }
    if (end > start) aligned.add(SubtitleCueData(start: start, end: end, text: cue.text));
  }
  return SpeechPlan(speech: speech, cues: aligned);
}

Duration _distance(TimeRange range, Duration start, Duration end) {
  if (end < range.start) return range.start - end;
  if (start > range.end) return start - range.end;
  return Duration.zero;
}

class SubtitleCueData {
  const SubtitleCueData({required this.start, required this.end, required this.text});
  final Duration start;
  final Duration end;
  final String text;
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
    final sorted = speechRanges
      .where((r) => r.end > Duration.zero && r.start < sourceDuration)
      .map((r) {
        final start = r.start - leadIn;
        final end = r.end + tail;
        return TimeRange(start < Duration.zero ? Duration.zero : start,
          end > sourceDuration ? sourceDuration : end);
      })
      .where((r) => r.duration >= const Duration(milliseconds: 180))
      .toList()..sort((a, b) => a.start.compareTo(b.start));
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
      result.add(SubtitleCueData(start: start, end: end, text: cue.text));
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
