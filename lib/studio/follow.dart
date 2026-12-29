import 'dart:math';
import 'dart:ui';

import '../services/edit_timeline.dart';
import 'tracker.dart';

/// Um personagem que a imagem acompanha. O caminho dele fica guardado nas horas e
/// nas medidas do arquivo original, então cortes, velocidade e formato da tela
/// mudam sem precisar procurar de novo.
class Follow {
  const Follow({required this.span, required this.path, this.zoom = 1.5, this.stop});

  factory Follow.fromJson(Map<String, dynamic> json) {
    final numbers = [for (final value in json['path'] as List) (value as num) / _grain];
    return Follow(span: TimeRange.fromJson(Map<String, dynamic>.from(json['span'] as Map)),
      zoom: ((json['zoom'] as num?)?.toDouble() ?? 1.5).clamp(leastZoom, mostZoom),
      stop: TrackStop.values.where((stop) => stop.name == json['stop']).firstOrNull,
      path: [for (var i = 0; i + 1 < numbers.length; i += 2) Offset(numbers[i], numbers[i + 1])]);
  }

  /// Quantos lugares do caminho há em cada segundo do arquivo.
  static const rate = 15;
  static const leastZoom = 1.0, mostZoom = 3.0;
  static const _grain = 10000;

  final TimeRange span;

  /// Onde ele está, de 0 a 1 na largura e na altura da imagem, a partir do começo de [span].
  final List<Offset> path;

  /// 1 é o menor enquadramento que enche a tela.
  final double zoom;

  /// Por que o caminho acabou, ou nulo se ele foi até o fim.
  final TrackStop? stop;

  Follow withZoom(double zoom) => Follow(span: span, path: path, zoom: zoom, stop: stop);

  /// O mesmo caminho, só até a hora [at] do arquivo.
  Follow until(Duration at) => at >= span.end ? this : Follow(span: TimeRange(span.start, at), zoom: zoom,
    path: path.sublist(0, min(path.length, _indexOf(at).ceil() + 1)));

  double _indexOf(Duration source) => max(0.0, (source - span.start).inMicroseconds * rate / 1e6);

  /// O lugar na hora [source] do arquivo, sem os tremidos. Cada lugar passa antes
  /// por [place], que o segura dentro do que cabe na tela.
  Offset at(Duration source, Offset Function(Offset raw) place) {
    final index = _indexOf(source);
    const spread = 0.32 * rate;
    final from = (index - 3 * spread).floor(), to = (index + 3 * spread).ceil();
    var sum = Offset.zero;
    var total = 0.0;
    for (var i = from; i <= to; i++) {
      final away = (i - index) / spread;
      final weight = exp(-away * away / 2);
      // Antes do começo e depois do fim vale o lugar da ponta.
      sum += place(path[i.clamp(0, path.length - 1)]) * weight;
      total += weight;
    }
    return sum / total;
  }

  Map<String, Object?> toJson() => {
    'span': span.toJson(), 'zoom': zoom, if (stop != null) 'stop': stop!.name,
    'path': [for (final place in path) ...[(place.dx * _grain).round(), (place.dy * _grain).round()]],
  };
}

/// O ponto que a pessoa pôs em cima de alguém, nas medidas da imagem.
class FollowMark {
  const FollowMark({required this.clip, required this.source, required this.place, required this.size});

  /// O círculo na tela, em larguras dela.
  static const smallest = 0.08, usual = 0.28, largest = 0.9;

  final String clip;

  /// A hora do arquivo em que o ponto foi posto.
  final Duration source;
  final Offset place;

  /// O tamanho do círculo, em larguras da imagem.
  final double size;

  FollowMark copyWith({Offset? place, double? size}) =>
      FollowMark(clip: clip, source: source, place: place ?? this.place, size: size ?? this.size);
}

/// Põe [next] entre os que já existem: o que vinha antes para onde ele começa, e o
/// que ele cobre sai.
List<Follow> withFollow(List<Follow> old, Follow next) => [
  for (final item in old)
    if (item.span.start < next.span.start) item.until(next.span.start),
  next,
  for (final item in old)
    if (item.span.start >= next.span.end) item,
];
