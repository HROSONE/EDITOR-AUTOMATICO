import 'dart:math';

import 'package:flutter/material.dart';

import '../services/caption_look.dart';
import '../services/edit_timeline.dart';
import '../services/transcription_models.dart';
import '../widgets/caption_font_picker.dart';
import '../widgets/edit_widgets.dart';
import '../widgets/gemini_consent.dart';
import '../widgets/retakes_section.dart';
import 'palette.dart';
import 'studio_controller.dart';
import 'studio_project.dart';

/// A moldura de um painel: o nome, o botão de fechar e o que há dentro.
class StudioPanel extends StatelessWidget {
  const StudioPanel({super.key, required this.title, required this.onClose, required this.children});
  final String title;
  final VoidCallback onClose;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => ColoredBox(color: Palette.track, child: Column(children: [
    Padding(padding: const EdgeInsets.fromLTRB(18, 6, 8, 0), child: Row(children: [
      Expanded(child: Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
      TextButton(onPressed: onClose, child: const Text('Pronto')),
    ])),
    Expanded(child: ListView(padding: const EdgeInsets.fromLTRB(18, 6, 18, 20), children: children)),
  ]));
}

/// O andamento de um trabalho demorado, no lugar da linha do tempo.
class JobPanel extends StatelessWidget {
  const JobPanel({super.key, required this.job, required this.onCancel});
  final StudioJob job;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final progress = job.progress;
    return ColoredBox(color: Palette.track, child: Center(child: SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(job.title, textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        const SizedBox(height: 16),
        ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(value: progress, minHeight: 8)),
        const SizedBox(height: 10),
        Text([if (progress != null) '${(progress * 100).round()}%', if (job.stage.isNotEmpty) job.stage].join('  '),
          textAlign: TextAlign.center, maxLines: 3, overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Palette.muted)),
        const SizedBox(height: 14),
        TextButton(onPressed: onCancel, child: const Text('Cancelar')),
      ]))));
  }
}

/// O andamento de quem escuta a fala, em cima da linha do tempo.
class ListeningBar extends StatelessWidget {
  const ListeningBar({super.key, required this.job, required this.onCancel});
  final StudioJob job;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => Container(color: Palette.track, padding: const EdgeInsets.only(left: 14),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text([job.title, if (job.progress case final value?) '${(value * 100).round()}%'].join('  '),
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
          Text(job.stage.isEmpty ? 'Você pode continuar editando.' : job.stage,
            maxLines: 2, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, color: Palette.muted)),
        ])),
        TextButton(onPressed: onCancel, child: const Text('Cancelar')),
      ]),
      LinearProgressIndicator(value: job.progress, minHeight: 3),
    ]));
}

class CutPanel extends StatelessWidget {
  const CutPanel({super.key, required this.controller, required this.items, required this.onClose, required this.onTell});
  final StudioController controller;
  final List<StudioItem> items;
  final VoidCallback onClose;
  final void Function(Future<String?> message) onTell;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final cut = items.any(c.isCut);
    final heard = {
      for (final item in items)
        if (c.project.heard[item.media]?.retakes case final retakes?) item.media: retakes,
    };
    final allHeard = items.every((item) => heard.containsKey(item.media));
    final voice = items.every((item) => item is SoundItem);
    return StudioPanel(title: voice ? 'Cortar narração' : 'Corte automático', onClose: onClose, children: [
      if (cut)
        Row(children: [
          const Icon(Icons.check_circle, color: Palette.voice, size: 20), const SizedBox(width: 8),
          const Expanded(child: Text('Pausas cortadas.')),
          TextButton(onPressed: () => c.uncut(items), child: const Text('Trazer de volta')),
        ])
      else
        FilledButton.icon(
          onPressed: () => onTell(c.cutPauses(items)), icon: const Icon(Icons.content_cut), label: const Text('Cortar as pausas')),
      const SizedBox(height: 14),
      ChoiceRow<CutPace>(title: 'Ritmo', values: CutPace.values, selected: c.paceOf(items), label: (pace) => pace.label,
        description: c.paceOf(items).description, onChanged: (pace) => c.setPace(pace, items)),
      const SizedBox(height: 18),
      if (!allHeard) ...[
        OutlinedButton.icon(onPressed: c.search != null ? null : () => onTell(askThenHear(context, () => c.cutRetakes(items))),
          icon: const Icon(Icons.replay), label: const Text('Tirar frases repetidas')),
        const SizedBox(height: 4),
        Text(c.search != null ? 'O app já está escutando a fala. Você pode continuar editando.'
            : 'O app escuta a fala para achar o que foi dito de novo. Leva alguns minutos, e você pode continuar editando.',
          style: const TextStyle(fontSize: 12.5, color: Palette.muted)),
      ] else
        for (final entry in heard.entries)
          RetakesSection(key: ValueKey(entry.key), retakes: entry.value,
            mediaPath: c.files.pathOf(c.project.media[entry.key]!), onListen: c.player.pause,
            onChanged: (index, removed) => c.setRetake(entry.key, index, removed: removed)),
    ]);
  }
}

