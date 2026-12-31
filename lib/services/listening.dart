import 'dart:isolate';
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
  /// pedaço para outro é dividida. [speech] diz onde há voz na gravação.
  List<({Piece piece, RecognizedCue cue})> byPiece(List<RecognizedCue> cues, {List<TimeRange> speech = const []}) {
    final voices = [for (final piece in pieces) _voiceIn(piece, speech)];
    final result = <({Piece piece, RecognizedCue cue})>[];
    String? before;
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
        final piece = pieces[_pieceOf(word, before, voices)];
        before = word.text;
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

  /// Onde há voz em [piece], nas horas desta escuta.
  static List<TimeRange> _voiceIn(Piece piece, List<TimeRange> speech) {
    final shift = piece.at - piece.source.start;
    final spoken = [for (final range in _spokenIn(piece, speech)) TimeRange(range.start + shift, range.end + shift)];
    return spoken.isEmpty ? [TimeRange(piece.at, piece.at + piece.source.duration)] : spoken;
  }

  /// O pedaço em que [word] foi dita, sendo [before] a palavra de antes dela.
  ///
  /// Uma palavra na emenda costuma vir com a pausa junto, e de que lado depende de
  /// quem ouviu: o Whisper conta a pausa como começo da palavra que vem depois, e
  /// o Gemini, como fim da que veio antes. Como os vizinhos de escuta não são
  /// vizinhos na gravação, errar aqui joga a palavra para outra frase, longe dali.
  /// Então vale o lado em que ela soou por um tempo que combina com o tamanho
  /// dela, e o ponto final desempata.
  int _pieceOf(CaptionWord word, String? before, List<List<TimeRange>> voices) {
    final first = _nearest(word.start, voices), last = _nearest(word.end, voices);
    if (first >= last) return last;
    final usual = 60 + 65 * plainWord(word.text).length;
    double oddness(int index) {
      final heard = voices[index].fold(Duration.zero, (sum, range) {
        final shared = _earlier(range.end, word.end) - _later(range.start, word.start);
        return shared > Duration.zero ? sum + shared : sum;
      });
      return log((heard.inMilliseconds + 30) / (usual + 30)).abs();
    }
    final mark = (before != null && endsSentence(before) ? 1 : 0) - (endsSentence(word.text) ? 1 : 0);
    return oddness(first) + mark <= oddness(last) ? first : last;
  }

  /// O pedaço que tem voz mais perto de [time].
  static int _nearest(Duration time, List<List<TimeRange>> voices) {
    var found = 0;
    Duration? best;
    for (final (index, ranges) in voices.indexed) {
      final away = time < ranges.first.start ? ranges.first.start - time
          : time > ranges.last.end ? time - ranges.last.end : Duration.zero;
      if (best != null && away >= best) continue;
      best = away;
      found = index;
    }
    return found;
  }
}

/// As falas de [speech] que estão em [piece].
List<TimeRange> _spokenIn(Piece piece, List<TimeRange> speech) => [
  for (final item in speech)
    if (item.end > piece.source.start && item.start < piece.source.end)
      TimeRange(_later(item.start, piece.source.start), _earlier(item.end, piece.source.end)),
];

const _longest = Duration(milliseconds: 28500);
const _between = Duration(milliseconds: 400);
const _margin = Duration(milliseconds: 200);
const _breath = Duration(milliseconds: 250);

