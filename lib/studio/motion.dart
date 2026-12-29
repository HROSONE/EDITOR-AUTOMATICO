import 'dart:math';
import 'dart:ui';

import '../services/edit_timeline.dart';
import 'follow.dart';
import 'studio_project.dart';
import 'tracker.dart';

/// Como a imagem está na tela: aumentada, virada e puxada para um lado. A prévia
/// e o vídeo pronto usam a mesma conta. As distâncias são em larguras da tela, a
/// partir do meio.
class Pose {
  const Pose({this.zoom = 1, this.turn = 0, this.x = 0, this.y = 0});
  static const still = Pose();

  final double zoom;

  /// Em radianos, no sentido do relógio.
  final double turn;
  final double x;
  final double y;

  bool get isStill => (zoom - 1).abs() < 1e-4 && turn.abs() < 1e-4 && x.abs() < 1e-4 && y.abs() < 1e-4;

  /// Aumenta sem tirar [focus] do lugar. Ele vai de 0 a 1 na largura e na altura.
  factory Pose.toward(double zoom, Offset focus, double tall) => Pose(zoom: zoom,
    x: (focus.dx - 0.5) * (1 - zoom), y: (focus.dy - 0.5) * tall * (1 - zoom));

  /// Esta posição aplicada depois de [first].
  Pose after(Pose first) {
    final c = cos(turn) * zoom, s = sin(turn) * zoom;
    return Pose(zoom: zoom * first.zoom, turn: turn + first.turn,
      x: first.x * c - first.y * s + x, y: first.x * s + first.y * c + y);
  }

  static Pose mix(Pose a, Pose b, double k) => Pose(zoom: a.zoom + (b.zoom - a.zoom) * k,
    turn: a.turn + (b.turn - a.turn) * k, x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k);

  /// Aumenta o que faltar para nenhuma beirada aparecer.
  Pose covering(double tall) {
    var need = zoom;
    final c = cos(turn), s = sin(turn);
    for (final (cx, cy) in [(-0.5, -tall / 2), (0.5, -tall / 2), (-0.5, tall / 2), (0.5, tall / 2)]) {
      final dx = cx - x, dy = cy - y;
      need = max(need, max((dx * c + dy * s).abs() * 2, (dy * c - dx * s).abs() * 2 / tall));
    }
    return need <= zoom ? this : Pose(zoom: need + 0.002, turn: turn, x: x, y: y);
  }
}

/// Um movimento pronto.
enum MoveKind {
  zoomIn('Zoom para dentro'),
  zoomOut('Zoom para fora'),
  punch('Zoom rápido'),
  turnRight('Giro para a direita'),
  turnLeft('Giro para a esquerda'),
  spin('Volta inteira'),
  slide('De lado'),
  shake('Tremida');

  const MoveKind(this.label);
  final String label;

  /// Os que puxam a imagem de repente e pedem um som junto.
  bool get sudden => this == punch || this == spin || this == shake;
}

/// Um movimento num pedaço do arquivo. Os tempos são os do arquivo original, para
/// ele continuar na mesma cena depois de um corte.
class ClipMove {
  const ClipMove({required this.kind, required this.span, this.focus = const Offset(0.5, 0.5)});

  factory ClipMove.fromJson(Map<String, dynamic> json) => ClipMove(
    kind: MoveKind.values.firstWhere((kind) => kind.name == json['kind'], orElse: () => MoveKind.zoomIn),
    span: TimeRange.fromJson(Map<String, dynamic>.from(json['span'] as Map)),
    focus: Offset((json['x'] as num?)?.toDouble() ?? 0.5, (json['y'] as num?)?.toDouble() ?? 0.5));

  final MoveKind kind;
  final TimeRange span;

  /// Para onde o zoom vai, de 0 a 1 na largura e na altura da tela.
  final Offset focus;

  ClipMove copyWith({MoveKind? kind, TimeRange? span, Offset? focus}) =>
      ClipMove(kind: kind ?? this.kind, span: span ?? this.span, focus: focus ?? this.focus);
  Map<String, Object?> toJson() => {'kind': kind.name, 'span': span.toJson(), 'x': focus.dx, 'y': focus.dy};

