import 'dart:math';
import 'dart:typed_data';

import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/listening.dart';
import 'package:editor_automatico/services/retakes.dart';
import 'package:flutter_test/flutter_test.dart';

Duration ms(int value) => Duration(milliseconds: value);
TimeRange range(int start, int end) => TimeRange(ms(start), ms(end));

/// Uma gravação em que cada frase de [phrases] soa na hora dela.
class Recording {
  Recording(this.length, this.phrases, {this.unheard = const {}, this.misheard = const {}});
  final int length;
  final List<(int, int, String)> phrases;

  /// Frases que o Whisper de mentira pula na primeira escuta.
  final Set<String> unheard;

  /// O que ele escreve errado na primeira escuta.
  final Map<String, String> misheard;
  final heard = <String>[];

  List<TimeRange> get speech => [for (final (start, end, _) in phrases) range(start, end)];

  Float32List get samples {
    final result = Float32List(length * 16);
    for (final (index, (start, end, _)) in phrases.indexed) {
      for (var i = start * 16; i < end * 16; i++) {
        // O volume diz qual frase é, para o Whisper de mentira reconhecer.
        result[i] = (0.2 + index * 0.02) * (i.isEven ? 1 : -1);
      }
    }
    return result;
  }

  /// Escreve o que soa em cada escuta, com as horas dela.
  Future<List<RecognizedCue>> listen(Float32List sound, void Function(double) onProgress) async {
    final cues = <RecognizedCue>[];
    int? at(int i) => sound[i].abs() < 0.19 ? null : ((sound[i].abs() - 0.2) / 0.02).round();
    var i = 0;
    while (i < sound.length) {
      final index = at(i);
      if (index == null) {
        i += 16;
        continue;
      }
      final start = i;
      while (i < sound.length && at(i) == index) {
        i += 16;
      }
      if (i - start < 1600) continue;
      final text = phrases[index].$3;
      if (unheard.contains(text) && !heard.contains(text)) {
        heard.add(text);
        continue;
      }
      final written = heard.contains(text) ? text : misheard[text] ?? text;
      heard.add(text);
      cues.add(RecognizedCue(start: ms(start ~/ 16), end: ms(i ~/ 16), text: written, confidence: 0.9,
        words: spreadWords(splitWords(written), ms(start ~/ 16), ms(i ~/ 16), const [])));
    }
    return cues;
  }

  Future<Heard> hearAll(List<Restart> restarts) => hear(samples, speech, restarts,
    listen: listen, onPart: (part, parts) => counted.add((part, parts)), onProgress: progress.add);
  final counted = <(int, int)>[];
  final progress = <double>[];
}

Restart restart(Recording recording, int first, int again) => Restart(
  first: recording.speech[first], start: recording.speech[again].start, again: recording.speech[again]);

