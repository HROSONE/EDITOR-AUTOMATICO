import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:video_player/video_player.dart';

import '../services/caption_look.dart';
import '../services/edit_timeline.dart';
import 'caption_painter.dart';
import 'video_preview.dart';

/// O vídeo original com a legenda por cima, do jeito que ela vai sair. Dá para
/// arrastar a legenda com o dedo.
class CaptionStage extends StatefulWidget {
  const CaptionStage({super.key, required this.controller, required this.cues, required this.speech,
    required this.look, required this.onMoved});

  /// Nulo enquanto o vídeo abre, ou se ele não abrir: a legenda aparece mesmo assim.
  final VideoPlayerController? controller;
  final List<SubtitleCueData> cues;
  final List<TimeRange> speech;
  final CaptionLook look;
  final ValueChanged<CaptionPlace>? onMoved;

  @override
  State<CaptionStage> createState() => _CaptionStageState();
}

class _CaptionStageState extends State<CaptionStage> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker((_) => _tick());
  final _clock = Stopwatch()..start();
  final _at = ValueNotifier(Duration.zero);
  Duration _known = Duration.zero;
  Duration _knownAt = Duration.zero;
  ({Duration from, Duration until, Duration began})? _demo;
  CaptionPlace? _dragging;
  List<CaptionBlock> _blocks = const [];

  VideoPlayerController? get _video =>
      widget.controller?.value.isInitialized == true ? widget.controller : null;

  Size get _size {
    final aspect = _video?.value.aspectRatio ?? 9 / 16;
    return aspect < 1 ? Size(720, 720 / aspect) : Size(720 * aspect, 720);
  }

  @override
  void initState() {
    super.initState();
    widget.controller?.addListener(_videoChanged);
    _arrange();
  }

  @override
  void didUpdateWidget(CaptionStage old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller?.removeListener(_videoChanged);
      widget.controller?.addListener(_videoChanged);
    }
    _arrange();
    if (old.look.style != widget.look.style) _playDemo();
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_videoChanged);
    _ticker.dispose();
    _at.dispose();
    super.dispose();
  }

  void _arrange() => _blocks = layoutCaptions(
    cues: widget.cues, speech: widget.speech, video: _size, measure: measureCaption,
    look: CaptionLook(font: widget.look.font, style: widget.look.style, place: _dragging ?? widget.look.place),
  );

  void _videoChanged() {
    if (!mounted) return;
    final value = widget.controller!.value;
    if (value.position != _known || !value.isPlaying) {
      _known = value.position;
      _knownAt = _clock.elapsed;
    }
    if (value.isPlaying) _demo = null;
    _run();
    if (_demo == null && !value.isPlaying) _at.value = _known;
    setState(_arrange);
  }

  void _run() {
    final needed = _demo != null || (_video?.value.isPlaying ?? false);
    if (needed && !_ticker.isActive) _ticker.start();
    if (!needed && _ticker.isActive) _ticker.stop();
  }

  void _tick() {
    final demo = _demo;
    if (demo != null) {
      final at = demo.from + (_clock.elapsed - demo.began);
      if (at < demo.until) {
        _at.value = at;
        return;
      }
      _demo = null;
      _at.value = demo.until;
      _run();
      return;
    }
    // O aparelho só informa a posição algumas vezes por segundo; no meio tempo
    // o relógio completa, para a legenda não andar aos soquinhos.
    final ahead = _clock.elapsed - _knownAt;
    _at.value = _known + (ahead < const Duration(milliseconds: 700) ? ahead : const Duration(milliseconds: 700));
  }

  /// Mostra o estilo novo em movimento sobre a imagem parada.
  void _playDemo() {
    if (_blocks.isEmpty || (_video?.value.isPlaying ?? false)) return;
    final first = _nearest(_at.value);
    final from = _blocks[first].start;
    var last = first;
    while (last + 1 < _blocks.length && _blocks[last].end - from < const Duration(seconds: 2)) {
      last++;
    }
    _demo = (from: from, until: _blocks[last].end - const Duration(milliseconds: 1), began: _clock.elapsed);
    _run();
  }

  int _nearest(Duration at) {
    var best = 0;
    var distance = const Duration(days: 1);
    for (final (index, block) in _blocks.indexed) {
      if (at >= block.start && at < block.end) return index;
      final gap = at < block.start ? block.start - at : at - block.end;
      if (gap < distance) {
        distance = gap;
        best = index;
      }
    }
    return best;
  }

  /// O que mostrar agora. Com o vídeo parado sempre há uma legenda na tela, para
  /// dar para ver e arrastar.
  ({CaptionBlock block, Duration at})? _showing(Duration at) {
    if (_blocks.isEmpty) return null;
    final block = _blocks[_nearest(at)];
    if (at >= block.start && at < block.end) return (block: block, at: at);
    if (_demo != null || (_video?.value.isPlaying ?? false)) return null;
    return (block: block, at: block.end - const Duration(milliseconds: 1));
  }

  void _drag(Offset delta, Size box) {
    final block = _showing(_at.value)?.block;
    if (block == null) return;
    final now = _dragging ?? CaptionPlace(block.bounds.center.dx / _size.width, block.bounds.center.dy / _size.height);
    setState(() {
      _dragging = CaptionPlace(
        (now.x + delta.dx / box.width).clamp(0.0, 1.0), (now.y + delta.dy / box.height).clamp(0.0, 1.0));
      _arrange();
    });
  }

  void _drop() {
    final moved = _dragging;
    if (moved == null) return;
    // Quase no meio da largura é no meio.
    final x = (moved.x - 0.5).abs() < 0.04 ? 0.5 : moved.x;
    setState(() {
      _dragging = null;
      _arrange();
    });
    widget.onMoved?.call(CaptionPlace(x, moved.y));
  }

  @override
  Widget build(BuildContext context) {
    final video = _video;
    final size = _size;
    return Column(children: [
      ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.55),
        child: Center(child: AspectRatio(
          aspectRatio: size.aspectRatio,
          child: LayoutBuilder(builder: (context, constraints) {
            final box = constraints.biggest;
            return ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: RawGestureDetector(
                gestures: {
                  _GrabRecognizer: GestureRecognizerFactoryWithHandlers<_GrabRecognizer>(
                    _GrabRecognizer.new,
                    (grab) => grab
                      ..mayGrab = (position) {
                        final block = widget.onMoved == null ? null : _showing(_at.value)?.block;
                        if (block == null) return false;
                        final scale = box.width / size.width;
                        final area = Rect.fromLTRB(block.bounds.left * scale, block.bounds.top * scale,
                          block.bounds.right * scale, block.bounds.bottom * scale);
                        return area.inflate(18).contains(position);
                      }
                      ..onUpdate = ((details) => _drag(details.delta, box))
                      ..onEnd = ((_) => _drop())
                      ..onCancel = _drop,
                  ),
                },
                child: Stack(fit: StackFit.expand, children: [
                  if (video != null)
                    GestureDetector(onTap: () => togglePlayback(video), child: VideoPlayer(video))
                  else
                    const DecoratedBox(decoration: BoxDecoration(
                      gradient: LinearGradient(colors: [Color(0xFF3C5A78), Color(0xFF8A6A4F)]))),
                  if (_dragging != null && (_dragging!.x - 0.5).abs() < 0.04)
                    const IgnorePointer(child: Center(child: VerticalDivider(color: Colors.white70, width: 1))),
                  IgnorePointer(child: ValueListenableBuilder<Duration>(
                    valueListenable: _at,
                    builder: (context, at, _) {
                      final showing = _showing(at);
                      if (showing == null) return const SizedBox.expand();
                      return RepaintBoundary(child: CustomPaint(size: Size.infinite, painter: CaptionPainter(
                        block: showing.block, look: widget.look, at: showing.at, video: size)));
                    },
                  )),
                ]),
              ),
            );
          }),
        )),
      ),
      if (video != null) VideoControls(controller: video),
    ]);
  }
}

/// Segura a legenda no instante do toque, antes que a página role. Fora dela o
/// toque continua valendo para rolar e para tocar o vídeo.
class _GrabRecognizer extends PanGestureRecognizer {
  bool Function(Offset position) mayGrab = (_) => false;

  @override
  bool isPointerAllowed(PointerEvent event) => mayGrab(event.localPosition) && super.isPointerAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}