  /// Onde a imagem está depois de [at] do começo de um movimento de [length].
  Pose poseAt(Duration at, Duration length, double tall) {
    final seconds = at.inMicroseconds / 1e6;
    final u = length <= Duration.zero ? 1.0 : (at.inMicroseconds / length.inMicroseconds).clamp(0.0, 1.0);
    final soft = (1 - cos(pi * u)) / 2;
    Pose near(double zoom) => Pose.toward(zoom, focus, tall);
    final pose = switch (kind) {
      MoveKind.zoomIn => near(1 + 0.28 * soft),
      MoveKind.zoomOut => near(1.28 - 0.28 * soft),
      MoveKind.punch => near(1 + 0.3 * _rush(seconds / 0.22) + 0.06 * u),
      MoveKind.turnRight => Pose(turn: _degrees(-5 + 11 * soft)).after(near(1.04 + 0.08 * u)),
      MoveKind.turnLeft => Pose(turn: _degrees(5 - 11 * soft)).after(near(1.04 + 0.08 * u)),
      // Só procura o alvo depois da volta, senão a beirada pediria um zoom enorme.
      MoveKind.spin => Pose(turn: seconds >= 0.7 ? 0 : 2 * pi * _soft(seconds / 0.7)).after(Pose.toward(1 + 0.12 * u,
        Offset.lerp(const Offset(0.5, 0.5), focus, _soft((seconds - 0.6) / 0.6))!, tall)),
      MoveKind.slide => Pose(zoom: 1.26, x: 0.12 - 0.24 * soft),
      MoveKind.shake => () {
        final force = 0.03 * max(0.0, 1 - seconds / 0.6);
        return Pose(x: force * sin(seconds * 71), y: force * cos(seconds * 57), turn: force * 0.5 * sin(seconds * 47))
          .after(near(1.1 + 0.1 * u));
      }(),
    };
    return pose.covering(tall);
  }
}

double _degrees(double value) => value * pi / 180;

/// Sai rápido e chega devagar.
double _rush(double k) => 1 - pow(1 - k.clamp(0.0, 1.0), 3).toDouble();
double _soft(double k) => (1 - cos(pi * k.clamp(0.0, 1.0))) / 2;

/// Um ponto marcado à mão: a imagem passa por aqui nesta hora do arquivo.
class Keyframe {
  const Keyframe(this.at, this.pose);
  factory Keyframe.fromJson(Map<String, dynamic> json) {
    double read(String key) => (json[key] as num).toDouble();
    return Keyframe(Duration(milliseconds: json['ms'] as int),
      Pose(zoom: read('zoom'), turn: read('turn'), x: read('x'), y: read('y')));
  }

  final Duration at;
  final Pose pose;

  Map<String, Object?> toJson() => {
    'ms': at.inMilliseconds, 'zoom': pose.zoom, 'turn': pose.turn, 'x': pose.x, 'y': pose.y,
  };
}

/// Como um vídeo passa para o seguinte.
enum JoinKind {
  zoom('Zoom'),
  spin('Giro'),
  slide('Deslizar'),
  flash('Clarão'),
  dark('Escurecer');

  const JoinKind(this.label);
  final String label;

  static JoinKind? fromName(Object? name) => values.where((kind) => kind.name == name).firstOrNull;

  /// O clarão é positivo e o escuro é negativo.
  int get light => switch (this) { flash => 1, dark => -1, _ => 0 };

  /// [near] é 1 bem na emenda e 0 longe dela.
  Pose poseAt(double near, {required bool leaving, required double tall}) {
    final k = near * near * near;
    final side = leaving ? 1.0 : -1.0;
    return switch (this) {
      zoom => Pose(zoom: 1 + 0.9 * k),
      spin => Pose(turn: side * _degrees(65) * k).covering(tall),
      slide => Pose(x: -side * 0.3 * k).covering(tall),
      _ => Pose.still,
    };
  }
}

