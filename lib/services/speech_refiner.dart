import 'dart:math';
import 'dart:typed_data';

import 'edit_timeline.dart';

/// Acha as bordas exatas de cada fala pelo volume do som.
///
/// O detector de voz diz com segurança onde há alguém falando, mas é grosseiro:
/// deixa respirações e pausas curtas dentro de uma fala só. Aqui cada fala dele
/// é repartida nos pedaços em que o volume cai para perto do ruído de fundo.
/// O som é PCM mono de 16 kHz, de -1 a 1.
List<TimeRange> refineSpeech(Float32List samples, List<TimeRange> speech) {
  if (speech.isEmpty || samples.length < _hop * 20) return speech;
  final levels = soundLevels(samples);
  final sorted = [...levels]..sort();
  double percentile(double p) => sorted[(p * (sorted.length - 1)).round()];

  // A voz é medida só onde o detector ouviu alguém, para uma gravação cheia de
  // silêncio não parecer mais baixa do que é.
  final voiced = <double>[
    for (final range in speech)
      for (var i = _frame(range.start); i < min(_frame(range.end), levels.length); i++) levels[i],
  ]..sort();
  if (voiced.length < 20) return speech;
  final voice = voiced[(0.8 * (voiced.length - 1)).round()];
  final noise = percentile(0.05);
  // Voz e ruído quase no mesmo volume: o volume não separa nada, melhor não mexer.
  if (voice - noise < 12) return speech;
  final loud = max(noise + 6.0, voice - 21.0);
  final faint = max(noise + 3.5, voice - 30.0);

  final result = <TimeRange>[];
  for (final range in speech) {
    // O detector costuma perder o comecinho de um "f" ou "s".
    final from = max(0, _frame(range.start) - 10);
    final to = min(levels.length, _frame(range.end) + 10);
    var parts = _active(levels, from, to, loud, faint);
    parts = _dropBreaths(samples, levels, parts, voice);
    // Se nada passou do volume mínimo, a palavra do detector vale: é fala baixa.
    if (parts.isEmpty) {
      result.add(range);
      continue;
    }
    for (final (start, end) in parts) {
      result.add(TimeRange(_hopTime * start, _hopTime * end));
    }
  }
  result.sort((a, b) => a.start.compareTo(b.start));
  final merged = <TimeRange>[];
  for (final range in result) {
    if (merged.isNotEmpty && range.start <= merged.last.end) {
      final previous = merged.removeLast();
      merged.add(TimeRange(previous.start, range.end > previous.end ? range.end : previous.end));
    } else {
      merged.add(range);
    }
  }
  return merged;
}

const _hop = 160;
const _hopTime = Duration(milliseconds: 10);
int _frame(Duration time) => time.inMilliseconds ~/ 10;

/// Volume, em decibéis, de janelas de 20 ms a cada 10 ms.
Float64List soundLevels(Float32List samples) {
  final energy = Float64List(samples.length ~/ _hop);
  for (var i = 0; i < energy.length; i++) {
    var mean = 0.0;
    for (var j = i * _hop; j < (i + 1) * _hop; j++) {
      mean += samples[j];
    }
    mean /= _hop;
    var sum = 0.0;
    for (var j = i * _hop; j < (i + 1) * _hop; j++) {
      sum += (samples[j] - mean) * (samples[j] - mean);
    }
    energy[i] = sum / _hop;
  }
  return Float64List.fromList([
    for (var i = 0; i < energy.length; i++)
      10 * log((energy[i] + energy[max(0, i - 1)]) / 2 + 1e-8) / ln10,
  ]);
}

/// Trechos acima de [loud]. Cada um continua enquanto o som some aos poucos, até
/// 120 ms, porque o "e" e o "o" do fim das palavras saem quase soprados.
List<(int, int)> _active(Float64List levels, int from, int to, double loud, double faint) {
  final parts = <(int, int)>[];
  var i = from;
  while (i < to) {
    if (levels[i] < loud) {
      i++;
      continue;
    }
    var start = i;
    while (start > from && i - start < 4 && levels[start - 1] >= faint) {
      start--;
    }
    while (i < to && levels[i] >= loud) {
      i++;
    }
    var end = i;
    while (end < to && end - i < 12 && levels[end] >= faint) {
      end++;
    }
    if (parts.isNotEmpty && start <= parts.last.$2) {
      parts.last = (parts.last.$1, max(end, parts.last.$2));
    } else {
      parts.add((start, end));
    }
    i = max(i, end);
  }
  return parts;
}

/// Tira respirações e estalos: sons sem vibração da voz, mais baixos que a fala
/// e soltos no meio da pausa. Um "s" ou um "tch" fica, porque vem grudado na
/// palavra.
List<(int, int)> _dropBreaths(Float32List samples, Float64List levels, List<(int, int)> parts, double voice) {
  final kept = <(int, int)>[];
  for (var k = 0; k < parts.length; k++) {
    final (start, end) = parts[k];
    final before = kept.isEmpty ? 1000 : start - kept.last.$2;
    final after = k + 1 < parts.length ? parts[k + 1].$1 - end : 1000;
    var peak = -200.0;
    for (var i = start; i < end; i++) {
      peak = max(peak, levels[i]);
    }
    final length = end - start;
    final loose = before >= 13 && after >= 13;
    final sigh = length >= 18 && before >= 4 && after >= 4 && peak < voice - 14;
    if ((loose && peak < voice - 6 || sigh) && !_hasVoice(samples, start, end)) continue;
    kept.add(parts[k]);
  }
  return kept;
}

/// Procura a vibração das cordas vocais (70 a 400 Hz) em três janelas seguidas.
bool _hasVoice(Float32List samples, int start, int end) {
  const step = 4; // 4 kHz bastam para a voz
  const window = 160; // 40 ms
  var run = 0;
  for (var i = start; i < end; i++) {
    final origin = i * _hop - window * step ~/ 2;
    if (origin < 0 || origin + (window + 58) * step >= samples.length) continue;
    final x = Float64List(window + 58);
    var mean = 0.0;
    for (var j = 0; j < x.length; j++) {
      final at = origin + j * step;
      x[j] = (samples[at] + samples[at + 1] + samples[at + 2] + samples[at + 3]) / 4;
      mean += x[j];
    }
    mean /= x.length;
    var best = 0.0;
    for (var lag = 10; lag <= 57; lag++) {
      var cross = 0.0, a = 1e-12, b = 1e-12;
      for (var j = 0; j < window; j++) {
        final p = x[j] - mean, q = x[j + lag] - mean;
        cross += p * q;
        a += p * p;
        b += q * q;
      }
      best = max(best, cross / sqrt(a * b));
    }
    run = best > 0.55 ? run + 1 : 0;
    if (run >= 3) return true;
  }
  return false;
}
