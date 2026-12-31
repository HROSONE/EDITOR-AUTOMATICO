import 'dart:math';
import 'dart:typed_data';

/// Dá vida à fala: aumenta a subida e a descida da voz repetindo ou pulando
/// ciclos das cordas vocais (PSOLA), sem mudar o tempo nem o timbre.
/// Vem de `vive()`, no `locutor.js` do Script Lab.
Float32List liven(Float32List y, int rate, {required double life, required double tone, required double down, required bool question}) {
  final (heights, middle, step) = _pitch(y, rate);
  final n = heights.length;
  if (middle == 0) return y;
  final ratio = Float32List(n)..fillRange(0, n, 1);
  var last = 0;
  for (var i = 0; i < n; i++) { if (heights[i] != 0) last = i; }
  // A curva lisa da frase, atravessando os pedaços sem voz.
  final curve = Float32List(n);
  var before = -1;
  for (var i = 0; i < n; i++) {
    if (heights[i] == 0) continue;
    curve[i] = _semitones(heights[i] / middle);
    for (var k = before + 1; k < i; k++) {
      curve[k] = before < 0 ? curve[i] : curve[before] + (curve[i] - curve[before]) * (k - before) / (i - before);
    }
    before = i;
  }
  for (var k = before + 1; k < n; k++) { curve[k] = curve[before]; }
  const reach = 6;
  final smooth = Float32List(n);
  for (var i = 0; i < n; i++) {
    var sum = 0.0, weight = 0.0;
    for (var k = max(0, i - reach); k <= min(n - 1, i + reach); k++) {
      final g = reach + 1 - (k - i).abs();
      sum += curve[k] * g;
      weight += g;
    }
    smooth[i] = sum / weight;
  }
  for (var i = 0; i < n; i++) {
    var goal = smooth[i] * life;
    if (question) {
      final f = (i - last + 60) / 60;
      if (f > 0 && f <= 1) goal += 3 * f * f;
    }
    // Nunca guincha nem afunda.
    goal = goal > 0 ? 9 * _tanh(goal / 9) : 6.5 * _tanh(goal / 6.5);
    var q = pow(2, (goal - smooth[i] + tone).clamp(-5, 7) / 12 + down / 12).toDouble();
    final f = middle * pow(2, smooth[i] / 12) * q;
    // Abaixo de 78 batidas por segundo a voz vira ronco.
    if (f < 78) q *= (78 - 14 * _tanh((78 - f) / 14)) / f;
    ratio[i] = q;
  }
  // Uma marca no pico de cada ciclo; onde não há voz, passos fixos.
  final size = y.length;
  int at(double t) => min(n - 1, t ~/ step);
  var top = 0.0, bottom = 0.0;
  for (final v in y) {
    if (v > top) top = v;
    if (v < bottom) bottom = v;
  }
  final sign = top > -bottom ? 1 : -1;
  double peak(double from, double to) {
    var best = from, value = -1.0;
    for (var k = max(0, from.truncate()); k < min<double>(size.toDouble(), to); k++) {
      if (y[k] * sign > value) { value = y[k] * sign.toDouble(); best = k.toDouble(); }
    }
    return best;
  }
  final marks = <double>[], periods = <double>[], voiced = <bool>[];
  var t = 0.0, inside = false;
  while (t < size) {
    final f = heights[at(t)];
    if (f != 0) {
      final period = rate / f;
      t = inside ? peak(t - period * .2, t + period * .2) : peak(t, t + period);
      if (marks.isNotEmpty && t <= marks.last) t = marks.last + (period * .8).round();
      marks.add(t);
      periods.add(period);
      voiced.add(true);
      t += period;
      inside = true;
    } else {
      t = t.roundToDouble();
      marks.add(t);
      periods.add(rate * .005);
      voiced.add(false);
      t += rate * .005;
      inside = false;
    }
  }
  final out = Float32List(size), weights = Float32List(size);
  var u = marks.isEmpty ? 0.0 : marks.first;
  var k = 0;
  while (u < size) {
    while (k < marks.length - 1 && (marks[k + 1] - u).abs() <= (marks[k] - u).abs()) { k++; }
    final m = marks[k].round(), period = periods[k].round(), c = u.round();
    for (var i = max(-period, max(-c, -m)); i <= period && c + i < size && m + i < size; i++) {
      final g = .5 + .5 * cos(pi * i / period);
      out[c + i] += y[m + i] * g;
      weights[c + i] += g;
    }
    u += voiced[k] ? periods[k] / ratio[at(min(size - 1, u))] : periods[k];
  }
  for (var i = 0; i < size; i++) { if (weights[i] > .3) out[i] /= max(.6, weights[i]); }
  return out;
}