/// Divide a fala em frases: nas pausas e nos lugares de [splits], onde o som
/// recomeça. Cada uma vai com um pouco do silêncio em volta.
List<TimeRange> splitPhrases(Float32List samples, List<TimeRange> speech, Iterable<Duration> splits) {
  final total = Duration(milliseconds: samples.length ~/ 16);
  final sounds = _withLoudParts(samples, speech, total);
  // Sem nenhuma fala achada, ouve tudo.
  if (sounds.isEmpty) return [if (total > Duration.zero) TimeRange(Duration.zero, total)];
  final groups = <List<TimeRange>>[];
  void add(TimeRange range, bool apart) {
    if (range.duration <= Duration.zero) return;
    if (groups.isEmpty || apart || range.start - groups.last.last.end >= _breath) {
      groups.add([range]);
    } else {
      groups.last.add(range);
    }
  }
  const near = Duration(milliseconds: 60);
  final points = [...splits]..sort();
  for (final range in sounds) {
    var start = range.start;
    var apart = points.any((point) => (point - start).abs() <= near);
    for (final point in points) {
      if (point <= start + near || point >= range.end - near) continue;
      add(TimeRange(start, point), apart);
      start = point;
      apart = true;
    }
    add(TimeRange(start, range.end), apart);
  }
  // Um pedacinho sozinho quase não é entendido: vai com o vizinho mais perto.
  Duration voiced(List<TimeRange> group) => group.fold(Duration.zero, (sum, range) => sum + range.duration);
  for (var i = 0; i < groups.length && groups.length > 1; i++) {
    if (voiced(groups[i]) >= const Duration(milliseconds: 350)) continue;
    final before = i == 0 ? null : groups[i].first.start - groups[i - 1].last.end;
    final after = i + 1 == groups.length ? null : groups[i + 1].first.start - groups[i].last.end;
    if (before != null && (after == null || before <= after)) {
      if (before < const Duration(milliseconds: 500)) groups[i - 1].addAll(groups.removeAt(i--));
    } else if (after! < const Duration(milliseconds: 500)) {
      groups[i + 1].insertAll(0, groups.removeAt(i--));
    }
  }
  final result = <TimeRange>[];
  for (final (i, group) in groups.indexed) {
    final before = i == 0 ? group.first.start : group.first.start - groups[i - 1].last.end;
    final after = i + 1 == groups.length ? total - group.last.end : groups[i + 1].first.start - group.last.end;
    // Em milésimos inteiros, para dois vizinhos se encostarem sem sobra.
    Duration share(Duration gap, bool last, int up) =>
        _earlier(_margin, last ? gap : Duration(milliseconds: (gap.inMilliseconds + up) ~/ 2));
    result.add(TimeRange(
      group.first.start - share(before, i == 0, 0), group.last.end + share(after, i + 1 == groups.length, 1)));
  }
  return result;
}

/// Reparte as frases no menor número de escutas, sem duas vizinhas na mesma.
///
/// Quem erra repete logo em seguida, e o Whisper, quando ouve as duas vezes
/// juntas, escreve uma só. Longe uma da outra, ele escreve as duas.
List<Listening> planListening(List<TimeRange> phrases, {Duration longest = _longest}) {
  if (phrases.isEmpty) return const [];
  final length = phrases.fold(Duration.zero, (sum, phrase) => sum + phrase.duration + _between);
  final spoken = [for (var i = 0; i < phrases.length; i++) i];
  // Uma frase comprida só cabe numa escuta quase vazia. Se as curtas já ocuparam
  // todas, em vez de gastar mais uma, as compridas entram primeiro.
  final longestFirst = [...spoken]
    ..sort((a, b) {
      final longer = phrases[b].duration.compareTo(phrases[a].duration);
      return longer != 0 ? longer : a - b;
    });
  for (var count = max(min(2, phrases.length), (length / longest).ceil());; count++) {
    final windows = _pack(phrases, spoken, count, longest) ?? _pack(phrases, longestFirst, count, longest);
    if (windows == null) continue;
    return [
      for (final window in windows)
        if (window.isNotEmpty) _spread(window).fold(Listening(), (listening, i) =>
          listening..add([phrases[i]], silence: _between)),
    ];
  }
}

/// As frases em [count] escutas, postas na ordem de [order], ou nulo se não cabem.
List<List<int>>? _pack(List<TimeRange> phrases, List<int> order, int count, Duration longest) {
  final windows = [for (var i = 0; i < count; i++) <int>{}];
  final lengths = List.filled(count, Duration.zero);
  for (final i in order) {
    final own = phrases[i].duration;
    int? best;
    for (var k = 0; k < count; k++) {
      final window = windows[k];
      if (window.isNotEmpty && (window.contains(i - 1) || window.contains(i + 1) ||
          lengths[k] + _between + own > longest)) {
        continue;
      }
      if (best == null || lengths[k] < lengths[best]) best = k;
    }
    if (best == null) return null;
    lengths[best] += own + (windows[best].isEmpty ? Duration.zero : _between);
    windows[best].add(i);
  }
  return [for (final window in windows) [...window]..sort()];
}

