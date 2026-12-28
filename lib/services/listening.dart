import 'dart:math';
import 'dart:typed_data';

import 'caption_words.dart';
import 'edit_timeline.dart';
import 'retakes.dart';
import 'speech_refiner.dart';

/// Um pedaço da gravação e o lugar dele numa [Listening].
typedef Piece = ({TimeRange source, Duration at});

/// O que o Whisper ouve de uma vez.
///
/// Cada escuta custa o mesmo que 30 segundos de som, mesmo que tenha só um. Por
/// isso os pedaços da gravação vão juntos, sem as pausas longas, e depois as
/// horas voltam para as da gravação.
class Listening {
  final List<Piece> pieces = [];
  Duration length = Duration.zero;

  void add(Iterable<TimeRange> ranges, {Duration silence = Duration.zero}) {
    if (pieces.isNotEmpty) length += silence;
    for (final range in ranges) {
      final last = pieces.lastOrNull;
      if (last != null && last.source.end == range.start && last.at + last.source.duration == length) {
        pieces.last = (source: TimeRange(last.source.start, range.end), at: last.at);
      } else {
        pieces.add((source: range, at: length));
      }
      length += range.duration;
    }
  }

  /// O som, com um sumiço curto em cada emenda para ela não dar um estalo.
  Float32List sound(Float32List samples) {
    const fade = 80;
    final result = Float32List(length.inMilliseconds * 16);
    for (final piece in pieces) {
      final from = piece.source.start.inMilliseconds * 16, to = piece.at.inMilliseconds * 16;
      final count = min(piece.source.duration.inMilliseconds * 16, samples.length - from);
      for (var i = 0; i < count; i++) {
        final edge = min(i, count - 1 - i);
        result[to + i] = samples[from + i] * (edge < fade ? edge / fade : 1);
      }
    }
    return result;
  }

  /// As legendas ouvidas aqui, com as horas da gravação.
  List<RecognizedCue> toSource(List<RecognizedCue> cues) => [for (final (:cue, piece: _) in byPiece(cues)) cue];

  /// O mesmo, com o pedaço de onde veio cada uma. Uma legenda que passa de um
  /// pedaço para outro é dividida.
  List<({Piece piece, RecognizedCue cue})> byPiece(List<RecognizedCue> cues) {
    final result = <({Piece piece, RecognizedCue cue})>[];
    for (final cue in cues) {
      final words = cue.words.isNotEmpty ? cue.words : spreadWords(splitWords(cue.text), cue.start, cue.end, [
        for (final piece in pieces) TimeRange(piece.at, piece.at + piece.source.duration),
      ]);
      var group = <CaptionWord>[];
      Piece? current;
      void close() {
        if (group.isEmpty) return;
        result.add((piece: current!, cue: RecognizedCue(start: group.first.start, end: group.last.end,
          confidence: cue.confidence, text: group.map((word) => word.text).join(' '), words: group)));
        group = [];
      }
      for (final word in words) {
        final piece = _pieceOf(word.end);
        if (piece != current) close();
        current = piece;
        Duration back(Duration time) {
          final value = piece.source.start + time - piece.at;
          if (value < piece.source.start) return piece.source.start;
          return value > piece.source.end ? piece.source.end : value;
        }
        group.add(CaptionWord(start: back(word.start), end: back(word.end), text: word.text));
      }
      close();
    }
    return result;
  }

  /// O fim de uma palavra é certeiro ou um pouco atrasado, então o que cai logo no
  /// começo de um pedaço ainda é do anterior.
  Piece _pieceOf(Duration end) {
    const late = Duration(milliseconds: 60);
    var found = pieces.first;
    for (final piece in pieces.skip(1)) {
      final gap = piece.at - (found.at + found.source.duration);
      if (end < piece.at + late - gap ~/ 3) break;
      found = piece;
    }
    return found;
  }
}

/// Uma fala que é ouvida longe das parecidas: junto delas, o Whisper engole uma.
class _Apart {
  _Apart(this.ranges, this.family, this.like);
  final List<TimeRange> ranges;

  /// Falas da mesma família dizem a mesma coisa.
  final int family;

  /// Onde a mesma coisa é dita de novo, em qualquer das vezes.
  final List<TimeRange> like;
  Duration get length => ranges.fold(Duration.zero, (sum, range) => sum + range.duration);
}

const _longest = Duration(milliseconds: 28500);
const _between = Duration(milliseconds: 1500);
const _margin = Duration(milliseconds: 250);

