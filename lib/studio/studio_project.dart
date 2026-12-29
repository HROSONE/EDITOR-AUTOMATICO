import 'dart:ui';

import '../services/caption_fonts.dart';
import '../services/caption_look.dart';
import '../services/caption_words.dart';
import '../services/edit_timeline.dart';
import '../services/narration_service.dart';
import 'keep_ranges.dart';
import 'follow.dart';
import 'motion.dart';

enum MediaKind { video, photo, sound }

T _named<T extends Enum>(List<T> values, Object? name, T fallback) =>
    values.firstWhere((value) => value.name == name, orElse: () => fallback);

Duration _ms(Object? value) => Duration(milliseconds: value as int);

List<TimeRange> _ranges(Object? json) => [
  for (final item in json as List) TimeRange.fromJson(Map<String, dynamic>.from(item as Map)),
];

/// Um arquivo que a pessoa trouxe para o projeto.
class StudioMedia {
  const StudioMedia({required this.id, required this.kind, required this.file, required this.name,
    required this.duration, this.width = 0, this.height = 0, this.rate, this.hasSound = false});

  factory StudioMedia.fromJson(Map<String, dynamic> json) => StudioMedia(
    id: json['id'] as String, kind: _named(MediaKind.values, json['kind'], MediaKind.video),
    file: json['file'] as String, name: json['name'] as String, duration: _ms(json['ms']),
    width: json['width'] as int, height: json['height'] as int, rate: json['rate'] as String?,
    hasSound: json['hasSound'] == true);

  final String id;
  final MediaKind kind;

  /// O nome dentro da pasta de arquivos do projeto.
  final String file;

  /// O nome que ele tinha no celular.
  final String name;

  /// Uma foto dura quanto a pessoa quiser, então aqui vai o máximo.
  final Duration duration;

  /// O tamanho com a imagem já em pé.
  final int width;
  final int height;

  /// O ritmo dos quadros, como o FFmpeg informa.
  final String? rate;
  final bool hasSound;

  bool get hasPicture => kind != MediaKind.sound;
  double get aspect => width > 0 && height > 0 ? width / height : 9 / 16;

  Map<String, Object?> toJson() => {
    'id': id, 'kind': kind.name, 'file': file, 'name': name, 'ms': duration.inMilliseconds,
    'width': width, 'height': height, if (rate != null) 'rate': rate, 'hasSound': hasSound,
  };
}

/// Os limites da velocidade de um vídeo.
const slowest = 0.25, fastest = 4.0;

/// Como a velocidade aparece escrita: 1,5x.
String speedText(double speed) {
  final text = speed.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
  return '${text.replaceFirst('.', ',')}x';
}

double _speed(Object? json) => json is num ? json.toDouble().clamp(slowest, fastest).toDouble() : 1;

/// Algo que ocupa um pedaço da linha do tempo.
abstract class StudioItem {
  const StudioItem({required this.id, required this.media, required this.keep, required this.volume, this.speed = 1});
  final String id;
  final String media;

  /// Os trechos do arquivo que ficam.
  final List<TimeRange> keep;

  /// 1 é o som como ele veio.
  final double volume;

  /// 2 passa duas vezes mais rápido, e 0,5 passa na metade da velocidade.
  final double speed;

  /// Os mesmos trechos de [keep], como se o arquivo já estivesse nesta velocidade.
  List<TimeRange> get shown => speed == 1 ? keep : atSpeed(keep, speed);

  Duration get duration => keptDuration(shown);

  /// A hora do arquivo que aparece depois de [at] do começo deste item.
  Duration sourceOf(Duration at) => speed == 1 ? sourceAt(keep, at) : sourceAt(shown, at) * speed;

  /// O mesmo que [sourceOf], sem pular para depois do corte.
  Duration sourceUntil(Duration at) => speed == 1 ? sourceBefore(keep, at) : sourceBefore(shown, at) * speed;

  /// Quanto falta do começo deste item até a hora [source] do arquivo.
  Duration placeOf(Duration source) => speed == 1 ? keptAt(keep, source) : keptAt(shown, source * (1 / speed));

  /// Onde ficam as emendas dos cortes, contando do começo deste item.
  List<Duration> get seams {
    var at = Duration.zero;
    final ranges = shown;
    return [for (final range in ranges.take(ranges.length - 1)) at += range.duration];
  }

