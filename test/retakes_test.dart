import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:editor_automatico/services/automatic_editor_service.dart';
import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/narration_service.dart';
import 'package:editor_automatico/services/retakes.dart';
import 'package:editor_automatico/services/speech_engine.dart';
import 'package:flutter_test/flutter_test.dart';

Duration ms(int value) => Duration(milliseconds: value);
TimeRange range(int start, int end) => TimeRange(ms(start), ms(end));

/// Uma legenda com as palavras repartidas entre [start] e [end].
RecognizedCue heard(int start, int end, String text) => RecognizedCue(
  start: ms(start), end: ms(end), text: text, confidence: 0.9,
  words: spreadWords(splitWords(text), ms(start), ms(end), const []));

/// Uma voz de mentira: cada letra é um som diferente de 0,1 s, e um espaço é
/// silêncio. [seed] muda os detalhes, como quem fala a mesma coisa outra vez.
Float32List voice(String letters, {int seed = 1, double speed = 1}) {
  final random = Random(seed);
  final result = <double>[];
  for (final letter in letters.codeUnits) {
    final length = (1600 / speed).round();
    if (letter == 32) {
      result.addAll([for (var i = 0; i < length; i++) (random.nextDouble() - 0.5) * 0.001]);
      continue;
    }
    final shape = Random(letter);
    final tones = [for (var k = 0; k < 4; k++) 200 + shape.nextDouble() * 3500];
    final pitch = 120 * (1 + random.nextDouble() * 0.05);
    for (var i = 0; i < length; i++) {
      var value = 0.0;
      for (var h = 1; h < 32; h++) {
        final hertz = pitch * h;
        final near = tones.map((t) => exp(-pow((hertz - t) / 150, 2))).reduce(max);
        value += near * sin(2 * pi * hertz * i / 16000);
      }
      result.add(value * 0.08 + (random.nextDouble() - 0.5) * 0.004);
    }
  }
  return Float32List.fromList(result);
}

/// Onde [letters] tem som.
List<TimeRange> speechOf(String letters, {double speed = 1}) => [
  for (final match in RegExp('[^ ]+').allMatches(letters))
    range((match.start * 100 / speed).round(), (match.end * 100 / speed).round()),
];

/// O texto falado, com "|" onde há uma pausa de [pause] milésimos, e as falas dele.
(List<CaptionWord>, List<TimeRange>) say(String text, {int pause = 700}) {
  final words = <CaptionWord>[];
  final speech = <TimeRange>[];
  var at = 1000;
  for (final phrase in text.split('|')) {
    final start = at;
    for (final word in splitWords(phrase.trim())) {
      final end = at + 120 + word.length * 40;
      words.add(CaptionWord(start: ms(at), end: ms(end), text: word));
      at = end;
    }
    speech.add(range(start, at));
    at += pause;
  }
  return (words, speech);
}

/// O que sai de [text]. Em [hints], de que palavra a que palavra o som se repete.
List<String> removed(String text, {int pause = 700, List<(int, int)> hints = const [], double cost = 0.75}) {
  final (words, speech) = say(text, pause: pause);
  return [
    for (final retake in findRetakes(words, speech, hints: [
      for (final (from, again) in hints)
        Restart(first: TimeRange(words[from].start, words[again - 1].end), start: words[again].start, cost: cost),
    ])) retake.text,
  ];
}

