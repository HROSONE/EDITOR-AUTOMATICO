import 'edit_timeline.dart';

/// Pela hora de [start]. O que começa junto fica como estava, o que o `sort` não
/// garante: numa lista comprida, ele troca os empatados de lugar.
List<T> inOrder<T>(List<T> items, Duration Function(T item) start) => [
  for (final (_, item) in [...items.indexed]..sort((a, b) {
    final apart = start(a.$2).compareTo(start(b.$2));
    return apart != 0 ? apart : a.$1 - b.$1;
  })) item,
];

/// Uma palavra e a hora em que ela é falada.
class CaptionWord {
  const CaptionWord({required this.start, required this.end, required this.text});
  final Duration start;
  final Duration end;
  final String text;

  Map<String, Object> toJson() => {'s': start.inMilliseconds, 'e': end.inMilliseconds, 't': text};
  factory CaptionWord.fromJson(Map<String, dynamic> json) => CaptionWord(
    start: Duration(milliseconds: json['s'] as int),
    end: Duration(milliseconds: json['e'] as int),
    text: json['t'] as String,
  );

  @override
  String toString() => '$text(${start.inMilliseconds}-${end.inMilliseconds})';
}

/// Um pedaço de palavra do Whisper. [mark] é a hora medida pelo alinhamento fino
/// do motor (cai no fim do pedaço); [start] e [end] são a estimativa comum dele.
class SpokenPiece {
  const SpokenPiece({required this.text, required this.start, required this.end, required this.mark});
  final String text;
  final Duration start;
  final Duration end;
  final Duration mark;
}

/// Junta os pedaços de cada trecho em palavras, com a hora de cada uma.
///
/// O fim de uma palavra é a marca do último pedaço dela que tem letra, e a
/// seguinte começa ali: no teste com uma voz de tempos conhecidos isso errou
/// menos de 0,1 segundo quase sempre. Um trecho em que os pedaços não batem com o
/// texto volta vazio.
List<List<CaptionWord>> wordsBySegment(List<({String text, List<SpokenPiece> pieces})> segments) {
  final letters = RegExp(r'[\p{L}\p{N}]', unicode: true);
  const far = Duration(milliseconds: 1500);
  final result = <List<CaptionWord>>[];
  Duration? previous;
  for (final segment in segments) {
    final times = <({Duration start, Duration end})>[];
    for (final piece in segment.pieces) {
      if (piece.text.startsWith('[_') || piece.text.trim().isEmpty) continue;
      final measured = piece.mark > Duration.zero && (piece.mark - piece.end).abs() < far;
      final end = measured ? piece.mark : piece.end;
      final sounds = letters.hasMatch(piece.text);
      if (times.isEmpty || piece.text.startsWith(' ')) {
        // Longe demais da anterior, a palavra não pode ter começado logo depois dela.
        final before = times.isEmpty ? previous : times.last.end;
        final start = measured && before != null && before <= end && end - before < far ? before : piece.start;
        times.add((start: start, end: end < start ? start : end));
      } else if (sounds && end > times.last.end) {
        times.add((start: times.removeLast().start, end: end));
      }
      previous = times.last.end;
    }
    final words = splitWords(segment.text);
    result.add(times.length != words.length ? const [] : [
      for (final (i, word) in words.indexed) CaptionWord(start: times[i].start, end: times[i].end, text: word),
    ]);
  }
  return result;
}

List<String> splitWords(String text) => text.split(RegExp(r'\s+')).where((word) => word.isNotEmpty).toList();

/// Reparte [words] entre [start] e [end] pelo tamanho de cada uma, pulando as
/// pausas quando [speech] diz onde elas estão. É o plano B para legendas sem
/// tempo por palavra: as das versões antigas e as que foram reescritas.
List<CaptionWord> spreadWords(List<String> words, Duration start, Duration end, List<TimeRange> speech) {
  if (words.isEmpty) return const [];
  var spans = [
    for (final range in speech)
      if (range.start < end && range.end > start)
        TimeRange(range.start > start ? range.start : start, range.end < end ? range.end : end),
  ];
  if (spans.isEmpty) spans = [TimeRange(start, end)];
  final total = spans.fold(Duration.zero, (sum, span) => sum + span.duration);
  final weights = [for (final word in words) word.length + 1];
  final sum = weights.reduce((a, b) => a + b);

  Duration at(double part, {required bool closing}) {
    var left = total * part;
    for (final span in spans) {
      if (left < span.duration || (closing && left == span.duration)) return span.start + left;
      left -= span.duration;
    }
    return spans.last.end;
  }

  final result = <CaptionWord>[];
  var done = 0;
  for (var i = 0; i < words.length; i++) {
    final from = at(done / sum, closing: false);
    done += weights[i];
    result.add(CaptionWord(start: from, end: at(done / sum, closing: true), text: words[i]));
  }
  return result;
}

