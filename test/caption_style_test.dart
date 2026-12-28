import 'dart:io';
import 'dart:ui' as ui;

import 'package:editor_automatico/services/automatic_editor_service.dart';
import 'package:editor_automatico/services/caption_fonts.dart';
import 'package:editor_automatico/services/caption_look.dart';
import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/widgets/caption_font_picker.dart';
import 'package:editor_automatico/widgets/caption_painter.dart';
import 'package:editor_automatico/widgets/caption_stage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Duration ms(int value) => Duration(milliseconds: value);

CaptionWord word(String text, int start, int end) => CaptionWord(start: ms(start), end: ms(end), text: text);

SubtitleCueData cue(String text, int start, int each) => SubtitleCueData.fromWords([
  for (final (i, w) in splitWords(text).indexed) word(w, start + i * each, start + (i + 1) * each),
]);

void main() {
  const tall = Size(720, 1280);
  final cues = [
    cue('O espirro rasgou a própria garganta', 1000, 300),
    cue('e a pressão não teve para onde ir.', 2800, 250),
  ];

  setUpAll(() async {
    for (final font in CaptionFont.values) {
      final bytes = File(font.asset).readAsBytesSync();
      await (FontLoader(font.family)..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    }
  });

  List<CaptionBlock> layout(CaptionLook look, {List<SubtitleCueData>? of, Size video = tall}) =>
      layoutCaptions(cues: of ?? cues, look: look, video: video, measure: measureCaption);

  test('every font ships with its license', () {
    for (final font in CaptionFont.values) {
      expect(File(font.asset).existsSync(), isTrue, reason: font.asset);
    }
    expect(Directory('assets/licencas').listSync().length, CaptionFont.values.length);
  });

  test('every style and font stays inside the picture, in any place', () {
    final long = [...cues, cue('extraordinariamente responsabilidade otorrinolaringologista', 6000, 500)];
    for (final video in const [tall, Size(1920, 1080), Size(1080, 1080)]) {
      for (final font in CaptionFont.values) {
        for (final style in CaptionStyle.values) {
          for (final place in const [null, CaptionPlace.top, CaptionPlace(0, 0), CaptionPlace(1, 1)]) {
            for (final block in layout(CaptionLook(font: font, style: style, place: place), of: long, video: video)) {
              final reason = '$video ${font.name} ${style.name} $place $block';
              expect(block.bounds.left, greaterThan(0), reason: reason);
              expect(block.bounds.top, greaterThan(0), reason: reason);
              expect(block.bounds.right, lessThan(video.width), reason: reason);
              expect(block.bounds.bottom, lessThan(video.height), reason: reason);
            }
          }
        }
      }
    }
  });

  test('one word and two words at a time follow the speech', () {
    final one = layout(const CaptionLook(style: CaptionStyle.uma));
    expect(one, hasLength(14));
    expect(one.every((b) => b.words.length == 1), isTrue);
    expect(one[1].start, ms(1300));
    expect(one[1].end, one[2].start);
    final two = layout(const CaptionLook(style: CaptionStyle.duas));
    expect(two.map((b) => b.words.map((w) => w.word.text).join(' ')).first, 'O espirro');
    expect(two.every((b) => b.words.length <= 2), isTrue);
  });

  test('karaoke lights only the spoken word, without touching the others', () {
    for (final font in CaptionFont.values) {
      final look = CaptionLook(font: font, style: CaptionStyle.karaoke);
      final block = layout(look).first;
      final yellow = [for (final w in block.words) lookAt(look.style, block, w, ms(1450)).yellow];
      expect(yellow, [0, 1, 0, 0, 0, 0]);
      for (final (i, a) in block.words.indexed) {
        expect(a.grown, greaterThan(1.04));
        for (final b in block.words.skip(i + 1)) {
          if ((a.visual.dy - b.visual.dy).abs() > 1) continue;
          expect(b.visual.dx - b.width / 2 - (a.visual.dx + a.width * a.grown / 2), greaterThan(0));
        }
      }
    }
  });

  test('animated words appear when they are spoken', () {
    const look = CaptionLook(style: CaptionStyle.animada);
    final block = layout(look).first;
    expect([for (final w in block.words) lookAt(look.style, block, w, ms(1700)).opacity > 0],
      [true, true, true, false, false, false]);
    expect(lookAt(look.style, block, block.words.first, ms(1700)).scale, 1);
  });

  test('the file for the video has one line per word and no loose commands', () {
    final text = writeAss(layout(const CaptionLook(style: CaptionStyle.karaoke), of: [
      const SubtitleCueData(start: Duration(seconds: 1), end: Duration(seconds: 2), text: r'{\b1}oi c:\nada'),
    ]), const CaptionLook(style: CaptionStyle.karaoke), tall);
    final lines = text.split('\n').where((l) => l.startsWith('Dialogue')).toList();
    expect(lines, hasLength(2));
    expect(lines.first, endsWith('(/b1)oi'));
    expect(lines.last, endsWith('c:/nada'));
    expect(lines.first, contains(r'\1c&H00E1FF&'));
  });

  test('words squeezed by a cut still get their time', () {
    final blocks = layout(const CaptionLook(style: CaptionStyle.uma), of: [
      SubtitleCueData.fromWords([word('um', 1000, 1000), word('dois', 1000, 1000), word('três', 1000, 1400)]),
    ]);
    expect(blocks.map((b) => (b.end - b.start).inMilliseconds >= 80), everyElement(isTrue));
  });

  test('a place survives being saved, and nonsense becomes the usual place', () {
    const place = CaptionPlace(0.25, 0.625);
    expect(CaptionPlace.fromText(place.toText()), place);
    for (final bad in [null, '', '1', 'a;b', 'NaN;0.5', '2;0.5', 7]) {
      expect(CaptionPlace.fromText(bad), isNull);
    }
  });

  test('projects from the previous version still open', () {
    // Formato gravado pela 0.5.0.
    final old = AutomaticTranscription.fromState({
      'version': 1, 'srt': '1\n00:00:01,000 --> 00:00:02,500\nOlá mundo\n\n', 'text': 'Olá mundo',
      'audioPath': '/a.wav', 'modelPath': '/m.bin', 'srtPath': '/l.srt',
      'timeline': const EditTimeline(sourceDuration: Duration(seconds: 5),
        keepRanges: [TimeRange(Duration(seconds: 1), Duration(seconds: 3))]).toJson(),
      'speech': [const TimeRange(Duration(seconds: 1), Duration(seconds: 2)).toJson()],
      'pace': 'normal', 'renderedVideoPath': null, 'updatedAt': '2026-12-28T00:00:00',
    });
    expect(old.cues.single.text, 'Olá mundo');
    expect(old.refined, isFalse);
    expect(layout(const CaptionLook(style: CaptionStyle.uma), of: old.cues), hasLength(2));
  });

  testWidgets('picking a font reports the choice', (tester) async {
    CaptionFont? chosen;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: CaptionFontPicker(
      selected: CaptionFont.limpa, onChanged: (font) => chosen = font,
    ))));
    await tester.tap(find.text('Forte'));
    expect(chosen, CaptionFont.forte);
  });

  testWidgets('dragging the caption moves it, and the page still scrolls elsewhere', (tester) async {
    CaptionPlace? moved;
    final scroll = ScrollController();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ListView(controller: scroll, children: [
      CaptionStage(controller: null, cues: cues, speech: const [], look: const CaptionLook(),
        onMoved: (place) => moved = place),
      const SizedBox(height: 2000),
    ]))));
    final box = tester.getRect(find.byType(AspectRatio).first);
    final caption = Offset(box.center.dx, box.top + box.height * 0.76);
    await tester.dragFrom(caption, Offset(0, -box.height * 0.4));
    await tester.pump();
    expect(moved!.x, 0.5);
    expect(moved!.y, closeTo(0.36, 0.03));
    expect(scroll.offset, 0);

    moved = null;
    await tester.dragFrom(Offset(box.center.dx, box.top + box.height * 0.3), const Offset(0, -100));
    await tester.pump();
    expect(moved, isNull);
    expect(scroll.offset, greaterThan(50));
  });

  // Com PREVIA=pasta, grava os quadros da prévia para comparar com os do vídeo.
  final folder = Platform.environment['PREVIA'];
  test('desenha a prévia', () async {
    for (final font in CaptionFont.values) {
      for (final style in CaptionStyle.values) {
        final look = CaptionLook(font: font, style: style);
        final block = layout(look).first;
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder)..drawColor(const Color(0xFF305070), BlendMode.src);
        CaptionPainter(block: block, look: look, at: ms(1500), video: tall).paint(canvas, tall);
        final image = await recorder.endRecording().toImage(720, 1280);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$folder/${font.name}_${style.name}.png').writeAsBytesSync(png!.buffer.asUint8List());
        File('$folder/${font.name}_${style.name}.ass').writeAsStringSync(writeAss(layout(look), look, tall));
      }
    }
  }, skip: folder == null);
}