/// Reparte a gravação no menor número de escutas. A fala vai na ordem, e o que
/// pode ser uma tentativa de [restarts] vai separado, com um silêncio antes.
List<Listening> planListening(Float32List samples, List<TimeRange> speech, List<Restart> restarts) {
  final total = Duration(milliseconds: samples.length ~/ 16);
  final sounds = _withLoudParts(samples, speech, total);
  if (sounds.isEmpty) {
    return [if (total > Duration.zero) Listening()..add([TimeRange(Duration.zero, total)])];
  }

  // As tentativas, divididas onde a pessoa recomeça.
  final apart = <({TimeRange range, int family})>[];
  final hulls = <TimeRange>[];
  for (final restart in [...restarts]..sort((a, b) => a.first.start.compareTo(b.first.start))) {
    if (hulls.isNotEmpty && restart.first.start < hulls.last.end) {
      if (restart.again.end > hulls.last.end) hulls.last = TimeRange(hulls.last.start, restart.again.end);
    } else {
      hulls.add(TimeRange(restart.first.start, restart.again.end));
    }
  }
  final edges = {for (final restart in restarts) ...[restart.first.start, restart.start]}.toList()..sort();
  for (var i = 0; i + 1 < edges.length; i++) {
    final range = TimeRange(edges[i], edges[i + 1]);
    if (!restarts.any((r) => r.first.start < range.end && r.start > range.start)) continue;
    apart.add((range: range, family: hulls.indexWhere((h) => h.start <= range.start && h.end > range.start)));
  }

  // Cada som com um pouco do silêncio em volta, até o meio do caminho do vizinho.
  final units = <({TimeRange range, int? apart, Duration pause})>[];
  final parts = <({TimeRange range, int? apart})>[
    for (final range in speechOutside(sounds, [for (final item in apart) item.range])) (range: range, apart: null),
    for (final (i, item) in apart.indexed)
      for (final range in sounds)
        if (range.start < item.range.end && range.end > item.range.start)
          (range: TimeRange(_later(range.start, item.range.start), _earlier(range.end, item.range.end)), apart: i),
  ]..sort((a, b) => a.range.start.compareTo(b.range.start));
  for (final (i, part) in parts.indexed) {
    final before = i == 0 ? part.range.start * 2 : part.range.start - parts[i - 1].range.end;
    final after = i + 1 == parts.length ? (total - part.range.end) * 2 : parts[i + 1].range.start - part.range.end;
    // Em milésimos inteiros, para dois vizinhos se encostarem sem sobra.
    Duration half(Duration gap, bool up) =>
        _earlier(_margin, Duration(milliseconds: (gap.inMilliseconds + (up ? 1 : 0)) ~/ 2));
    units.add((range: TimeRange(part.range.start - half(before, false), part.range.end + half(after, true)),
      apart: part.apart, pause: before));
  }

  final result = _inOrder([for (final unit in units) if (unit.apart == null) unit]);
  _place(result, [
    for (final (i, item) in apart.indexed)
      if (units.any((unit) => unit.apart == i))
        _Apart([for (final unit in units) if (unit.apart == i) unit.range], item.family, [
          for (final r in restarts)
            if (r.first.start >= hulls[item.family].start && r.start < hulls[item.family].end)
              TimeRange(r.start, r.start + r.first.duration * 1.3),
        ]),
  ]);
  return result;
}

/// Os recomeços que podem ser ouvidos separados sem picar a frase de outro. O som
/// às vezes se parece por acaso no meio de uma frase boa, e aí fica o mais parecido.
List<Restart> clearRestarts(List<Restart> restarts) {
  const near = Duration(milliseconds: 120);
  bool inside(Duration middle, Restart r) =>
      middle > r.first.start + near && middle < r.start + r.first.duration * 1.3 - near;
  bool splits(Restart a, Restart b) {
    // Errou de novo no mesmo começo: a segunda vez de uma é a primeira da outra.
    if ((a.first.start - b.start).abs() <= near) return false;
    return inside(a.first.start, b) || inside(a.start, b) && (a.start - b.start).abs() > near;
  }

  final result = <Restart>[];
  for (final item in [...restarts]..sort((a, b) => a.cost.compareTo(b.cost))) {
    if (!result.any((other) => splits(item, other) || splits(other, item))) result.add(item);
  }
  return result..sort((a, b) => a.start.compareTo(b.start));
}

/// Escutas só com [takes], sem juntar as que dizem a mesma coisa.
List<Listening> _listenAgain(List<List<TimeRange>> takes, List<Restart> restarts) {
  final result = <Listening>[];
  _place(result, [
    for (final (i, take) in takes.indexed)
      _Apart(take, switch (restarts.indexWhere((r) => r.first.start < take.last.end && r.again.end > take.first.start)) {
        -1 => -1 - i, final family => family,
      }, const []),
  ], strict: true);
  return result;
}

