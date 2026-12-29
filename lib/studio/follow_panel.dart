import 'package:flutter/material.dart';

import 'follow.dart';
import 'motion.dart';
import 'palette.dart';
import 'studio_controller.dart';
import 'studio_panels.dart';
import 'studio_project.dart';
import 'tracker.dart' show TrackStop;

/// Seguir um personagem: a pessoa põe o círculo nele, e a imagem o acompanha.
class FollowPanel extends StatelessWidget {
  const FollowPanel({super.key, required this.controller, required this.item, required this.onClose, required this.onFollow});
  final StudioController controller;
  final MainClip item;
  final VoidCallback onClose;
  final VoidCallback onFollow;

  static const _help = TextStyle(fontSize: 13, color: Palette.muted);

  Widget _slider(String name, double value, double least, double most, {required (Widget, Widget) icons,
    required String Function(double value) read, required ValueChanged<double> onChanged, VoidCallback? onEnd}) =>
    Row(children: [
      Tooltip(message: 'Menor', child: icons.$1),
      Expanded(child: Semantics(label: name, child: Slider(value: value.clamp(least, most), min: least, max: most,
        semanticFormatterCallback: read, onChanged: onChanged, onChangeEnd: onEnd == null ? null : (_) => onEnd()))),
      Tooltip(message: 'Maior', child: icons.$2),
      SizedBox(width: 56, child: Text(read(value), textAlign: TextAlign.end,
        style: const TextStyle(fontWeight: FontWeight.w700))),
    ]);

  List<Widget> _marking(FollowMark mark, ClipMotion motion) {
    final reach = motion.fitted.width * motion.poseAt(controller.placeIn(item)).zoom;
    return [
      const Text('Deixe o círculo do tamanho do rosto ou do corpo dele, sem muita sobra.', style: _help),
      _slider('Tamanho do círculo', mark.size * reach, FollowMark.smallest, FollowMark.largest,
        icons: (const SizedBox(width: 24, child: Icon(Icons.circle_outlined, size: 13, color: Palette.muted)),
          const Icon(Icons.circle_outlined, color: Palette.muted)), read: (value) => '${(value * 100).round()}%',
        onChanged: (value) => controller.setMark(mark.copyWith(size: value / reach))),
      SizedBox(width: double.infinity, child: FilledButton.icon(onPressed: onFollow,
        icon: const Icon(Icons.center_focus_strong, size: 20), label: const Text('Seguir a partir daqui'))),
    ];
  }

  List<Widget> _following(ClipMotion motion) {
    final last = motion.follows.lastOrNull;
    final start = controller.project.startOf(item);
    final zoom = item.follows.last.zoom;
    final ended = last == null || last.follow.stop == null || last.to >= motion.duration ? null
        : last.follow.stop == TrackStop.scene ? 'Ali a cena muda.' : 'Ali perdi de vista.';
    return [
      if (last != null)
        Text(ended == null ? 'Seguindo até o fim deste vídeo. Aperte o play para ver.' : 'Seguindo até ${clockText(start + last.to)}. $ended',
          style: const TextStyle(fontWeight: FontWeight.w600)),
      _slider('Aproximação', zoom, Follow.leastZoom, Follow.mostZoom, icons: (const Icon(Icons.zoom_out, color: Palette.muted), const Icon(Icons.zoom_in, color: Palette.muted)), read: speedText,
        onChanged: (value) => controller.setFollowZoom(item.id, (value * 20).round() / 20, dragging: true),
        onEnd: controller.drop),
      Wrap(spacing: 8, children: [
        if (ended != null) ActionChip(label: const Text('Ir até lá'), onPressed: () => controller.player.seek(start + last!.to)),
        ActionChip(label: const Text('Parar de seguir'), onPressed: () => controller.stopFollowing(item.id)),
      ]),
      const SizedBox(height: 6),
      Text(ended != null && controller.motionHere?.clip.id == item.id && (controller.placeIn(item) - last!.to).inMilliseconds.abs() < 100
        ? 'Para continuar daqui, toque em cima dele de novo.'
        : 'Para corrigir, leve o vídeo até a hora certa e toque em cima dele de novo.', style: _help),
    ];
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(valueListenable: controller.player.position,
    builder: (context, _, __) {
      final motion = controller.motionOfClip(item.id);
      final mark = controller.mark;
      return StudioPanel(title: 'Seguir', onClose: onClose, children: [
        if (motion != null && mark != null && mark.clip == item.id) ..._marking(mark, motion)
        else if (motion != null && item.follows.isNotEmpty) ..._following(motion)
        else ...[
          const Text('Toque no vídeo, em cima de quem você quer seguir.', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          const Text('A imagem chega perto e acompanha ele até o fim. Funciona melhor com alguém de perto.', style: _help),
        ],
      ]);
    });
}
