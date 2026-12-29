import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:video_player/video_player.dart';

import '../services/edit_timeline.dart';
import 'sound_mix.dart';
import 'studio_files.dart';
import 'studio_project.dart';

VideoPlayerController _open(String path) => VideoPlayerController.file(File(path),
  videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));

/// Um vídeo sem som que corre atrás do relógio da prévia.
class PictureFeed {
  PictureFeed(this._changed);
  final VoidCallback _changed;

  /// O trecho que ele está mostrando, ou esperando para mostrar.
  Object? key;
  VideoPlayerController? controller;
  String? _path;
  String? _wantedPath;
  Duration _target = Duration.zero;
  Duration? _placed;
  double _speed = 1;
  bool _playing = false;
  bool _working = false;
  bool _dirty = false;
  bool _gone = false;
  final _sinceSeek = Stopwatch()..start();
  final _sinceCheck = Stopwatch()..start();

  bool opens(String path) => _wantedPath == path;
  bool get ready => controller?.value.isInitialized == true && _path == _wantedPath;

  void aim(String path, Duration target, {required bool playing, required Object key, double speed = 1}) {
    this.key = key;
    final still = path == _wantedPath && playing == _playing && speed == _speed &&
        (playing ? _sinceCheck.elapsedMilliseconds < 250 : _placed == target);
    _wantedPath = path;
    _target = target;
    _speed = speed;
    _playing = playing;
    if (still) return;
    _dirty = true;
    if (!_working) unawaited(_work());
  }

  Future<void> _work() async {
    _working = true;
    // Uma ordem por vez, e só a mais nova: arrastar o dedo rápido não faz fila.
    while (_dirty && !_gone) {
      _dirty = false;
      try {
        if (_path != _wantedPath) {
          final old = controller;
          controller = null;
          await old?.dispose();
          final path = _wantedPath!;
          final next = _open(path);
          await next.initialize();
          if (_gone) return unawaited(next.dispose());
          await next.setVolume(0);
          controller = next;
          _path = path;
          _placed = null;
          _changed();
        }
        final video = controller!;
        if (!_playing) {
          if (video.value.isPlaying) await video.pause();
          final target = _target;
          if (_placed != target) {
            await video.seekTo(target);
            _placed = target;
            _sinceSeek.reset();
          }
        } else {
          _sinceCheck.reset();
          final speed = _speed;
          if (video.value.playbackSpeed != speed) await video.setPlaybackSpeed(speed);
          if (!video.value.isPlaying) {
            if (_placed == null || (_placed! - _target).inMilliseconds.abs() > 120 * speed) await video.seekTo(_target);
            await video.play();
            _sinceSeek.reset();
          } else {
            final now = await video.position ?? _target;
            // Pular custa uma travadinha, então só quando a diferença aparece.
            if ((now - _target).inMilliseconds.abs() > 180 * speed && _sinceSeek.elapsedMilliseconds > 700) {
              await video.seekTo(_target + const Duration(milliseconds: 60) * speed);
              _sinceSeek.reset();
            }
          }
          _placed = null;
        }
      } on Object {
        // Um vídeo que não abre na prévia fica com a miniatura no lugar.
        _path = _wantedPath;
        break;
      }
    }
    _working = false;
  }

  void rest() {
    key = null;
    _dirty = false;
    _playing = false;
    _placed = null;
    final video = controller;
    if (video != null && video.value.isPlaying) unawaited(video.pause());
  }

  void dispose() {
    _gone = true;
    unawaited(controller?.dispose());
  }
}

/// Um trecho corrido da faixa principal.
class _Stretch {
  const _Stretch(this.clip, this.index, this.start, this.end, this.source);
  final MainClip clip;
  final int index;
  final Duration start;
  final Duration end;
  final TimeRange source;
  Duration sourceAt(Duration at) => source.start + (at - start) * clip.speed;
  String get key => '${clip.id}/$index/${source.start.inMilliseconds}';
}

/// Toca o projeto. O som inteiro é um arquivo só e manda no relógio; os vídeos
/// ficam mudos e seguem.
class StudioPlayer extends ChangeNotifier {
  StudioPlayer(this.files, TickerProvider ticker) {
    _ticker = ticker.createTicker((_) => _tick());
    _feeds = [PictureFeed(_feedChanged), PictureFeed(_feedChanged)];
  }

  final StudioFiles files;
  late final Ticker _ticker;
  late final List<PictureFeed> _feeds;
  final _layerFeeds = <String, PictureFeed>{};
  final position = ValueNotifier(Duration.zero);

