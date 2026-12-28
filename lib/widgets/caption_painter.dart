import 'package:flutter/material.dart';

import '../services/caption_fonts.dart';
import '../services/caption_look.dart';

final _widths = <(CaptionFont, String), double>{};

/// Largura de um texto na fonte, para uma letra de tamanho 1.
double measureCaption(String text, CaptionFont font) => _widths.putIfAbsent((font, text), () {
  final painter = _text(text, font, 100, Paint());
  final width = painter.width / 100;
  painter.dispose();
  return width;
});

TextPainter _text(String text, CaptionFont font, double size, Paint paint) => TextPainter(
  textDirection: TextDirection.ltr,
  text: TextSpan(text: text, style: TextStyle(
    fontFamily: font.family,
    fontWeight: font.bold ? FontWeight.w700 : FontWeight.w400,
    fontSize: size,
    letterSpacing: 0,
    foreground: paint,
  )),
)..layout();

/// Desenha um quadro de legenda como o FFmpeg vai desenhar no vídeo final.
class CaptionPainter extends CustomPainter {
  CaptionPainter({required this.block, required this.look, required this.at, required this.video});
  final CaptionBlock block;
  final CaptionLook look;
  final Duration at;

  /// Tamanho do vídeo em que [block] foi montado.
  final Size video;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / video.width, size.height / video.height);
    for (final placed in block.words) {
      final now = lookAt(look.style, block, placed, at);
      if (now.opacity <= 0) continue;
      final fill = Paint()..color = Color.lerp(Colors.white, captionYellow, now.yellow)!.withValues(alpha: now.opacity);
      final stroke = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = block.outline * 2 / now.scale
        ..strokeJoin = StrokeJoin.round
        ..color = Colors.black.withValues(alpha: now.opacity);
      canvas.save();
      canvas.translate(placed.visual.dx, placed.visual.dy);
      canvas.scale(now.scale);
      for (final paint in [stroke, fill]) {
        final painter = _text(placed.word.text, look.font, block.fontSize, paint);
        final baseline = painter.computeDistanceToActualBaseline(TextBaseline.alphabetic);
        painter.paint(canvas, Offset(-painter.width / 2, block.fontSize * look.font.capHeight / 2 - baseline));
        painter.dispose();
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(CaptionPainter old) => old.block != block || old.look != look || old.at != at;
}