class CaptionPanel extends StatelessWidget {
  const CaptionPanel({super.key, required this.controller, required this.onClose, required this.onTell});
  final StudioController controller;
  final VoidCallback onClose;
  final void Function(Future<String?> message) onTell;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final project = c.project;
    final look = project.look;
    final fromVoice = project.sounds.any((sound) => sound.voice);
    // Um vídeo ou uma narração que entrou depois ainda não tem legenda.
    final missing = project.speakers.any((item) => switch (project.heard[item.media]) {
      null => true,
      final heard => heard.speech.isNotEmpty && (heard.retakes == null || heard.draft),
    });
    void change({CaptionStyle? style, CaptionPlace? place, bool bottom = false}) => c.setLook(CaptionLook(
      font: look.font, style: style ?? look.style, place: bottom ? null : place ?? look.place));
    final create = FilledButton.icon(onPressed: c.search != null ? null : () => onTell(askThenHear(context, c.makeCaptions)), icon: const Icon(Icons.auto_awesome),
      label: Text(project.captions ? 'Legendar o que falta' : 'Criar legenda'));
    return StudioPanel(title: 'Legenda', onClose: onClose, children: [
      if (!project.captions) ...[
        Text(fromVoice ? 'O texto sai do que é falado na narração.' : 'O texto sai do que é falado no vídeo.'),
        const SizedBox(height: 10),
        create,
        const SizedBox(height: 16),
        ChoiceRow<TranscriptionModel>(title: 'Quem escuta', values: TranscriptionModel.values, selected: c.model,
          label: (model) => model.label, description: c.model.description, onChanged: c.setModel),
      ] else ...[
        if (missing) ...[create, const SizedBox(height: 14)],
        ChoiceRow<CaptionStyle>(title: 'Jeito de aparecer', values: CaptionStyle.values, selected: look.style,
          label: (style) => style.label, description: look.style.description, onChanged: (style) => change(style: style)),
        const SizedBox(height: 14),
        Text('Letra', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 6),
        CaptionFontPicker(selected: look.font,
          onChanged: (font) => c.setLook(CaptionLook(font: font, style: look.style, place: look.place))),
        const SizedBox(height: 14),
        Text('Lugar', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 6),
        Wrap(spacing: 8, children: [
          ChoiceChip(label: const Text('Em cima'), selected: look.place == CaptionPlace.top,
            onSelected: (_) => change(place: CaptionPlace.top)),
          ChoiceChip(label: const Text('No meio'), selected: look.place == CaptionPlace.middle,
            onSelected: (_) => change(place: CaptionPlace.middle)),
          ChoiceChip(label: const Text('Embaixo'), selected: look.place == null, onSelected: (_) => change(bottom: true)),
        ]),
        const SizedBox(height: 4),
        const Text('Ou arraste a legenda com o dedo em cima do vídeo. Para corrigir uma palavra, toque na legenda amarela da linha do tempo.',
          style: TextStyle(fontSize: 12.5, color: Palette.muted)),
        const SizedBox(height: 12),
        Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: c.removeCaptions,
          icon: const Icon(Icons.subtitles_off_outlined), label: const Text('Tirar a legenda'))),
      ],
    ]);
  }
}

/// Uma barrinha que mexe em [item] ao vivo e vira uma edição só ao soltar.
class SliderPanel extends StatelessWidget {
  const SliderPanel({super.key, required this.controller, required this.title, required this.value, required this.most,
    required this.icons, required this.apply, required this.onClose, this.help, this.least = 0, this.extra});
  final StudioController controller;
  final String title;
  final double value;
  final double least;
  final double most;
  final (IconData, IconData) icons;
  final StudioItem Function(double value) apply;
  final VoidCallback onClose;
  final String? help;
  final Widget? extra;

