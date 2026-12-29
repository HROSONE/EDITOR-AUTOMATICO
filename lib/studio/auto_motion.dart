import '../services/edit_timeline.dart';
import 'motion.dart';
import 'studio_project.dart';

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
    beats.addAll([for (final seam in item.seams) start + seam]);
    if (written) continue;
    for (final speech in project.heard[item.media]?.speech ?? const <TimeRange>[]) {
      if (item.keep.any((range) => speech.start >= range.start && speech.start < range.end)) {
        beats.add(start + item.placeOf(speech.start));
      }
    }
  }
  return beats.toList()..sort();
}

/// Quanto a imagem se mexe.
enum MotionPace {
  parado(1), calmo(2), normal(1), agitado(0.6);

  const MotionPace(this.stretch);

  /// Quanto cada movimento dura, comparado com o normal.
  final double stretch;
}

/// Divide [length] em pedaços de um a quatro segundos, mudando nas [beats].
/// [stretch] deixa os pedaços mais longos ou mais curtos.
List<TimeRange> cutByBeats(Duration length, List<Duration> beats, {double stretch = 1}) {
  final shortest = _shortest * stretch, wanted = _wanted * stretch, longest = _longest * stretch;
  if (length < const Duration(milliseconds: 400)) return const [];
  final result = <TimeRange>[];
  var at = Duration.zero;
  while (at < length) {
    if (length - at <= longest && (length - at < shortest * 2 || beats.every((beat) =>
        beat - at < shortest || length - beat < shortest))) {
      result.add(TimeRange(at, length));
      break;
    }
    Duration? best;
    for (final beat in beats) {
      if (beat - at < shortest || beat - at > longest || length - beat < shortest) continue;
      if (best == null || (beat - at - wanted).abs() < (best - at - wanted).abs()) best = beat;
    }
    final end = best ?? (length - at - wanted < shortest ? at + (length - at) * 0.5 : at + wanted);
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

/// Põe um movimento em cada pedaço do vídeo, trocando quando a fala troca. Só usa
/// [kinds], e cada um de [highlights] começa na hora marcada. O mesmo movimento
/// nunca aparece duas vezes seguidas: sem outro para pôr, o pedaço fica parado.
StudioProject withAutoMoves(StudioProject project, {MotionPace pace = MotionPace.normal,
  List<MoveKind> kinds = MoveKind.values, List<({Duration at, MoveKind kind})> highlights = const []}) {
  final beats = beatsOf(project);
  final pieces = <({String clip, TimeRange span, MoveKind? wanted})>[];
  for (final (:clip, :start) in project.placedClips) {
    final marks = <({Duration at, MoveKind? kind})>[(at: Duration.zero, kind: null)];
    for (final mark in highlights) {
      final at = mark.at - start;
      if (at.isNegative || clip.duration - at < _least) continue;
      if (at - marks.last.at >= _least) {
        marks.add((at: at, kind: mark.kind));
      } else if (marks.length == 1 && marks.first.kind == null) {
        marks[0] = (at: Duration.zero, kind: mark.kind);
      }
    }
    for (final (index, mark) in marks.indexed) {
      final length = (index + 1 < marks.length ? marks[index + 1].at : clip.duration) - mark.at;
      final cuts = pace == MotionPace.parado
          ? [if (mark.kind != null) TimeRange(Duration.zero, length < _wanted ? length : _wanted)]
          : cutByBeats(length, [
              for (final beat in beats)
                if (beat - start > mark.at && beat - start < mark.at + length) beat - start - mark.at,
            ], stretch: pace.stretch);
      for (final (number, cut) in cuts.indexed) {
        pieces.add((clip: clip.id, wanted: number == 0 ? mark.kind : null, span: TimeRange(
          clip.sourceOf(mark.at + cut.start), clip.sourceUntil(mark.at + cut.end))));
      }
    }
  }
  final order = [for (final kind in _order) if (kinds.contains(kind)) kind];
  final moves = <String, List<ClipMove>>{};
  MoveKind? last;
  var turn = 0;
  for (final (index, piece) in pieces.indexed) {
    var kind = piece.wanted == last ? null : piece.wanted;
    final after = index + 1 < pieces.length ? pieces[index + 1].wanted : null;
    for (var tries = 0; kind == null && tries < order.length; tries++) {
      final next = order[turn++ % order.length];
      if (next != last && next != after) kind = next;
    }
    if (kind != null) (moves[piece.clip] ??= []).add(ClipMove(kind: kind, span: piece.span));
    last = kind;
  }
  return project.withClips([for (final clip in project.clips) clip.copyWith(moves: moves[clip.id] ?? const [])]);
}

/// Um destaque mais curto que isto passaria sem ser visto.
const _least = Duration(milliseconds: 600);

const _joins = [JoinKind.zoom, JoinKind.slide, JoinKind.flash, JoinKind.spin, JoinKind.dark];

/// Uma transição em cada troca de vídeo, só com [kinds] e sem repetir a anterior
/// enquanto houver outra.
StudioProject withAutoJoins(StudioProject project, {List<JoinKind> kinds = JoinKind.values}) {
  final order = [for (final kind in _joins) if (kinds.contains(kind)) kind];
  return project.withClips([
    for (final (index, clip) in project.clips.indexed)
      clip.withJoin(index == project.clips.length - 1 || order.isEmpty ? null : order[index % order.length]),
  ]);
}
