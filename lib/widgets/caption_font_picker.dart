import 'package:flutter/material.dart';

import '../services/caption_fonts.dart';

/// As fontes, cada uma com o nome escrito nela mesma.
class CaptionFontPicker extends StatelessWidget {
  const CaptionFontPicker({super.key, required this.selected, required this.onChanged});
  final CaptionFont selected;
  final ValueChanged<CaptionFont>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Wrap(spacing: 8, runSpacing: 8, children: [
      for (final font in CaptionFont.values)
        ChoiceChip(
          selected: font == selected,
          onSelected: onChanged == null ? null : (_) => onChanged!(font),
          label: Text(font.label, style: TextStyle(
            fontFamily: font.family,
            fontWeight: font.bold ? FontWeight.w700 : FontWeight.w400,
            fontSize: 17 * font.scale,
            color: font == selected ? colors.onSecondaryContainer : colors.onSurface,
          )),
        ),
    ]);
  }
}
