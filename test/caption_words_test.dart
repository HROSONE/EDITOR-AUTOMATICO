import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:flutter_test/flutter_test.dart';

Duration ms(int value) => Duration(milliseconds: value);
SpokenPiece piece(String text, int start, int end, int mark) =>
    SpokenPiece(text: text, start: ms(start), end: ms(end), mark: ms(mark));
CaptionWord word(String text, int start, int end) => CaptionWord(start: ms(start), end: ms(end), text: text);

void main() {
  test('word times from the engine land close to the real ones', () {
    // Saída real do modelo grande para uma voz de tempos conhecidos.
    final segments = wordsBySegment([
      (text: ' Ele tapou o ladis, fechou a boca e a', pieces: [
        piece('[_BEG_]', 0, 0, -10),
        piece(' Ele', 4140, 4140, 4300), piece(' tap', 4140, 4300, 4560), piece('ou', 4300, 4500, 4720),
        piece(' o', 4500, 4590, 4860), piece(' lad', 4610, 4900, 5020), piece('is', 4900, 5100, 5320),
        piece(',', 5100, 5330, 5600), piece(' fe', 5340, 5500, 5760), piece('ch', 5500, 5660, 5900),
        piece('ou', 5660, 5810, 5980), piece(' a', 5820, 5900, 6160), piece(' boca', 5900, 6150, 6460),
        piece(' e', 6290, 6290, 6640), piece(' a', 6300, 6380, 6760),
      ]),
      (text: ' pressão não', pieces: [
        piece(' press', 6380, 6780, 7080), piece('ão', 6780, 6880, 7220), piece(' não', 6990, 7170, 7440),
      ]),
    ]);
    final speech = [TimeRange(ms(4130), ms(5330)), TimeRange(ms(5560), ms(8800))];
    final words = fitWords([for (final segment in segments) ...segment], speech);
    const real = {'tapou': 4325, 'o': 4733, 'fechou': 5566, 'boca': 6183, 'pressão': 6767, 'não': 7264};
    for (final MapEntry(:key, :value) in real.entries) {
      expect(words.firstWhere((w) => w.text == key).start.inMilliseconds, closeTo(value, 100), reason: key);
    }
    expect(words.firstWhere((w) => w.text == 'ladis,').end, ms(5330));
  });

  test('pieces that do not match the text are not trusted', () {
    expect(wordsBySegment([(text: 'um dois', pieces: [piece(' um', 0, 100, 100)])]).single, isEmpty);
  });

  test('phrases break where the speech does and leave no word alone', () {
    var at = 0;
    final words = [
      for (final text in splitWords('Quando o Bento segurou aquele espirro enorme no meio da reunião, a garganta dele rasgou. '
          'Ninguém acreditou. Sim. O médico olhou para trás.'))
        word(text, at += 300, at + 300),
    ];
    final phrases = groupPhrases(words);
    expect([for (final phrase in phrases) ...phrase].map((w) => w.text), words.map((w) => w.text));
    for (final phrase in phrases) {
      final text = phrase.map((w) => w.text).join(' ');
      expect(phrase.length, greaterThan(1), reason: text);
      expect(text.length, lessThanOrEqualTo(38), reason: text);
      expect(phrase.take(phrase.length - 1).where((w) => endsSentence(w.text) && w.text != 'acreditou.'), isEmpty);
    }
  });

  test('correcting a word keeps the time of the others', () {
    final old = [word('Embora', 0, 400), word('a', 400, 500), word('pistadeira', 500, 1200), word('doeu.', 1200, 1600)];
    final same = retimeWords(old, 'Embora a testadeira doeu.', ms(0), ms(1600), const []);
    expect(same.map((w) => '$w'), ['Embora(0-400)', 'a(400-500)', 'testadeira(500-1200)', 'doeu.(1200-1600)']);
    final more = retimeWords(old, 'Embora a pistola inteira doeu.', ms(0), ms(1600), const []);
    expect(more.first.end, ms(400));
    expect(more.last.start, ms(1200));
    expect(more[2].start, ms(500));
    expect(more[3].end, ms(1200));
    final extra = retimeWords(old, 'Embora a pistadeira doeu muito.', ms(0), ms(1600), const []);
    expect(extra.map((w) => w.text), ['Embora', 'a', 'pistadeira', 'doeu', 'muito.']);
    expect(retimeWords(old, 'Embora doeu.', ms(0), ms(1600), const []).map((w) => '$w'), ['Embora(0-400)', 'doeu.(1200-1600)']);
    for (final list in [more, extra]) {
      for (var i = 1; i < list.length; i++) {
        expect(list[i].start, greaterThanOrEqualTo(list[i - 1].start));
      }
    }
  });

  test('words without times are spread over the speech, skipping the pause', () {
    final words = spreadWords(['um', 'dois', 'três', 'nove'], ms(0), ms(4000),
      [TimeRange(ms(0), ms(1000)), TimeRange(ms(3000), ms(4000))]);
    expect(words.first.start, ms(0));
    expect(words.last.end, ms(4000));
    expect(words.where((w) => w.start > ms(1000) && w.start < ms(3000)), isEmpty);
  });
}
