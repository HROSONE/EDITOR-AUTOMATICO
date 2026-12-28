import 'dart:math';
import 'dart:typed_data';

import 'caption_words.dart';
import 'edit_timeline.dart';
import 'sound_print.dart';

/// Uma frase que foi falada de novo logo depois: a tentativa que veio antes.
class Retake {
  const Retake({required this.range, required this.cues, required this.again,
    required this.sure, required this.removed, this.chosen = false});

  factory Retake.fromJson(Map<String, dynamic> json) => Retake(
    range: TimeRange.fromJson(json),
    cues: [
      for (final item in json['cues'] as List) SubtitleCueData.fromJson(Map<String, dynamic>.from(item as Map)),
    ],
    again: json['again'] as String,
    sure: json['sure'] == true,
    removed: json['removed'] == true,
    // A versão 0.8.0 não anotava isto e não cortava na dúvida.
    chosen: json['chosen'] as bool? ?? (json['sure'] == true) != (json['removed'] == true),
  );

  static List<Retake> listFromJson(Object? json) => [
    if (json is List)
      for (final item in json) Retake.fromJson(Map<String, dynamic>.from(item as Map)),
  ];

  /// Do começo da tentativa até a hora em que a pessoa recomeça.
  final TimeRange range;

  /// O que foi dito na tentativa, para a legenda voltar se ela for mantida.
  final List<SubtitleCueData> cues;

  /// O que foi dito no lugar dela.
  final String again;

  /// Falso quando o app ficou na dúvida. Ele corta também, mas avisa.
  final bool sure;
  final bool removed;

  /// A pessoa tocou em Manter ou em Tirar.
  final bool chosen;

  String get text => cues.map((cue) => cue.text).join(' ');

  Retake copyWith({List<SubtitleCueData>? cues, bool? removed, bool? chosen}) => Retake(
    range: range, cues: cues ?? this.cues, again: again, sure: sure, removed: removed ?? this.removed,
    chosen: chosen ?? this.chosen);

  Map<String, Object> toJson() => {
    ...range.toJson(), 'cues': [for (final cue in cues) cue.toJson()],
    'again': again, 'sure': sure, 'removed': removed, 'chosen': chosen,
  };
}

/// Um lugar em que o som recomeça igual a pouco antes. Falta conferir o texto.
class Restart {
  const Restart({required this.first, required this.start, required this.again, this.cost = 1});

  /// A fala da primeira vez, sem a pausa do fim.
  final TimeRange first;

  /// Quando a pessoa recomeça.
  final Duration start;

  /// O começo da segunda vez, o bastante para comparar.
  final TimeRange again;

  /// O quanto o som das duas vezes difere, como em [SoundPrint.find].
  final double cost;
  Duration get pause => start - first.end;
}

const _frame = Duration(milliseconds: 10);
int _at(Duration time) => time.inMilliseconds ~/ 10;