/// Tudo o que mexe na imagem de um item da faixa principal, com os tempos já
/// contados do começo dele na linha do tempo.
class ClipMotion {
  ClipMotion(this.clip, {this.before, this.after, required this.tall, required double aspect}) : duration = clip.duration,
    fitted = clip.fill == aspect * tall > 1 ? Size(tall * aspect, tall) : Size(1, 1 / aspect) {
    for (final follow in clip.follows) {
      final from = clip.placeOf(follow.span.start), to = clip.placeOf(follow.span.end);
      if (to > from) follows.add((follow: follow, from: from, to: to));
    }
    for (final move in clip.moves) {
      final from = clip.placeOf(move.span.start), to = clip.placeOf(move.span.end);
      // Quem a imagem acompanha já está no meio da tela, e o zoom vai para ele.
      final centered = follows.any((item) => from < item.to && to > item.from);
      if (to - from >= const Duration(milliseconds: 40)) {
        moves.add((move: centered ? move.copyWith(focus: const Offset(0.5, 0.5)) : move, from: from, to: to));
      }
    }
    moves.sort((a, b) => a.from.compareTo(b.from));
    for (final (index, point) in clip.points.indexed) {
      if (clip.keep.any((range) => point.at >= range.start && point.at <= range.end)) {
        points.add((index: index, at: clip.placeOf(point.at), pose: point.pose));
      }
    }
    points.sort((a, b) => a.at.compareTo(b.at));
    _seams.addAll(clip.seams);
    const most = Duration(milliseconds: 280);
    final share = duration * 0.4;
    joinLength = share < most ? share : most;
  }

  final MainClip clip;

  /// As transições dos dois lados.
  final JoinKind? before;
  final JoinKind? after;

  /// A altura da tela em larguras.
  final double tall;
  final Duration duration;

  /// O tamanho da imagem parada, em larguras da tela.
  final Size fitted;
  late final Duration joinLength;
  final follows = <({Follow follow, Duration from, Duration to})>[];
  final moves = <({ClipMove move, Duration from, Duration to})>[];
  final points = <({int index, Duration at, Pose pose})>[];
  final _seams = <Duration>[];

  static const _blend = Duration(milliseconds: 260);

  bool get moving => follows.isNotEmpty || moves.isNotEmpty || points.any((point) => !point.pose.isStill) ||
      (before != null && before!.light == 0) || (after != null && after!.light == 0);

  Pose _moved(Duration at) {
    final index = moves.lastIndexWhere((item) => item.from <= at);
    if (index < 0) return Pose.still;
    final now = moves[index];
    final inside = at < now.to || now.to >= duration;
    Pose end(int index) {
      final item = moves[index];
      final length = item.to - item.from;
      return item.move.poseAt(length, length, tall);
    }
    // Depois do fim, a imagem volta para o lugar.
    if (!inside) return Pose.mix(end(index), Pose.still, _rush((at - now.to).inMicroseconds / _blend.inMicroseconds));
    final pose = now.move.poseAt(at - now.from, now.to - now.from, tall);
    // Um movimento sai de onde o anterior parou, menos quando há um corte ali.
    if (index == 0 || at - now.from >= _blend || now.from - moves[index - 1].to > const Duration(milliseconds: 40) ||
        _seams.any((seam) => (seam - now.from).inMilliseconds.abs() <= 40)) {
      return pose;
    }
    return Pose.mix(end(index - 1), pose, _rush((at - now.from).inMicroseconds / _blend.inMicroseconds)).covering(tall);
  }

  /// O tempo que a imagem leva para chegar perto de quem ela segue.
  static const settling = Duration(milliseconds: 500);
  static const _ease = settling, _touch = Duration(milliseconds: 100);

  /// O enquadramento de um personagem: ele no meio, sem nunca passar da beirada.
  Pose _framed(int index, Duration at) {
    final (:follow, :from, :to) = follows[index];
    final now = at < from ? from : at;
    // No fim de um trecho a hora não pode pular para depois do corte.
    final source = now >= to ? clip.sourceUntil(to) : clip.sourceOf(now);
    // A folga cobre os arredondamentos do vídeo pronto.
    const spare = 0.0015;
    final zoom = max(1 / fitted.width, tall / fitted.height) * follow.zoom * 1.004;
    final wide = fitted.width * zoom, high = fitted.height * zoom;
    final sideways = max(0.0, wide / 2 - 0.5 - spare), upward = max(0.0, high / 2 - tall / 2 - spare);
    final moved = follow.at(source, (place) => Offset(((0.5 - place.dx) * wide).clamp(-sideways, sideways),
      ((0.5 - place.dy) * high).clamp(-upward, upward)));
    return Pose(zoom: zoom, x: moved.dx, y: moved.dy);
  }