  /// Tira [amount] da linha do tempo no começo ou no fim. Negativo traz de volta.
  List<TimeRange> cutStart(Duration amount) => trimStart(keep, amount * speed, shortestPiece * speed);
  List<TimeRange> cutEnd(Duration amount, Duration limit) => trimEnd(keep, amount * speed, limit, shortestPiece * speed);
  (List<TimeRange>, List<TimeRange>)? splitAt(Duration at) => splitKeep(keep, at * speed, shortestPiece * speed);

  StudioItem withKeep(List<TimeRange> keep);
  StudioItem withVolume(double volume);

  /// Só vídeos mudam de velocidade; o resto fica igual.
  StudioItem withSpeed(double speed) => this;
  StudioItem withId(String id);

  Map<String, Object?> toJson() => {
    'id': id, 'media': media, 'keep': [for (final range in keep) range.toJson()], 'volume': volume,
    if (speed != 1) 'speed': speed,
  };
}

/// Um vídeo ou uma foto da faixa principal. Eles ficam em fila, um depois do outro.
class MainClip extends StudioItem {
  const MainClip({required super.id, required super.media, required super.keep, super.volume = 1, super.speed,
    this.fill = false,
    this.moves = const [], this.points = const [], this.follows = const [], this.join});

  factory MainClip.fromJson(Map<String, dynamic> json) => MainClip(
    id: json['id'] as String, media: json['media'] as String, keep: _ranges(json['keep']),
    volume: (json['volume'] as num).toDouble(), speed: _speed(json['speed']), fill: json['fill'] == true,
    moves: [for (final item in json['moves'] as List? ?? const []) ClipMove.fromJson(Map<String, dynamic>.from(item as Map))],
    points: [for (final item in json['points'] as List? ?? const []) Keyframe.fromJson(Map<String, dynamic>.from(item as Map))],
    follows: [for (final item in json['follows'] as List? ?? const []) Follow.fromJson(Map<String, dynamic>.from(item as Map))],
    join: JoinKind.fromName(json['join']));

  /// Verdadeiro para encher a tela, mesmo cortando as beiradas.
  final bool fill;

  /// Os movimentos prontos, como o zoom e o giro.
  final List<ClipMove> moves;

  /// Os pontos marcados à mão.
  final List<Keyframe> points;

  /// Os personagens que a imagem acompanha, na ordem do tempo, sem se cruzarem.
  final List<Follow> follows;

  /// A transição para o vídeo seguinte.
  final JoinKind? join;

  MainClip copyWith({String? id, List<TimeRange>? keep, double? volume, double? speed, bool? fill,
    List<ClipMove>? moves, List<Keyframe>? points, List<Follow>? follows}) => MainClip(
      id: id ?? this.id, media: media, keep: keep ?? this.keep, volume: volume ?? this.volume,
      speed: speed ?? this.speed, fill: fill ?? this.fill,
      moves: moves ?? this.moves, points: points ?? this.points, follows: follows ?? this.follows, join: join);
  MainClip withJoin(JoinKind? join) => MainClip(id: id, media: media, keep: keep, volume: volume, speed: speed,
    fill: fill, moves: moves, points: points, follows: follows, join: join);
  @override
  MainClip withKeep(List<TimeRange> keep) => copyWith(keep: keep);
  @override
  MainClip withSpeed(double speed) => copyWith(speed: speed);
  @override
  MainClip withVolume(double volume) => copyWith(volume: volume);
  @override
  MainClip withId(String id) => copyWith(id: id);
  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(), 'fill': fill,
    if (moves.isNotEmpty) 'moves': [for (final move in moves) move.toJson()],
    if (points.isNotEmpty) 'points': [for (final point in points) point.toJson()],
    if (follows.isNotEmpty) 'follows': [for (final follow in follows) follow.toJson()],
    if (join != null) 'join': join!.name,
  };
}

/// Algo que começa numa hora escolhida: um som ou uma camada.
abstract class FloatingItem extends StudioItem {
  const FloatingItem({required super.id, required super.media, required super.keep, required super.volume,
    super.speed, required this.start});
  final Duration start;
  Duration get end => start + duration;
  FloatingItem withStart(Duration start);
  @override
  FloatingItem withKeep(List<TimeRange> keep);
  @override
  FloatingItem withId(String id);
  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'startMs': start.inMilliseconds};
}