/// Tempos para uma legenda corrigida: as palavras que continuam iguais ficam com
/// o tempo que tinham, e só as trocadas dividem o espaço entre elas.
List<CaptionWord> retimeWords(List<CaptionWord> old, String text, Duration start, Duration end, List<TimeRange> speech) {
  final words = splitWords(text);
  if (old.isEmpty) return spreadWords(words, start, end, speech);
  final shortest = old.length < words.length ? old.length : words.length;
  var head = 0;
  while (head < shortest && _same(old[head].text, words[head])) {
    head++;
  }
  var tail = 0;
  while (tail < shortest - head && _same(old[old.length - 1 - tail].text, words[words.length - 1 - tail])) {
    tail++;
  }
  final changed = words.sublist(head, words.length - tail);
  final replaced = old.sublist(head, old.length - tail);
  var middle = const <CaptionWord>[];
  if (changed.length == replaced.length) {
    middle = [
      for (var i = 0; i < changed.length; i++)
        CaptionWord(start: replaced[i].start, end: replaced[i].end, text: changed[i]),
    ];
  } else if (changed.isNotEmpty) {
    if (replaced.isNotEmpty) {
      middle = spreadWords(changed, replaced.first.start, replaced.last.end, speech);
    } else {
      // Palavra a mais: ela divide o tempo com a vizinha.
      final near = head > 0 ? old[head - 1] : old[head];
      final shared = head > 0 ? [words[head - 1], ...changed] : [...changed, words[head]];
      final spread = spreadWords(shared, near.start, near.end, speech);
      if (head > 0) {
        head--;
      } else {
        tail--;
      }
      middle = spread;
    }
  }
  return [
    for (var i = 0; i < head; i++) CaptionWord(start: old[i].start, end: old[i].end, text: words[i]),
    ...middle,
    for (var i = tail; i > 0; i--)
      CaptionWord(start: old[old.length - i].start, end: old[old.length - i].end, text: words[words.length - i]),
  ];
}

bool _same(String a, String b) => plainWord(a) == plainWord(b);

/// Só as letras e os números, para comparar palavras.
String plainWord(String word) => word.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

bool endsSentence(String word) => RegExp(r'[.!?…]["”’)]*$').hasMatch(word);
bool _endsClause(String word) => RegExp(r'[,;:]$').hasMatch(word);

/// Junta as palavras em legendas de até [maxLetters] letras, divididas onde a
/// fala respira e do tamanho mais parecido possível, para não sobrar palavra
/// sozinha.
List<List<CaptionWord>> groupPhrases(List<CaptionWord> words, {int maxLetters = 38}) {
  const breath = Duration(milliseconds: 450);
  final sentences = <List<CaptionWord>>[];
  for (final word in words) {
    if (sentences.isEmpty || endsSentence(sentences.last.last.text) ||
        word.start - sentences.last.last.end > breath) {
      sentences.add([word]);
    } else {
      sentences.last.add(word);
    }
  }
  // Uma frase de uma palavra só ("Sim.") acompanha a vizinha, se couber.
  for (var i = 0; i < sentences.length; i++) {
    if (sentences[i].length > 1 || sentences.length == 1) continue;
    final previous = i > 0 ? sentences[i - 1] : null;
    if (previous != null && _letters(previous) + _letters(sentences[i]) < maxLetters &&
        sentences[i].first.start - previous.last.end <= const Duration(milliseconds: 900)) {
      previous.addAll(sentences.removeAt(i));
      i--;
    }
  }
  return [for (final sentence in sentences) ..._balanced(sentence, maxLetters)];
}

int _letters(List<CaptionWord> words) =>
    words.fold(0, (sum, word) => sum + word.text.length) + words.length - 1;

List<List<CaptionWord>> _balanced(List<CaptionWord> words, int maxLetters) {
  if (_letters(words) <= maxLetters) return [words];
  final pieces = (_letters(words) / maxLetters).ceil();
  final ideal = _letters(words) / pieces;
  // cost[i]: o melhor jeito de dividir as i primeiras palavras.
  final cost = List.filled(words.length + 1, double.infinity)..[0] = 0;
  final from = List.filled(words.length + 1, 0);
  for (var end = 1; end <= words.length; end++) {
    for (var start = end - 1; start >= 0; start--) {
      final letters = _letters(words.sublist(start, end));
      if (letters > maxLetters && start < end - 1) break;
      var here = (letters - ideal) * (letters - ideal);
      if (end - start == 1) here += 400;
      if (end < words.length) {
        final next = words[end].start - words[end - 1].end;
        if (_endsClause(words[end - 1].text)) here -= 60;
        if (next > const Duration(milliseconds: 180)) here -= 60;
        if (_small(words[end - 1].text)) here += 50;
      }
      if (cost[start] + here < cost[end]) {
        cost[end] = cost[start] + here;
        from[end] = start;
      }
    }
  }
  final result = <List<CaptionWord>>[];
  for (var end = words.length; end > 0; end = from[end]) {
    result.insert(0, words.sublist(from[end], end));
  }
  return result;
}

/// "de", "que", "um": palavras que ficam melhor no começo da próxima legenda.
bool _small(String word) => const {
  'a', 'o', 'e', 'as', 'os', 'um', 'uma', 'de', 'do', 'da', 'dos', 'das', 'em', 'no', 'na', 'nos', 'nas',
  'por', 'pra', 'pro', 'para', 'com', 'que', 'se', 'ao', 'à', 'é', 'ou', 'mas', 'sem',
}.contains(word.toLowerCase());

/// Grupos de até [count] palavras, sem atravessar o fim de uma frase.
List<List<CaptionWord>> groupByCount(List<CaptionWord> words, int count) {
  final result = <List<CaptionWord>>[];
  for (final word in words) {
    if (result.isEmpty || result.last.length >= count || endsSentence(result.last.last.text) ||
        word.start - result.last.last.end > const Duration(milliseconds: 450)) {
      result.add([word]);
    } else {
      result.last.add(word);
    }
  }
  return result;
}
