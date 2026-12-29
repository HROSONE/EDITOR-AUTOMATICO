import '../services/edit_timeline.dart';
import 'keep_ranges.dart';
import 'motion.dart';
import 'studio_project.dart';

/// A hora do arquivo em que um trecho termina, sem pular para depois do corte.
Duration sourceBefore(List<TimeRange> keep, Duration at) {
  var left = at;
  for (final range in keep) {
    if (left <= range.duration) return range.start + (left.isNegative ? Duration.zero : left);
    left -= range.duration;
  }
  return keep.last.end;
}

const _shortest = Duration(milliseconds: 1200);
const _wanted = Duration(milliseconds: 2400);
const _longest = Duration(milliseconds: 4000);

/// O lugar vazio em volta de [at] para um movimento novo. Num vídeo comprido, ele
/// começa onde a prévia está e dura poucos segundos.
TimeRange freeSpan(ClipMotion motion, Duration at) {
  var from = Duration.zero, to = motion.duration;
  for (final move in motion.moves) {
    if (move.to <= at && move.to > from) from = move.to;
    if (move.from > at && move.from < to) to = move.from;
  }
  if (to - from <= _longest) return TimeRange(from, to);
  final start = to - at < _shortest ? to - _shortest : at;
  final end = start + const Duration(seconds: 3);
  return TimeRange(start, end + const Duration(milliseconds: 600) > to ? to : end);
}

/// As horas do vídeo em que uma frase começa ou um corte acontece.
List<Duration> beatsOf(StudioProject project) {
  final beats = <Duration>{for (final placed in project.placedCues) placed.cue.start};
  final written = beats.isNotEmpty;
  for (final item in project.speakers) {
    final start = project.startOf(item);
    var at = start;
    for (final range in item.keep.take(item.keep.length - 1)) {
      beats.add(at += range.duration);
    }
    if (written) continue;
    for (final speech in project.heard[item.media]?.speech ?? const <TimeRange>[]) {
      if (item.keep.any((range) => speech.start >= range.start && speech.start < range.end)) {
        beats.add(start + keptAt(item.keep, speech.start));
      }
    }
  }
  return beats.toList()..sort();
}

/// Divide [length] em pedaços de um a quatro segundos, mudando nas [beats].
List<TimeRange> cutByBeats(Duration length, List<Duration> beats) {
  if (length < const Duration(milliseconds: 400)) return const [];
  final result = <TimeRange>[];
  var at = Duration.zero;
  while (at < length) {
    if (length - at <= _longest && (length - at < _shortest * 2 || beats.every((beat) =>
        beat - at < _shortest || length - beat < _shortest))) {
      result.add(TimeRange(at, length));
      break;
    }
    Duration? best;
    for (final beat in beats) {
      if (beat - at < _shortest || beat - at > _longest || length - beat < _shortest) continue;
      if (best == null || (beat - at - _wanted).abs() < (best - at - _wanted).abs()) best = beat;
    }
    final end = best ?? (length - at - _wanted < _shortest ? at + (length - at) * 0.5 : at + _wanted);
    result.add(TimeRange(at, end));
    at = end;
  }
  return result;
}

/// A ordem dos movimentos. Um nunca repete o jeito do que veio antes dele.
const _order = [
  MoveKind.punch, MoveKind.zoomOut, MoveKind.turnRight, MoveKind.zoomIn, MoveKind.slide, MoveKind.zoomOut,
  MoveKind.turnLeft, MoveKind.punch, MoveKind.zoomOut, MoveKind.spin, MoveKind.zoomIn, MoveKind.turnRight,
  MoveKind.zoomOut, MoveKind.shake, MoveKind.slide, MoveKind.zoomIn, MoveKind.turnLeft, MoveKind.zoomOut,
];

/// Põe um movimento em cada pedaço do vídeo, trocando quando a fala troca.
StudioProject withAutoMoves(StudioProject project) {
  final beats = beatsOf(project);
  var turn = 0;
  return project.withClips([
    for (final placed in project.placedClips)
      placed.clip.copyWith(moves: [
        for (final piece in cutByBeats(placed.clip.duration, [
          for (final beat in beats)
            if (beat > placed.start && beat < placed.start + placed.clip.duration) beat - placed.start,
        ]))
          ClipMove(kind: _order[turn++ % _order.length], span: TimeRange(
            sourceAt(placed.clip.keep, piece.start), sourceBefore(placed.clip.keep, piece.end))),
      ]),
  ]);
}

const _joins = [JoinKind.zoom, JoinKind.slide, JoinKind.flash, JoinKind.spin, JoinKind.dark];

/// Uma transição em cada troca de vídeo, sem repetir a anterior.
StudioProject withAutoJoins(StudioProject project) => project.withClips([
  for (final (index, clip) in project.clips.indexed)
    clip.withJoin(index == project.clips.length - 1 ? null : _joins[index % _joins.length]),
]);