  Pose _followed(Duration at, [int? which]) {
    final index = which ?? follows.lastIndexWhere((item) => item.from <= at);
    if (index < 0) return Pose.still;
    final (:follow, :from, :to) = follows[index];
    final goesOn = index + 1 < follows.length && follows[index + 1].from - to <= _touch;
    final cut = follow.stop == TrackStop.scene;
    final Pose pose;
    if (at < to || goesOn || to >= duration - _touch) {
      pose = _framed(index, at < to ? at : to);
    } else {
      pose = cut ? Pose.still
          : Pose.mix(_framed(index, to), Pose.still, _soft((at - to).inMicroseconds / _ease.inMicroseconds));
    }
    if (at - from >= _ease || from <= _touch) return pose;
    if (index > 0 && follows[index - 1].follow.stop == TrackStop.scene && from - follows[index - 1].to <= _touch) return pose;
    return Pose.mix(_followed(at, index - 1), pose, _soft((at - from).inMicroseconds / _ease.inMicroseconds));
  }

  /// O personagem que a imagem acompanha nesta hora.
  ({Follow follow, Duration from, Duration to})? followAt(Duration at) =>
      follows.where((item) => at >= item.from && (at < item.to || at >= duration && item.to >= duration)).firstOrNull;

  /// O lugar da imagem, de 0 a 1, que está em [screen] nesta hora. A tela é
  /// contada em larguras, a partir do meio.
  Offset placeUnder(Offset screen, Duration at) {
    final pose = poseAt(at);
    final dx = screen.dx - pose.x, dy = screen.dy - pose.y;
    final c = cos(pose.turn), s = sin(pose.turn);
    return Offset((dx * c + dy * s) / pose.zoom / fitted.width + 0.5, (dy * c - dx * s) / pose.zoom / fitted.height + 0.5);
  }

  /// O contrário de [placeUnder].
  Offset screenOf(Offset place, Duration at) {
    final pose = poseAt(at);
    final x = (place.dx - 0.5) * fitted.width * pose.zoom, y = (place.dy - 0.5) * fitted.height * pose.zoom;
    final c = cos(pose.turn), s = sin(pose.turn);
    return Offset(x * c - y * s + pose.x, x * s + y * c + pose.y);
  }

  /// Onde os pontos marcados à mão põem a imagem.
  Pose markedAt(Duration at) {
    if (points.isEmpty) return Pose.still;
    final next = points.indexWhere((point) => point.at > at);
    if (next == 0) return points.first.pose;
    if (next < 0) return points.last.pose;
    final a = points[next - 1], b = points[next];
    return Pose.mix(a.pose, b.pose, _soft((at - a.at).inMicroseconds / (b.at - a.at).inMicroseconds));
  }

  double _near(Duration away) => joinLength <= Duration.zero ? 0
      : (1 - away.inMicroseconds / joinLength.inMicroseconds).clamp(0.0, 1.0);

  /// A posição da imagem depois de [at] do começo deste item.
  Pose poseAt(Duration at) {
    var pose = markedAt(at).after(_moved(at));
    if (follows.isNotEmpty) pose = pose.after(_followed(at));
    if (before case final join?) {
      final near = _near(at);
      if (near > 0) pose = join.poseAt(near, leaving: false, tall: tall).after(pose);
    }
    if (after case final join?) {
      final near = _near(duration - at);
      if (near > 0) pose = join.poseAt(near, leaving: true, tall: tall).after(pose);
    }
    return pose;
  }

  /// O quanto a tela está branca, ou preta quando é negativo.
  double lightAt(Duration at) {
    final from = before == null ? 0.0 : before!.light * _near(at);
    final to = after == null ? 0.0 : after!.light * _near(duration - at);
    return from.abs() > to.abs() ? from : to;
  }

  /// O ponto marcado em cima de [at].
  ({int index, Duration at, Pose pose})? pointNear(Duration at) => points
    .where((point) => (point.at - at).inMilliseconds.abs() <= 70).firstOrNull;
}

/// O movimento de cada item da faixa principal, na ordem deles.
List<ClipMotion> motionOf(StudioProject project) {
  final canvas = project.canvas;
  final clips = project.clips;
  return [
    for (final (index, clip) in clips.indexed)
      ClipMotion(clip, tall: canvas.height / canvas.width, aspect: project.mediaOf(clip).aspect,
        before: index == 0 ? null : clips[index - 1].join, after: index == clips.length - 1 ? null : clip.join),
  ];
}
