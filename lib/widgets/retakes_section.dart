import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../services/retakes.dart';
import 'edit_widgets.dart';

/// As frases faladas de novo: o que saiu, o que ficou no lugar e um toque para
/// ouvir, manter ou tirar cada uma.
class RetakesSection extends StatefulWidget {
  const RetakesSection({super.key, required this.retakes, required this.mediaPath, required this.onChanged,
    this.onListen});
  final List<Retake> retakes;

  /// O arquivo original, de onde sai o trecho para ouvir.
  final String mediaPath;
  final void Function(int index, bool removed)? onChanged;

  /// Chamado antes de tocar, para parar o que já estiver tocando.
  final VoidCallback? onListen;

  @override
  State<RetakesSection> createState() => _RetakesSectionState();
}

class _RetakesSectionState extends State<RetakesSection> {
  VideoPlayerController? _player;
  int? _playing;

  @override
  void dispose() {
    _player?.dispose();
    super.dispose();
  }

  Future<void> _listen(int index) async {
    final wasPlaying = _playing;
    await _player?.pause();
    if (!mounted) return;
    if (wasPlaying == index) return setState(() => _playing = null);
    widget.onListen?.call();
    setState(() => _playing = index);
    try {
      var player = _player;
      if (player == null) {
        player = VideoPlayerController.file(File(widget.mediaPath));
        await player.initialize();
        if (!mounted) return unawaited(player.dispose());
        _player = player..addListener(_stopAtEnd);
      }
      await player.seekTo(widget.retakes[index].range.start);
      await player.play();
    } on Object {
      if (!mounted) return;
      setState(() => _playing = null);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Não consegui tocar esse trecho.')));
    }
  }

  void _switch(int index) {
    _player?.pause();
    setState(() => _playing = null);
    widget.onChanged!(index, !widget.retakes[index].removed);
  }

  void _stopAtEnd() {
    final player = _player, playing = _playing;
    if (player == null || playing == null || !player.value.isPlaying) return;
    if (playing < widget.retakes.length && player.value.position < widget.retakes[playing].range.end) return;
    unawaited(player.pause());
    setState(() => _playing = null);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final styled = widget.retakes.where((retake) => retake.style).toList();
    final cut = styled.where((retake) => retake.removed).length;
    final repeats = widget.retakes.length - styled.length;
    final removed = widget.retakes.where((retake) => retake.removed && !retake.style).length;
    final doubts = widget.retakes.where((retake) => retake.removed && !retake.sure).length;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(styled.isEmpty ? 'Frases repetidas' : 'Trechos tirados', style: theme.textTheme.titleLarge),
      const SizedBox(height: 4),
      Text([
        if (widget.retakes.isEmpty) 'Não achei nenhuma frase falada de novo.',
        if (cut == 1) 'Tirei 1 trecho pelo seu estilo.',
        if (cut > 1) 'Tirei $cut trechos pelo seu estilo.',
        if (removed == 1) 'Tirei 1 frase que você falou de novo depois. Ficou a última.',
        if (removed > 1) 'Tirei $removed frases que você falou de novo depois. Ficou sempre a última.',
        if (doubts == 1) removed == 1 ? 'Fiquei na dúvida nela: confira.' : 'Em 1 delas fiquei na dúvida: confira.',
        if (doubts > 1) 'Em $doubts delas fiquei na dúvida: confira.',
        if (repeats > 0 && removed == 0) styled.isEmpty ? 'Todas foram mantidas.' : 'As repetidas foram mantidas.',
        if (styled.isNotEmpty && cut == 0) 'O que saiu pelo seu estilo voltou.',
      ].join(' ')),
      const SizedBox(height: 6),
      for (final (index, retake) in widget.retakes.indexed)
        Card(
          margin: const EdgeInsets.only(bottom: 6),
          child: ListTile(
            dense: true,
            contentPadding: const EdgeInsets.only(left: 4, right: 8),
            leading: IconButton(
              tooltip: _playing == index ? 'Parar' : 'Ouvir',
              icon: Icon(_playing == index ? Icons.stop_circle_outlined : Icons.play_circle_outline),
              onPressed: () => _listen(index),
            ),
            title: Text(retake.text, style: theme.textTheme.bodyLarge?.copyWith(
              decoration: retake.removed ? TextDecoration.lineThrough : null)),
            subtitle: Text(
              '${formatTenths(retake.range.start)}  '
              '${retake.style ? retake.removed ? 'Tirado pelo seu estilo' : 'Voltou para o vídeo'
                  : '${!retake.removed ? 'Mantida. Depois vem' : retake.sure ? 'Cortada. Ficou' : 'Cortada na dúvida. Ficou'}: '
                    '“${retake.again}”'}',
              maxLines: 3, overflow: TextOverflow.ellipsis,
            ),
            trailing: TextButton(
              onPressed: widget.onChanged == null ? null : () => _switch(index),
              child: Text(retake.removed ? 'Manter' : 'Tirar'),
            ),
          ),
        ),
    ]);
  }
}