  StudioProject _project = const StudioProject();
  List<_Stretch> _stretches = const [];
  VideoPlayerController? _sound;
  String? _mixed;
  Future<void> _mixing = Future.value();
  Timer? _mixTimer;
  int _mixNumber = 0;
  bool _playing = false;
  bool _starting = false;
  bool _gone = false;
  final _clock = Stopwatch();
  Duration _base = Duration.zero;
  final _sinceCheck = Stopwatch()..start();
  bool _checking = false;
  String? _shown;

  bool get playing => _playing || _starting;
  Duration get duration => _project.duration;

  void _feedChanged() {
    if (!_gone) notifyListeners();
  }

  /// O vídeo que mostra a faixa principal agora, se ele já abriu.
  VideoPlayerController? get picture {
    final key = _current?.key;
    for (final feed in _feeds) {
      if (key != null && feed.key == key && feed.ready) return feed.controller;
    }
    return null;
  }

  /// Todos os vídeos abertos, para a tela deixar o próximo pronto por baixo.
  List<VideoPlayerController> get pictures => [
    for (final feed in _feeds) if (feed.controller case final video? when video.value.isInitialized) video];

  VideoPlayerController? pictureOf(LayerItem layer) {
    final feed = _layerFeeds[layer.id];
    return feed != null && feed.ready ? feed.controller : null;
  }

  _Stretch? _at(Duration at) {
    for (final stretch in _stretches) {
      if (at < stretch.end) return at >= stretch.start ? stretch : null;
    }
    return null;
  }

  /// O trecho na tela. No fim do vídeo, o último continua aparecendo.
  _Stretch? get _current {
    final at = position.value;
    final now = _at(at);
    if (now != null || _stretches.isEmpty) return now;
    return at == duration && at <= _stretches.last.end ? _stretches.last : null;
  }

  /// O que a faixa principal mostra agora, e em que hora do arquivo.
  ({MainClip clip, Duration source})? get showing {
    final now = _current;
    return now == null ? null : (clip: now.clip, source: now.sourceAt(position.value));
  }

  /// Troca o que está sendo tocado.
  void show(StudioProject project) {
    _project = project;
    _stretches = [
      for (final placed in project.placedClips) ..._cut(placed.clip, placed.start),
    ];
    for (final id in _layerFeeds.keys.toList()) {
      if (!project.layers.any((layer) => layer.id == id)) _layerFeeds.remove(id)!.dispose();
    }
    if (position.value > duration) position.value = duration;
    _base = position.value;
    _clock.reset();
    _aim();
    _mixTimer?.cancel();
    if (_planOf(project) != _mixed) _mixTimer = Timer(const Duration(milliseconds: 350), _remix);
  }

  Iterable<_Stretch> _cut(MainClip clip, Duration start) sync* {
    final shown = clip.shown;
    for (final (index, range) in clip.keep.indexed) {
      final end = start + shown[index].duration;
      yield _Stretch(clip, index, start, end, range);
      start = end;
    }
  }

  String _planOf(StudioProject project) => [
    project.duration.inMilliseconds,
    for (final piece in planSound(project, files.wavOf))
      '${piece.path}:${piece.from}:${piece.length}:${piece.at}:${piece.volume}',
  ].join('|');

  void _remix() {
    _mixTimer?.cancel();
    _mixing = _mixing.then((_) => _makeMix());
  }

  Future<void> _makeMix() async {
    final project = _project;
    final plan = _planOf(project);
    if (_gone || plan == _mixed || project.duration == Duration.zero) return;
    // Um arquivo novo a cada vez: o anterior ainda pode estar aberto no tocador.
    final path = '${files.folder.path}/previa_${_mixNumber++ % 2}.wav';
    final old = _sound;
    _sound = null;
    await old?.dispose();
    try {
      await files.mix(project, path);
      if (_gone) return;
      final next = _open(path);
      await next.initialize();
      if (_gone) return unawaited(next.dispose());
      _sound = next;
      _mixed = plan;
      if (_playing) {
        await next.seekTo(position.value);
        await next.play();
      }
    } on Object {
      // Sem o som, a imagem ainda toca pelo relógio.
      _mixed = plan;
    }
  }

  Future<void> toggle() => playing ? pause() : play();