/// Uma narração, uma música ou um efeito sonoro.
class SoundItem extends FloatingItem {
  const SoundItem({required super.id, required super.media, required super.keep, required super.start,
    super.volume = 1, required this.voice, this.effect = false});

  factory SoundItem.fromJson(Map<String, dynamic> json) => SoundItem(
    id: json['id'] as String, media: json['media'] as String, keep: _ranges(json['keep']),
    volume: (json['volume'] as num).toDouble(), start: _ms(json['startMs']), voice: json['voice'] == true,
    effect: json['effect'] == true);

  final bool voice;

  /// Um som curto do pacote, que acompanha a cena onde foi colocado.
  final bool effect;

  SoundItem copyWith({String? id, List<TimeRange>? keep, double? volume, Duration? start, bool? voice}) => SoundItem(
    id: id ?? this.id, media: media, keep: keep ?? this.keep, volume: volume ?? this.volume,
    start: start ?? this.start, voice: voice ?? this.voice, effect: effect);
  @override
  SoundItem withKeep(List<TimeRange> keep) => copyWith(keep: keep);
  @override
  SoundItem withVolume(double volume) => copyWith(volume: volume);
  @override
  SoundItem withStart(Duration start) => copyWith(start: start.isNegative ? Duration.zero : start);
  @override
  SoundItem withId(String id) => copyWith(id: id);
  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'voice': voice, if (effect) 'effect': true};
}

/// Um vídeo ou uma imagem por cima da faixa principal.
class LayerItem extends FloatingItem {
  const LayerItem({required super.id, required super.media, required super.keep, required super.start,
    super.volume = 1, super.speed, this.x = 0.5, this.y = 0.5, this.size = 0.5});

  factory LayerItem.fromJson(Map<String, dynamic> json) => LayerItem(
    id: json['id'] as String, media: json['media'] as String, keep: _ranges(json['keep']),
    volume: (json['volume'] as num).toDouble(), speed: _speed(json['speed']), start: _ms(json['startMs']),
    x: (json['x'] as num).toDouble(), y: (json['y'] as num).toDouble(), size: (json['size'] as num).toDouble());

  /// O meio dela, de 0 a 1 na largura e na altura da tela.
  final double x;
  final double y;

  /// A largura dela, em relação à da tela.
  final double size;

  LayerItem copyWith({String? id, List<TimeRange>? keep, double? volume, double? speed, Duration? start,
    double? x, double? y, double? size}) => LayerItem(
      id: id ?? this.id, media: media, keep: keep ?? this.keep, volume: volume ?? this.volume, speed: speed ?? this.speed,
      start: start ?? this.start, x: x ?? this.x, y: y ?? this.y, size: size ?? this.size);
  @override
  LayerItem withKeep(List<TimeRange> keep) => copyWith(keep: keep);
  @override
  LayerItem withSpeed(double speed) => copyWith(speed: speed);
  @override
  LayerItem withVolume(double volume) => copyWith(volume: volume);
  @override
  LayerItem withStart(Duration start) => copyWith(start: start.isNegative ? Duration.zero : start);
  @override
  LayerItem withId(String id) => copyWith(id: id);
  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'x': x, 'y': y, 'size': size};

  /// Onde ela fica numa tela de tamanho [canvas].
  Rect rectOn(Size canvas, double aspect) {
    final width = canvas.width * size;
    return Rect.fromCenter(center: Offset(canvas.width * x, canvas.height * y), width: width, height: width / aspect);
  }
}

enum CanvasFormat {
  original('Como o vídeo', null),
  emPe('Em pé', 9 / 16),
  quadrado('Quadrado', 1),
  retrato('Retrato', 4 / 5),
  deitado('Deitado', 16 / 9);

  const CanvasFormat(this.label, this.aspect);
  final String label;
  final double? aspect;
}

/// Uma legenda na linha do tempo e de onde ela saiu, para dar para corrigir.
class PlacedCue {
  const PlacedCue({required this.cue, required this.media, required this.index});
  final SubtitleCueData cue;
  final String media;

  /// O lugar dela na lista de legendas do arquivo.
  final int index;
}

