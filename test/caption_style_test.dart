import 'dart:io';

import 'package:editor_automatico/services/caption_fonts.dart';
import 'package:editor_automatico/widgets/caption_font_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every font ships with its license', () {
    for (final font in CaptionFont.values) {
      expect(File(font.asset).existsSync(), isTrue, reason: font.asset);
    }
    expect(Directory('assets/licencas').listSync().length, CaptionFont.values.length);
  });

  testWidgets('picking a font reports the choice', (tester) async {
    CaptionFont? chosen;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: CaptionFontPicker(
      selected: CaptionFont.limpa, sample: 'Não é só isso', onChanged: (font) => chosen = font,
    ))));
    await tester.tap(find.text('Forte'));
    expect(chosen, CaptionFont.forte);
  });
}