/// Procura pelo som os lugares em que alguém parou e recomeçou a frase.
///
/// O Whisper, quando ouve a gravação inteira, costuma engolir a tentativa que deu
/// errado e escrever a frase uma vez só. Por isso o texto dele sozinho não basta:
/// o som diz onde pode haver repetição, e aí cada vez é transcrita separada.
List<Restart> findRestarts(Float32List samples, List<TimeRange> speech) {
  if (speech.isEmpty) return const [];
  final voiced = <int>[
    for (final range in speech)
      for (var i = _at(range.start); i < _at(range.end); i++) i,
  ];
  final spoken = voiced.toSet();
  final print = SoundPrint(samples, spoken.contains);
  voiced.removeWhere((frame) => frame >= print.length);
  // Onde a fala volta depois de uma pausa, mesmo curta.
  final starts = <int>[
    for (final (i, range) in speech.indexed)
      if (i == 0 || range.start - speech[i - 1].end >= const Duration(milliseconds: 150)) _at(range.start),
  ];
  List<int> between(int from, int to, [int? count]) {
    final low = _lowerBound(voiced, from);
    var high = _lowerBound(voiced, to);
    if (count != null) high = min(high, low + count);
    return high > low ? voiced.sublist(low, high) : const [];
  }

  final found = <({int from, int start, double cost})>[];
  for (final start in starts.skip(1)) {
    int? from;
    var to = 0;
    var cost = 1.0;
    for (final (length, limit) in const [(45, 0.78), (70, 0.80), (100, 0.82)]) {
      final query = between(start, start + length * 2, length);
      if (query.length < 45) continue;
      // De trás para a frente: vale a vez mais perto desta.
      var low = max(from ?? 0, start - 1500);
      while (true) {
        final place = between(low, start);
        if (place.length < query.length * 0.55) break;
        final match = print.find(query, place);
        if (match.cost > limit) break;
        cost = match.cost;
        // Outra vez só conta depois do fim desta, senão seria a mesma, torta.
        if (from == null || match.from >= to - 5) (from, to) = (match.from, match.to);
        low = match.to - 5;
      }
    }
    // Uma tentativa que parou nas primeiras palavras, ou que voltou mudando a
    // frase: só o comecinho é igual, então ela tem que ser curta e vir logo antes.
    if (from == null) {
      final query = between(start, start + 40, 20);
      for (final earlier in starts.reversed) {
        if (earlier >= start) continue;
        final take = between(earlier, start);
        if (take.length > 300) break;
        if (query.length < 20 || take.length < 20 || start - take.last < 25) continue;
        final match = print.find(query, between(earlier, earlier + 40, 40), anchored: true);
        if (match.cost < 0.80) {
          from = earlier;
          cost = match.cost;
          break;
        }
      }
    }
    if (from == null) continue;
    found.add((from: _snap(from, starts, between, samples), start: start, cost: cost));
  }

  final result = <Restart>[];
  for (final (i, item) in found.indexed) {
    final take = between(item.from, item.start);
    if (take.length < 12) continue;
    // A segunda vez para onde a terceira começa, senão o Whisper junta as duas.
    var stop = item.start + (take.length * 1.6).round() + 150;
    if (i + 1 < found.length && found[i + 1].start < stop && found[i + 1].from < stop) stop = found[i + 1].start;
    final again = between(item.start, stop);
    result.add(Restart(
      cost: item.cost,
      first: TimeRange(_frame * item.from, _frame * (take.last + 1)),
      start: _frame * item.start,
      again: TimeRange(_frame * item.start, _frame * (again.last + 1)),
    ));
  }
  return result;
}

/// Leva o começo achado para o começo de uma fala, se houver um perto, ou para o
/// ponto mais baixo do som em volta, para o corte não pegar uma sílaba.
int _snap(int from, List<int> starts, List<int> Function(int, int, [int?]) between, Float32List samples) {
  for (final start in starts.reversed) {
    if (start > from + 25) continue;
    if (start >= from || between(start, from).length <= 25) return start;
    break;
  }
  var best = from;
  var lowest = double.infinity;
  for (var frame = max(0, from - 8); frame <= from + 4; frame++) {
    var energy = 0.0;
    for (var i = frame * 160 - 80; i < frame * 160 + 80; i++) {
      if (i >= 0 && i < samples.length) energy += samples[i] * samples[i];
    }
    if (energy < lowest) {
      lowest = energy;
      best = frame;
    }
  }
  return best;
}

int _lowerBound(List<int> sorted, int value) {
  var low = 0, high = sorted.length;
  while (low < high) {
    final middle = (low + high) >> 1;
    if (sorted[middle] < value) {
      low = middle + 1;
    } else {
      high = middle;
    }
  }
  return low;
}

enum RetakeVerdict { no, doubt, sure }