/// As falas em ordem, trocando de escuta nas pausas maiores.
List<Listening> _inOrder(List<({TimeRange range, int? apart, Duration pause})> units) {
  double cut(Duration pause) => switch (pause.inMilliseconds) {
    >= 600 => 0, >= 300 => 0.2, >= 150 => 0.5, _ => 2,
  };
  final cost = List.filled(units.length + 1, double.infinity)..[0] = 0;
  final from = List.filled(units.length + 1, 0);
  for (var end = 1; end <= units.length; end++) {
    var length = Duration.zero;
    for (var start = end - 1; start >= 0; start--) {
      length += units[start].range.duration;
      // Uma fala maior que uma escuta vai sozinha, e o motor a divide como sabe.
      if (length > _longest && start < end - 1) break;
      final value = cost[start] + (length / const Duration(seconds: 30)).ceil() + (start == 0 ? 0 : cut(units[start].pause));
      if (value < cost[end]) {
        cost[end] = value;
        from[end] = start;
      }
    }
  }
  final result = <Listening>[];
  for (var end = units.length; end > 0; end = from[end]) {
    result.insert(0, Listening()..add([for (final unit in units.sublist(from[end], end)) unit.range]));
  }
  return result;
}

extension on Duration {
  double operator /(Duration other) => inMicroseconds / other.inMicroseconds;
}

/// Encaixa cada fala de [left] onde sobra lugar, longe das parecidas, e abre
/// outra escuta só quando não cabe.
void _place(List<Listening> windows, List<_Apart> left, {bool strict = false}) {
  final families = [for (final _ in windows) <int>[]];
  bool fits(int i, _Apart item) => windows[i].length + _between + item.length <= _longest;
  bool alike(int i, _Apart item) => families[i].contains(item.family) || windows[i].pieces.any((piece) =>
      item.like.any((range) => piece.source.start < range.end && piece.source.end > range.start));
  void put(int i, _Apart item) {
    windows[i].add(item.ranges, silence: _between);
    families[i].add(item.family);
    left.remove(item);
  }

  for (final item in [...left]) {
    final places = [for (var i = 0; i < windows.length; i++) if (fits(i, item) && !alike(i, item)) i]
      ..sort((a, b) => windows[b].length.compareTo(windows[a].length));
    if (places.isNotEmpty) put(places.first, item);
  }
  while (left.isNotEmpty) {
    windows.add(Listening());
    families.add([]);
    final i = windows.length - 1;
    put(i, left.first);
    while (true) {
      final fitting = left.where((item) => fits(i, item));
      final next = fitting.where((item) => !families[i].contains(item.family)).firstOrNull ??
          (strict ? null : fitting.where((item) => families[i].last != item.family).firstOrNull ?? fitting.firstOrNull);
      if (next == null) break;
      put(i, next);
    }
  }
}

/// As falas do detector mais o que soa alto fora delas: ele às vezes perde uma
/// palavra, e o Whisper ainda pode ouvir.
List<TimeRange> _withLoudParts(Float32List samples, List<TimeRange> speech, Duration total) {
  final clipped = [
    for (final range in speech)
      if (range.start < total && range.end > range.start) TimeRange(range.start, _earlier(range.end, total)),
  ];
  final levels = soundLevels(samples);
  const frame = Duration(milliseconds: 10);
  final voiced = <double>[
    for (final range in clipped)
      for (var i = range.start.inMilliseconds ~/ 10; i < min(range.end.inMilliseconds ~/ 10, levels.length); i++) levels[i],
  ]..sort();
  if (voiced.isEmpty) return const [];
  final loud = voiced[(0.8 * (voiced.length - 1)).round()] - 15;
  final found = <TimeRange>[];
  for (var i = 0; i < levels.length;) {
    final start = i;
    while (i < levels.length && levels[i] >= loud) {
      i++;
    }
    if (i - start >= 10) found.add(TimeRange(frame * start, frame * i));
    i++;
  }
  // Uma sobra encostada numa fala é só o fim dela.
  final extra = [
    for (final range in speechOutside(found, clipped))
      if (range.duration >= const Duration(milliseconds: 100)) range,
  ];
  final result = <TimeRange>[];
  for (final range in [...clipped, ...extra]..sort((a, b) => a.start.compareTo(b.start))) {
    if (result.isNotEmpty && range.start <= result.last.end) {
      result.last = TimeRange(result.last.start, _later(result.last.end, range.end));
    } else {
      result.add(range);
    }
  }
  return result;
}

