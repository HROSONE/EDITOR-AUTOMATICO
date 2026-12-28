import 'dart:math';
import 'dart:typed_data';

import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/speech_refiner.dart';
import 'package:flutter_test/flutter_test.dart';

Duration ms(int value) => Duration(milliseconds: value);

/// Som feito de pedaços (início e fim em ms), com ruído de fundo baixo.
class Sound {
  Sound(int length) : samples = Float32List(length * 16) {
    for (var i = 0; i < samples.length; i++) {
      samples[i] = (_random.nextDouble() * 2 - 1) * 0.006;
    }
  }
  final Float32List samples;
  final _random = Random(7);

  void _add(int from, int to, double level, double Function(int i) wave) {
    for (var i = from * 16; i < to * 16; i++) {
      final edge = min(1.0, min(i - from * 16, to * 16 - i) / 160);
      samples[i] += wave(i) * level * edge;
    }
  }

  void voice(int from, int to, [double level = 0.35]) => _add(from, to, level, (i) =>
      (sin(2 * pi * 140 * i / 16000) + sin(2 * pi * 280 * i / 16000) + sin(2 * pi * 700 * i / 16000)) / 2);

  /// Chiado: respiração quando baixo, "s" e "f" quando mais alto.
  void hiss(int from, int to, double level) => _add(from, to, level, (_) => _random.nextDouble() * 2 - 1);
}

void main() {
  test('closes a short pause and a breath the detector left inside the speech', () {
    final sound = Sound(5000)..voice(500, 1500)..hiss(1700, 2000, 0.03)..voice(2200, 3000)..voice(3180, 4000);
    final ranges = refineSpeech(sound.samples, [TimeRange(ms(400), ms(4100))]);
    final timeline = EditTimeline.fromSpeech(sourceDuration: ms(5000), speechRanges: ranges);
    // A respiração do meio saiu.
    expect(timeline.keepRanges.any((r) => r.start < ms(1850) && r.end > ms(1850)), isFalse);
    for (final (from, to) in [(500, 1500), (2200, 3000), (3180, 4000)]) {
      expect(timeline.keepRanges.any((r) => r.start <= ms(from + 10) && r.end >= ms(to - 10)), isTrue,
        reason: '$from-$to em ${timeline.keepRanges}');
    }
    expect(timeline.outputDuration, lessThan(ms(3100)));
  });

  test('keeps the hiss of an "s" next to the voice and the gap of a "p" inside a word', () {
    final sound = Sound(3000)..hiss(500, 620, 0.1)..voice(620, 900)..voice(970, 1400)..hiss(1400, 1540, 0.08);
    final timeline = EditTimeline.fromSpeech(sourceDuration: ms(3000),
      speechRanges: refineSpeech(sound.samples, [TimeRange(ms(560), ms(1450))]));
    expect(timeline.keepRanges, hasLength(1));
    expect(timeline.keepRanges.single.start, lessThanOrEqualTo(ms(510)));
    expect(timeline.keepRanges.single.end, greaterThanOrEqualTo(ms(1530)));
  });

  test('leaves the detector alone when the noise is as loud as the voice', () {
    final sound = Sound(3000)..hiss(0, 3000, 0.3)..voice(500, 1500, 0.2);
    final speech = [TimeRange(ms(500), ms(1500))];
    expect(refineSpeech(sound.samples, speech), speech);
  });
}
