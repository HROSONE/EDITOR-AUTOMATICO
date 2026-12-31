import 'dart:math';
import 'dart:typed_data';

import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/gemini.dart';
import 'package:editor_automatico/services/listening.dart';
import 'package:editor_automatico/services/retakes.dart';
import 'package:editor_automatico/services/speech_engine.dart';
import 'package:flutter_test/flutter_test.dart';

Duration ms(int value) => Duration(milliseconds: value);
TimeRange range(int start, int end) => TimeRange(ms(start), ms(end));

/// Uma gravação em que cada frase de [phrases] soa na hora dela.
class Recording {
  Recording(this.length, this.phrases);
  final int length;
  final List<(int, int, String)> phrases;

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

  /// Escreve o que soa em cada escuta, com as horas dela. Como o Whisper, engole
  /// uma frase quando a seguinte, na mesma escuta, começa igual.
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
      heard.add(text);
      String opening(String text) => splitWords(text).take(3).join(' ');
      if (cues.isNotEmpty && opening(cues.last.text) == opening(text)) cues.removeLast();
      cues.add(RecognizedCue(start: ms(start ~/ 16), end: ms(i ~/ 16), text: text, confidence: 0.9,
        words: spreadWords(splitWords(text), ms(start ~/ 16), ms(i ~/ 16), const [])));
    }
    return cues;
  }

  Future<Heard> hearAll(List<Restart> restarts) => hear(samples, speech, restarts,
    listen: listen, onPart: (part, parts) => counted.add((part, parts)), onProgress: progress.add);
  final counted = <(int, int)>[];
  final progress = <double>[];
}

Restart restart(Recording recording, int first, int again) =>
    Restart(first: recording.speech[first], start: recording.speech[again].start);

