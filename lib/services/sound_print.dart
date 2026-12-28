import 'dart:math';
import 'dart:typed_data';

/// O "desenho" do som a cada 10 ms: o bastante para dizer se dois trechos da
/// mesma pessoa são a mesma fala, sem saber o que foi dito.
///
/// São os coeficientes que os reconhecedores de voz clássicos usam (MFCC), mais o
/// quanto eles estão mudando, medidos em relação ao resto da gravação.
class SoundPrint {
  SoundPrint._(this._features, this.length);

  /// [samples] é PCM mono de 16 kHz. [voiced] diz em que quadros há fala: só eles
  /// contam para a média.
  factory SoundPrint(Float32List samples, bool Function(int frame) voiced) {
    final length = max(0, (samples.length - _window) ~/ _hop + 1);
    final cepstrum = Float32List(length * _coefficients);
    final re = Float64List(_size), im = Float64List(_size);
    final bands = Float64List(_bands);
    for (var t = 0; t < length; t++) {
      for (var i = 0; i < _size; i++) {
        re[i] = i < _window ? samples[t * _hop + i] * _hamming[i] : 0;
        im[i] = 0;
      }
      _fft(re, im);
      for (var b = 0; b < _bands; b++) {
        var sum = 1e-8;
        final (from, weights) = _filters[b];
        for (var k = 0; k < weights.length; k++) {
          final at = from + k;
          sum += (re[at] * re[at] + im[at] * im[at]) * weights[k];
        }
        bands[b] = log(sum);
      }
      for (var c = 0; c < _coefficients; c++) {
        var sum = 0.0;
        for (var b = 0; b < _bands; b++) {
          sum += bands[b] * _cosines[c * _bands + b];
        }
        cepstrum[t * _coefficients + c] = sum;
      }
    }
    final features = Float32List(length * _width);
    for (var t = 0; t < length; t++) {
      double at(int frame, int c) => cepstrum[frame.clamp(0, length - 1) * _coefficients + c];
      for (var c = 0; c < _coefficients; c++) {
        features[t * _width + c] = at(t, c);
        features[t * _width + _coefficients + c] = at(t + 2, c) - at(t - 2, c) + (at(t + 1, c) - at(t - 1, c)) / 2;
      }
    }
    for (var c = 0; c < _width; c++) {
      var count = 0, sum = 0.0, squares = 0.0;
      for (var t = 0; t < length; t++) {
        if (!voiced(t)) continue;
        final value = features[t * _width + c];
        count++;
        sum += value;
        squares += value * value;
      }
      if (count == 0) continue;
      final mean = sum / count;
      final scale = (c < _coefficients ? 1 : 0.7) / sqrt(max(1e-9, squares / count - mean * mean));
      for (var t = 0; t < length; t++) {
        features[t * _width + c] = (features[t * _width + c] - mean) * scale;
      }
    }
    return SoundPrint._(features, length);
  }

  static const _hop = 160;
  static const _window = 400;
  static const _size = 512;
  static const _bands = 24;
  static const _coefficients = 12;
  static const _width = _coefficients * 2;

  final Float32List _features;

  /// Quantos quadros de 10 ms.
  final int length;

  /// O pedaço de [place] mais parecido com [query], e o quanto difere: perto de
  /// 0,65 é a mesma fala, perto de 1 são falas diferentes. Cada fala pode ser até
  /// umas duas vezes mais rápida que a outra. Os dois são listas de quadros.
  ({double cost, int from, int to}) find(List<int> query, List<int> place, {bool anchored = false}) {
    const slip = 0.15;
    final n = query.length, m = place.length;
    var previous = Float64List(m + 1), current = Float64List(m + 1);
    var origin = Int32List(m + 1), nextOrigin = Int32List(m + 1);
    for (var j = 0; j <= m; j++) {
      previous[j] = anchored && j > 0 ? double.infinity : 0;
      origin[j] = j;
    }
    for (var i = 1; i <= n; i++) {
      current[0] = double.infinity;
      for (var j = 1; j <= m; j++) {
        var best = previous[j - 1], from = origin[j - 1];
        if (previous[j] + slip < best) {
          best = previous[j] + slip;
          from = origin[j];
        }
        if (current[j - 1] + slip < best) {
          best = current[j - 1] + slip;
          from = nextOrigin[j - 1];
        }
        current[j] = best + _distance(query[i - 1], place[j - 1]);
        nextOrigin[j] = from;
      }
      (previous, current) = (current, previous);
      (origin, nextOrigin) = (nextOrigin, origin);
    }
    var best = (cost: double.infinity, from: 0, to: 0);
    for (var j = 1; j <= m; j++) {
      final used = j - origin[j];
      if (used < n * 0.55 || used > n * 1.8) continue;
      final cost = previous[j] / n;
      if (cost < best.cost) best = (cost: cost, from: place[origin[j]], to: place[j - 1]);
    }
    return best;
  }

  double _distance(int a, int b) {
    var sum = 0.0;
    final p = a * _width, q = b * _width;
    for (var c = 0; c < _width; c++) {
      final d = _features[p + c] - _features[q + c];
      sum += d * d;
    }
    return sqrt(sum / _width);
  }

  static final _hamming = Float64List.fromList([
    for (var i = 0; i < _window; i++) 0.54 - 0.46 * cos(2 * pi * i / (_window - 1)),
  ]);

  static final _cosines = Float64List.fromList([
    for (var c = 1; c <= _coefficients; c++)
      for (var b = 0; b < _bands; b++) cos(pi / _bands * (b + 0.5) * c),
  ]);

  static final List<(int, Float64List)> _filters = () {
    double mel(double hertz) => 2595 * log(1 + hertz / 700) / ln10;
    double hertz(double mel) => 700 * (pow(10, mel / 2595) - 1);
    final low = mel(100), high = mel(7000);
    final edges = [
      for (var i = 0; i < _bands + 2; i++) (hertz(low + (high - low) * i / (_bands + 1)) * (_size + 1) / 16000).floor(),
    ];
    return [
      for (var b = 0; b < _bands; b++)
        (edges[b], Float64List.fromList([
          for (var k = edges[b]; k < edges[b + 2]; k++)
            k < edges[b + 1]
                ? (k - edges[b]) / max(1, edges[b + 1] - edges[b])
                : (edges[b + 2] - k) / max(1, edges[b + 2] - edges[b + 1]),
        ])),
    ];
  }();

  static void _fft(Float64List re, Float64List im) {
    final n = re.length;
    for (var i = 1, j = 0; i < n; i++) {
      var bit = n >> 1;
      for (; j & bit != 0; bit >>= 1) {
        j ^= bit;
      }
      j ^= bit;
      if (i < j) {
        final t = re[i];
        re[i] = re[j];
        re[j] = t;
      }
    }
    for (var span = 2; span <= n; span <<= 1) {
      final half = span >> 1, step = n ~/ span;
      for (var k = 0; k < half; k++) {
        final wr = _twiddleRe[k * step], wi = _twiddleIm[k * step];
        for (var i = k; i < n; i += span) {
          final j = i + half;
          final xr = re[j] * wr - im[j] * wi, xi = re[j] * wi + im[j] * wr;
          re[j] = re[i] - xr;
          im[j] = im[i] - xi;
          re[i] += xr;
          im[i] += xi;
        }
      }
    }
  }

  static final _twiddleRe = Float64List.fromList([for (var i = 0; i < _size / 2; i++) cos(-2 * pi * i / _size)]);
  static final _twiddleIm = Float64List.fromList([for (var i = 0; i < _size / 2; i++) sin(-2 * pi * i / _size)]);
}
