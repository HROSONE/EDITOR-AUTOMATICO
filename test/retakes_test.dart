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

void main() {
  RetakeVerdict judge(String first, String again, [int pause = 900]) =>
      judgeRetake(splitWords(first), splitWords(again), pause: ms(pause));

  group('pelo texto', () {
    test('uma tentativa que foi dita de novo inteira sai', () {
      expect(judge('Ele tapou o nariz.', 'Ele tapou o nariz e fechou a boca.'), RetakeVerdict.sure);
      expect(judge('Ele tapou o nariz e fechou', 'Ele tapou o nariz e fechou a boca bem na hora.'), RetakeVerdict.sure);
      // O Whisper erra uma letra, e a última palavra pode ter sido cortada.
      expect(judge('Quando os alunos perguntaram eles,', 'Quando os alunos perguntaram, ele explicou.'), RetakeVerdict.sure);
      expect(judge('Foram sete dias no bar', 'Foram 7 dias no barco remando contra o vento.'), RetakeVerdict.sure);
      expect(judge('Ele ta', 'Ele tapou o nariz.', 300), RetakeVerdict.sure);
      // A frase toda outra vez, depois de respirar.
      expect(judge('O ar desceu até chegar no peito.', 'O ar desceu até chegar no peito.', 1200), RetakeVerdict.sure);
    });

    test('repetir de propósito não sai', () {
      expect(judge('Muito,', 'muito forte.', 100), RetakeVerdict.no);
      expect(judge('Muito, muito', 'muito forte.', 200), RetakeVerdict.no);
      expect(judge('Nunca mais.', 'Nunca mais!', 300), RetakeVerdict.doubt);
      expect(judge('Eu não acredito nisso.', 'Eu não acredito nisso!', 400), RetakeVerdict.doubt);
    });

    test('frases que só começam iguais não saem', () {
      expect(judge('O homem entrou na sala.', 'O homem saiu correndo pela porta.'), RetakeVerdict.no);
      expect(judge('Quando chove eu fico em casa.', 'Quando chove o rio sobe muito.'), RetakeVerdict.no);
      expect(judge('Ele sentiu um estalo.', 'O pescoço dele inchou.'), RetakeVerdict.no);
      expect(judge('', 'Ele tapou o nariz.'), RetakeVerdict.no);
      expect(judge('Ele tapou o nariz.', ''), RetakeVerdict.no);
    });

    test('quando a frase voltou diferente, só avisa', () {
      expect(judge('Foram mais ou menos 7.', 'Foram sete dias no barco.'), RetakeVerdict.doubt);
      expect(judge('Quando chove eu fico.', 'Quando chove eu saio.'), RetakeVerdict.doubt);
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
      expect(found[0].again.end, lessThanOrEqualTo(found[1].start));
      expect(found[0].pause, greaterThan(ms(400)));
    });

    test('acha quem volta para o meio da frase', () {
      final found = find([('qwertyuiopasdfghj      ', 1), ('asdfghjklzxcvb', 1)]);
      expect(found, hasLength(1));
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
  final restart = Restart(first: speech[1], start: ms(5000), again: speech[2]);
  Recognition recognition({String first = 'Ele tapou o nariz.'}) => Recognition(
    modelPath: '', measuredWords: true,
    cues: [
      heard(1000, 2000, 'Um espirro.'), heard(4900, 7000, 'Ele tapou o nariz e a boca.'), heard(8000, 9000, 'E fim.'),
    ],
    retakes: retakesFrom([restart], {
      restart.first: [heard(3000, 4000, first)], restart.again: [heard(5000, 7000, 'Ele tapou o nariz e a boca.')],
    }),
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
    final doubt = recognition(first: 'Ele logo tapou a cara, o nariz');
    final result = narration(doubt);
    expect(result.retakes!.single.sure, isFalse);
    expect(result.timeline.keepRanges, hasLength(3));
    final kept = result.withRetake(0, removed: false);
    expect(kept.timeline.keepRanges, hasLength(4));
    expect(kept.withRecognition(doubt).timeline.keepRanges, hasLength(4));
  });

  test('uma dúvida que a versão 0.8.0 só mostrou sai ao transcrever de novo', () {
    final doubt = recognition(first: 'Ele logo tapou a cara, o nariz');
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
