import 'dart:math';
import 'dart:typed_data';

/// Um quadro pequeno do vídeo: o claro e escuro inteiro, e as duas cores na metade
/// do tamanho, do jeito que o FFmpeg entrega em yuv420p.
class SmallFrame {
  SmallFrame(this.width, this.height, Uint8List bytes)
    : light = Uint8List.sublistView(bytes, 0, width * height),
      blue = Uint8List.sublistView(bytes, width * height, width * height + (width ~/ 2) * (height ~/ 2)),
      red = Uint8List.sublistView(bytes, width * height + (width ~/ 2) * (height ~/ 2), bytesFor(width, height));

  /// Os dois lados são sempre pares.
  static int bytesFor(int width, int height) => width * height + 2 * (width ~/ 2) * (height ~/ 2);

  final int width;
  final int height;
  final Uint8List light;
  final Uint8List blue;
  final Uint8List red;
}

/// Por que o seguimento parou.
enum TrackStop { lost, scene }

/// Segue o que está em volta de um ponto, quadro a quadro. Aprende o jeito do alvo,
/// que é o desenho das bordas e as cores, e procura o lugar mais parecido perto de
/// onde ele estava. Tudo é conta feita no próprio celular.
class PointTracker {
  /// [x] e [y] são em pontos do quadro, e [size] é o tamanho do alvo.
  PointTracker(SmallFrame first, this.x, this.y, double size) : _size = size, _start = size {
    _scene = _look(first);
    _read(first, x, y, _size);
    _paint(1);
    _read(first, x, y, _size);
    _learn(1);
    _known = _portrait();
    _recent = Float64List.fromList(_known);
  }

  double x;
  double y;

  double get size => _size;
  double _size;
  final double _start;
  double _vx = 0, _vy = 0;

  /// O quanto o último quadro parecia o alvo, de 0 a 1.
  double likeness = 1;
  double sharpness = 99;

  /// Há quantos quadros seguidos o alvo não aparece direito.
  int doubtful = 0;

  static const _cells = 32, _cell = 4, _side = _cells * _cell;
  static const _bins = 9, _channels = _bins + 4;

  /// A janela de procura, em tamanhos do alvo.
  static const _around = 2.6;

  // ---- O que se vê numa janela

  final _patch = Float64List((_side + 2) * (_side + 2));
  final _seen = List.generate(_channels, (_) => Float64List(_cells * _cells));
  final _energy = Float64List(_cells * _cells);

  static final _hann = () {
    final line = [for (var i = 0; i < _cells; i++) 0.5 - 0.5 * cos(2 * pi * (i + 0.5) / _cells)];
    return Float64List.fromList([for (final a in line) for (final b in line) a * b]);
  }();