/// Tudo o que a pessoa montou. Nunca muda: cada edição faz um projeto novo, e é
/// isso que deixa desfazer.
class StudioProject {
  const StudioProject({this.media = const {}, this.clips = const [], this.sounds = const [], this.layers = const [],
    this.heard = const {}, this.format = CanvasFormat.original, this.look = const CaptionLook(),
    this.captions = false});

  factory StudioProject.fromJson(Map<String, dynamic> json) {
    List<T> read<T>(String key, T Function(Map<String, dynamic>) make) => [
      for (final item in json[key] as List) make(Map<String, dynamic>.from(item as Map)),
    ];
    return StudioProject(
      media: {for (final item in read('media', StudioMedia.fromJson)) item.id: item},
      clips: read('clips', MainClip.fromJson), sounds: read('sounds', SoundItem.fromJson),
      layers: read('layers', LayerItem.fromJson),
      heard: {
        for (final entry in (json['heard'] as Map).entries)
          entry.key as String: Narration.fromJson(Map<String, dynamic>.from(entry.value as Map)),
      },
      format: _named(CanvasFormat.values, json['format'], CanvasFormat.original),
      captions: json['captions'] == true,
      look: CaptionLook(font: CaptionFont.fromName(json['captionFont']),
        style: CaptionStyle.fromName(json['captionStyle']), place: CaptionPlace.fromText(json['captionPlace'])),
    );
  }

  final Map<String, StudioMedia> media;
  final List<MainClip> clips;
  final List<SoundItem> sounds;

  /// A última fica por cima das outras.
  final List<LayerItem> layers;

  /// O que já foi ouvido em cada arquivo: as falas, as repetições e o texto, com
  /// os tempos do arquivo original.
  final Map<String, Narration> heard;
  final CanvasFormat format;
  final CaptionLook look;
  final bool captions;

  StudioProject copyWith({Map<String, StudioMedia>? media, List<MainClip>? clips, List<SoundItem>? sounds,
    List<LayerItem>? layers, Map<String, Narration>? heard, CanvasFormat? format, CaptionLook? look,
    bool? captions}) => StudioProject(
      media: media ?? this.media, clips: clips ?? this.clips, sounds: sounds ?? this.sounds,
      layers: layers ?? this.layers, heard: heard ?? this.heard, format: format ?? this.format,
      look: look ?? this.look, captions: captions ?? this.captions);

  Map<String, Object?> toJson() => {
    'version': 1,
    'media': [for (final item in media.values) item.toJson()],
    'clips': [for (final item in clips) item.toJson()],
    'sounds': [for (final item in sounds) item.toJson()],
    'layers': [for (final item in layers) item.toJson()],
    'heard': {for (final entry in heard.entries) entry.key: entry.value.toJson()},
    'format': format.name, 'captions': captions,
    'captionFont': look.font.name, 'captionStyle': look.style.name, 'captionPlace': look.place?.toText(),
  };

  StudioMedia mediaOf(StudioItem item) => media[item.media]!;

  Duration get clipsEnd => clips.fold(Duration.zero, (total, clip) => total + clip.duration);

  /// O vídeo vai até o fim da imagem ou da narração. A música e as camadas não o
  /// esticam, a não ser que só haja elas.
  Duration get duration {
    Duration latest(Iterable<Duration> ends) => ends.fold(Duration.zero, (a, b) => a > b ? a : b);
    final main = latest([clipsEnd, for (final sound in sounds) if (sound.voice) sound.end]);
    return main > Duration.zero ? main
        : latest([for (final item in sounds) item.end, for (final item in layers) item.end]);
  }

  /// Cada item da faixa principal com a hora em que começa.
  List<({MainClip clip, Duration start})> get placedClips {
    var at = Duration.zero;
    return [
      for (final clip in clips) (clip: clip, start: (at += clip.duration) - clip.duration),
    ];
  }

  ({MainClip clip, Duration start})? clipAt(Duration at) {
    for (final placed in placedClips) {
      if (at >= placed.start && at < placed.start + placed.clip.duration) return placed;
    }
    return null;
  }

  StudioItem? find(String? id) => id == null ? null
      : [...clips, ...sounds, ...layers].where((item) => item.id == id).firstOrNull;

  Duration startOf(StudioItem item) => item is FloatingItem ? item.start
      : placedClips.firstWhere((placed) => placed.clip.id == item.id).start;