  @override
  Widget build(BuildContext context) => StudioPanel(title: title, onClose: onClose, children: [
    const SizedBox(height: 8),
    Row(children: [
      Icon(icons.$1, color: Palette.muted),
      Expanded(child: Slider(value: value.clamp(least, most), min: least, max: most, onChanged: (value) {
        final item = apply(value);
        controller.drag(controller.grab().replacing(item.id, [item]));
      }, onChangeEnd: (_) => controller.drop())),
      Icon(icons.$2, color: Palette.muted),
      SizedBox(width: 56, child: Text('${(value * 100).round()}%', textAlign: TextAlign.end,
        style: const TextStyle(fontWeight: FontWeight.w700))),
    ]),
    if (help != null) Text(help!, style: const TextStyle(fontSize: 12.5, color: Palette.muted)),
    if (extra != null) ...[const SizedBox(height: 12), extra!],
  ]);
}

/// A velocidade de um vídeo: um toque nas mais usadas, ou o dedo na barra.
class SpeedPanel extends StatelessWidget {
  const SpeedPanel({super.key, required this.controller, required this.item, required this.onClose});
  final StudioController controller;
  final StudioItem item;
  final VoidCallback onClose;

  static const _common = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0];

  @override
  Widget build(BuildContext context) => StudioPanel(title: 'Velocidade', onClose: onClose, children: [
    Wrap(spacing: 8, children: [
      for (final speed in _common)
        ChoiceChip(label: Text(speedText(speed)), selected: (item.speed - speed).abs() < 0.005,
          onSelected: (_) => controller.setSpeed(item.id, speed)),
    ]),
    Row(children: [
      const Tooltip(message: 'Mais devagar', child: Icon(Icons.slow_motion_video, color: Palette.muted)),
      // Na barra, o dobro e a metade ficam à mesma distância do normal.
      Expanded(child: Slider(value: log(item.speed) / ln2, min: log(slowest) / ln2, max: log(fastest) / ln2,
        semanticFormatterCallback: (value) => speedText(_rounded(value)),
        onChanged: (value) => controller.setSpeed(item.id, _rounded(value), dragging: true),
        onChangeEnd: (_) => controller.drop())),
      const Tooltip(message: 'Mais rápido', child: Icon(Icons.fast_forward, color: Palette.muted)),
      SizedBox(width: 56, child: Text(speedText(item.speed), textAlign: TextAlign.end,
        style: const TextStyle(fontWeight: FontWeight.w700))),
    ]),
    Text('Este vídeo fica com ${_length(item.duration)}. A voz continua no tom normal, e a legenda acompanha.',
      style: const TextStyle(fontSize: 12.5, color: Palette.muted)),
  ]);

  static double _rounded(double value) => (pow(2, value) * 20).round() / 20;

  static String _length(Duration value) {
    final seconds = value.inMilliseconds / 1000;
    if (seconds >= 59.95) return '${value.inMinutes} min ${value.inSeconds % 60} s';
    return '${seconds.toStringAsFixed(1).replaceFirst('.', ',')} s';
  }
}

class FormatPanel extends StatelessWidget {
  const FormatPanel({super.key, required this.controller, required this.onClose});
  final StudioController controller;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => StudioPanel(title: 'Formato', onClose: onClose, children: [
    const SizedBox(height: 6),
    Wrap(spacing: 10, runSpacing: 10, children: [
      for (final format in CanvasFormat.values)
        _FormatChoice(format: format, selected: controller.project.format == format,
          onTap: () => controller.setFormat(format)),
    ]),
    const SizedBox(height: 12),
    const Text('Em pé é o dos Shorts. Deitado é o do vídeo comum do YouTube.',
      style: TextStyle(fontSize: 12.5, color: Palette.muted)),
  ]);
}

class _FormatChoice extends StatelessWidget {
  const _FormatChoice({required this.format, required this.selected, required this.onTap});
  final CanvasFormat format;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final aspect = format.aspect;
    final size = aspect == null ? const Size(30, 34) : aspect < 1 ? Size(36 * aspect, 36) : Size(36, 36 / aspect);
    return Semantics(button: true, selected: selected, label: format.label, excludeSemantics: true, onTap: onTap,
      child: Material(color: selected ? const Color(0xFF2A4180) : Palette.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: selected ? Palette.blue : Colors.transparent, width: 2)),
        child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(12), child: SizedBox(width: 88, height: 84,
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            SizedBox(height: 40, child: Center(child: aspect == null
                ? const Icon(Icons.auto_awesome_motion_outlined, size: 30)
                : Container(width: size.width, height: size.height, decoration: BoxDecoration(
                    border: Border.all(color: Palette.paper, width: 2), borderRadius: BorderRadius.circular(4))))),
            const SizedBox(height: 5),
            Text(format.label, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
          ])))));
  }
}