  void _read(SmallFrame frame, double cx, double cy, double size) {
    final step = size * _around / _side;
    final w = frame.width, h = frame.height, light = frame.light;
    const wide = _side + 2;
    final left = cx - step * (_side + 1) / 2, top = cy - step * (_side + 1) / 2;
    // Quando a janela é maior que o quadro pequeno, cada ponto é a média de alguns.
    final many = step > 1.5 ? 2 : 1;
    for (var j = 0; j < wide; j++) {
      for (var i = 0; i < wide; i++) {
        var sum = 0.0;
        for (var b = 0; b < many; b++) {
          final fy = (top + (j + (many == 1 ? 0 : b * 0.5 - 0.25)) * step).clamp(0.0, h - 1.001);
          final y0 = fy.toInt(), ky = fy - y0;
          for (var a = 0; a < many; a++) {
            final fx = (left + (i + (many == 1 ? 0 : a * 0.5 - 0.25)) * step).clamp(0.0, w - 1.001);
            final x0 = fx.toInt(), kx = fx - x0;
            final at = y0 * w + x0;
            final above = light[at] + (light[at + 1] - light[at]) * kx;
            final below = light[at + w] + (light[at + w + 1] - light[at + w]) * kx;
            sum += above + (below - above) * ky;
          }
        }
        _patch[j * wide + i] = sum / (many * many);
      }
    }
    for (final channel in _seen) {
      channel.fillRange(0, channel.length, 0);
    }
    final mean = _seen[_bins];
    for (var j = 0; j < _side; j++) {
      final row = (j + 1) * wide;
      final fj = (j + 0.5) / _cell - 0.5;
      final j0 = fj.floor(), kj = fj - j0;
      for (var i = 0; i < _side; i++) {
        final at = row + i + 1;
        final dx = _patch[at + 1] - _patch[at - 1], dy = _patch[at + wide] - _patch[at - wide];
        mean[(j ~/ _cell) * _cells + i ~/ _cell] += _patch[at];
        final force = sqrt(dx * dx + dy * dy);
        if (force < 1) continue;
        // A direção da borda, sem importar de que lado é o claro.
        var turn = atan2(dy, dx) * _bins / pi;
        if (turn < 0) turn += _bins;
        final b0 = turn.toInt() % _bins, kb = turn - turn.floorToDouble();
        final b1 = (b0 + 1) % _bins;
        final fi = (i + 0.5) / _cell - 0.5;
        final i0 = fi.floor(), ki = fi - i0;
        for (var a = 0; a < 2; a++) {
          final cj = j0 + a;
          if (cj < 0 || cj >= _cells) continue;
          final part = force * (a == 0 ? 1 - kj : kj);
          for (var b = 0; b < 2; b++) {
            final ci = i0 + b;
            if (ci < 0 || ci >= _cells) continue;
            final value = part * (b == 0 ? 1 - ki : ki);
            final cell = cj * _cells + ci;
            _seen[b0][cell] += value * (1 - kb);
            _seen[b1][cell] += value * kb;
          }
        }
      }
    }
    for (var c = 0; c < _energy.length; c++) {
      var sum = 0.0;
      for (var b = 0; b < _bins; b++) {
        sum += _seen[b][c] * _seen[b][c];
      }
      _energy[c] = sum;
    }
    var average = 0.0;
    for (final value in mean) {
      average += value;
    }
    average /= mean.length;
    final half = w ~/ 2, tall = h ~/ 2;
    for (var j = 0; j < _cells; j++) {
      for (var i = 0; i < _cells; i++) {
        final c = j * _cells + i;
        var near = 0.0, count = 0;
        for (var a = max(0, j - 1); a <= min(_cells - 1, j + 1); a++) {
          for (var b = max(0, i - 1); b <= min(_cells - 1, i + 1); b++) {
            near += _energy[a * _cells + b];
            count++;
          }
        }
        final scale = 1 / sqrt(near / count + 900);
        for (var b = 0; b < _bins; b++) {
          _seen[b][c] = min(0.6, _seen[b][c] * scale);
        }
        mean[c] = (mean[c] - average) / (_cell * _cell * 128);
        final px = ((left + (i + 0.5) * _cell * step) / 2).clamp(0.0, half - 1.0).toInt();
        final py = ((top + (j + 0.5) * _cell * step) / 2).clamp(0.0, tall - 1.0).toInt();
        final at = py * half + px;
        _seen[_bins + 1][c] = (frame.blue[at] - 128) / 64;
        _seen[_bins + 2][c] = (frame.red[at] - 128) / 64;
        // Quatro cores de dentro da célula: quanto elas são do alvo e não do fundo.
        var own = 0.0;
        for (var q = 0; q < 4; q++) {
          final qx = (left + (i + (q.isEven ? 0.25 : 0.75)) * _cell * step).clamp(0.0, w - 1.0).toInt();
          final qy = (top + (j + (q < 2 ? 0.25 : 0.75)) * _cell * step).clamp(0.0, h - 1.0).toInt();
          final small = min<int>(qy ~/ 2, tall - 1) * half + min<int>(qx ~/ 2, half - 1);
          final color = _colorOf(frame.light[qy * w + qx], frame.blue[small], frame.red[small]);
          _colors[c * 4 + q] = color;
          own += _own[color];
        }
        _seen[_bins + 3][c] = own / 4 - 0.5;
      }
    }
  }

  // ---- As cores do alvo e as do fundo

  static const _shades = 8 * 16 * 16;
  final _colors = Int32List(_cells * _cells * 4);
  final _mine = Float64List(_shades), _around0 = Float64List(_shades);

  /// Para cada cor, a chance de ela ser do alvo.
  final _own = Float64List(_shades)..fillRange(0, _shades, 0.5);

  static int _colorOf(int light, int blue, int red) =>
      (light >> 5) << 8 | ((blue - 64) >> 3).clamp(0, 15) << 4 | ((red - 64) >> 3).clamp(0, 15);

