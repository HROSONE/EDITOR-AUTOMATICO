import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../services/edit_timeline.dart';
import 'keep_ranges.dart';
import 'motion_panels.dart';
import 'palette.dart';
import 'sound_mix.dart';
import 'studio_controller.dart';
import 'studio_files.dart';
import 'studio_project.dart';

enum _Row { layer, main, caption, voice, music, effect }

/// Uma coisa desenhada na linha do tempo, com as horas dela e a altura.
class _Box {
  const _Box({required this.row, required this.start, required this.end, required this.top, required this.height,
    this.item, this.cue, required this.label});
  final _Row row;
  final Duration start;
  final Duration end;
  final double top;
  final double height;
  final StudioItem? item;
  final PlacedCue? cue;

  /// O nome dela para quem usa leitor de tela.
  final String label;
}

/// Onde cada coisa fica na linha do tempo.
class _Layout {
  _Layout(StudioProject project) {
    var top = 28.0;
    void lanes(_Row row, List<FloatingItem> items, double height, String label) {
      final ends = <Duration>[];
      for (final item in [...items]..sort((a, b) => a.start.compareTo(b.start))) {
        var place = ends.indexWhere((end) => end <= item.start);
        if (place < 0) {
          place = ends.length;
          ends.add(Duration.zero);
        }
        ends[place] = item.end;
        boxes.add(_Box(row: row, start: item.start, end: item.end, item: item, height: height,
          top: top + place * (height + 5), label: '$label ${items.indexOf(item) + 1}'));
      }
      top += ends.length * (height + 5);
      if (ends.isNotEmpty) top += 3;
    }

    lanes(_Row.layer, project.layers, 36, 'Camada');
    mainTop = top;
    for (final (index, placed) in project.placedClips.indexed) {
      boxes.add(_Box(row: _Row.main, start: placed.start, end: placed.start + placed.clip.duration, item: placed.clip,
        top: top, height: mainHeight, label: '${project.mediaOf(placed.clip).kind == MediaKind.photo ? 'Foto' : 'Vídeo'} ${index + 1}'));
    }
    top += mainHeight + 8;
    if (project.captions) {
      final cues = project.placedCues;
      for (final cue in cues) {
        boxes.add(_Box(row: _Row.caption, start: cue.cue.start, end: cue.cue.end, cue: cue, top: top, height: 26,
          label: 'Legenda: ${cue.cue.text}'));
      }
      if (cues.isNotEmpty) top += 34;
    }
    lanes(_Row.voice, [for (final sound in project.sounds) if (sound.voice) sound], 38, 'Narração');
    lanes(_Row.music, [for (final sound in project.sounds) if (!sound.voice && !sound.effect) sound], 30, 'Música');
    lanes(_Row.effect, [for (final sound in project.sounds) if (sound.effect) sound], 28, 'Efeito');
    height = top + 8;
  }

  static const mainHeight = 54.0;
  final boxes = <_Box>[];
  late final double mainTop;
  late final double height;
}

/// A linha do tempo. O risco branco fica parado no meio e o vídeo passa por ele.
class TimelineView extends StatefulWidget {
  const TimelineView({super.key, required this.controller, required this.onAdd, required this.onCue});
  final StudioController controller;
  final VoidCallback? onAdd;
  final ValueChanged<PlacedCue> onCue;

  @override
  State<TimelineView> createState() => _TimelineViewState();
}

enum _Grab { none, view, trimStart, trimEnd }

class _TimelineViewState extends State<TimelineView> with TickerProviderStateMixin {
  static const _least = 2.0;
  static const _most = 220.0;
  static const _handle = 22.0;

  late final AnimationController _glide = AnimationController.unbounded(vsync: this)..addListener(_gliding);
  late final AnimationController _settle = AnimationController(vsync: this, duration: const Duration(milliseconds: 160))
    ..addListener(() => _paint.value++);
  Animation<double>? _shiftBack;

  /// Pontos na tela por segundo.
  double _scale = 40;
  double _scaleAtGrab = 40;
  double _top = 0;

  /// O item tocado que a linha já trouxe para a vista.
  String? _brought;
  bool _touched = false;

  /// Avisa o desenho de que algo mudou sem ser o projeto.
  final _paint = ValueNotifier(0);
  _Grab _grab = _Grab.none;
  double _moved = 0;

  /// Onde o dedo encostou. O arrasto só é percebido um pouco depois.
  Offset _down = Offset.zero;

  /// Enquanto a borda é puxada, a linha fica parada nesta hora.
  double? _frozen;
  double _shift = 0;

