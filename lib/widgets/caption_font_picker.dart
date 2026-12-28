import 'package:flutter/material.dart';

import '../services/caption_fonts.dart';

/// Mostra cada fonte já escrita do jeito que vai aparecer no vídeo.
class CaptionFontPicker extends StatelessWidget {
  const CaptionFontPicker({super.key, required this.selected, required this.sample, required this.onChanged});
  final CaptionFont selected;
  final String sample;
  final ValueChanged<CaptionFont>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 22),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          gradient: const LinearGradient(colors: [Color(0xFF3C5A78), Color(0xFF8A6A4F)]),
        ),
        child: OutlinedCaption(text: sample, font: selected, size: 26),
      ),
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 8, children: [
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
      ]),
    ]);
  }
}

class OutlinedCaption extends StatelessWidget {
  const OutlinedCaption({super.key, required this.text, required this.font, required this.size});
  final String text;
  final CaptionFont font;
  final double size;

  @override
  Widget build(BuildContext context) {
    TextStyle style({Paint? stroke}) => TextStyle(
      fontFamily: font.family,
      fontWeight: font.bold ? FontWeight.w700 : FontWeight.w400,
      fontSize: size * font.scale,
      height: 1.2,
      foreground: stroke,
      color: stroke == null ? Colors.white : null,
    );
    final outline = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeJoin = StrokeJoin.round
      ..color = Colors.black;
    return Stack(alignment: Alignment.center, children: [
      ExcludeSemantics(child: Text(text, textAlign: TextAlign.center, style: style(stroke: outline))),
      Text(text, textAlign: TextAlign.center, style: style()),
    ]);
  }
}