double _semitones(double ratio) => 12 * log(ratio) / ln2;
double _tanh(double x) {
  final e = exp(2 * x);
  return e.isInfinite ? 1 : (e - 1) / (e + 1);
}

/// A altura da voz a cada 5 milésimos, com 0 onde as cordas não batem; a altura do meio; e o passo.
(Float32List, double, int) _pitch(Float32List y, int rate) {
  final step = (rate / 200).round(), window = (rate * .028).round(), shortest = rate ~/ 330, longest = rate ~/ 62;
  final n = max(0, (y.length - window - longest) ~/ step);
  final raw = Float32List(n), match = Float32List(longest + 1);
  for (var i = 0; i < n; i++) {
    final o = i * step;
    var energy = 0.0, best = 0.0;
    var where = 0;
    for (var k = 0; k < window; k += 2) { energy += y[o + k] * y[o + k]; }
    if (energy / window < 5e-5) continue;
    for (var d = shortest; d <= longest; d++) {
      var c = 0.0, f = 0.0;
      for (var k = 0; k < window; k += 2) {
        final v = y[o + k + d];
        c += y[o + k] * v;
        f += v * v;
      }
      match[d] = c / sqrt(energy * f + 1e-12);
      if (match[d] > best) { best = match[d]; where = d; }
    }
    if (best < .62) continue;
    for (var d = shortest + 1; d < where; d++) {
      if (match[d] > best * .9 && match[d] >= match[d - 1] && match[d] >= match[d + 1]) { where = d; break; }
    }
    raw[i] = rate / where;
  }
  final sorted = raw.where((v) => v != 0).toList()..sort();
  final middle = sorted.isEmpty ? 0.0 : sorted[sorted.length ~/ 2];
  for (var i = 0; i < n; i++) {
    if (raw[i] == 0) continue;
    final s = _semitones(raw[i] / middle);
    if (s > 9) { raw[i] /= 2; } else if (s < -9) { raw[i] = 0; }
  }
  final calm = Float32List.fromList(raw);
  for (var i = 2; i < n - 2; i++) {
    if (raw[i] == 0) continue;
    final near = [for (var k = i - 2; k <= i + 2; k++) if (raw[k] != 0) raw[k]]..sort();
    calm[i] = near[near.length ~/ 2];
  }
  return (calm, middle, step);
}

/// Toca mais depressa uma fala feita mais devagar: a voz fica mais fina ([pitch] acima de 1) ou mais grossa.
Float32List resize(Float32List y, double pitch) {
  final n = y.length ~/ pitch, out = Float32List(n);
  for (var i = 0; i < n; i++) {
    final q = i * pitch, k = q.floor(), f = q - k;
    out[i] = y[k] * (1 - f) + (k + 1 < y.length ? y[k + 1] : 0) * f;
  }
  return out;
}

/// Junta as frases, com a pausa de cada uma, num som de 16 bits.
Int16List joinSpeech(List<(Float32List, double)> pieces, int rate) {
  var size = rate ~/ 5, peak = 0.0;
  for (final (sound, pause) in pieces) {
    size += sound.length + (pause * rate).round();
    for (final v in sound) { if (v.abs() > peak) peak = v.abs(); }
  }
  final gain = peak == 0 ? 0.0 : .85 / peak * 32767, out = Int16List(size);
  var at = 0;
  for (final (sound, pause) in pieces) {
    for (var i = 0; i < sound.length; i++) { out[at + i] = (sound[i] * gain).round(); }
    at += sound.length + (pause * rate).round();
  }
  return out;
}