  /// O quanto cada célula pertence ao alvo: 1 no meio, 0 fora.
  static final _inner = () {
    const half = _cells / _around / 2;
    return Float64List.fromList([for (var j = 0; j < _cells; j++) for (var i = 0; i < _cells; i++)
      exp(-(pow(j + 0.5 - _cells / 2, 2) + pow(i + 0.5 - _cells / 2, 2)) / (2 * pow(half * 0.5, 2)))]);
  }();

  void _paint(double rate) {
    final mine = Float64List(_shades), others = Float64List(_shades);
    var a = 0.0, b = 0.0;
    for (var c = 0; c < _n; c++) {
      final k = _inner[c], away = k < 0.13 ? 1.0 : 0.0;
      for (var q = 0; q < 4; q++) {
        mine[_colors[c * 4 + q]] += k;
        others[_colors[c * 4 + q]] += away;
      }
      a += k * 4;
      b += away * 4;
    }
    for (var c = 0; c < _shades; c++) {
      _mine[c] = _mine[c] * (1 - rate) + mine[c] / a * rate;
      _around0[c] = _around0[c] * (1 - rate) + others[c] / b * rate;
      _own[c] = (_mine[c] + 0.0002) / (_mine[c] + _around0[c] + 0.001);
    }
  }

  // ---- O que se aprendeu do alvo

  static const _n = _cells * _cells;
  final _topRe = List.generate(_channels, (_) => Float64List(_n));
  final _topIm = List.generate(_channels, (_) => Float64List(_n));
  final _under = Float64List(_n);
  final _re = List.generate(_channels, (_) => Float64List(_n));
  final _im = List.generate(_channels, (_) => Float64List(_n));

  /// Onde o alvo está numa janela bem centrada: um morrinho no meio.
  static final (Float64List, Float64List) _aim = () {
    final re = Float64List(_n), im = Float64List(_n);
    const spread = _cells / _around / 11;
    for (var j = 0; j < _cells; j++) {
      for (var i = 0; i < _cells; i++) {
        final dy = j < _cells / 2 ? j : j - _cells, dx = i < _cells / 2 ? i : i - _cells;
        re[j * _cells + i] = exp(-(dx * dx + dy * dy) / (2 * spread * spread));
      }
    }
    _spin(re, im, back: false);
    return (re, im);
  }();

  void _transform() {
    for (var k = 0; k < _channels; k++) {
      final re = _re[k], im = _im[k], seen = _seen[k];
      for (var c = 0; c < _n; c++) {
        re[c] = seen[c] * _hann[c];
        im[c] = 0;
      }
      _spin(re, im, back: false);
    }
  }

  void _learn(double rate) {
    _transform();
    final (gr, gi) = _aim;
    final keep = 1 - rate;
    for (var c = 0; c < _n; c++) {
      _under[c] *= keep;
    }
    for (var k = 0; k < _channels; k++) {
      final re = _re[k], im = _im[k], tr = _topRe[k], ti = _topIm[k];
      for (var c = 0; c < _n; c++) {
        // O alvo vezes o conjugado do que se vê.
        tr[c] = tr[c] * keep + rate * (gr[c] * re[c] + gi[c] * im[c]);
        ti[c] = ti[c] * keep + rate * (gi[c] * re[c] - gr[c] * im[c]);
        _under[c] += rate * (re[c] * re[c] + im[c] * im[c]);
      }
    }
  }

  final _mapRe = Float64List(_n), _mapIm = Float64List(_n);

