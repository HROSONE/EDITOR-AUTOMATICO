import 'package:flutter/material.dart';

import '../services/edit_timeline.dart';

/// 02:07,3
String formatTenths(Duration value) {
  final m = value.inMinutes.toString().padLeft(2, '0');
  final s = (value.inSeconds % 60).toString().padLeft(2, '0');
  final tenth = (value.inMilliseconds % 1000) ~/ 100;
  return '$m:$s,$tenth';
}

/// 12,3 s
String formatSeconds(Duration value) =>
    '${(value.inMilliseconds / 1000).toStringAsFixed(1).replaceAll('.', ',')} s';

/// Um título e as opções dele, para escolher uma.
class ChoiceRow<T> extends StatelessWidget {
  const ChoiceRow({super.key, required this.title, this.description, required this.values,
    required this.selected, required this.label, required this.onChanged});
  final String title;
  final String? description;
  final List<T> values;
  final T selected;
  final String Function(T) label;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(title, style: Theme.of(context).textTheme.titleMedium),
    const SizedBox(height: 6),
    Wrap(spacing: 8, children: [
      for (final value in values)
        ChoiceChip(
          label: Text(label(value)),
          selected: value == selected,
          onSelected: onChanged == null ? null : (_) => onChanged!(value),
        ),
    ]),
    if (description != null) ...[
      const SizedBox(height: 4),
      Text(description!, style: Theme.of(context).textTheme.bodySmall),
    ],
  ]);
}

/// A lista das pausas cortadas, com o botão para trazer cada uma de volta.
class CutsTile extends StatelessWidget {
  const CutsTile({super.key, required this.timeline, required this.onRestore, this.onListen});
  final EditTimeline timeline;
  final ValueChanged<TimeRange>? onRestore;

  /// Toca o resultado em volta da emenda.
  final ValueChanged<TimeRange>? onListen;

  @override
  Widget build(BuildContext context) {
    final removed = timeline.removedRanges;
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: const Text('Ver os cortes'),
      subtitle: Text(removed.isEmpty
          ? 'Nenhuma pausa será removida.'
          : 'Se alguma pausa fizer falta, toque em Manter.'),
      children: [
        for (final pause in removed)
          ListTile(
            dense: true,
            leading: Icon(onListen == null ? Icons.content_cut : Icons.play_circle_outline, size: 20),
            title: Text('${formatTenths(pause.start)} a ${formatTenths(pause.end)}'),
            subtitle: Text('Tira ${formatSeconds(pause.duration)}'),
            onTap: onListen == null ? null : () => onListen!(pause),
            trailing: TextButton(
              onPressed: onRestore == null ? null : () => onRestore!(pause),
              child: const Text('Manter'),
            ),
          ),
      ],
    );
  }
}
