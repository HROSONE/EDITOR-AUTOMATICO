import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:video_player/video_player.dart';

import '../services/caption_look.dart';
import '../widgets/caption_painter.dart';
import 'studio_controller.dart';
import 'studio_files.dart';
import 'studio_project.dart';

/// A prévia: o vídeo do jeito que vai sair. Dá para arrastar a legenda e as
/// camadas com o dedo, e aumentar uma camada com dois dedos.
class StudioStage extends StatefulWidget {
  const StudioStage({super.key, required this.controller, this.touchable = true, this.showCaption = false});
  final StudioController controller;
  final bool touchable;

  /// Mostra a legenda mais perto mesmo numa hora sem fala, para escolher a cara dela.
  final bool showCaption;

  @override
  State<StudioStage> createState() => _StudioStageState();
}

class _StudioStageState extends State<StudioStage> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_play);
  late final Listenable _changes = Listenable.merge([_c, _c.player]);
  final _demo = ValueNotifier<Duration?>(null);
  (Duration, Duration)? _demoSpan;

  StudioProject? _arranged;
  CaptionPlace? _arrangedPlace;
  List<CaptionBlock> _blocks = const [];
  CaptionPlace? _dragging;

  LayerItem? _held;
  Offset _moved = Offset.zero;
  bool _centered = false;

  /// Onde o dedo encostou. O arrasto só é percebido um pouco depois.
  Offset _down = Offset.zero;

  StudioController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _c.addListener(_changed);
  }

  @override
  void didUpdateWidget(StudioStage old) {
    super.didUpdateWidget(old);
    if (old.showCaption != widget.showCaption) _stopDemo();
  }

  @override
  void dispose() {
    _c.removeListener(_changed);
    _ticker.dispose();
    _demo.dispose();
    super.dispose();
  }

  CaptionStyle? _style;
  void _changed() {
    final style = _c.project.look.style;
    if (_style != null && _style != style && widget.showCaption && !_c.player.playing) _startDemo();
    _style = style;
    if (_c.player.playing) _stopDemo();
  }

  /// Mostra o estilo novo em movimento sobre a imagem parada.
  void _startDemo() {
    final blocks = _arrange();
    if (blocks.isEmpty) return;
    final first = _nearest(blocks, _c.position);
    var last = first;
    while (last + 1 < blocks.length && blocks[last].end - blocks[first].start < const Duration(seconds: 2)) {
      last++;
    }
    _ticker.stop();
    _demoSpan = (blocks[first].start, blocks[last].end);
    _ticker.start();
  }

  void _stopDemo() {
    _ticker.stop();
    _demoSpan = null;
    _demo.value = null;
  }

  void _play(Duration elapsed) {
    final span = _demoSpan;
    if (span == null || span.$1 + elapsed >= span.$2 || _c.player.playing) return _stopDemo();
    _demo.value = span.$1 + elapsed;
  }

  List<CaptionBlock> _arrange() {
    final project = _c.project;
    if (!identical(project, _arranged) || _arrangedPlace != _dragging) {
      _arranged = project;
      _arrangedPlace = _dragging;
      _blocks = !project.captions ? const [] : layoutCaptions(
        cues: [for (final placed in project.placedCues) placed.cue], video: project.canvas, measure: measureCaption,
        look: CaptionLook(font: project.look.font, style: project.look.style, place: _dragging ?? project.look.place));
    }
    return _blocks;
  }

  int _nearest(List<CaptionBlock> blocks, Duration at) {
    var best = 0;
    var distance = const Duration(days: 1);
    for (final (index, block) in blocks.indexed) {
      if (at >= block.start && at < block.end) return index;
      final gap = at < block.start ? block.start - at : at - block.end;
      if (gap < distance) {
        distance = gap;
        best = index;
      }
    }
    return best;
  }

  ({CaptionBlock block, Duration at})? _showing() {
    final blocks = _arrange();
    if (blocks.isEmpty) return null;
    final at = _demo.value ?? _c.position;
    final block = blocks[_nearest(blocks, at)];
    if (at >= block.start && at < block.end) return (block: block, at: at);
    if (_dragging == null && (!widget.showCaption || _demo.value != null || _c.player.playing)) return null;
    return (block: block, at: block.end - const Duration(milliseconds: 1));
  }

  bool _visible(LayerItem layer) {
    final at = _c.position;
    // No último instante a camada que vai até o fim continua lá.
    return at >= layer.start && (at < layer.end || (at == layer.end && at == _c.project.duration));
  }

  LayerItem? _layerAt(Offset point, Size box) => _c.project.layers.reversed
    .where((layer) => _visible(layer) && layer.rectOn(box, _c.project.mediaOf(layer).aspect).contains(point)).firstOrNull;

  bool _onCaption(Offset point, Size box) {
    final block = _showing()?.block;
    if (block == null) return false;
    final scale = box.width / _c.project.canvas.width;
    return Rect.fromLTRB(block.bounds.left * scale, block.bounds.top * scale, block.bounds.right * scale,
      block.bounds.bottom * scale).inflate(14).contains(point);
  }

  void _tap(Offset point, Size box) {
    final layer = _layerAt(point, box);
    if (layer != null && layer.id != _c.selected?.id) {
      _c.select(layer.id);
    } else if (layer == null && _c.selected is LayerItem) {
      _c.select(null);
    } else if (layer == null) {
      _c.player.toggle();
    }
  }

  void _start(ScaleStartDetails details, Size box) {
    final chosen = _c.selected;
    final from = details.pointerCount < 2 ? _down : details.localFocalPoint;
    if (details.pointerCount < 2 && _onCaption(from, box)) {
      final block = _showing()!.block;
      final canvas = _c.project.canvas;
      _c.player.pause();
      setState(() => _dragging = CaptionPlace((block.bounds.center.dx / canvas.width).clamp(0.0, 1.0),
        (block.bounds.center.dy / canvas.height).clamp(0.0, 1.0)));
      return;
    }
    // A camada já tocada pode ser pega de qualquer lugar com dois dedos.
    final layer = _layerAt(from, box) ??
        (details.pointerCount > 1 && chosen is LayerItem && _visible(chosen) ? chosen : null);
    if (layer == null) return;
    _c.select(layer.id);
    _c.grab();
    setState(() {
      _held = layer;
      _moved = Offset.zero;
    });
  }

  void _update(ScaleUpdateDetails details, Size box) {
    if (_dragging case final now?) {
      setState(() => _dragging = CaptionPlace((now.x + details.focalPointDelta.dx / box.width).clamp(0.0, 1.0),
        (now.y + details.focalPointDelta.dy / box.height).clamp(0.0, 1.0)));
      return;
    }
    final layer = _held;
    if (layer == null) return;
    _moved += details.focalPointDelta;
    var x = (layer.x + _moved.dx / box.width).clamp(0.0, 1.0);
    final y = (layer.y + _moved.dy / box.height).clamp(0.0, 1.0);
    final centered = (x - 0.5).abs() < 0.02;
    if (centered) x = 0.5;
    if (centered != _centered) setState(() => _centered = centered);
    _c.drag(_c.grab().replacing(layer.id, [
      layer.copyWith(x: x, y: y, size: (layer.size * details.scale).clamp(0.08, 2.0))]));
  }

  void _end() {
    if (_dragging case final moved?) {
      // Quase no meio da largura é no meio.
      final x = (moved.x - 0.5).abs() < 0.04 ? 0.5 : moved.x;
      final look = _c.project.look;
      _dragging = null;
      _c.setLook(CaptionLook(font: look.font, style: look.style, place: CaptionPlace(x, moved.y)));
      setState(() {});
      return;
    }
    if (_held == null) return;
    setState(() {
      _held = null;
      _centered = false;
    });
    _c.drop();
  }

  Widget _fitted(StudioMedia media, BoxFit fit, Widget child) => ClipRect(child: SizedBox.expand(
    child: FittedBox(fit: fit, child: SizedBox(width: 1000 * media.aspect, height: 1000, child: child))));

  Widget _photo(StudioMedia media, BoxFit fit) => Image.file(File(_c.files.pathOf(media)),
    fit: fit, width: double.infinity, height: double.infinity, cacheWidth: 1080, gaplessPlayback: true,
    errorBuilder: (_, error, stack) => const SizedBox.expand());

  /// A miniatura mais perto, enquanto o vídeo de verdade não abre.
  Widget _thumb(StudioMedia media, Duration source, BoxFit fit) {
    final images = _c.thumbsOf(media);
    if (images == null) return const SizedBox.expand();
    final index = (source.inMilliseconds / StudioFiles.thumbStep(media).inMilliseconds).round();
    final ui.Image image = images[index.clamp(0, images.length - 1)];
    return RawImage(image: image, fit: fit, width: double.infinity, height: double.infinity);
  }

  List<Widget> _main() {
    final now = _c.player.showing;
    if (now == null) return const [];
    final media = _c.project.mediaOf(now.clip);
    final fit = now.clip.fill ? BoxFit.cover : BoxFit.contain;
    final current = _c.player.picture;
    return [
      // Os vídeos que vêm depois ficam por baixo, já desenhados, para a emenda não piscar.
      for (final video in _c.player.pictures)
        if (video != current)
          Positioned.fill(key: ObjectKey(video), child: VideoPlayer(video)),
      const Positioned.fill(key: ValueKey('fundo'), child: ColoredBox(color: Colors.black)),
      Positioned.fill(key: const ValueKey('parada'), child: media.kind == MediaKind.photo
          ? _photo(media, fit)
          : current == null ? _thumb(media, now.source, fit) : const SizedBox.shrink()),
      if (current != null && media.kind == MediaKind.video)
        Positioned.fill(key: ObjectKey(current), child: _fitted(media, fit, VideoPlayer(current))),
    ];
  }

  Widget _layer(LayerItem layer, Size box) {
    final media = _c.project.mediaOf(layer);
    final video = _c.player.pictureOf(layer);
    return Positioned.fromRect(
      key: ValueKey('camada ${layer.id}'),
      rect: layer.rectOn(box, media.aspect),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(border: widget.touchable && layer.id == _c.selected?.id
            ? Border.all(color: Colors.white, width: 2) : null),
        child: media.kind == MediaKind.photo ? _photo(media, BoxFit.fill)
            : video != null ? VideoPlayer(video) : _thumb(media, Duration.zero, BoxFit.fill)));
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(animation: _changes, builder: (context, _) {
    final canvas = _c.project.canvas;
    return Center(child: AspectRatio(aspectRatio: canvas.aspectRatio, child: LayoutBuilder(builder: (context, constraints) {
      final box = constraints.biggest;
      final stage = ClipRect(child: ColoredBox(color: Colors.black, child: Stack(children: [
        ..._main(),
        // As camadas entram e saem conforme a hora.
        Positioned.fill(child: ValueListenableBuilder(valueListenable: _c.player.position, builder: (context, at, child) =>
          Stack(children: [for (final layer in _c.project.layers) if (_visible(layer)) _layer(layer, box)]))),
        if (_centered || (_dragging != null && (_dragging!.x - 0.5).abs() < 0.04))
          const Positioned.fill(child: Center(child: VerticalDivider(color: Colors.white70, width: 1))),
        Positioned.fill(child: AnimatedBuilder(
          animation: Listenable.merge([_c.player.position, _demo]),
          builder: (context, _) {
            final showing = _showing();
            if (showing == null) return const SizedBox.expand();
            return RepaintBoundary(child: CustomPaint(size: Size.infinite, painter: CaptionPainter(
              block: showing.block, look: _c.project.look, at: showing.at, video: canvas)));
          })),
      ])));
      if (!widget.touchable) return stage;
      return Listener(onPointerDown: (event) => _down = event.localPosition, child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) => _tap(details.localPosition, box),
        onScaleStart: (details) => _start(details, box),
        onScaleUpdate: (details) => _update(details, box),
        onScaleEnd: (_) => _end(),
        child: stage));
    })));
  });
}