/// As frases na ordem em que foram ditas, em poucas escutas de tamanho parecido.
///
/// Para quando nada no som se repete: o Whisper entende melhor uma frase junto da
/// que veio antes.
List<Listening> planInOrder(List<TimeRange> phrases, {Duration longest = _longest}) {
  if (phrases.isEmpty) return const [];
  Duration gap(int i) => i == 0 ? Duration.zero : _earlier(phrases[i].start - phrases[i - 1].end, _between);
  var total = Duration.zero;
  for (final (i, phrase) in phrases.indexed) {
    total += gap(i) + phrase.duration;
  }
  final count = (total / longest).ceil();
  // Do tamanho igual para todas até o maior que cabe, para não sobrar uma quase vazia.
  for (var limit = total ~/ count;; limit += const Duration(milliseconds: 500)) {
    limit = _earlier(limit, longest);
    final result = [Listening()];
    for (final (i, phrase) in phrases.indexed) {
      if (i > 0 && result.last.length + gap(i) + phrase.duration > limit) result.add(Listening());
      result.last.add([phrase], silence: gap(i));
    }
    if (result.length <= count || limit == longest) return result;
  }
}

/// Com poucas escutas, a de duas frases antes ainda pode ser a mesma coisa.
List<int> _spread(List<int> window) {
  if (window.length < 4) return window;
  final close = [for (var i = 1; i < window.length; i++) window[i] - window[i - 1]].any((gap) => gap < 3);
  if (!close) return window;
  return [for (var i = 0; i < window.length; i += 2) window[i], for (var i = 1; i < window.length; i += 2) window[i]];
}

