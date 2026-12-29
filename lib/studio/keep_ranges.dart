import '../services/edit_timeline.dart';

/// Contas com os trechos que ficam de um vídeo ou de um áudio. Eles vão um
/// colado no outro na linha do tempo.
const shortestPiece = Duration(milliseconds: 100);

Duration keptDuration(List<TimeRange> keep) =>
    keep.fold(Duration.zero, (total, range) => total + range.duration);

/// Os mesmos trechos num arquivo que passa [speed] vezes mais rápido.
List<TimeRange> atSpeed(List<TimeRange> keep, double speed) =>
    [for (final range in keep) TimeRange(range.start * (1 / speed), range.end * (1 / speed))];

TimeRange spanOf(List<TimeRange> keep) => TimeRange(keep.first.start, keep.last.end);

/// A hora do arquivo original em que se está depois de [at] do começo do trecho.
Duration sourceAt(List<TimeRange> keep, Duration at) {
  var left = at.isNegative ? Duration.zero : at;
  for (final range in keep) {
    if (left < range.duration) return range.start + left;
    left -= range.duration;
  }
  return keep.last.end;
}

/// A hora do arquivo em que um trecho termina, sem pular para depois do corte.
Duration sourceBefore(List<TimeRange> keep, Duration at) {
  var left = at;
  for (final range in keep) {
    if (left <= range.duration) return range.start + (left.isNegative ? Duration.zero : left);
    left -= range.duration;
  }
  return keep.last.end;
}

/// O contrário de [sourceAt]. O que foi cortado cai na emenda mais próxima.
Duration keptAt(List<TimeRange> keep, Duration source) {
  var offset = Duration.zero;
  for (final range in keep) {
    if (source <= range.start) return offset;
    if (source < range.end) return offset + (source - range.start);
    offset += range.duration;
  }
  return offset;
}

/// Tira [amount] do começo. Com um valor negativo, traz de volta o que vem antes.
List<TimeRange> trimStart(List<TimeRange> keep, Duration amount, [Duration shortest = shortestPiece]) {
  if (amount.isNegative) {
    final first = keep.first;
    final start = first.start + amount;
    return [TimeRange(start.isNegative ? Duration.zero : start, first.end), ...keep.skip(1)];
  }
  final most = keptDuration(keep) - shortest;
  return _after(keep, amount > most ? (most.isNegative ? Duration.zero : most) : amount);
}

/// Tira [amount] do fim. Com um valor negativo, traz de volta o que vem depois,
/// até [limit].
List<TimeRange> trimEnd(List<TimeRange> keep, Duration amount, Duration limit, [Duration shortest = shortestPiece]) {
  if (amount.isNegative) {
    final last = keep.last;
    final end = last.end - amount;
    return [...keep.take(keep.length - 1), TimeRange(last.start, end > limit ? limit : end)];
  }
  final total = keptDuration(keep);
  final left = total - amount;
  return _before(keep, left < shortest ? (total < shortest ? total : shortest) : left);
}

/// Os dois lados de um corte em [at], ou nulo se um deles ficaria pequeno demais.
(List<TimeRange>, List<TimeRange>)? splitKeep(List<TimeRange> keep, Duration at,
    [Duration shortest = shortestPiece]) {
  if (at < shortest || keptDuration(keep) - at < shortest) return null;
  return (_before(keep, at), _after(keep, at));
}

List<TimeRange> _before(List<TimeRange> keep, Duration at) {
  final result = <TimeRange>[];
  var left = at;
  for (final range in keep) {
    if (left <= Duration.zero) break;
    result.add(left >= range.duration ? range : TimeRange(range.start, range.start + left));
    left -= range.duration;
  }
  return result;
}

List<TimeRange> _after(List<TimeRange> keep, Duration at) {
  final result = <TimeRange>[];
  var left = at;
  for (final range in keep) {
    if (left >= range.duration) {
      left -= range.duration;
      continue;
    }
    result.add(TimeRange(range.start + left, range.end));
    left = Duration.zero;
  }
  return result;
}

/// O que [plan] mantém dentro de [span]. Vazio quando não sobra nada que preste.
List<TimeRange> keepInside(List<TimeRange> plan, TimeRange span) => [
  for (final range in plan)
    if (range.end > span.start && range.start < span.end)
      if ((range.end < span.end ? range.end : span.end) - (range.start > span.start ? range.start : span.start) >=
          const Duration(milliseconds: 40))
        TimeRange(range.start > span.start ? range.start : span.start, range.end < span.end ? range.end : span.end),
];