  /// Procura o alvo na janela lida: o quanto andou, em células, e a força do achado.
  ({double dx, double dy, double peak, double sharp}) _find() {
    _transform();
    _mapRe.fillRange(0, _n, 0);
    _mapIm.fillRange(0, _n, 0);
    for (var k = 0; k < _channels; k++) {
      final re = _re[k], im = _im[k], tr = _topRe[k], ti = _topIm[k];
      for (var c = 0; c < _n; c++) {
        _mapRe[c] += tr[c] * re[c] - ti[c] * im[c];
        _mapIm[c] += tr[c] * im[c] + ti[c] * re[c];
      }
    }
    for (var c = 0; c < _n; c++) {
      final under = 1 / (_under[c] + 0.01 * _channels);
      _mapRe[c] *= under;
      _mapIm[c] *= under;
    }
    _spin(_mapRe, _mapIm, back: true);
    var best = 0;
    for (var c = 1; c < _n; c++) {
      if (_mapRe[c] > _mapRe[best]) best = c;
    }
    final bj = best ~/ _cells, bi = best % _cells;
    final peak = _mapRe[best];
    var sum = 0.0, squares = 0.0, count = 0;
    for (var j = 0; j < _cells; j++) {
      for (var i = 0; i < _cells; i++) {
        final aj = (j - bj).abs(), ai = (i - bi).abs();
        if (min(aj, _cells - aj) <= 3 && min(ai, _cells - ai) <= 3) continue;
        final value = _mapRe[j * _cells + i];
        sum += value;
        squares += value * value;
        count++;
      }
    }
    final average = sum / count, spread = sqrt(max(1e-12, squares / count - average * average));
    double fine(int before, int after) {
      final a = _mapRe[before], b = _mapRe[after], curve = a - 2 * peak + b;
      return curve >= -1e-9 ? 0 : ((a - b) / (2 * curve)).clamp(-0.5, 0.5);
    }
    final dy = fine(((bj + _cells - 1) % _cells) * _cells + bi, ((bj + 1) % _cells) * _cells + bi);
    final dx = fine(bj * _cells + (bi + _cells - 1) % _cells, bj * _cells + (bi + 1) % _cells);
    return (dx: (bi > _cells / 2 ? bi - _cells : bi) + dx, dy: (bj > _cells / 2 ? bj - _cells : bj) + dy,
      peak: peak, sharp: (peak - average) / spread);
  }

  /// O alvo sozinho, sem o que há em volta.
  Float64List _portrait() {
    const half = _cells / _around / 2;
    final from = (_cells / 2 - half).round(), to = (_cells / 2 + half).round();
    final result = Float64List(_channels * (to - from) * (to - from));
    var at = 0;
    for (var k = 0; k < _channels; k++) {
      for (var j = from; j < to; j++) {
        for (var i = from; i < to; i++) {
          result[at++] = _seen[k][j * _cells + i] * (k < _bins ? 1 : 1.6);
        }
      }
    }
    return result;
  }

  late Float64List _known;
  late Float64List _recent;

  static double _alike(Float64List a, Float64List b) {
    var ab = 0.0, aa = 1e-9, bb = 1e-9;
    for (var i = 0; i < a.length; i++) {
      ab += a[i] * b[i];
      aa += a[i] * a[i];
      bb += b[i] * b[i];
    }
    return ab / sqrt(aa * bb);
  }

  // ---- A troca de cena

  late Float64List _scene;
  double _usual = 0.03;

  /// O quadro inteiro em 12 por 12 pedaços de claro e cor.
  Float64List _look(SmallFrame frame) {
    const grid = 12;
    final result = Float64List(grid * grid * 3);
    for (var j = 0; j < grid; j++) {
      for (var i = 0; i < grid; i++) {
        var light = 0, blue = 0, red = 0, count = 0;
        for (var a = 0; a < 4; a++) {
          for (var b = 0; b < 4; b++) {
            final py = ((j + (a + 0.5) / 4) / grid * frame.height).toInt(), px = ((i + (b + 0.5) / 4) / grid * frame.width).toInt();
            final int small = min<int>(py ~/ 2, frame.height ~/ 2 - 1) * (frame.width ~/ 2) + min<int>(px ~/ 2, frame.width ~/ 2 - 1);
            light += frame.light[py * frame.width + px];
            blue += frame.blue[small];
            red += frame.red[small];
            count++;
          }
        }
        final at = (j * grid + i) * 3;
        result[at] = light / count / 255;
        result[at + 1] = blue / count / 128;
        result[at + 2] = red / count / 128;
      }
    }
    return result;
  }

  /// Verdadeiro quando o quadro é de outra cena.
  bool _sceneCut(SmallFrame frame) {
    final now = _look(frame);
    var change = 0.0, light = 0.0;
    for (var i = 0; i < now.length; i += 3) {
      light += now[i] - _scene[i];
    }
    light /= now.length / 3;
    for (var i = 0; i < now.length; i += 3) {
      // Um clarão muda tudo por igual, e isso não é outra cena.
      change += (now[i] - _scene[i] - light).abs() + (now[i + 1] - _scene[i + 1]).abs() + (now[i + 2] - _scene[i + 2]).abs();
    }
    change /= now.length / 3;
    _scene = now;
    final cut = change > 0.11 && change > _usual * 3.5;
    if (!cut) _usual = _usual * 0.9 + change * 0.1;
    return cut;
  }