void main() {
  final takes = Recording(60000, [
    (1000, 5000, 'Um homem segurou um espirro.'),
    (9000, 10200, 'Ele tapou o nariz.'),
    (14000, 15800, 'Ele tapou o nariz e fechou'),
    (20000, 26000, 'Ele tapou o nariz e fechou a boca bem na hora.'),
    (31000, 36000, 'O ar ficou sem saída.'),
    (41000, 42000, 'Foram mais ou menos'),
    (45000, 50000, 'Foram mais ou menos sete dias no hospital.'),
    (55000, 57000, 'E fim.'),
  ]);
  final found = [restart(takes, 1, 2), restart(takes, 2, 3), restart(takes, 5, 6)];

  test('a gravação cabe em poucas escutas, sem frases parecidas juntas', () {
    final plan = planListening(takes.samples, takes.speech, found);
    expect(plan, hasLength(2));
    for (final listening in plan) {
      expect(listening.length, lessThanOrEqualTo(ms(28500)));
      expect(listening.sound(takes.samples), hasLength(listening.length.inMilliseconds * 16));
    }
    // Toda a fala é ouvida uma vez só.
    final total = plan.expand((l) => l.pieces).fold(Duration.zero, (sum, piece) => sum + piece.source.duration);
    expect(total, lessThan(ms(26000 + 8 * 500 + 10)));
    for (final item in takes.speech) {
      expect(plan.expand((l) => l.pieces).where((p) => p.source.start <= item.start && p.source.end >= item.end),
        hasLength(1));
    }
    // As duas tentativas da mesma frase ficam longe da frase certa.
    final main = plan.firstWhere((l) => l.pieces.any((p) => p.source.start <= ms(20000) && p.source.end >= ms(26000)));
    expect(main.pieces.any((p) => p.source.start < ms(15800) && p.source.end > ms(9000)), isFalse);
  });

  test('as horas voltam para as da gravação e as tentativas saem', () async {
    final heard = await takes.hearAll(found);
    expect(heard.cues.map((cue) => cue.text), [
      'Um homem segurou um espirro.', 'Ele tapou o nariz e fechou a boca bem na hora.', 'O ar ficou sem saída.',
      'Foram mais ou menos sete dias no hospital.', 'E fim.',
    ]);
    expect((heard.cues[1].start - ms(20000)).abs(), lessThan(ms(20)));
    expect((heard.cues[3].end - ms(50000)).abs(), lessThan(ms(20)));
    expect(heard.retakes.map((retake) => retake.text),
      ['Ele tapou o nariz.', 'Ele tapou o nariz e fechou', 'Foram mais ou menos']);
    expect(heard.retakes.every((retake) => retake.removed), isTrue);
    expect(takes.counted, [(1, 2), (2, 2)]);
    expect(takes.progress.last, 1);
  });

  test('uma tentativa que o Whisper pulou é ouvida de novo', () async {
    final recording = Recording(60000, takes.phrases, unheard: {'Foram mais ou menos'});
    final heard = await recording.hearAll(found);
    expect(heard.retakes.last.text, 'Foram mais ou menos');
    expect(recording.counted.last, (3, 3));
  });

  test('o que não era repetição é ouvido inteiro de novo e fica', () async {
    final recording = Recording(20000, [
      (1000, 3000, 'A dor foi'), (3200, 3700, 'muito,'), (3900, 5500, 'muito forte.'), (9000, 12000, 'E passou.'),
    ]);
    final heard = await recording.hearAll([restart(recording, 1, 2)]);
    expect(heard.retakes, isEmpty);
    expect(heard.cues.map((cue) => cue.text), ['A dor foi', 'muito,', 'muito forte.', 'E passou.']);
    expect(recording.heard.where((text) => text == 'A dor foi'), hasLength(2));
    expect(recording.heard.where((text) => text == 'E passou.'), hasLength(1));
  });

  group('sons parecidos por acaso', () {
    final recording = Recording(40000, [
      (1000, 3000, 'O gato subiu no'), (5000, 6200, 'O gato subiu'), (6260, 7000, 'no telhado'),
      (7060, 9000, 'da casa azul.'), (12000, 14000, 'E dormiu ali.'),
    ]);
    // O de verdade, e um falso bem no meio da frase certa.
    final real = Restart(first: range(1000, 3000), start: ms(5000), again: range(5000, 7000), cost: 0.3);
    final chance = Restart(first: range(6260, 7000), start: ms(7060), again: range(7060, 7800), cost: 0.75);

    test('não picam a frase certa de uma repetição de verdade', () async {
      expect(clearRestarts([real, chance]), [real]);
      final heard = await recording.hearAll([real, chance]);
      expect(heard.retakes.map((retake) => retake.text), ['O gato subiu no']);
      expect(heard.cues.map((cue) => cue.text), ['O gato subiu', 'no telhado', 'da casa azul.', 'E dormiu ali.']);
    });

    test('errar três vezes o mesmo começo não é acaso', () {
      final again = [
        Restart(first: range(1000, 2000), start: ms(3000), again: range(3000, 4000), cost: 0.5),
        Restart(first: range(3000, 4500), start: ms(6000), again: range(6000, 7500), cost: 0.6),
      ];
      expect(clearRestarts(again), again);
    });
  });

  test('uma repetição de lado que o Whisper engoliu é ouvida à parte', () async {
    // A segunda é menos parecida e corta a primeira ao meio, mas também é erro.
    final recording = Recording(40000, [
      (1000, 4000, 'O rei mandou chamar'), (5000, 6500, 'todos os guardas'), (7500, 9000, 'todos os guardas do castelo.'),
      (10000, 13000, 'O rei mandou chamar todos.'),
    ], unheard: {'todos os guardas'});
    final heard = await recording.hearAll([
      Restart(first: range(1000, 9000), start: ms(10000), again: range(10000, 13000), cost: 0.2),
      Restart(first: range(5000, 6500), start: ms(7500), again: range(7500, 9000), cost: 0.7),
    ]);
    expect(recording.heard.where((text) => text == 'todos os guardas'), hasLength(greaterThan(1)));
    expect(heard.cues.map((cue) => cue.text), isNot(contains('todos os guardas')));
  });

  test('uma tentativa escrita diferente quando separada sai ao ser ouvida junto', () async {
    final recording = Recording(20000, [
      (1000, 2500, 'Ele tapou o nariz.'), (3200, 6000, 'Ele tapou o nariz e fechou a boca.'), (9000, 12000, 'E passou.'),
    ], misheard: {'Ele tapou o nariz.': 'É um nada de conforto.'});
    final heard = await recording.hearAll([restart(recording, 0, 1)]);
    expect(heard.retakes.single.text, 'Ele tapou o nariz.');
    expect(heard.cues.map((cue) => cue.text), ['Ele tapou o nariz e fechou a boca.', 'E passou.']);
  });

  test('a primeira de três tentativas também sai, mesmo mal escrita', () async {
    final recording = Recording(20000, [
      (1000, 2500, 'Ele tapou o nariz.'), (3200, 5000, 'Ele tapou o nariz e fechou'),
      (6000, 9000, 'Ele tapou o nariz e fechou a boca.'),
    ], misheard: {'Ele tapou o nariz.': 'É um nada de conforto.'});
    final heard = await recording.hearAll([restart(recording, 0, 1), restart(recording, 1, 2)]);
    expect(heard.retakes.map((retake) => retake.text), ['Ele tapou o nariz.', 'Ele tapou o nariz e fechou']);
    expect(heard.cues.map((cue) => cue.text), ['Ele tapou o nariz e fechou a boca.']);
  });

  test('uma fala sem pausa vai inteira, e uma longa é dividida na pausa maior', () {
    final straight = Recording(70000, [(0, 70000, 'Sem parar.')]);
    expect(planListening(straight.samples, straight.speech, const []).single.length, ms(70000));
    final long = Recording(50000, [
      for (var i = 0; i < 9; i++) (i * 5000 + (i > 4 ? 2000 : 0), i * 5000 + (i > 4 ? 2000 : 0) + 4800, 'Parte $i.'),
    ]);
    final plan = planListening(long.samples, long.speech, const []);
    expect(plan, hasLength(2));
    expect(plan.first.pieces.last.source.end, ms(25050));
    expect(plan.last.pieces.first.source.start, ms(26750));
  });

  test('um som alto que o detector perdeu também é ouvido', () async {
    final recording = Recording(30000, [(1000, 4000, 'Uma frase.'), (15000, 17000, 'Outra, perdida.')]);
    final plan = planListening(recording.samples, [recording.speech.first], const []);
    expect(plan.single.pieces, hasLength(2));
    expect(plan.single.length, lessThan(ms(7000)));
  });

  test('sem nenhuma fala achada, ouve tudo', () {
    final silent = Float32List(16000 * 5);
    expect(planListening(silent, const [], const []).single.length, ms(5000));
    expect(planListening(Float32List(0), const [], const []), isEmpty);
  });

  test('a palavra depois de uma pausa fica com a frase dela', () async {
    final recording = Recording(12000, [(1000, 3000, ''), (4000, 9000, '')]);
    final heard = await hear(recording.samples, recording.speech, [restart(recording, 0, 1)],
      onPart: (part, parts) {}, onProgress: (_) {}, listen: (sound, _) async {
        // A primeira palavra de cada fala já começa no silêncio antes dela.
        final loud = <int>[];
        for (var i = 0; i < sound.length; i += 16) {
          if (sound[i].abs() > 0.19 && (i < 1600 || sound[i - 1600].abs() < 0.19)) loud.add(i ~/ 16);
        }
        final starts = [for (final (i, at) in loud.indexed) if (i == 0 || at - loud[i - 1] > 300) at];
        return [
          for (final at in starts)
            RecognizedCue(start: ms(at - 400), end: ms(at + 1200), text: 'Ele tapou o nariz', confidence: 0.9, words: [
              CaptionWord(start: ms(at - 400), end: ms(at + 150), text: 'Ele'),
              CaptionWord(start: ms(at + 150), end: ms(at + 600), text: 'tapou'),
              CaptionWord(start: ms(at + 600), end: ms(at + 700), text: 'o'),
              CaptionWord(start: ms(at + 700), end: ms(at + 1200), text: 'nariz'),
            ]),
        ];
      });
    expect(heard.retakes.single.text, 'Ele tapou o nariz');
    expect(heard.cues.single.text, 'Ele tapou o nariz');
    expect(heard.cues.single.start, greaterThanOrEqualTo(ms(4000)));
  });

  test('uma legenda que atravessa a emenda é dividida em duas', () {
    final listening = Listening()..add([range(1000, 3000), range(9000, 12000)]);
    final cues = listening.toSource([
      RecognizedCue(start: ms(1000), end: ms(4000), text: 'fim da primeira começo', confidence: 0.8, words: [
        CaptionWord(start: ms(1000), end: ms(1300), text: 'fim'), CaptionWord(start: ms(1300), end: ms(1500), text: 'da'),
        // Um pouco atrasada: ainda é do primeiro pedaço.
        CaptionWord(start: ms(1500), end: ms(2040), text: 'primeira'),
        CaptionWord(start: ms(2040), end: ms(2800), text: 'começo'),
      ]),
    ]);
    expect(cues.map((cue) => cue.text), ['fim da primeira', 'começo']);
    expect(cues.first.end, ms(3000));
    expect(cues.last.start, ms(9040));
    expect(cues.last.end, ms(9800));
  });

  test('nenhum plano perde nem repete som, com qualquer gravação', () {
    for (var seed = 0; seed < 60; seed++) {
      final random = Random(seed);
      var at = random.nextInt(2000);
      final phrases = <(int, int, String)>[];
      while (phrases.length < 30) {
        final end = at + 200 + random.nextInt(4000);
        phrases.add((at ~/ 10 * 10, end ~/ 10 * 10, 'Frase.'));
        at = end + 60 + random.nextInt(random.nextBool() ? 300 : 2500);
      }
      final recording = Recording(at, phrases);
      final restarts = <Restart>[
        for (var i = 1; i < 29; i++) if (random.nextInt(3) == 0) restart(recording, i, i + 1),
      ];
      final plan = planListening(recording.samples, recording.speech, restarts);
      final pieces = [for (final listening in plan) for (final piece in listening.pieces) piece.source]
        ..sort((a, b) => a.start.compareTo(b.start));
      for (var i = 0; i + 1 < pieces.length; i++) {
        expect(pieces[i].end, lessThanOrEqualTo(pieces[i + 1].start), reason: 'gravação $seed');
      }
      for (final item in recording.speech) {
        expect(speechOutside([item], pieces), isEmpty, reason: 'gravação $seed');
      }
    }
  });
}
