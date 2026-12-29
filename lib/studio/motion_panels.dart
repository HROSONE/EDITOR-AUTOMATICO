import 'dart:math';

import 'package:flutter/material.dart';

import 'motion.dart';
import 'palette.dart';
import 'studio_controller.dart';
import 'studio_panels.dart';

extension MoveIcon on MoveKind {
  IconData get icon => switch (this) {
    MoveKind.zoomIn => Icons.zoom_in,
    MoveKind.zoomOut => Icons.zoom_out,
    MoveKind.punch => Icons.bolt,
    MoveKind.turnRight => Icons.rotate_right,
    MoveKind.turnLeft => Icons.rotate_left,
    MoveKind.spin => Icons.cached,
    MoveKind.slide => Icons.swap_horiz,
    MoveKind.shake => Icons.vibration,
  };
}

const _help = TextStyle(fontSize: 12.5, color: Palette.muted);

class _Chips<T extends Object> extends StatelessWidget {
  const _Chips({required this.values, required this.selected, required this.label, required this.onChanged, this.none = 'Nenhum'});
  final String none;
  final List<T> values;
  final T? selected;
  final String Function(T value) label;

  /// Nulo é a primeira opção, que tira.
  final ValueChanged<T?> onChanged;

  @override
  Widget build(BuildContext context) => Wrap(spacing: 8, children: [
    ChoiceChip(label: Text(none), selected: selected == null, onSelected: (_) => onChanged(null)),
    for (final value in values)
      ChoiceChip(label: Text(label(value)), selected: value == selected, onSelected: (_) => onChanged(value)),
  ]);
}

/// O zoom e o giro: no vídeo inteiro de uma vez, ou só na hora em que a prévia está.
class MovesPanel extends StatelessWidget {
  const MovesPanel({super.key, required this.controller, required this.onClose, required this.onSay});
  final StudioController controller;
  final VoidCallback onClose;
  final ValueChanged<String> onSay;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(valueListenable: controller.player.position,
    builder: (context, _, __) => StudioPanel(title: 'Zoom e giro', onClose: onClose, children: [
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        FilledButton.icon(icon: const Icon(Icons.auto_fix_high, size: 19), label: const Text('Pôr no vídeo todo'),
          onPressed: controller.project.clips.isEmpty ? null : () {
            controller.moveAll();
            onSay('Pronto. Toque o vídeo para ver.');
          }),
        if (controller.hasMoves) TextButton(onPressed: controller.clearMoves, child: const Text('Tirar todos')),
      ]),
      const SizedBox(height: 4),
      const Text('Muda na hora da fala, e nunca é o mesmo duas vezes seguidas.', style: _help),
      const SizedBox(height: 14),
      Text('Só aqui, onde está o risco branco', style: Theme.of(context).textTheme.titleSmall),
      const SizedBox(height: 4),
      if (controller.motionHere == null)
        const Text('Leve o risco branco até um vídeo ou uma foto.', style: _help)
      else
        _Chips(values: MoveKind.values, selected: controller.moveHere?.move.kind, label: (kind) => kind.label,
          onChanged: controller.setMove),
    ]));
}

/// A passagem de um vídeo para o outro.
class JoinsPanel extends StatelessWidget {
  const JoinsPanel({super.key, required this.controller, required this.onClose, required this.onSay});
  final StudioController controller;
  final VoidCallback onClose;
  final ValueChanged<String> onSay;

  void _choose(int index, JoinKind? kind) {
    final c = controller;
    c.setJoin(index, kind);
    if (kind == null) return;
    // Mostra a transição que acabou de entrar.
    final at = c.project.placedClips[index + 1].start - const Duration(milliseconds: 700);
    c.player.seek(at.isNegative ? Duration.zero : at);
    c.player.play();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(valueListenable: controller.player.position,
    builder: (context, _, __) {
      final clips = controller.project.clips;
      final here = controller.joinHere;
      return StudioPanel(title: 'Transição', onClose: onClose, children: [
        if (here == null)
          const Text('A transição fica entre dois vídeos. Coloque mais um, ou divida este.', style: _help)
        else ...[
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(icon: const Icon(Icons.auto_fix_high, size: 19), label: const Text('Pôr em todas as trocas'),
              onPressed: () {
                controller.joinAll();
                onSay('Pronto, uma diferente em cada troca.');
              }),
            if (clips.any((clip) => clip.join != null))
              TextButton(onPressed: controller.clearJoins, child: const Text('Tirar todas')),
          ]),
          const SizedBox(height: 14),
          Text('Do ${here + 1}º para o ${here + 2}º', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          _Chips(none: 'Nenhuma', values: JoinKind.values, selected: clips[here].join, label: (kind) => kind.label,
            onChanged: (kind) => _choose(here, kind)),
        ],
      ]);
    });
}

/// O botão que marca um ponto na hora em que a prévia está.
class KeyframeButton extends StatelessWidget {
  const KeyframeButton({super.key, required this.marked, required this.onTap});

  /// Verdadeiro quando já há um ponto aqui, e o toque tira.
  final bool marked;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(button: true, excludeSemantics: true, onTap: onTap,
    label: marked ? 'Tirar keyframe' : 'Keyframe',
    child: Material(color: marked ? Palette.surface : Palette.red, borderRadius: BorderRadius.circular(11),
      child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(11),
        child: SizedBox(height: 36, child: Padding(padding: const EdgeInsets.symmetric(horizontal: 9),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Transform.rotate(angle: pi / 4, child: Container(width: 16, height: 16,
              decoration: BoxDecoration(border: Border.all(color: Colors.white, width: 2), borderRadius: BorderRadius.circular(3)),
              child: Transform.rotate(angle: -pi / 4,
                child: Icon(marked ? Icons.remove : Icons.add, size: 12, color: Colors.white)))),
            const SizedBox(width: 7),
            Text('Keyframe', textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.1),
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
          ]))))));
}