  /// Troca o item de mesmo id por [items]: nenhum apaga, dois dividem.
  StudioProject replacing(String id, List<StudioItem> items) {
    List<T> swap<T extends StudioItem>(List<T> list) => [
      for (final item in list)
        if (item.id != id) item else for (final other in items) other as T,
    ];
    return copyWith(sounds: swap(sounds), layers: swap(layers)).withClips(swap(clips));
  }

  /// Troca a faixa principal, com as camadas e os efeitos indo atrás das cenas deles.
  StudioProject withClips(List<MainClip> clips) {
    final next = copyWith(clips: clips);
    return next.copyWith(
      layers: [for (final layer in layers) next._followed(this, layer) as LayerItem],
      sounds: [for (final sound in sounds) sound.effect ? next._followed(this, sound) as SoundItem : sound]);
  }

  /// Quando a faixa principal encolhe ou cresce, cada camada e cada efeito
  /// continua na mesma cena.
  FloatingItem _followed(StudioProject before, FloatingItem item) {
    final under = before.clipAt(item.start);
    if (under == null) return item;
    final now = placedClips.where((placed) => placed.clip.id == under.clip.id).firstOrNull;
    if (now == null) return item;
    return item.withStart(now.start + now.clip.placeOf(under.clip.sourceOf(item.start - under.start)));
  }

  /// O tamanho do vídeo pronto. O lado menor fica entre 720 e 1080.
  Size get canvas {
    final first = [for (final clip in clips) mediaOf(clip), for (final layer in layers) mediaOf(layer)].firstOrNull;
    final fromPhoto = first == null || first.kind == MediaKind.photo;
    final aspect = format.aspect ?? (fromPhoto ? 9 / 16 : first.aspect.clamp(0.4, 2.5).toDouble());
    final shorter = fromPhoto || first.width == 0 ? 1080
        : (first.width < first.height ? first.width : first.height).clamp(720, 1080).toInt();
    int even(double value) => (value / 2).round() * 2;
    return aspect < 1
        ? Size(even(shorter.toDouble()).toDouble(), even(shorter / aspect).toDouble())
        : Size(even(shorter * aspect).toDouble(), even(shorter.toDouble()).toDouble());
  }

  FrameRate get frameRate {
    for (final item in <StudioItem>[...clips, ...layers]) {
      final media = mediaOf(item);
      if (media.kind == MediaKind.video) return pickFrameRate(media.rate);
    }
    return pickFrameRate(null);
  }

  /// Quem fala: a narração, se houver uma; senão, os vídeos.
  List<StudioItem> get speakers {
    final voices = [for (final sound in sounds) if (sound.voice) sound];
    return voices.isNotEmpty ? voices : [for (final clip in clips) if (mediaOf(clip).hasSound) clip];
  }

  /// As legendas na hora em que aparecem no vídeo pronto.
  List<PlacedCue> get placedCues {
    final result = <PlacedCue>[];
    for (final item in speakers) {
      final heard = this.heard[item.media];
      if (heard == null || heard.draft) continue;
      final start = startOf(item);
      final timeline = EditTimeline(sourceDuration: mediaOf(item).duration, keepRanges: item.keep);
      Duration map(Duration source) => start + timeline.mapToOutput(source) * (1 / item.speed);
      for (final (index, cue) in heard.cues.indexed) {
        final words = cue.words.isNotEmpty ? cue.words
            : spreadWords(splitWords(cue.text), cue.start, cue.end, heard.speech);
        // Uma palavra que caiu quase toda num corte não é mais falada.
        final spoken = [
          for (final word in words)
            if (map(word.end) - map(word.start) case final left
                when left > Duration.zero && (left >= const Duration(milliseconds: 60) || left * 2 >= word.end - word.start))
              CaptionWord(start: map(word.start), end: map(word.end), text: word.text),
        ];
        if (spoken.isEmpty) continue;
        result.add(PlacedCue(media: item.media, index: index, cue: SubtitleCueData.fromWords(spoken)));
      }
    }
    return result..sort((a, b) => a.cue.start.compareTo(b.cue.start));
  }

  /// Os arquivos que ainda estão em uso.
  Set<String> get usedMedia => {for (final item in <StudioItem>[...clips, ...sounds, ...layers]) item.media};
}