/// Decide pelo texto se [first] foi uma tentativa de dizer o que está em [again].
///
/// Certeza só quando tudo que foi dito na primeira vez aparece de novo, na mesma
/// ordem, no começo da segunda. "Muito, muito" e uma frase curta repetida logo em
/// seguida costumam ser de propósito.
RetakeVerdict judgeRetake(List<String> first, List<String> again, {required Duration pause}) {
  final a = [for (final word in first) _spoken(word)]..removeWhere((word) => word.isEmpty);
  final kept = [for (final word in again) if (_spoken(word).isNotEmpty) word];
  final b = [for (final word in kept) _spoken(word)];
  if (a.length < 2 || b.isEmpty) return RetakeVerdict.no;

  // Quantas palavras da primeira aparecem em ordem na segunda.
  bool alike(int i, int j) => _alike(a[i], b[j], broken: i == a.length - 1);
  final reach = min(b.length, a.length + 3);
  final table = List.generate(a.length + 1, (_) => List.filled(reach + 1, 0));
  for (var i = a.length - 1; i >= 0; i--) {
    for (var j = reach - 1; j >= 0; j--) {
      table[i][j] = max(alike(i, j) ? table[i + 1][j + 1] + 1 : 0, max(table[i + 1][j], table[i][j + 1]));
    }
  }
  final matched = table[0][0];
  if (matched < 2) return RetakeVerdict.no;

  final straight = a.length <= b.length && [for (var i = 0; i < a.length; i++) i].every((i) => alike(i, i));
  if (straight) {
    final broken = a.last != b[a.length - 1] && b[a.length - 1].startsWith(a.last);
    if (a.length < 3) {
      return broken && pause >= const Duration(milliseconds: 200) ? RetakeVerdict.sure : RetakeVerdict.doubt;
    }
    // Uma frase curta dita inteira duas vezes, quase sem pausa, é ênfase.
    final whole = !broken && (a.length == b.length || endsSentence(kept[a.length - 1]));
    if (whole && a.length <= 5 && pause < const Duration(milliseconds: 600)) return RetakeVerdict.doubt;
    return RetakeVerdict.sure;
  }
  if (!alike(0, 0)) return RetakeVerdict.no;
  if (a.length >= 6 && matched >= a.length - 1) return RetakeVerdict.sure;
  final share = matched / a.length;
  final reachesEnd = [for (var j = 0; j < reach; j++) j].any((j) => alike(a.length - 1, j));
  return share >= 0.6 || (reachesEnd && share >= 0.4) ? RetakeVerdict.doubt : RetakeVerdict.no;
}

/// O Whisper escreve o mesmo número ora "7", ora "sete".
String _spoken(String word) {
  final plain = plainWord(word);
  final number = int.tryParse(plain);
  return number != null && number >= 0 && number < _numbers.length ? _numbers[number] : plain;
}

const _numbers = [
  'zero', 'um', 'dois', 'três', 'quatro', 'cinco', 'seis', 'sete', 'oito', 'nove', 'dez', 'onze', 'doze',
  'treze', 'quatorze', 'quinze', 'dezesseis', 'dezessete', 'dezoito', 'dezenove', 'vinte',
];

/// Iguais, ou quase: o Whisper troca uma letra ou outra ("ele" e "eles"). Na
/// última palavra da tentativa, vale também uma palavra cortada no meio.
bool _alike(String a, String b, {required bool broken}) {
  if (a == b) return true;
  if (broken && a.length >= 2 && b.startsWith(a)) return true;
  final longest = max(a.length, b.length);
  if (longest < 4) return false;
  return _edits(a, b) <= (longest >= 8 ? 2 : 1);
}

int _edits(String a, String b) {
  var row = [for (var j = 0; j <= b.length; j++) j];
  for (var i = 1; i <= a.length; i++) {
    final next = [i];
    for (var j = 1; j <= b.length; j++) {
      next.add(min(min(next[j - 1], row[j]) + 1, row[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)));
    }
    row = next;
  }
  return row.last;
}

/// Junta os lugares em que o som recomeça com o que foi ouvido em cada um, e fica
/// com os que o texto confirma. As horas de [heard] são as da gravação.
List<Retake> retakesFrom(List<Restart> restarts, Map<TimeRange, List<RecognizedCue>> heard) {
  final result = <Retake>[];
  for (final restart in restarts) {
    final range = TimeRange(restart.first.start, restart.start);
    if (result.isNotEmpty && range.start < result.last.range.end) continue;
    final first = planSpeech([restart.first], heard[restart.first] ?? const []).cues;
    final again = [for (final cue in heard[restart.again] ?? const <RecognizedCue>[]) cue.text].join(' ');
    final verdict = judgeRetake(
      splitWords([for (final cue in first) cue.text].join(' ')), splitWords(again), pause: restart.pause);
    if (verdict == RetakeVerdict.no) continue;
    // Na dúvida também sai: ela fica na lista e volta com um toque.
    result.add(Retake(range: range, cues: first, again: again, sure: verdict == RetakeVerdict.sure, removed: true));
  }
  return result;
}

/// As legendas do vídeo: as do texto principal mais as das repetições que ficam.
List<SubtitleCueData> visibleCues(List<SubtitleCueData> cues, List<Retake> retakes) => [
  ...cues,
  for (final retake in retakes)
    if (!retake.removed) ...retake.cues,
]..sort((a, b) => a.start.compareTo(b.start));

/// Mantém o que a pessoa já tinha decidido sobre as mesmas repetições.
List<Retake> keepChoices(List<Retake> fresh, List<Retake> old) {
  bool near(Duration a, Duration b) => (a - b).abs() < const Duration(milliseconds: 200);
  return [
    for (final retake in fresh)
      if (old.where((o) => o.chosen && near(o.range.start, retake.range.start) && near(o.range.end, retake.range.end))
          .firstOrNull case final o?)
        retake.copyWith(removed: o.removed, chosen: true)
      else
        retake,
  ];
}