  StudioItem? _carried;
  Offset _carryFrom = Offset.zero;
  Offset _carryNow = Offset.zero;
  int? _dropAt;

  /// Ao trocar de lugar, os vídeos viram quadradinhos lado a lado, para um
  /// vídeo comprido caber na tela. Aqui fica o começo da fila.
  double _tiles = 0;
  Timer? _roll;
  static const tile = 58.0;
  Duration? _snapped;
  _Layout? _layout;
  StudioProject? _layoutOf;

  StudioController get _c => widget.controller;

  _Layout get layout {
    if (!identical(_layoutOf, _c.project)) {
      _layoutOf = _c.project;
      _layout = _Layout(_c.project);
    }
    return _layout!;
  }

  @override
  void initState() {
    super.initState();
    _c.addListener(_projectChanged);
    // A pessoa pode ter ido embora daqui e voltado com a prévia em outra hora.
    _projectChanged();
  }

  @override
  void didUpdateWidget(TimelineView old) {
    super.didUpdateWidget(old);
    if (old.controller != _c) {
      old.controller.removeListener(_projectChanged);
      _c.addListener(_projectChanged);
    }
  }

  @override
  void dispose() {
    _c.removeListener(_projectChanged);
    _roll?.cancel();
    _glide.dispose();
    _settle.dispose();
    _paint.dispose();
    super.dispose();
  }

  void _projectChanged() {
    // Um vídeo curto começa ocupando boa parte da tela; um longo, cabendo mais.
    final seconds = _c.project.duration.inMilliseconds / 1000;
    if (!_touched && seconds > 0) _scale = (700 / seconds).clamp(14.0, 60.0);
    if (mounted) setState(() {});
  }

  double get _now => (_frozen ?? _c.position.inMicroseconds / 1e6) - _shownShift;
  double get _shownShift => _settle.isAnimating ? _shiftBack!.value : _shift;
  double _xOf(Duration at, double width) => width / 2 + (at.inMicroseconds / 1e6 - _now) * _scale;
  Duration _time(double seconds) => Duration(milliseconds: (seconds * 1000).round());

  void _gliding() {
    final at = _time(_glide.value);
    _c.player.seek(at);
    if (at < Duration.zero || at > _c.project.duration) _glide.stop();
  }

  _Box? _boxAt(Offset point, double width) {
    final y = point.dy + (point.dy < 24 ? -1000 : _top);
    _Box? near;
    var gap = 12.0;
    for (final box in layout.boxes) {
      if (y < box.top - 2 || y > box.top + box.height + 3) continue;
      final left = _xOf(box.start, width), right = _xOf(box.end, width);
      if (point.dx >= left && point.dx <= right) return box;
      // Um pedaço bem curtinho ainda dá para tocar.
      final away = point.dx < left ? left - point.dx : point.dx - right;
      if (away < gap) {
        gap = away;
        near = box;
      }
    }
    return near;
  }

  _Box? get _selectedBox {
    final id = _c.selected?.id;
    return id == null ? null : layout.boxes.where((box) => box.item?.id == id).firstOrNull;
  }

  _Grab _handleAt(Offset point, double width) {
    final box = _selectedBox;
    if (box == null) return _Grab.none;
    final y = point.dy + _top;
    if (y < box.top - 8 || y > box.top + box.height + 8) return _Grab.none;
    final left = _xOf(box.start, width), right = _xOf(box.end, width);
    // Num pedaço estreito, cada lado do meio puxa a borda dele.
    final inside = min(12.0, (right - left) / 2);
    if (point.dx >= left - _handle && point.dx <= left + inside) return _Grab.trimStart;
    if (point.dx <= right + _handle && point.dx >= right - inside) return _Grab.trimEnd;
    return _Grab.none;
  }

  void _start(ScaleStartDetails details, double width) {
    _glide.stop();
    _touched = true;
    _moved = 0;
    _scaleAtGrab = _scale;
    _grab = details.pointerCount > 1 ? _Grab.view : _handleAt(_down, width);
    if (_grab == _Grab.none) _grab = _Grab.view;
    if (_grab == _Grab.view) {
      if (_c.player.playing) _c.player.pause();
      return;
    }
    _c.grab();
    _frozen = _c.position.inMicroseconds / 1e6;
    HapticFeedback.selectionClick();
  }