Duration _earlier(Duration a, Duration b) => a < b ? a : b;
Duration _later(Duration a, Duration b) => a > b ? a : b;

/// Só as palavras faladas dentro de [range].
List<RecognizedCue> cuesWithin(List<RecognizedCue> cues, TimeRange range) =>
    _pick(cues, (middle) => middle >= range.start && middle < range.end);

/// As palavras fora de todos os [ranges].
List<RecognizedCue> cuesOutside(List<RecognizedCue> cues, Iterable<TimeRange> ranges) =>
    _pick(cues, (middle) => !ranges.any((range) => middle >= range.start && middle < range.end));

List<RecognizedCue> _pick(List<RecognizedCue> cues, bool Function(Duration middle) test) => [
  for (final cue in cues)
    if ([for (final word in cue.words) if (test((word.start + word.end) ~/ 2)) word] case final words when words.isNotEmpty)
      words.length == cue.words.length ? cue : RecognizedCue(start: words.first.start, end: words.last.end,
        text: words.map((word) => word.text).join(' '), confidence: cue.confidence, words: words),
];

typedef Heard = ({List<RecognizedCue> cues, List<Retake> retakes});
typedef Listen = Future<List<RecognizedCue>> Function(Float32List sound, void Function(double progress) onProgress);

/// Ouve a gravação toda, com [listen] fazendo cada escuta, e separa as frases
/// faladas de novo.
Future<Heard> hear(Float32List samples, List<TimeRange> speech, List<Restart> restarts, {
  required Listen listen,
  required void Function(int part, int parts) onPart,
  required void Function(double progress) onProgress,
}) async {
  var done = 0, planned = 0;
  Future<List<({Piece piece, RecognizedCue cue})>> run(List<Listening> listenings) async {
    planned += listenings.length;
    final cues = <({Piece piece, RecognizedCue cue})>[];
    for (final listening in listenings) {
      onPart(done + 1, planned);
      onProgress(done / planned);
      final heard = listening.byPiece(
        await listen(listening.sound(samples), (progress) => onProgress((done + progress) / planned)));
      cues.addAll([for (final (:piece, :cue) in heard) (piece: piece, cue: _fit(cue, piece, speech))]);
      done++;
    }
    return cues;
  }

  List<RecognizedCue> inOrder(Iterable<RecognizedCue> cues) =>
      [...cues]..sort((a, b) => a.start.compareTo(b.start));

  final clear = clearRestarts(restarts);
  final plan = planListening(samples, speech, clear);
  var cues = inOrder((await run(plan)).map((item) => item.cue));

  // Ouve [takes] de novo e troca o texto delas, se agora saiu algum.
  Future<void> again(List<List<TimeRange>> takes, List<Restart> alike) async {
    if (takes.isEmpty) return;
    final fresh = [for (final item in await run(_listenAgain(takes, alike))) item.cue];
    cues = inOrder([
      ...cuesOutside(cues, [
        for (final take in takes)
          if (TimeRange(take.first.start, take.last.end) case final range when cuesWithin(fresh, range).isNotEmpty) range,
      ]),
      ...fresh,
    ]);
  }

  // Uma tentativa em que quase nada foi ouvido é ouvida longe das outras.
  await again([
    for (final listening in plan)
      for (final piece in listening.pieces)
        if (clear.any((r) => r.first.start < piece.source.end && r.start > piece.source.start) &&
            _barelyHeard(piece.source, speech, cues))
          [piece.source],
  ], clear);

  // Os outros recomeços foram ouvidos junto com a frase. Se o Whisper engoliu uma
  // das vezes, as duas são ouvidas à parte, só para comparar.
  final aside = {
    for (final restart in restarts)
      if (!clear.contains(restart) &&
          (_barelyHeard(restart.first, speech, cues) || _barelyHeard(restart.again, speech, cues)))
        ...[restart.first, restart.again],
  };
  final apart = <TimeRange, List<RecognizedCue>>{};
  if (aside.isNotEmpty) {
    final fresh = await run(_listenAgain([for (final range in aside) [_withMargin(range, samples)]], restarts));
    for (final range in aside) {
      apart[range] = [for (final item in fresh) if (item.piece.source == _withMargin(range, samples)) item.cue];
    }
  }

  final retakes = retakesFrom(restarts, {
    for (final restart in restarts)
      for (final range in [restart.first, restart.again]) range: apart[range] ?? cuesWithin(cues, range),
  });
  final cut = [for (final retake in retakes) retake.range];

  // Quando a frase boa foi ouvida picada ou junto com a tentativa, ela é ouvida
  // de novo inteira, como vai ficar.
  final spoken = speechOutside(speech, cut);
  final whole = <TimeRange>[];
  for (final restart in restarts) {
    final range = TimeRange(restart.first.start, restart.start);
    final removed = cut.any((other) => other.start <= range.start && other.end >= range.end);
    if (removed ? !apart.containsKey(restart.first) : !clear.contains(restart)) continue;
    final sentence = _sentenceAround(range, spoken);
    if (sentence == null || sentence.duration > const Duration(seconds: 20)) continue;
    if (whole.isNotEmpty && sentence.start < whole.last.end) {
      whole.last = TimeRange(_earlier(whole.last.start, sentence.start), _later(whole.last.end, sentence.end));
    } else {
      whole.add(sentence);
    }
  }
  await again([for (final range in whole) speechOutside([range], cut)], const []);

  // Separadas, as duas vezes às vezes saem escritas diferente. Agora foram
  // ouvidas juntas, e o texto pode mostrar que era repetição mesmo.
  final together = <Restart>[];
  for (final restart in restarts) {
    final range = TimeRange(restart.first.start, restart.start);
    if (!whole.any((item) => item.start <= range.start && item.end > range.end) ||
        cut.any((item) => item.start < range.end && item.end > range.start)) {
      continue;
    }
    // Se a segunda vez também foi erro e já saiu, vale a que veio depois dela.
    var again = restart.again;
    for (final item in cut) {
      if (item.start <= again.start && item.end > again.start) again = TimeRange(item.end, item.end + again.duration);
    }
    together.add(Restart(first: restart.first, start: restart.start, again: again, cost: restart.cost));
  }
  final late = retakesFrom(together, {
    for (final restart in together)
      for (final range in [restart.first, restart.again]) range: cuesWithin(cues, range),
  });
  onProgress(1);
  return (
    cues: cuesOutside(cues, [...cut, for (final retake in late) retake.range]),
    retakes: [...retakes, ...late]..sort((a, b) => a.range.start.compareTo(b.range.start)),
  );
}