extension RetakeCuts on EditTimeline {
  /// O mesmo plano sem a tentativa em [range].
  EditTimeline withoutRetake(TimeRange range, List<TimeRange> speech, CutPace pace) {
    final area = _area(range, speech, pace);
    return EditTimeline(sourceDuration: sourceDuration, keepRanges: [
      for (final piece in speechOutside(keepRanges, [area]))
        if (piece.duration >= const Duration(milliseconds: 40)) piece,
    ]);
  }

  /// O mesmo plano com a tentativa de volta, já sem as pausas dela.
  EditTimeline withRetake(TimeRange range, List<TimeRange> speech, CutPace pace) {
    final area = _area(range, speech, pace);
    final whole = EditTimeline.fromSpeech(sourceDuration: sourceDuration, speechRanges: speech, pace: pace);
    var result = this;
    for (final piece in whole.keepRanges) {
      final start = piece.start > area.start ? piece.start : area.start;
      final end = piece.end < area.end ? piece.end : area.end;
      if (end > start) result = result.keeping(TimeRange(start, end));
    }
    return result;
  }

  /// O que sai junto com a tentativa: ela, a pausa depois e o respiro antes, sem
  /// encostar no fim da fala anterior nem no começo da que fica.
  static TimeRange _area(TimeRange range, List<TimeRange> speech, CutPace pace) {
    var before = Duration.zero;
    var inside = range.start;
    for (final piece in speech) {
      if (piece.start < range.start) before = piece.end < range.start ? piece.end : range.start;
      if (piece.start < range.end && piece.end > range.start) {
        inside = piece.end < range.end ? piece.end : range.end;
      }
    }
    var start = range.start - pace.leadIn;
    if (start < before + pace.tail) start = before + pace.tail < range.start ? before + pace.tail : range.start;
    if (before == Duration.zero && start.isNegative) start = Duration.zero;
    var end = range.end - pace.leadIn;
    if (end < inside) end = inside;
    return TimeRange(start, end);
  }
}

/// Os cortes das pausas e das repetições, para um ritmo.
EditTimeline planCuts({required Duration sourceDuration, required List<TimeRange> speech, required CutPace pace,
  required List<Retake> retakes}) {
  var timeline = EditTimeline.fromSpeech(sourceDuration: sourceDuration, speechRanges: speech, pace: pace);
  for (final retake in retakes) {
    if (retake.removed) timeline = timeline.withoutRetake(retake.range, speech, pace);
  }
  return timeline;
}

/// As pausas cortadas, sem as que saíram junto com uma repetição.
List<TimeRange> removedPauses(EditTimeline timeline, List<Retake> retakes) => [
  for (final range in timeline.removedRanges)
    if (!retakes.any((r) => r.removed && r.range.start < range.end && r.range.end > range.start &&
        range.end - r.range.start > const Duration(milliseconds: 200) && range.start < r.range.end - const Duration(milliseconds: 200)))
      range,
];

typedef RetakeState = ({EditTimeline timeline, List<SubtitleCueData> cues, List<Retake> retakes});

/// Tira ou traz de volta a repetição [index], com a legenda dela.
RetakeState switchRetake(RetakeState state, int index,
  {required bool removed, required List<TimeRange> speech, required CutPace pace}) {
  final retake = state.retakes[index];
  if (retake.removed == removed) return state;
  bool inside(SubtitleCueData cue) => cue.start >= retake.range.start && cue.start < retake.range.end;
  final cues = removed
      ? [for (final cue in state.cues) if (!inside(cue)) cue]
      : ([...state.cues, ...retake.cues]..sort((a, b) => a.start.compareTo(b.start)));
  // Uma correção feita no texto enquanto ela estava no vídeo não se perde.
  final own = removed ? [for (final cue in state.cues) if (inside(cue)) cue] : retake.cues;
  return (
    timeline: removed
        ? state.timeline.withoutRetake(retake.range, speech, pace)
        : state.timeline.withRetake(retake.range, speech, pace),
    cues: cues,
    retakes: [
      for (final (i, item) in state.retakes.indexed)
        i == index ? item.copyWith(removed: removed, chosen: true, cues: own.isEmpty ? retake.cues : own) : item,
    ],
  );
}