  void _update(ScaleUpdateDetails details, double height) {
    if (_grab == _Grab.view) {
      if (details.pointerCount > 1) {
        _scale = (_scaleAtGrab * details.horizontalScale.abs()).clamp(_least, _most);
        if (details.horizontalScale == 1 && details.scale != 1) {
          _scale = (_scaleAtGrab * details.scale).clamp(_least, _most);
        }
      }
      _top = (_top - details.focalPointDelta.dy).clamp(0.0, max(0.0, layout.height - height));
      _c.player.seek(_time(_c.position.inMicroseconds / 1e6 - details.focalPointDelta.dx / _scale));
      _paint.value++;
      return;
    }
    if (_grab == _Grab.none) return;
    _moved += details.focalPointDelta.dx;
    _trim();
  }

  /// Puxa uma borda do item tocado, sempre a partir de como ele estava.
  void _trim() {
    final before = _c.grab();
    final item = before.find(_c.selected?.id);
    if (item == null) return;
    final media = before.mediaOf(item);
    final limit = media.kind == MediaKind.photo ? StudioController.longestPhoto : media.duration;
    final start = before.startOf(item);
    var amount = _time(_moved / _scale);
    if (_grab == _Grab.trimStart) {
      if (item is FloatingItem) {
        amount = _snapTo(start + amount, item.id) - start;
        // Não começa antes do começo do vídeo.
        if (start + amount < Duration.zero) amount = -start;
      }
      final List<TimeRange> keep;
      if (media.kind == MediaKind.photo) {
        // Uma foto é igual do começo ao fim, então sempre dá para crescer.
        final length = item.duration - amount;
        keep = [TimeRange(Duration.zero, length < shortestPiece ? shortestPiece : length > limit ? limit : length)];
      } else {
        keep = item.cutStart(amount);
      }
      final next = item.withKeep(keep);
      final taken = item.duration - next.duration;
      _shift = item is FloatingItem ? 0 : taken.inMicroseconds / 1e6;
      _c.drag(before.replacing(item.id, [if (next is FloatingItem) next.withStart(start + taken) else next]));
      _look(_c.project.startOf(_c.project.find(item.id)!));
    } else {
      if (item is FloatingItem) amount = _snapTo(start + item.duration + amount, item.id) - start - item.duration;
      final next = item.withKeep(item.cutEnd(-amount, limit));
      _c.drag(before.replacing(item.id, [next]));
      _look(start + next.duration - const Duration(milliseconds: 40));
    }
    _paint.value++;
  }

  /// Mostra na prévia a borda que está sendo puxada.
  void _look(Duration at) => _c.player.seek(at);

  void _end(ScaleEndDetails details) {
    final grab = _grab;
    _grab = _Grab.none;
    _snapped = null;
    if (grab == _Grab.view) {
      final speed = -details.velocity.pixelsPerSecond.dx / _scale;
      if (details.pointerCount == 0 && speed.abs() * _scale > 120) {
        _glide.animateWith(FrictionSimulation(0.05, _c.position.inMicroseconds / 1e6, speed,
          tolerance: Tolerance(distance: 0.5 / _scale, velocity: 10 / _scale)));
      }
      return;
    }
    if (grab == _Grab.none) return;
    _c.drop();
    _letGo();
  }

  /// Solta a linha: ela volta a seguir a prévia sem dar um pulo.
  void _letGo() {
    final wanted = (_frozen ?? 0) - _shift;
    final seconds = _c.project.duration.inMicroseconds / 1e6;
    final at = wanted.clamp(0.0, seconds);
    _frozen = null;
    _shift = at - wanted;
    _shiftBack = _settle.drive(CurveTween(curve: Curves.easeOut)).drive(Tween(begin: _shift, end: 0));
    _shift = 0;
    _c.player.seek(_time(at));
    _settle.forward(from: 0);
  }

  /// As bordas perto do dedo grudam: o risco do meio e o começo e o fim das coisas.
  Duration _snapTo(Duration at, String id, {Duration? length}) {
    final reach = _time(7 / _scale);
    final points = <Duration>[Duration.zero, _time(_frozen ?? _c.position.inMicroseconds / 1e6),
      for (final box in layout.boxes)
        if (box.item != null && box.item!.id != id) ...[box.start, box.end]];
    Duration? best;
    var gap = reach;
    var place = at;
    for (final point in points) {
      for (final edge in [Duration.zero, if (length != null) length]) {
        final away = (at + edge - point).abs();
        if (away <= gap) {
          gap = away;
          best = point;
          place = point - edge;
        }
      }
    }
    if (best != _snapped && best != null) HapticFeedback.selectionClick();
    _snapped = best;
    return place;
  }

  void _tap(Offset point, double width) {
    final box = _boxAt(point, width);
    if (box?.cue case final cue?) return widget.onCue(cue);
    _c.select(box?.item?.id == _c.selected?.id ? null : box?.item?.id);
  }