  Future<void> play() async {
    if (playing || duration == Duration.zero) return;
    _starting = true;
    if (position.value >= duration - const Duration(milliseconds: 50)) position.value = Duration.zero;
    notifyListeners();
    if (_planOf(_project) != _mixed) _remix();
    await _mixing;
    if (_gone || !_starting) return;
    _aim();
    final sound = _sound;
    await sound?.seekTo(position.value);
    await sound?.play();
    if (_gone || !_starting) return unawaited(sound?.pause());
    _starting = false;
    _playing = true;
    _base = position.value;
    _clock..reset()..start();
    _sinceCheck.reset();
    _aim();
    if (!_ticker.isActive) unawaited(_ticker.start());
    notifyListeners();
  }

  Future<void> pause() async {
    if (!playing) return;
    _starting = false;
    _playing = false;
    _clock.stop();
    _ticker.stop();
    unawaited(_sound?.pause());
    _aim();
    notifyListeners();
  }

  /// Vai para uma hora do vídeo. Parado, mostra a imagem de lá.
  void seek(Duration to) {
    final at = to.isNegative ? Duration.zero : to > duration ? duration : to;
    position.value = at;
    _base = at;
    _clock.reset();
    if (_playing) unawaited(_sound?.seekTo(at));
    _aim();
  }

  void _tick() {
    final now = _base + _clock.elapsed;
    if (now >= duration) {
      position.value = duration;
      unawaited(pause());
      return;
    }
    position.value = now;
    if (_sinceCheck.elapsedMilliseconds > 200 && !_checking) unawaited(_followSound());
    _aim();
  }

  Future<void> _followSound() async {
    _sinceCheck.reset();
    final sound = _sound;
    if (sound == null || !sound.value.isPlaying) return;
    _checking = true;
    try {
      final asked = _clock.elapsed;
      final heard = await sound.position;
      if (heard == null || !_playing || _sound != sound || _clock.elapsed < asked) return;
      final late = heard - (_base + asked);
      // Perto, o relógio desliza até o som; longe, pula.
      _base += late.inMilliseconds.abs() > 120 ? late : late * 0.2;
    } finally {
      _checking = false;
    }
  }

  void _aim() {
    if (_gone) return;
    final at = position.value;
    final current = _current;
    final index = current == null ? -1 : _stretches.indexOf(current);
    bool moves(_Stretch? stretch) => stretch != null && _project.mediaOf(stretch.clip).kind == MediaKind.video;
    PictureFeed? used;
    if (moves(current)) {
      final path = files.pathOf(_project.mediaOf(current!.clip));
      used = _feeds.firstWhere((feed) => feed.key == current.key, orElse: () =>
        _feeds.firstWhere((feed) => feed.opens(path), orElse: () =>
          _feeds.firstWhere((feed) => feed.key == null, orElse: () => _feeds.first)));
      used.aim(path, current.sourceAt(at),
        playing: _playing, key: current.key, speed: current.clip.speed);
    }
    // O próximo trecho já fica aberto e parado no começo dele, para a emenda não
    // piscar.
    final next = index >= 0 && index + 1 < _stretches.length ? _stretches[index + 1] : null;
    for (final feed in _feeds) {
      if (feed == used) continue;
      if (moves(next)) {
        feed.aim(files.pathOf(_project.mediaOf(next!.clip)), next.source.start, playing: false, key: next.key);
      } else {
        feed.rest();
      }
    }
    for (final layer in _project.layers) {
      final media = _project.mediaOf(layer);
      if (media.kind != MediaKind.video) continue;
      final near = at >= layer.start - const Duration(milliseconds: 1500) && at < layer.end;
      final feed = _layerFeeds[layer.id];
      if (!near) {
        // Poucos vídeos abertos ao mesmo tempo: o celular tem limite.
        if (feed != null) _layerFeeds.remove(layer.id)!.dispose();
        continue;
      }
      if (feed == null && _layerFeeds.length >= 2) continue;
      final inside = at >= layer.start;
      (feed ?? (_layerFeeds[layer.id] = PictureFeed(_feedChanged))).aim(files.pathOf(media),
        inside ? layer.sourceOf(at - layer.start) : layer.keep.first.start,
        playing: _playing && inside, key: layer.id, speed: layer.speed);
    }
    if (current?.key != _shown) {
      _shown = current?.key;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _gone = true;
    _mixTimer?.cancel();
    _ticker.dispose();
    unawaited(_sound?.dispose());
    for (final feed in [..._feeds, ..._layerFeeds.values]) {
      feed.dispose();
    }
    position.dispose();
    super.dispose();
  }
}
