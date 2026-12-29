import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import 'effect_list.dart';
import 'effect_pack.dart';
import 'palette.dart';

/// Escutar os efeitos sonoros e colocar um no vídeo.
class EffectsPanel extends StatefulWidget {
  const EffectsPanel({super.key, required this.pack, required this.category, required this.onCategory,
    required this.onListen, required this.onPlace, required this.onClose});
  final EffectPack pack;

  /// O tipo aberto. Fica guardado fora daqui, para voltar no mesmo lugar.
  final String category;
  final ValueChanged<String> onCategory;

  /// Um efeito vai tocar: a prévia do vídeo precisa parar.
  final VoidCallback onListen;
  final void Function(SoundEffect effect) onPlace;
  final VoidCallback onClose;

  static final categories = {for (final effect in soundEffects) effect.category}.toList();

  @override
  State<EffectsPanel> createState() => _EffectsPanelState();
}

class _EffectsPanelState extends State<EffectsPanel> {
  VideoPlayerController? _sound;
  String? _playing;

  /// Cada toque ganha um número, para o som que abriu tarde não tocar.
  int _turn = 0;
  final _list = ScrollController();

  @override
  void initState() {
    super.initState();
    unawaited(widget.pack.prepare());
  }

  @override
  void dispose() {
    _turn++;
    _list.dispose();
    unawaited(_sound?.dispose());
    super.dispose();
  }

  void _stop() {
    _turn++;
    final old = _sound;
    _sound = null;
    unawaited(old?.dispose());
    if (_playing != null) setState(() => _playing = null);
  }

  Future<void> _listen(SoundEffect effect) async {
    if (_playing == effect.id) return _stop();
    _stop();
    final turn = _turn;
    widget.onListen();
    setState(() => _playing = effect.id);
    VideoPlayerController? sound;
    try {
      sound = VideoPlayerController.file(await widget.pack.take(effect),
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));
      await sound.initialize();
      if (turn != _turn) return unawaited(sound.dispose());
      _sound = sound;
      await sound.play();
      // O aviso de fim às vezes não vem num som curtinho.
      await Future<void>.delayed(Duration(milliseconds: effect.milliseconds + 250));
      if (turn == _turn) _stop();
    } on Object {
      if (turn == _turn) _stop();
    }
  }

  void _category(String name) {
    _stop();
    widget.onCategory(name);
    if (_list.hasClients) _list.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) => ColoredBox(color: Palette.track, child: ListenableBuilder(
    listenable: widget.pack, builder: (context, _) {
      final pack = widget.pack;
      final effects = [for (final effect in soundEffects) if (effect.category == widget.category) effect];
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: const EdgeInsets.fromLTRB(18, 6, 8, 0), child: Row(children: [
          const Expanded(child: Text('Efeitos sonoros', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
          TextButton(onPressed: widget.onClose, child: const Text('Pronto')),
        ])),
        SizedBox(height: 40, child: SingleChildScrollView(scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [for (final name in EffectsPanel.categories) _chip(name)]))),
        if (!pack.ready) _download(pack),
        const SizedBox(height: 10),
        Expanded(child: ListView.builder(controller: _list, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          itemCount: effects.length, itemExtent: 64, itemBuilder: (context, index) => _row(effects[index], pack.ready))),
      ]);
    }));

  Widget _chip(String name) {
    final on = name == widget.category;
    return Padding(padding: const EdgeInsets.only(right: 8), child: Semantics(selected: on, button: true, child: Material(
      color: on ? Palette.effect : Palette.background,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11),
        side: BorderSide(color: on ? Palette.effect : Palette.line)),
      child: InkWell(customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
        onTap: () => _category(name),
        child: SizedBox(height: 40, child: Padding(padding: const EdgeInsets.symmetric(horizontal: 15), child: Center(
          child: Text(name, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700,
            color: on ? Palette.effectInk : Palette.paper)))))))));
  }

  Widget _download(EffectPack pack) {
    final problem = pack.problem, progress = pack.progress;
    return Padding(padding: const EdgeInsets.fromLTRB(18, 12, 10, 0), child: problem != null
      ? Row(children: [
          Expanded(child: Text(problem, style: const TextStyle(fontSize: 13, color: Palette.caption))),
          TextButton(onPressed: pack.prepare, child: const Text('Tentar de novo')),
        ])
      : Padding(padding: const EdgeInsets.only(right: 8), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Baixando os sons, só desta vez  ${((progress ?? 0) * 100).round()}%',
            style: const TextStyle(fontSize: 13, color: Palette.muted)),
          const SizedBox(height: 6),
          ClipRRect(borderRadius: BorderRadius.circular(3), child: LinearProgressIndicator(minHeight: 6,
            value: progress ?? 0, color: Palette.effect)),
        ])));
  }

  Widget _row(SoundEffect effect, bool ready) {
    final on = _playing == effect.id;
    final seconds = effect.seconds < 10 ? effect.seconds.toStringAsFixed(1).replaceAll('.', ',') : '${effect.seconds.round()}';
    void Function()? tap(void Function() run) => ready ? run : null;
    return Padding(padding: const EdgeInsets.only(bottom: 8), child: Material(
      color: on ? const Color(0xFF2B2350) : Palette.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: on ? Palette.effect : Palette.surface, width: 1.5)),
      child: InkWell(onTap: tap(() => _listen(effect)), customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        child: Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Row(children: [
          IconButton.filled(tooltip: on ? 'Parar' : 'Escutar ${effect.name}', onPressed: tap(() => _listen(effect)),
            icon: Icon(on ? Icons.stop_rounded : Icons.play_arrow_rounded, size: 26),
            style: IconButton.styleFrom(fixedSize: const Size(40, 40), padding: EdgeInsets.zero,
              backgroundColor: on ? Palette.effect : Palette.line, foregroundColor: on ? Palette.effectInk : Palette.paper)),
          const SizedBox(width: 8),
          Expanded(flex: 5, child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(effect.name, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14, height: 1.1, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text('$seconds s', style: const TextStyle(fontSize: 11.5, color: Palette.muted)),
          ])),
          const SizedBox(width: 8),
          Expanded(flex: 2, child: SizedBox(height: 26, child: ExcludeSemantics(child: CustomPaint(
            painter: _WavePainter(effect.wave, on ? Palette.effect : const Color(0xFF6B789B)))))),
          const SizedBox(width: 10),
          FilledButton(onPressed: tap(() { _stop(); widget.onPlace(effect); }),
            style: FilledButton.styleFrom(minimumSize: const Size(0, 36), padding: const EdgeInsets.symmetric(horizontal: 13),
              backgroundColor: on ? Palette.red : Palette.line, foregroundColor: Colors.white),
            child: const Text('Pôr aqui', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700))),
        ])))));
  }
}

class _WavePainter extends CustomPainter {
  const _WavePainter(this.wave, this.color);
  final String wave;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final gap = size.width / wave.length;
    final paint = Paint()..color = color..strokeWidth = min(2, gap * 0.65)..strokeCap = StrokeCap.round;
    for (var i = 0; i < wave.length; i++) {
      final half = max(0.75, (wave.codeUnitAt(i) - 48) / 9 * (size.height / 2 - 1));
      final x = (i + 0.5) * gap;
      canvas.drawLine(Offset(x, size.height / 2 - half), Offset(x, size.height / 2 + half), paint);
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) => old.wave != wave || old.color != color;
}