extension on Duration {
  double operator /(Duration other) => inMicroseconds / other.inMicroseconds;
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

// Fora da tela principal, para ela não travar num áudio longo.
Future<List<Retake>> _findRetakes(List<CaptionWord> words, List<TimeRange> speech, List<Restart> hints) =>
    Isolate.run(() => findRetakes(words, speech, hints: hints));

/// Ouve a gravação toda, com [listen] fazendo cada escuta, e separa as frases
/// faladas de novo. [hints] são os lugares em que o som parece recomeçar.
///
/// Com [known], as repetições já foram achadas antes: as que saíram do vídeo não
/// são ouvidas outra vez, e só o texto do resto é escrito.
///
/// Onde o som se repete muito e o texto não confirma, [careful] ouve de novo.
/// Cada escuta tem no máximo [longest]: o que cabe de uma vez no Whisper.
Future<Heard> hear(Float32List samples, List<TimeRange> speech, List<Restart> hints, {
  List<Retake>? known,
  required Listen listen,
  Listen? careful,
  Duration longest = _longest,
  required void Function(int part, int parts) onPart,
  required void Function(double progress) onProgress,
}) async {
  var done = 0, planned = 0;
  Future<List<RecognizedCue>> run(List<Listening> listenings, [Listen? other]) async {
    planned += listenings.length;
    final cues = <RecognizedCue>[];
    for (final listening in listenings) {
      onPart(done + 1, planned);
      onProgress(done / planned);
      final heard = listening.byPiece(
        await (other ?? listen)(listening.sound(samples), (progress) => onProgress((done + progress) / planned)), speech: speech);
      cues.addAll([for (final (:piece, :cue) in heard) _fit(cue, piece, speech)]);
      done++;
    }
    return inOrder(cues, (cue) => cue.start);
  }

  if (known != null) {
    final out = [for (final retake in known) if (retake.removed) retake.range];
    final kept = [for (final retake in known) if (!retake.removed) retake.range];
    speech = [
      for (final range in speechOutside(speech, out))
        if (range.duration >= const Duration(milliseconds: 100)) range,
    ];
    // Em silêncio, para as sobras delas não parecerem uma fala perdida.
    samples = Float32List.fromList(samples);
    for (final range in out) {
      samples.fillRange(min(range.start.inMilliseconds * 16, samples.length),
        min(range.end.inMilliseconds * 16, samples.length), 0);
    }
    final phrases = splitPhrases(samples, speech, [for (final range in kept) ...[range.start, range.end]]..sort());
    // Uma repetição que ficou não pode ser ouvida junto da outra vez em que foi dita.
    final cues = speech.isEmpty ? <RecognizedCue>[]
        : await run(kept.isEmpty ? planInOrder(phrases, longest: longest) : planListening(phrases, longest: longest));
    onProgress(1);
    List<SubtitleCueData> inside(TimeRange range) => [
      for (final cue in cues)
        if ([
          for (final word in cue.words)
            if ((word.start + word.end) ~/ 2 >= range.start && (word.start + word.end) ~/ 2 < range.end) word,
        ] case final words when words.isNotEmpty) SubtitleCueData.fromWords(words),
    ];
    return (
      cues: _joinSentences(cuesOutside(cues, kept)),
      retakes: [
        for (final retake in known)
          if (retake.removed) retake
          else if (inside(retake.range) case final better when better.isNotEmpty) retake.copyWith(cues: better)
          else retake,
      ],
    );
  }

  final phrases = splitPhrases(samples, speech, [for (final hint in hints) hint.start]);
  // O som se repete em quase toda frase falada de novo. Se não se repete em lugar
  // nenhum, ela é ouvida em ordem, e o texto ainda é conferido.
  var cues = await run(hints.isEmpty ? planInOrder(phrases, longest: longest) : planListening(phrases, longest: longest));
  Future<List<Retake>> search() => _findRetakes(
    inOrder([for (final cue in cues) ...cue.words], (word) => word.start), speech, hints);
  var retakes = await search();
  final doubts = doubtfulPhrases(phrases, hints, retakes);
  if (doubts.isNotEmpty) {
    final again = await run(planListening(doubts, longest: longest), careful);
    // Se desta vez não se entendeu nada, vale o que já tinha sido ouvido.
    final better = [for (final phrase in doubts) if (cuesWithin(again, phrase).isNotEmpty) phrase];
    cues = inOrder([...cuesOutside(cues, better), for (final phrase in better) ...cuesWithin(again, phrase)],
      (cue) => cue.start);
    final fresh = await search();
    bool overlap(TimeRange a, TimeRange b) => a.start < b.end && a.end > b.start;
    retakes = [
      ...fresh,
      for (final old in retakes) if (!fresh.any((item) => overlap(item.range, old.range))) old,
    ]..sort((a, b) => a.range.start.compareTo(b.range.start));
  }
  onProgress(1);
  return (cues: _joinSentences(cuesOutside(cues, [for (final retake in retakes) retake.range])), retakes: retakes);
}

/// As frases em volta dos lugares em que o som se repete muito e o texto não achou
/// repetição nenhuma: ou é de propósito, ou alguma das duas vezes foi mal entendida.
List<TimeRange> doubtfulPhrases(List<TimeRange> phrases, List<Restart> hints, List<Retake> retakes) {
  bool gone(Duration from, Duration to) => retakes.any((retake) => retake.range.start < to && retake.range.end > from);
  final found = <TimeRange>{};
  for (final hint in hints) {
    final end = hint.start + hint.first.duration;
    if (hint.cost > 0.66 || gone(hint.first.start, hint.first.end) || gone(hint.start, end)) continue;
    found.addAll(phrases.where((phrase) => phrase.start < end && phrase.end > hint.first.start));
  }
  return [...found]..sort((a, b) => a.start.compareTo(b.start));
}

/// Cada frase foi ouvida sozinha, e o Whisper não soube se ela começava ali ou
/// continuava a de antes. Aqui a letra maiúscula segue o ponto: "Depois disso, ele".
List<RecognizedCue> _joinSentences(List<RecognizedCue> cues) {
  final result = <RecognizedCue>[];
  for (final cue in cues) {
    final word = cue.words.first.text, before = result.lastOrNull?.words.last.text;
    final String fixed;
    if (before == null || endsSentence(before) && !before.endsWith('..') && !before.endsWith('…')) {
      fixed = word[0].toUpperCase() + word.substring(1);
    } else {
      fixed = !endsSentence(before) && isSmallWord(word) ? word.toLowerCase() : word;
    }
    result.add(fixed == word || !cue.text.startsWith(word) ? cue : RecognizedCue(start: cue.start, end: cue.end,
      confidence: cue.confidence, text: fixed + cue.text.substring(word.length), words: [
        CaptionWord(start: cue.words.first.start, end: cue.words.first.end, text: fixed), ...cue.words.skip(1),
      ]));
  }
  return result;
}

/// O Whisper conta a pausa como começo da palavra que vem depois dela. Aqui cada
/// palavra vai para dentro da fala, para se saber de que frase ela é.
RecognizedCue _fit(RecognizedCue cue, Piece piece, List<TimeRange> speech) {
  final spoken = _spokenIn(piece, speech);
  if (spoken.isEmpty) return cue;
  final words = fitWords(cue.words, spoken);
  return RecognizedCue(start: words.first.start, end: words.last.end, text: cue.text, confidence: cue.confidence, words: words);
}