  void _lift(Offset point, double width) {
    final item = _boxAt(point, width)?.item;
    if (item == null) return;
    _glide.stop();
    HapticFeedback.mediumImpact();
    _c.select(item.id);
    _c.grab();
    _frozen = _c.position.inMicroseconds / 1e6;
    final index = _c.project.clips.indexWhere((clip) => clip.id == item.id);
    setState(() {
      _carried = item;
      _carryFrom = _carryNow = point;
      _dropAt = item is MainClip ? index : null;
      _tiles = point.dx - (index + 0.5) * tile;
    });
    if (item is! MainClip) return;
    // Perto da beirada a fila anda sozinha.
    _roll = Timer.periodic(const Duration(milliseconds: 16), (_) {
      final x = _carryNow.dx;
      final length = _c.project.clips.length * tile;
      final pull = x < 36 && _tiles < 20 ? min(1.0, (36 - x) / 36) * 6
          : x > width - 36 && _tiles + length > width - 20 ? -min(1.0, (x - width + 36) / 36) * 6 : 0.0;
      if (pull == 0) return;
      _tiles += pull;
      _carry(_carryNow, width);
    });
  }

  void _carry(Offset point, double width) {
    final item = _carried;
    if (item == null) return;
    _carryNow = point;
    final before = _c.grab();
    if (item is FloatingItem) {
      final moved = item.start + _time((point.dx - _carryFrom.dx) / _scale);
      final start = _snapTo(moved, item.id, length: item.duration);
      _c.drag(before.replacing(item.id, [item.withStart(start)]));
    } else {
      final to = ((point.dx - _tiles) / tile).floor().clamp(0, before.clips.length - 1);
      if (to != _dropAt) HapticFeedback.selectionClick();
      _dropAt = to;
    }
    _paint.value++;
  }

  void _put() {
    final item = _carried;
    if (item == null) return;
    final to = _dropAt;
    _roll?.cancel();
    setState(() {
      _carried = null;
      _dropAt = null;
      _snapped = null;
    });
    _c.drop();
    if (item is MainClip && to != null) _c.moveClip(item.id, to);
    _letGo();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
    final size = constraints.biggest;
    final empty = _c.project.duration == Duration.zero && _c.project.clips.isEmpty;
    // O que acabou de entrar pode ter ficado mais embaixo, fora da vista.
    if (_c.selected?.id != _brought) {
      _brought = _c.selected?.id;
      if (_selectedBox case final box?) {
        _top = min(max(_top, box.top + box.height + 8 - size.height), box.top - 28);
      }
    }
    _top = _top.clamp(0.0, max(0.0, layout.height - size.height));
    return ClipRect(child: Stack(children: [
      Positioned.fill(child: Listener(
        onPointerDown: (event) => _down = event.localPosition,
        child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onScaleStart: (details) => _start(details, size.width),
        onScaleUpdate: (details) => _update(details, size.height),
        onScaleEnd: _end,
        onTapUp: (details) => _tap(details.localPosition, size.width),
        onLongPressStart: (details) => _lift(details.localPosition, size.width),
        onLongPressMoveUpdate: (details) => _carry(details.localPosition, size.width),
        onLongPressEnd: (_) => _put(),
        onLongPressCancel: _put,
        child: RepaintBoundary(child: CustomPaint(
          painter: _TimelinePainter(this, Listenable.merge([_c.player.position, _paint])))),
      ))),
      if (widget.onAdd != null && _c.selected == null && _carried == null)
        AnimatedBuilder(animation: _paint, builder: (context, child) =>
          Positioned(right: 10, top: layout.mainTop - _top + 7, child: child!),
          child: IconButton.filled(
            tooltip: 'Adicionar vídeo ou foto', onPressed: widget.onAdd, icon: const Icon(Icons.add, size: 26),
            style: IconButton.styleFrom(backgroundColor: Palette.paper, foregroundColor: Palette.navy,
              fixedSize: const Size(40, 40), padding: EdgeInsets.zero,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))))),
      if (empty)
        const IgnorePointer(child: Center(child: Text('Toque no + para colocar vídeos e fotos',
          style: TextStyle(color: Palette.muted)))),
    ]));
  });
}

class _TimelinePainter extends CustomPainter {
  _TimelinePainter(this.view, Listenable repaint) : super(repaint: repaint);
  final _TimelineViewState view;
  StudioController get c => view._c;

  static final _texts = <(String, Color, double), TextPainter>{};