/// O Whisper conta a pausa como começo da palavra que vem depois dela. Aqui cada
/// palavra vai para dentro da fala, para se saber de que frase ela é.
RecognizedCue _fit(RecognizedCue cue, Piece piece, List<TimeRange> speech) {
  final spoken = [
    for (final item in speech)
      if (item.end > piece.source.start && item.start < piece.source.end)
        TimeRange(_later(item.start, piece.source.start), _earlier(item.end, piece.source.end)),
  ];
  if (spoken.isEmpty) return cue;
  final words = fitWords(cue.words, spoken);
  return RecognizedCue(start: words.first.start, end: words.last.end, text: cue.text, confidence: cue.confidence, words: words);
}

TimeRange _withMargin(TimeRange range, Float32List samples) {
  const margin = Duration(milliseconds: 100);
  return TimeRange(_later(Duration.zero, range.start - margin),
    _earlier(Duration(milliseconds: samples.length ~/ 16), range.end + margin));
}

/// Da pausa antes de [range] até a pausa depois da fala que vem em seguida.
TimeRange? _sentenceAround(TimeRange range, List<TimeRange> speech) {
  const pause = Duration(milliseconds: 300);
  var i = speech.indexWhere((item) => item.end > range.start);
  var j = speech.indexWhere((item) => item.end > range.end);
  if (i < 0) return null;
  if (j < 0) j = speech.length - 1;
  while (i > 0 && speech[i].start - speech[i - 1].end < pause) {
    i--;
  }
  while (j + 1 < speech.length && speech[j + 1].start - speech[j].end < pause) {
    j++;
  }
  const margin = Duration(milliseconds: 100);
  return TimeRange(_later(Duration.zero, speech[i].start - margin), speech[j].end + margin);
}

/// Há fala bastante em [range] e quase nenhuma palavra: o Whisper pulou.
bool _barelyHeard(TimeRange range, List<TimeRange> speech, List<RecognizedCue> cues) {
  var voiced = Duration.zero;
  for (final item in speech) {
    final start = _later(item.start, range.start), end = _earlier(item.end, range.end);
    if (end > start) voiced += end - start;
  }
  final words = cuesWithin(cues, range).fold(0, (sum, cue) => sum + cue.words.length);
  return voiced >= const Duration(milliseconds: 400) && words < voiced.inMilliseconds / 1000;
}
