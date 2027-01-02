import 'dart:math';
import 'dart:typed_data';

import 'package:editor_automatico/narrator/speech_sound.dart';
import 'package:editor_automatico/narrator/speech_style.dart';
import 'package:editor_automatico/narrator/speech_text.dart';
import 'package:flutter_test/flutter_test.dart';

List<(String, String)> _pieces(String text) => [for (final p in speechPieces(text, speechStyles['normal']!)) (p.style.name, p.text)];

void main() {
  test('lê números, dinheiro, medidas e horas por extenso', () {
    for (final (written, spoken) in [
      (r'Custa R$ 1.500,50 hoje', 'Custa 1500 reais e 50 centavos hoje'),
      (r'R$ 2 milhões', '2 milhões de reais'),
      (r'R$ 1,00', '1 real'),
      ('mede 3,5 km (ou mais) de altura', 'mede 3 vírgula 5 quilômetros, ou mais, de altura'),
      ('às 22h15 e 7h', 'às 22 e 15 e 7 horas'),
      ('25 °C', '25 graus'),
      ('O Dr. João — médico — disse “oi”', 'O doutor João, médico, disse oi'),
      ('em 1.945 e 2024', 'em 1945 e 2024'),
      ('- um\n- dois', 'um\ndois'),
    ]) { expect(readable(written), spoken); }
  });

  test('separa frases, junta as curtinhas e muda o jeito de uma linha', () {
    expect(_pieces('Ele nunca mais voltou para casa. Ninguém sabe explicar por quê! Sim. Não.'), [
      ('Normal', 'Ele nunca mais voltou para casa.'), ('Normal', 'Ninguém sabe explicar por quê! Sim. Não.')]);
    expect(_pieces('mistério: Tinha alguém lá dentro da casa.\nNota: isto fica como está.'), [
      ('Mistério', 'Tinha alguém lá dentro da casa.'), ('Normal', 'Nota: isto fica como está.')]);
    expect(_pieces('!!! … 😀\n\n'), isEmpty);
    final long = _pieces('${'palavra ' * 90}.');
    expect(long.length, greaterThan(2));
    expect(long.every((p) => p.$2.length <= 222), isTrue);
  });

  test('devolve o acento que falta sem mexer no que já está certo', () {
    const list = AccentList({'insonia': 'insônia'}, {'pratica': 'prática'});
    expect(list.fix('A insonia de quem pratica', bare: true), 'A insônia de quem prática');
    expect(list.fix('A insonia de quem já pratica', bare: false), 'A insônia de quem já pratica');
    expect(withoutAccents('ele nao dorme'), isTrue);
    expect(withoutAccents('na\u0303o'), isFalse);
  });

  test('acerta os sons do jeito que a voz aprendeu', () {
    expect(tuneSounds('xˈiʊ'), 'xˈiʲʊ');
    expect(tuneSounds('a kˈaʊzɐ da ˈaʊtɐ.'), 'a kˈaːʊzɐ da ˈaːʊtɐ.');
    expect(tuneSounds('poɾˈeɪŋ, kõw ˈaɾ'), 'poɾˈeɪm, ko\u0303ŋ ˈaɾ');
    expect(speechSounds('No site, sim!', (clause) => '<$clause>'), '<No sa\u0301iti>, <sim>!');
    expect(soundIds('ab?', {'a': [5], 'b': [7]}), [1, 0, 5, 0, 7, 0, 2]);
  });

  test('a voz grave desce a nota sem mudar o tempo', () {
    const rate = 22050;
    final sound = Float32List(rate * 2);
    var phase = 0.0;
    for (var i = 0; i < sound.length; i++) {
      phase += 2 * pi * (150 + 20 * sin(2 * pi * i / rate)) / rate;
      for (var h = 1; h < 12; h++) { sound[i] += .1 * exp(-h * .25) * sin(h * phase); }
    }
    double beats(Float32List y) {
      // A volta que mais se parece com ela mesma, no meio do som.
      final start = y.length ~/ 2;
      var best = 0.0, where = 1;
      for (var d = rate ~/ 330; d < rate ~/ 62; d++) {
        var c = 0.0, e = 1e-9;
        for (var k = 0; k < 900; k++) { c += y[start + k] * y[start + k + d]; e += y[start + k + d] * y[start + k + d]; }
        if (c / sqrt(e) > best * 1.02) { best = c / sqrt(e); where = d; }
      }
      return rate / where;
    }
    final low = liven(sound, rate, life: 1, tone: 0, down: -6, question: false);
    expect(low.length, sound.length);
    expect(beats(low) / beats(sound), closeTo(pow(2, -6 / 12), .06));
    expect(resize(low, 1.1).length, closeTo(low.length / 1.1, 1));
    final joined = joinSpeech([(low, .5), (sound, 0)], rate);
    expect(joined.length, low.length + sound.length + (rate * .7).round());
    expect(joined.map((v) => v.abs()).reduce(max), closeTo(.85 * 32767, 2));
  });
}