  TextPainter _text(String text, Color color, double size, {FontWeight weight = FontWeight.w700}) {
    if (_texts.length > 400) _texts.clear();
    return _texts[(text, color, size)] ??= TextPainter(
      text: TextSpan(text: text, style: TextStyle(color: color, fontSize: size, fontWeight: weight, fontFamily: 'Roboto')),
      textDirection: TextDirection.ltr, maxLines: 1)..layout();
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Palette.track);
    final project = c.project;
    final layout = view.layout;
    final selected = c.selected?.id;
    final carried = view._carried;

    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, 24, size.width, size.height - 24));
    canvas.translate(0, -view._top);
    // Depois do último vídeo, enquanto a narração continua, a tela fica preta.
    final hole = project.duration - project.clipsEnd;
    if (project.clips.isNotEmpty && hole > const Duration(milliseconds: 60)) {
      final rect = Rect.fromLTRB(view._xOf(project.clipsEnd, size.width) + 2, layout.mainTop,
        view._xOf(project.duration, size.width), layout.mainTop + _Layout.mainHeight);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(7)), Paint()
        ..color = Palette.muted.withValues(alpha: 0.5)..style = PaintingStyle.stroke);
      final text = _text('Falta imagem aqui', Palette.muted, 11, weight: FontWeight.w500);
      if (text.width + 12 < rect.width) text.paint(canvas, rect.centerLeft + Offset(8, -text.height / 2));
    }
    _Box? top;
    for (final box in layout.boxes) {
      if (carried is MainClip && box.row == _Row.main) continue;
      if (box.item?.id == selected && selected != null) {
        top = box;
        continue;
      }
      _box(canvas, size, box, false);
    }
    if (top != null) _box(canvas, size, top, true);
    if (carried == null) _swaps(canvas, size, layout);
    if (carried is MainClip) _queue(canvas, layout, carried);
    canvas.restore();

    _ruler(canvas, size);
    if (view._snapped case final at?) {
      final x = view._xOf(at, size.width);
      canvas.drawLine(Offset(x, 24), Offset(x, size.height), Paint()..color = Palette.caption..strokeWidth = 1.2);
    }
    final middle = size.width / 2;
    final white = Paint()..color = Colors.white;
    canvas.drawRect(Rect.fromLTWH(middle - 1, 0, 2, size.height), white);
    canvas.drawRRect(RRect.fromRectAndCorners(Rect.fromLTWH(middle - 6, 0, 12, 8),
      bottomLeft: const Radius.circular(6), bottomRight: const Radius.circular(6)), white);
  }

  /// A fila de quadradinhos, com o carregado debaixo do dedo.
  void _queue(Canvas canvas, _Layout layout, MainClip carried) {
    const tile = _TimelineViewState.tile;
    final clips = [for (final clip in c.project.clips) if (clip.id != carried.id) clip];
    for (var i = 0; i < clips.length; i++) {
      final place = i < view._dropAt! ? i : i + 1;
      _tile(canvas, clips[i], Rect.fromLTWH(view._tiles + place * tile, layout.mainTop, tile, _Layout.mainHeight), false);
    }
    final finger = view._carryNow;
    _tile(canvas, carried, Rect.fromLTWH(finger.dx - tile / 2,
      layout.mainTop - 8 + min(0, finger.dy - view._carryFrom.dy), tile, _Layout.mainHeight), true);
  }

  void _tile(Canvas canvas, MainClip clip, Rect place, bool held) {
    final rect = Rect.fromLTRB(place.left + 1, place.top, place.right - 1, place.bottom);
    final shape = RRect.fromRectAndRadius(rect, const Radius.circular(7));
    final media = c.project.mediaOf(clip);
    canvas.save();
    canvas.clipRRect(shape);
    canvas.drawRect(rect, Paint()..color = Palette.surface);
    if (c.thumbsOf(media) case final images?) {
      final at = media.kind == MediaKind.photo ? 0
          : (clip.keep.first.start.inMilliseconds / StudioFiles.thumbStep(media).inMilliseconds).round();
      _cover(canvas, images[at.clamp(0, images.length - 1)], rect);
    }
    canvas.restore();
    if (held) canvas.drawRRect(shape.deflate(1), Paint()..color = Palette.caption..style = PaintingStyle.stroke..strokeWidth = 3);
  }

  void _ruler(Canvas canvas, Size size) {
    const steps = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600];
    final step = steps.firstWhere((step) => step * view._scale >= 52, orElse: () => 600).toDouble();
    final from = max(0, ((view._now - size.width / 2 / view._scale) / step).floor());
    final to = ((view._now + size.width / 2 / view._scale) / step).ceil();
    for (var i = from; i <= to; i++) {
      final seconds = i * step;
      final whole = seconds.floor();
      final label = '${whole ~/ 60}:${(whole % 60).toString().padLeft(2, '0')}${seconds != whole ? ',5' : ''}';
      final x = size.width / 2 + (seconds - view._now) * view._scale;
      final text = _text(label, Palette.muted, 10, weight: FontWeight.w500);
      text.paint(canvas, Offset(x - text.width / 2, 7));
    }
  }

  void _box(Canvas canvas, Size size, _Box box, bool selected) {
    final left = view._xOf(box.start, size.width), right = view._xOf(box.end, size.width);
    if (right < -40 || left > size.width + 40) return;
    final rect = Rect.fromLTRB(left, box.top, max(left + 2, right - 2), box.top + box.height);
    final shape = RRect.fromRectAndRadius(rect, const Radius.circular(7));
    canvas.save();
    canvas.clipRRect(shape);
    switch (box.row) {
      case _Row.main:
        canvas.drawRect(rect, Paint()..color = Palette.surface);
        _pictures(canvas, size, box, rect, rect.height);
        _joints(canvas, box, rect);
        _follows(canvas, box, rect);
        if (!selected) _moves(canvas, size, box, rect);
      case _Row.layer:
        canvas.drawRect(rect, Paint()..color = Palette.layer);
        final images = c.thumbsOf(c.project.mediaOf(box.item!));
        var x = rect.left;
        if (images != null) {
          _cover(canvas, images.first, Rect.fromLTWH(x, rect.top, 34, rect.height));
          x += 34;
        }
        _label(canvas, c.project.mediaOf(box.item!).name, x + 6, rect, const Color(0xFF3A1505));
      case _Row.caption:
        canvas.drawRect(rect, Paint()..color = Palette.caption);
        _label(canvas, box.cue!.cue.text, rect.left + 7, rect, const Color(0xFF3A2E00));
      case _Row.voice:
        canvas.drawRect(rect, Paint()..color = Palette.voiceDark);
        _wave(canvas, size, box, rect, Palette.voice);
        _joints(canvas, box, rect);
      case _Row.music:
        canvas.drawRect(rect, Paint()..color = Palette.musicDark);
        _wave(canvas, size, box, rect, Palette.music);
      case _Row.effect:
        canvas.drawRect(rect, Paint()..color = Palette.effect);
        _label(canvas, c.project.mediaOf(box.item!).name, rect.left + 6, rect, Palette.effectInk);
    }
    final item = box.item;
    if (selected && item != null && item is! LayerItem) {
      final red = Paint()..color = const Color(0x99DC2430);
      for (final cut in c.toCut(item)) {
        canvas.drawRect(Rect.fromLTRB(view._xOf(cut.start, size.width), rect.top, view._xOf(cut.end, size.width),
          rect.bottom), red);
      }
    }
    if (item != null && item.volume <= 0 && c.project.mediaOf(item).hasSound && rect.width > 26) {
      final icon = TextPainter(textDirection: TextDirection.ltr, text: TextSpan(
        text: String.fromCharCode(Icons.volume_off.codePoint),
        style: TextStyle(fontFamily: Icons.volume_off.fontFamily, fontSize: 14, color: Colors.white,
          shadows: const [Shadow(blurRadius: 4)])))..layout();
      icon.paint(canvas, rect.bottomLeft + const Offset(5, -18));
      icon.dispose();
    }
    if (item != null && item.speed != 1 && rect.width > 44) _speed(canvas, size, rect, item.speed);
    canvas.restore();
    if (box.row == _Row.main && view._carried == null) _points(canvas, box, rect, selected);
    if (!selected) return;
    canvas.drawRRect(shape.deflate(1), Paint()..color = Colors.white..style = PaintingStyle.stroke..strokeWidth = 2.5);
    if (view._carried != null) return;
    for (final (x, side) in [(rect.left, -1.0), (rect.right, 1.0)]) {
      final handle = Rect.fromLTWH(side < 0 ? x - 13 : x, rect.top, 13, rect.height);
      canvas.drawRRect(RRect.fromRectAndCorners(handle,
        topLeft: side < 0 ? const Radius.circular(7) : Radius.zero,
        bottomLeft: side < 0 ? const Radius.circular(7) : Radius.zero,
        topRight: side > 0 ? const Radius.circular(7) : Radius.zero,
        bottomRight: side > 0 ? const Radius.circular(7) : Radius.zero), Paint()..color = Colors.white);
      canvas.drawLine(handle.center - const Offset(0, 6), handle.center + const Offset(0, 6),
        Paint()..color = Palette.navy..strokeWidth = 2..strokeCap = StrokeCap.round);
    }
  }

  void _label(Canvas canvas, String text, double x, Rect rect, Color color) {
    final painter = _text(text.replaceAll('\n', ' '), color, 11);
    painter.paint(canvas, Offset(x, rect.center.dy - painter.height / 2));
  }

  TextPainter _icon(IconData icon, double size, Color color) => _icons[(icon, size, color)] ??= TextPainter(
    textDirection: TextDirection.ltr, text: TextSpan(text: String.fromCharCode(icon.codePoint),
      style: TextStyle(fontFamily: icon.fontFamily, fontSize: size, height: 1, color: color)))..layout();
  static final _icons = <(IconData, double, Color), TextPainter>{};

  /// A velocidade, no canto que ainda está na tela.
  void _speed(Canvas canvas, Size size, Rect rect, double speed) {
    final painter = _text(speedText(speed), Colors.white, 11);
    final width = painter.width + 12;
    final right = max(min(rect.right, size.width) - 3, rect.left + width + 3);
    final badge = Rect.fromLTWH(right - width, rect.top + 3, width, 19);
    canvas.drawRRect(RRect.fromRectAndRadius(badge, const Radius.circular(6)), Paint()..color = const Color(0xE62A4180));
    painter.paint(canvas, badge.center - Offset(painter.width / 2, painter.height / 2));
  }

  /// Uma linha azul por cima de onde a imagem segue alguém.
  void _follows(Canvas canvas, _Box box, Rect rect) {
    final motion = c.motionOfClip(box.item!.id);
    if (motion == null) return;
    for (final item in motion.follows) {
      final left = max(rect.left + 2, rect.left + item.from.inMicroseconds / 1e6 * view._scale);
      final right = min(rect.right - 2, rect.left + item.to.inMicroseconds / 1e6 * view._scale);
      if (right > left) {
        canvas.drawLine(Offset(left + 4, rect.bottom - 7), Offset(right - 4, rect.bottom - 7),
          Paint()..color = Palette.blue..strokeWidth = 4..strokeCap = StrokeCap.round);
      }
    }
  }

  /// Um quadradinho no começo de cada movimento.
  void _moves(Canvas canvas, Size size, _Box box, Rect rect) {
    final motion = c.motionOfClip(box.item!.id);
    if (motion == null) return;
    for (final item in motion.moves) {
      final left = rect.left + item.from.inMicroseconds / 1e6 * view._scale;
      final width = (item.to - item.from).inMicroseconds / 1e6 * view._scale;
      if (width < 20 || left > size.width || left + 30 < 0) continue;
      final badge = Rect.fromLTWH(left + 3, rect.top + 3, 19, 19);
      canvas.drawRRect(RRect.fromRectAndRadius(badge, const Radius.circular(6)), Paint()..color = const Color(0xE60D1322));
      final icon = _icon(item.move.kind.icon, 14, Colors.white);
      icon.paint(canvas, badge.center - Offset(icon.width / 2, icon.height / 2));
    }
  }

  void _diamond(Canvas canvas, Offset center, double side, Color fill, Color edge) {
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(pi / 4);
    final shape = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: side, height: side), const Radius.circular(3));
    canvas.drawRRect(shape, Paint()..color = fill);
    canvas.drawRRect(shape, Paint()..color = edge..style = PaintingStyle.stroke..strokeWidth = 2);
    canvas.restore();
  }

  /// Os pontos marcados à mão. O vermelho é o que está debaixo do risco branco.
  void _points(Canvas canvas, _Box box, Rect rect, bool selected) {
    final motion = c.motionOfClip(box.item!.id);
    if (motion == null || motion.points.isEmpty) return;
    double x(Duration at) => rect.left + at.inMicroseconds / 1e6 * view._scale;
    if (!selected) {
      for (final point in motion.points) {
        _diamond(canvas, Offset(x(point.at), rect.bottom - 9), 7, Colors.white, Palette.navy);
      }
      return;
    }
    canvas.drawLine(Offset(x(motion.points.first.at), rect.center.dy), Offset(x(motion.points.last.at), rect.center.dy),
      Paint()..color = Colors.white..strokeWidth = 2);
    final here = c.pointHere?.index;
    for (final point in motion.points) {
      final on = point.index == here;
      _diamond(canvas, Offset(x(point.at), rect.center.dy), 14, on ? Palette.red : Colors.white, on ? Colors.white : Palette.navy);
    }
  }

  /// O sinal das transições, em cima de cada troca de vídeo.
  void _swaps(Canvas canvas, Size size, _Layout layout) {
    for (final box in layout.boxes) {
      final item = box.item;
      if (item is! MainClip || item.join == null || item.id == c.project.clips.last.id) continue;
      final x = view._xOf(box.end, size.width) - 1;
      if (x < -20 || x > size.width + 20) continue;
      final center = Offset(x, box.top + box.height / 2);
      _diamond(canvas, center, 19, Palette.paper, Palette.navy);
      final icon = _icon(Icons.compare_arrows, 14, Palette.navy);
      icon.paint(canvas, center - Offset(icon.width / 2, icon.height / 2));
    }
  }

  /// Um risquinho em cada emenda de corte.
  void _joints(Canvas canvas, _Box box, Rect rect) {
    final seams = box.item!.seams;
    if (seams.isEmpty) return;
    final paint = Paint()..color = Palette.track..strokeWidth = 1.5;
    for (final seam in seams) {
      final x = rect.left + seam.inMicroseconds / 1e6 * view._scale;
      canvas.drawLine(Offset(x, rect.top), Offset(x, rect.bottom), paint);
    }
  }

  void _pictures(Canvas canvas, Size size, _Box box, Rect rect, double height) {
    final item = box.item!;
    final media = c.project.mediaOf(item);
    final images = c.thumbsOf(media);
    if (images == null) return;
    final width = (height * media.aspect).clamp(30.0, 72.0);
    final step = StudioFiles.thumbStep(media);
    final shown = item.shown;
    for (var i = max(0, (-rect.left / width).floor()); rect.left + i * width < min(rect.right, size.width); i++) {
      final at = sourceAt(shown, Duration(microseconds: (i * width / view._scale * 1e6).round())) * item.speed;
      final index = media.kind == MediaKind.photo ? 0 : (at.inMilliseconds / step.inMilliseconds).round();
      _cover(canvas, images[index.clamp(0, images.length - 1)], Rect.fromLTWH(rect.left + i * width, rect.top, width + 0.5, height));
    }
  }

  void _cover(Canvas canvas, ui.Image image, Rect to) {
    final from = Size(image.width.toDouble(), image.height.toDouble());
    final fitted = applyBoxFit(BoxFit.cover, from, to.size);
    canvas.drawImageRect(image, Alignment.center.inscribe(fitted.source, Offset.zero & from), to,
      Paint()..filterQuality = FilterQuality.low);
  }

  void _wave(Canvas canvas, Size size, _Box box, Rect rect, Color color) {
    final Uint8List? wave = c.waveOf(c.project.mediaOf(box.item!));
    if (wave == null || wave.isEmpty) return;
    const gap = 3.4;
    final paint = Paint()..color = color..strokeWidth = 2..strokeCap = StrokeCap.round;
    final shown = box.item!.shown;
    final speed = box.item!.speed;
    final volume = box.item!.volume.clamp(0.15, 1.3);
    final points = <Offset>[];
    for (var i = max(0, (-rect.left / gap).floor()); rect.left + i * gap < min(rect.right, size.width); i++) {
      Duration at(num bar) => sourceAt(shown, Duration(microseconds: (bar * gap / view._scale * 1e6).round())) * speed;
      final from = (at(i).inMilliseconds * wavesPerSecond / 1000).floor();
      final to = max(from + 1, min((at(i + 1).inMilliseconds * wavesPerSecond / 1000).ceil(), from + 200));
      var peak = 0;
      for (var j = from; j < min(to, wave.length); j++) {
        if (wave[j] > peak) peak = wave[j];
      }
      final half = max(0.75, min(1.0, peak / 255 * volume) * (rect.height / 2 - 3));
      final x = rect.left + i * gap + 2;
      points..add(Offset(x, rect.center.dy - half))..add(Offset(x, rect.center.dy + half));
    }
    canvas.drawPoints(ui.PointMode.lines, points, paint);
  }

  @override
  SemanticsBuilderCallback get semanticsBuilder => (size) => [
    for (final box in view.layout.boxes)
      if (Rect.fromLTRB(view._xOf(box.start, size.width), box.top - view._top, view._xOf(box.end, size.width),
        box.top + box.height - view._top).intersect(Offset.zero & size) case final Rect rect
          when rect.width > 4 && rect.height > 4)
        CustomPainterSemantics(rect: rect, properties: SemanticsProperties(
          label: box.label, button: true, selected: box.item != null && box.item!.id == c.selected?.id,
          textDirection: TextDirection.ltr,
          onTap: () => box.cue != null ? view.widget.onCue(box.cue!) : c.select(box.item!.id))),
  ];

  @override
  bool shouldRepaint(_TimelinePainter old) => true;

  // Refazer a leitura de tela a cada quadro tocado travaria a rolagem.
  @override
  bool shouldRebuildSemantics(_TimelinePainter old) => true;
}