  // ---- Andar

  static const _doubtLikeness = 0.5, _doubtSharpness = 5.0;

  /// Acha o alvo no quadro seguinte. Quando ele some por mais de [patience] quadros
  /// ou a cena muda, devolve o motivo.
  TrackStop? next(SmallFrame frame, {int patience = 20}) {
    final cut = _sceneCut(frame);
    final cell = _size * _around / _cells;
    ({double x, double y, double size, double peak, double sharp, double like})? best;
    void look(double cx, double cy, double size, double worth) {
      _read(frame, cx, cy, size);
      final found = _find();
      final step = size * _around / _cells;
      final value = (x: cx + found.dx * step, y: cy + found.dy * step, size: size, peak: found.peak * worth,
        sharp: found.sharp, like: 0.0);
      if (best == null || value.peak > best!.peak) best = value;
    }
    if (doubtful == 0) {
      look(x + _vx, y + _vy, _size, 1);
      if (best!.sharp < 9) look(x, y, _size, 1);
      _grow = !_grow;
      look(best!.x, best!.y, _size * (_grow ? 1.035 : 1 / 1.035), 0.985);
    } else {
      // Sumiu: procura também em volta, cada vez mais longe.
      final far = _size * min(1.6, 0.6 + doubtful * 0.12);
      look(x, y, _size, 1);
      for (final (ox, oy) in const [(-1, 0), (1, 0), (0, -1), (0, 1)]) {
        final cx = x + ox * far, cy = y + oy * far;
        if (cx > 0 && cy > 0 && cx < frame.width && cy < frame.height) look(cx, cy, _size, 0.97);
      }
    }
    final found = best!;
    _read(frame, found.x, found.y, found.size);
    final portrait = _portrait();
    final first = _alike(portrait, _known), recent = _alike(portrait, _recent);
    likeness = max(first, recent * 0.92);
    sharpness = found.sharp;
    final inside = found.x > 0 && found.y > 0 && found.x < frame.width && found.y < frame.height;
    // A imagem inteira mudou: só segue se é mesmo ele que continua ali.
    if (cut && (!inside || likeness < 0.65)) return TrackStop.scene;
    if (!inside || likeness < _doubtLikeness || sharpness < _doubtSharpness) {
      doubtful++;
      return doubtful > patience ? TrackStop.lost : null;
    }
    final back = doubtful > 0;
    doubtful = 0;
    final dx = found.x - x, dy = found.y - y;
    _vx = back ? 0 : _vx * 0.5 + dx * 0.5;
    _vy = back ? 0 : _vy * 0.5 + dy * 0.5;
    final speed = sqrt(_vx * _vx + _vy * _vy);
    if (speed < cell * 0.5) _vx = _vy = 0;
    x = found.x;
    y = found.y;
    _size = found.size.clamp(_start * 0.35, _start * 3);
    // Só aprende quando tem certeza.
    if (sharpness > 7 && likeness > 0.6) {
      _learn(0.02);
      _paint(0.02);
      for (var i = 0; i < _recent.length; i++) {
        _recent[i] = _recent[i] * 0.96 + portrait[i] * 0.04;
      }
    }
    return null;
  }

  bool _grow = false;

  /// O quanto um lugar da imagem parece com o alvo do começo.
  double alikeAt(SmallFrame frame, double x, double y, double size) {
    _read(frame, x, y, size);
    return _alike(_portrait(), _known);
  }

  // ---- A transformada de Fourier de 32 por 32

  static final _turns = Float64List.fromList([
    for (var i = 0; i < _cells ~/ 2; i++) ...[cos(2 * pi * i / _cells), sin(2 * pi * i / _cells)]]);
  static final _swap = [for (var i = 0; i < _cells; i++) () {
    var value = i, result = 0;
    for (var bit = 1; bit < _cells; bit <<= 1) {
      result = result << 1 | value & 1;
      value >>= 1;
    }
    return result;
  }()];

  static void _spin(Float64List re, Float64List im, {required bool back}) {
    for (var j = 0; j < _cells; j++) {
      _line(re, im, j * _cells, 1, back);
    }
    for (var i = 0; i < _cells; i++) {
      _line(re, im, i, _cells, back);
    }
    if (back) {
      for (var c = 0; c < _n; c++) {
        re[c] /= _n;
        im[c] /= _n;
      }
    }
  }