/// As escutas de [recording].
List<Listening> plan(Recording recording, {List<TimeRange>? speech, List<Duration> splits = const []}) =>
    planListening(splitPhrases(recording.samples, speech ?? recording.speech, splits));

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

  test('a gravação cabe em poucas escutas, sem duas frases vizinhas juntas', () {
    final listenings = plan(takes);
    expect(listenings, hasLength(2));
    for (final listening in listenings) {
      expect(listening.length, lessThanOrEqualTo(ms(28500)));
      expect(listening.sound(takes.samples), hasLength(listening.length.inMilliseconds * 16));
      final heard = [
        for (final piece in listening.pieces)
          takes.speech.indexWhere((item) => piece.source.start <= item.start && piece.source.end >= item.end),
      ];
      expect(heard, isNot(contains(-1)));
      for (var i = 1; i < heard.length; i++) {
        expect((heard[i] - heard[i - 1]).abs(), greaterThan(1));
      }
    }
    expect(listenings.expand((listening) => listening.pieces), hasLength(takes.phrases.length));
  });

  test('sem nada parecido no som, a gravação é ouvida em ordem', () {
    final listenings = planInOrder(splitPhrases(takes.samples, takes.speech, const []));
    expect(listenings, hasLength(2));
    final starts = [for (final listening in listenings) for (final piece in listening.pieces) piece.source.start];
    expect(starts, [...starts]..sort());
    expect((listenings[0].length - listenings[1].length).abs(), lessThan(ms(8000)));
    expect(planInOrder(const []), isEmpty);
  });

  test('as horas voltam para as da gravação e as tentativas saem', () async {
    // Basta uma pista do som: as outras o texto acha.
    for (final hints in [found, [found.last]]) {
      takes.counted.clear();
      final heard = await takes.hearAll(hints);
      expect(heard.cues.map((cue) => cue.text), [
        'Um homem segurou um espirro.', 'Ele tapou o nariz e fechou a boca bem na hora.', 'O ar ficou sem saída.',
        'Foram mais ou menos sete dias no hospital.', 'E fim.',
      ]);
      expect((heard.cues[1].start - ms(20000)).abs(), lessThan(ms(20)));
      expect((heard.cues[3].end - ms(50000)).abs(), lessThan(ms(20)));
      expect(heard.retakes.map((retake) => retake.text).join(' '),
        'Ele tapou o nariz. Ele tapou o nariz e fechou Foram mais ou menos');
      expect(heard.retakes.every((retake) => retake.removed), isTrue);
      expect(takes.counted, [(1, 2), (2, 2)]);
      expect(takes.progress.last, 1);
    }
  });

  test('onde o som se repete e o texto não confirma, ouve de novo com mais cuidado', () async {
    final again = <String>[];
    Future<Heard> hearWith(double cost) => hear(takes.samples, takes.speech,
      [Restart(first: takes.speech[5], start: takes.speech[6].start, cost: cost)],
      // Da primeira vez, a tentativa é mal entendida.
      listen: (sound, onProgress) async => [
        for (final cue in await takes.listen(sound, onProgress))
          if (cue.text != 'Foram mais ou menos') cue
          else RecognizedCue(start: cue.start, end: cue.end, text: 'Quintal de barro azul', confidence: 0.3,
            words: spreadWords(splitWords('Quintal de barro azul'), cue.start, cue.end, const [])),
      ],
      careful: (sound, onProgress) async {
        final cues = await takes.listen(sound, onProgress);
        again.addAll(cues.map((cue) => cue.text));
        return cues;
      },
      onPart: (_, __) {}, onProgress: (_) {});
    final sure = await hearWith(0.5);
    expect(again, unorderedEquals(['Foram mais ou menos', 'Foram mais ou menos sete dias no hospital.']));
    expect(sure.retakes.last.text, 'Foram mais ou menos');
    expect(sure.retakes, hasLength(2));
    expect(sure.cues, hasLength(5));
    again.clear();
    expect((await hearWith(0.75)).retakes, hasLength(1));
    expect(again, isEmpty);
  });

  test('uma repetição sem pausa é separada onde o som recomeça', () async {
    final recording = Recording(20000, [
      (1000, 3000, 'O gato subiu no telhado'), (3040, 7000, 'O gato subiu no telhado da casa azul.'),
      (9000, 12000, 'E dormiu ali.'),
    ]);
    expect(splitPhrases(recording.samples, recording.speech, const []), hasLength(2));
    final heard = await recording.hearAll([restart(recording, 0, 1)]);
    expect(heard.retakes.single.text, 'O gato subiu no telhado');
    expect(heard.cues.map((cue) => cue.text), ['O gato subiu no telhado da casa azul.', 'E dormiu ali.']);
  });

  test('o que não era repetição fica inteiro', () async {
    final recording = Recording(20000, [
      (1000, 3000, 'A dor foi'), (3200, 3700, 'muito,'), (3900, 5500, 'muito forte.'), (9000, 12000, 'E passou.'),
    ]);
    final heard = await recording.hearAll([restart(recording, 1, 2)]);
    expect(heard.retakes, isEmpty);
    expect(heard.cues.map((cue) => cue.text).join(' '), 'A dor foi muito, muito forte. E passou.');
    expect(recording.heard, hasLength(4));
  });

  test('a letra maiúscula segue o ponto da frase de antes', () async {
    final recording = Recording(20000, [
      (1000, 3000, 'depois disso,'), (4000, 6000, 'Ele foi para casa.'), (7000, 9000, 'o vento parou'),
      (10000, 12000, 'Maria chegou...'), (13000, 15000, 'Mas não entrou.'),
    ]);
    final heard = await recording.hearAll(const []);
    expect(heard.cues.map((cue) => cue.text),
      ['Depois disso,', 'ele foi para casa.', 'O vento parou', 'Maria chegou...', 'Mas não entrou.']);
    expect(heard.cues[1].words.first.text, 'ele');
  });

  test('com as repetições já achadas, só o texto do que ficou é escrito', () async {
    final first = await takes.hearAll(found);
    expect(first.retakes, hasLength(2));
    takes.heard.clear();
    // A última, a pessoa quis manter.
    final known = [first.retakes.first, first.retakes.last.copyWith(removed: false, chosen: true, cues: const [])];
    final again = await hear(takes.samples, takes.speech, const [], known: known,
      listen: takes.listen, onPart: (_, __) {}, onProgress: (_) {});
    expect(takes.heard, hasLength(takes.phrases.length - 2));
    expect([for (final cue in again.cues) cue.text], [for (final cue in first.cues) cue.text]);
    expect([for (final retake in again.retakes) retake.removed], [true, false]);
    expect(again.retakes.last.cues.single.text, 'Foram mais ou menos');
    expect((await hear(takes.samples, [takes.speech[1]], const [], known: [first.retakes.first],
      listen: takes.listen, onPart: (_, __) {}, onProgress: (_) {})).cues, isEmpty);
  });

  test('um pedacinho de fala vai com a frase mais perto', () {
    final recording = Recording(12000, [(1000, 3000, 'Ele caiu'), (3300, 3500, 'e'), (4500, 7000, 'levantou.')]);
    expect(splitPhrases(recording.samples, recording.speech, const []), hasLength(2));
  });

  test('uma fala sem pausa vai inteira, e uma longa cabe em duas escutas', () {
    final straight = Recording(70000, [(0, 70000, 'Sem parar.')]);
    expect(plan(straight).single.length, ms(70000));
    final long = Recording(50000, [
      for (var i = 0; i < 9; i++) (i * 5400, i * 5400 + 4800, 'Parte $i.'),
    ]);
    expect(plan(long), hasLength(2));
  });

  test('uma frase comprida no meio das curtas não gasta escutas a mais', () {
    // Numa gravação de 10 minutos, isto dava uma escuta por frase.
    var at = 0;
    (int, int, String) next(int length) {
      final phrase = (at, at + length, 'Frase.');
      at += length + 600;
      return phrase;
    }
    final phrases = [
      for (var i = 0; i < 110; i++) next(i % 30 == 25 ? 24000 : 1500 + i % 7 * 400),
    ];
    final listenings = plan(Recording(at, phrases));
    final sound = phrases.fold(0, (sum, item) => sum + item.$2 - item.$1 + 800);
    expect(listenings.length, lessThanOrEqualTo((sound / 28500).ceil() + 1));
  });

  test('um som alto que o detector perdeu também é ouvido', () {
    final recording = Recording(30000, [(1000, 4000, 'Uma frase.'), (15000, 17000, 'Outra, perdida.')]);
    final listenings = plan(recording, speech: [recording.speech.first]);
    expect(listenings.expand((listening) => listening.pieces), hasLength(2));
    expect(listenings.fold(Duration.zero, (sum, listening) => sum + listening.length), lessThan(ms(7000)));
  });

  test('sem nenhuma fala achada, ouve tudo', () {
    expect(planListening(splitPhrases(Float32List(16000 * 5), const [], const [])).single.length, ms(5000));
    expect(planListening(splitPhrases(Float32List(0), const [], const [])), isEmpty);
  });

  group('a palavra vizinha de uma pausa fica na frase dela', () {
    // Do tamanho de uma gravação de verdade: dá duas escutas, com frases que não
    // são vizinhas encostadas uma na outra.
    const said = ['A panela ficou no fogo a noite toda.', 'O cheiro acordou o prédio.', 'Um vizinho bateu na porta.',
      'Ninguém ouviu porque a televisão gritava.', 'Então chamaram a dona Lúcia.', 'E veio também o porteiro.',
      'Na cozinha a fumaça já tocava o chão.', 'Alguém lembrou de abrir a janela.', 'O gato fugiu na hora.',
      'A tampa caiu em cima do pé.', 'O barulho espantou o menino.', 'Três homens desceram correndo pela escada.',
      'Lá fora chovia bastante.', 'Tinha gente debaixo da marquise.', 'Só o feijão estava longe de tudo.', 'E queimou até virar carvão.'];
    var at = 500;
    final recording = Recording(0, [
      for (final text in said) () {
        final start = at, end = start + splitWords(text).fold<int>(0, (sum, word) => sum + 60 + 65 * plainWord(word).length);
        at = end + 700;
        return (start, end, text);
      }(),
    ]);
    final whole = Recording(at, recording.phrases);

    /// Escuta de verdade, e depois estica as palavras que encostam numa pausa.
    Future<List<String>> hearing({required bool ends, bool dots = true}) async {
      Future<List<RecognizedCue>> listen(Float32List sound, void Function(double) onProgress) async {
        final cues = await whole.listen(sound, onProgress);
        final words = [for (final cue in cues) ...cue.words];
        return cuesFromWords([
          for (final (i, word) in words.indexed) CaptionWord(
            start: !ends && i > 0 && word.start > words[i - 1].end ? words[i - 1].end : word.start,
            end: ends && i + 1 < words.length ? words[i + 1].start : word.end,
            text: dots ? word.text : word.text.replaceAll('.', '')),
        ]);
      }
      // Um som que lembra outro, sem ser repetição, já faz ouvir fora de ordem.
      final heard = await hear(whole.samples, whole.speech, [
        Restart(first: whole.speech[4], start: whole.speech[5].start, cost: 0.8),
      ], listen: listen, longest: const Duration(minutes: 4), onPart: (_, __) {}, onProgress: (_) {});
      expect(heard.retakes, isEmpty);
      for (final word in [for (final cue in heard.cues) ...cue.words]) {
        expect(word.end - word.start, greaterThan(ms(90)), reason: word.text);
      }
      return [for (final cue in heard.cues) ...splitWords(cue.text)];
    }

    String plain(Iterable<String> words) => words.map(plainWord).join(' ');
    final right = plain([for (final text in said) ...splitWords(text)]);

    test('quando a pausa vem contada no fim da palavra, como faz o Gemini', () async {
      expect(plain(await hearing(ends: true)), right);
      expect(plain(await hearing(ends: true, dots: false)), right);
    });

    test('quando a pausa vem contada no começo da seguinte, como faz o Whisper', () async {
      expect(plain(await hearing(ends: false)), right);
      expect(plain(await hearing(ends: false, dots: false)), right);
    });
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
      for (final listenings in [
        plan(recording, splits: [for (final item in restarts) item.start]),
        planInOrder(splitPhrases(recording.samples, recording.speech, const [])),
      ]) {
        final pieces = [for (final listening in listenings) for (final piece in listening.pieces) piece.source]
          ..sort((a, b) => a.start.compareTo(b.start));
        for (var i = 0; i + 1 < pieces.length; i++) {
          expect(pieces[i].end, lessThanOrEqualTo(pieces[i + 1].start), reason: 'gravação $seed');
        }
        for (final item in recording.speech) {
          expect(speechOutside([item], pieces), isEmpty, reason: 'gravação $seed');
        }
        expect(listenings.every((listening) => listening.length <= ms(28500)), isTrue);
      }
    }
  });

  test('o aviso diz quanto falta depois da primeira parte', () {
    expect(listeningStage(1, 15, Duration.zero),
      'Escutando a fala, parte 1 de 15. Pode levar alguns minutos. Deixe o app aberto.');
    expect(listeningStage(4, 15, const Duration(seconds: 45)), contains('Faltam uns 3 minutos.'));
    expect(listeningStage(15, 15, const Duration(seconds: 210)), contains('Falta menos de 1 minuto.'));
  });
}