void main() {
  group('pelo texto', () {
    test('uma tentativa que foi dita de novo inteira sai', () {
      expect(removed('Ele tapou o nariz. | Ele tapou o nariz e fechou a boca.'), ['Ele tapou o nariz.']);
      // O Whisper erra uma letra, e a última palavra pode ter sido cortada.
      expect(removed('Quando os alunos perguntaram eles, | Quando os alunos perguntaram, ele explicou.'), hasLength(1));
      expect(removed('Foram sete dias no bar | Foram 7 dias no barco remando contra o vento.'), hasLength(1));
      // A frase toda outra vez, depois de respirar.
      expect(removed('O ar desceu até chegar no peito. | O ar desceu até chegar no peito.'), hasLength(1));
    });

    test('três tentativas seguidas saem, com o resto no lugar', () {
      const text = 'Um dia ele parou. | Ele tapou o nariz. | Ele tapou o nariz e fechou | '
        'Ele tapou o nariz e fechou a boca. | E foi embora.';
      final (words, speech) = say(text);
      final found = findRetakes(words, speech);
      expect(found.first.range.start, speech[1].start);
      expect(found.last.range.end, speech[3].start);
      expect(found.map((retake) => retake.text).join(' '), 'Ele tapou o nariz. Ele tapou o nariz e fechou');
      expect(found.first.again, startsWith('Ele tapou o nariz e fechou a boca.'));
      expect(found.every((retake) => retake.removed), isTrue);
    });

    test('quem recomeça sem parar também sai', () {
      expect(removed('O cachorro subiu na O cachorro subiu na cama e dormiu.'), ['O cachorro subiu na']);
      expect(removed('Ela abriu a porta, ela abriu a porta do quarto e gritou.'), ['Ela abriu a porta,']);
    });

    test('quem troca uma palavra ou outra também sai', () {
      expect(removed('Ele achava que a chuva estava caindo nele. | Ele achava que as chuvas caíam nele.'), hasLength(1));
      expect(removed('Ele enfiou a mão numa caixa funda e | Ele colocou a mão dentro de uma caixa funda e puxou.'),
        hasLength(1));
      expect(removed('Então o ladrão pegou o carro e fugiu | O ladrão pegou o carro, fugiu de noite e sumiu.'), hasLength(1));
    });

    test('quem recomeça com uma palavrinha a mais na frente também sai', () {
      expect(removed('Hoje ele finalmente... | E hoje ele finalmente abriu a loja nova.'), ['Hoje ele finalmente...']);
      expect(removed('Hoje ele finalmente | E hoje ele finalmente abriu a loja nova.'), ['Hoje ele finalmente']);
      expect(removed('Ele tinha razão. | E ele tinha razão mesmo.'), isEmpty);
      expect(removed('Ele gostava dela, | e ele gostava do mar.'), isEmpty);
    });

    test('quem volta duas frases atrás perde as duas', () {
      expect(removed('O navio saiu do porto. O capitão olhou | O navio saiu do porto. O capitão olhou para trás.')
        .join(' '), 'O navio saiu do porto. O capitão olhou');
    });

    test('o som ajuda quando a frase voltou bem diferente', () {
      const text = 'Foram mais ou menos nove... | Foram nove meses no mar sem ver ninguém.';
      expect(removed(text, pause: 2000), isEmpty);
      expect(removed(text, pause: 2000, hints: [(0, 5)]), ['Foram mais ou menos nove...']);
    });

    test('o mesmo som sai mesmo quando o texto veio torto', () {
      const text = 'Ele vai por uma confusão. | Ele está muito reforçado e abriu a porta.';
      expect(removed(text, hints: [(0, 5)]), isEmpty);
      expect(removed(text, hints: [(0, 5)], cost: 0.3), ['Ele vai por uma confusão.']);
    });

    test('uma palavra só: sai quando foi um tropeço', () {
      expect(removed('Ele... | Ele foi embora.'), ['Ele...']);
      expect(removed('Doze | Doze dias sem comer.'), ['Doze']);
    });

    test('repetir de propósito não sai', () {
      expect(removed('A dor foi muito, muito forte.'), isEmpty);
      expect(removed('A dor foi muito, | muito forte.', pause: 200), isEmpty);
      expect(removed('Nunca mais. | Nunca mais!', pause: 250), isEmpty);
      expect(removed('Aquilo custa mais que uma casa. | Mais que uma casa!'), isEmpty);
    });

    test('frases que só começam iguais não saem', () {
      expect(removed('O homem entrou na sala. | O homem saiu correndo pela porta.'), isEmpty);
      expect(removed('Quando chove eu fico em casa. | Quando chove o rio sobe muito.'), isEmpty);
      expect(removed('Ele não tinha água. | Ele não tinha roupa. | Ele não tinha nada.', ), isEmpty);
      expect(removed('Ele perdeu a mãe. | Ele perdeu o pai. | Ele correu para a rua.', hints: [(0, 4), (4, 8)]), isEmpty);
    });

    test('o assunto que continua na frase seguinte não sai', () {
      expect(removed('Era a geladeira. | A geladeira estava aberta.', hints: [(0, 3)]), isEmpty);
      expect(removed('Alguém entrou no quarto | Nenhum deles entrou no quarto.', hints: [(0, 4)]), hasLength(1));
    });

    test('uma lista não sai, mesmo com o som parecido', () {
      expect(removed('Ela olhou a primeira gaveta, e nada. | Ela olhou a segunda gaveta, e nada. | '
        'Ela olhou a terceira gaveta, e achou.', hints: [(0, 7), (7, 14)]), isEmpty);
      expect(removed('Quem vive no alto ia descer para o vale. | Quem vive no vale ia trancar a porta.',
        hints: [(0, 9)]), isEmpty);
    });

    test('sem nada para comparar, não acha nada', () {
      expect(findRetakes(const [], const []), isEmpty);
      expect(removed('Oi.'), isEmpty);
      expect(removed('... | ...'), isEmpty);
    });
  });

  group('pelo som', () {
    List<Restart> find(List<(String, double)> takes) {
      final samples = <double>[];
      final speech = <TimeRange>[];
      for (final (i, (letters, speed)) in takes.indexed) {
        final offset = ms(samples.length ~/ 16);
        speech.addAll([for (final r in speechOf(letters, speed: speed)) TimeRange(r.start + offset, r.end + offset)]);
        samples.addAll(voice(letters, seed: i + 1, speed: speed));
      }
      return findRestarts(Float32List.fromList(samples), speech);
    }

    test('acha três tentativas seguidas, uma em cada vez', () {
      final found = find([
        ('qwertyuiop      ', 1), ('asdfghjk     ', 1), ('asdfghjklzx       ', 1.1), ('asdfghjklzxcvbnm      ', 0.95),
        ('mnbvcxz', 1),
      ]);
      expect(found, hasLength(2));
      expect(found[0].first.start, ms(1600));
      expect(found[1].first.start, found[0].start);
      expect(found[0].start - found[0].first.end, greaterThan(ms(400)));
    });

    test('acha quem volta para o meio da frase', () {
      final found = find([('qwertyuiopasdfghj      ', 1), ('asdfghjklzxcvb', 1)]);
      expect(found, hasLength(1));
      expect((found.single.first.start - ms(1000)).abs(), lessThan(ms(100)));
    });

    test('não acha nada onde nada se repete', () {
      expect(find([('qwertyuiop      ', 1), ('asdfghjkl      ', 1), ('zxcvbnm', 1)]), isEmpty);
      expect(findRestarts(Float32List(0), const []), isEmpty);
      expect(findRestarts(Float32List(100), [range(0, 6)]), isEmpty);
    });
  });

  // Uma fala, a tentativa, a frase certa e o resto.
  final speech = [range(1000, 2000), range(3000, 4000), range(5000, 7000), range(8000, 9000)];
  Recognition recognition({String first = 'Ele tapou o nariz.', bool sure = true}) => Recognition(
    modelPath: '', measuredWords: true,
    cues: [
      heard(1000, 2000, 'Um espirro.'), heard(4900, 7000, 'Ele tapou o nariz e a boca.'), heard(8000, 9000, 'E fim.'),
    ],
    retakes: [
      Retake(range: range(3000, 5000), cues: [SubtitleCueData.fromWords(heard(3000, 4000, first).words)],
        again: 'Ele tapou o nariz e a boca.', sure: sure, removed: true),
    ],
  );
  Narration narration([Recognition? result]) => Narration(speech: speech, pace: CutPace.normal,
    timeline: EditTimeline.fromSpeech(sourceDuration: ms(10000), speechRanges: speech),
  ).withRecognition(result ?? recognition());
  String text(Narration narration) => narration.cues.map((cue) => cue.text).join(' ');

  test('a tentativa sai do som e do texto, e a fala em volta fica inteira', () {
    final result = narration();
    expect(result.retakes!.single.text, 'Ele tapou o nariz.');
    expect(result.timeline.keepRanges, [range(950, 2080), range(4950, 7080), range(7950, 9080)]);
    expect(text(result), 'Um espirro. Ele tapou o nariz e a boca. E fim.');
    expect(removedPauses(result.timeline, result.retakes!), [range(0, 950), range(7080, 7950), range(9080, 10000)]);
    // A frase que ficou começa na hora em que ela é falada, não na da tentativa.
    expect(result.cues[1].start, greaterThanOrEqualTo(ms(5000)));
  });

  test('manter traz de volta o som e a legenda, e tirar de novo dá no mesmo', () {
    final cut = narration();
    final kept = cut.withRetake(0, removed: false);
    expect(kept.timeline.keepRanges, [range(950, 2080), range(2950, 4080), range(4950, 7080), range(7950, 9080)]);
    expect(text(kept), 'Um espirro. Ele tapou o nariz. Ele tapou o nariz e a boca. E fim.');
    expect(jsonEncode(kept.withRetake(0, removed: true).toJson()),
      jsonEncode(cut.toJson()).replaceFirst('"chosen":false', '"chosen":true'));
  });

  test('a escolha continua ao mudar o ritmo, salvar, abrir e transcrever de novo', () {
    final cut = narration().withPace(CutPace.rapido);
    expect(cut.timeline.keepRanges, [range(970, 2040), range(4970, 7040), range(7970, 9040)]);
    final kept = narration().withRetake(0, removed: false);
    expect(kept.withPace(CutPace.rapido).timeline.keepRanges, hasLength(4));
    final opened = Narration.fromJson(jsonDecode(jsonEncode(kept.toJson())) as Map<String, dynamic>);
    expect(opened.toJson(), kept.toJson());
    final again = opened.withRecognition(recognition());
    expect(again.retakes!.single.removed, isFalse);
    expect(text(again), text(kept));
    expect(again.timeline.keepRanges, kept.timeline.keepRanges);
  });

  test('uma pausa mantida continua quando a repetição sai e volta', () {
    var result = narration();
    result = result.copyWith(timeline: result.timeline.keeping(range(7080, 7950)));
    result = result.withRetake(0, removed: false).withRetake(0, removed: true);
    expect(result.timeline.keepRanges, [range(950, 2080), range(4950, 9080)]);
  });

  test('na dúvida também corta, e volta com um toque', () {
    final doubt = recognition(first: 'Ele logo tapou a cara, o nariz', sure: false);
    final result = narration(doubt);
    expect(result.retakes!.single.sure, isFalse);
    expect(result.timeline.keepRanges, hasLength(3));
    final kept = result.withRetake(0, removed: false);
    expect(kept.timeline.keepRanges, hasLength(4));
    expect(kept.withRecognition(doubt).timeline.keepRanges, hasLength(4));
  });

  test('uma dúvida que a versão 0.8.0 só mostrou sai ao transcrever de novo', () {
    final doubt = recognition(first: 'Ele logo tapou a cara, o nariz', sure: false);
    final json = {...narration(doubt).withRetake(0, removed: false).toJson()};
    json['retakes'] = [
      for (final item in json['retakes']! as List) {...item as Map<String, Object>}..remove('chosen'),
    ];
    final old = Narration.fromJson(jsonDecode(jsonEncode(json)) as Map<String, dynamic>);
    expect(old.retakes!.single.removed, isFalse);
    expect(old.timeline.keepRanges, hasLength(4));
    expect(old.withRecognition(doubt).timeline.keepRanges, hasLength(3));
  });

  test('um corte no meio de uma fala não come o que vem antes', () {
    final joined = [range(1000, 4000), range(5000, 7000)];
    final timeline = EditTimeline.fromSpeech(sourceDuration: ms(8000), speechRanges: joined)
      .withoutRetake(range(3000, 5000), joined, CutPace.normal);
    expect(timeline.keepRanges, [range(950, 3000), range(4950, 7080)]);
  });

  test('projetos de vídeo guardam as repetições, e os antigos abrem sem elas', () {
    final retakes = recognition().retakes;
    final state = {
      'srt': '1\n00:00:01,000 --> 00:00:02,000\nUm espirro.\n\n', 'srtPath': '', 'audioPath': '', 'modelPath': '',
      'timeline': EditTimeline.fromSpeech(sourceDuration: ms(10000), speechRanges: speech).toJson(),
      'speech': [for (final item in speech) item.toJson()], 'pace': 'normal', 'refined': true,
    };
    final old = AutomaticTranscription.fromState(jsonDecode(jsonEncode(state)) as Map<String, dynamic>);
    expect(old.retakes, isNull);
    expect(old.timeline.keepRanges, hasLength(4));
    state['retakes'] = [for (final retake in retakes) retake.toJson()];
    final opened = AutomaticTranscription.fromState(jsonDecode(jsonEncode(state)) as Map<String, dynamic>);
    expect(opened.retakes!.single.toJson(), retakes.single.toJson());
  });
}