  static void _line(Float64List re, Float64List im, int from, int step, bool back) {
    for (var i = 0; i < _cells; i++) {
      final k = _swap[i];
      if (k <= i) continue;
      final a = from + i * step, b = from + k * step;
      final r = re[a], m = im[a];
      re[a] = re[b];
      im[a] = im[b];
      re[b] = r;
      im[b] = m;
    }
    for (var half = 1; half < _cells; half <<= 1) {
      final skip = _cells ~/ (2 * half);
      for (var group = 0; group < _cells; group += 2 * half) {
        for (var i = 0; i < half; i++) {
          final c = _turns[2 * i * skip], s = back ? _turns[2 * i * skip + 1] : -_turns[2 * i * skip + 1];
          final a = from + (group + i) * step, b = a + half * step;
          final r = re[b] * c - im[b] * s, m = re[b] * s + im[b] * c;
          re[b] = re[a] - r;
          im[b] = im[a] - m;
          re[a] += r;
          im[a] += m;
        }
      }
    }
  }
}

/// Por onde o alvo passou, e o motivo de ter parado antes do fim.
typedef Trail = ({List<({double x, double y, double size})> places, TrackStop? stop});

/// Segue o alvo por muitos quadros e confere o caminho voltando: se a volta não
/// passa pelos mesmos lugares, ele tinha trocado de alvo no meio, e o caminho certo
/// acaba onde os dois se separam.
class Follower {
  Follower(this.frames, {required this.count, required this.patience});

  /// O quadro de cada número. Só os últimos [_back] são pedidos de novo.
  final Future<SmallFrame?> Function(int index) frames;
  final int count;
  final int patience;

  static const _every = 12, _back = 30;

  Future<Trail> run(double x, double y, double size, {void Function(int done)? onProgress}) async {
    final places = <({double x, double y, double size})>[(x: x, y: y, size: size)];
    final first = await frames(0);
    if (first == null) return (places: places, stop: null);
    final tracker = PointTracker(first, x, y, size);
    final kept = <int, SmallFrame>{0: first};
    var sure = 0, worst = 1.0;
    TrackStop? stop;
    for (var i = 1; i < count; i++) {
      final frame = await frames(i);
      if (frame == null) break;
      kept[i] = frame;
      kept.remove(i - _back - 1);
      stop = tracker.next(frame, patience: patience);
      if (stop != null) break;
      places.add((x: tracker.x, y: tracker.y, size: tracker.size));
      worst = min(worst, tracker.likeness);
      if (tracker.doubtful == 0) {
        sure = i;
        if (i % _every == 0) {
          final split = worst < 0.78 ? _split(kept, places, i) : null;
          if (split != null) {
            sure = split;
            stop = TrackStop.lost;
            break;
          }
          worst = 1;
        }
      }
      onProgress?.call(i);
    }
    if (stop == TrackStop.lost) places.removeRange(max(1, sure + 1), places.length);
    return (places: places, stop: stop);
  }

  /// Até onde o caminho está certo, ou nulo se ele está inteiro certo.
  int? _split(Map<int, SmallFrame> kept, List<({double x, double y, double size})> places, int now) {
    final here = places[now];
    final back = PointTracker(kept[now]!, here.x, here.y, here.size);
    final start = max(0, now - _back);
    int? parted;
    var away = 0.0;
    for (var i = now - 1; i >= start; i--) {
      // Se a volta também se perde, ela não prova nada.
      back.next(kept[i]!, patience: 1000);
      final there = places[i];
      away = sqrt(pow(back.x - there.x, 2) + pow(back.y - there.y, 2)) / there.size;
      if (away < 0.35) {
        parted = null;
      } else {
        parted ??= i;
      }
    }
    if (away < 0.6 || back.doubtful > 0 || parted == null) return null;
    // A volta também erra: só vale se onde ela chegou parece mais com o alvo de agora.
    final gone = places[start];
    final (there, mine) = (back.alikeAt(kept[start]!, back.x, back.y, back.size),
      back.alikeAt(kept[start]!, gone.x, gone.y, gone.size));
    return there > 0.58 && there > mine + 0.08 ? parted : null;
  }
}
