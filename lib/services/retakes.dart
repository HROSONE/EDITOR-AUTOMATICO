import 'dart:math';
import 'dart:typed_data';

import 'caption_words.dart';
import 'edit_timeline.dart';
import 'sound_print.dart';

/// Uma frase que foi falada de novo logo depois: a tentativa que veio antes.
class Retake {
  const Retake({required this.range, required this.cues, required this.again,
    required this.sure, required this.removed, this.chosen = false, this.style = false});

  factory Retake.fromJson(Map<String, dynamic> json) => Retake(
    range: TimeRange.fromJson(json),
    cues: [
      for (final item in json['cues'] as List) SubtitleCueData.fromJson(Map<String, dynamic>.from(item as Map)),
    ],
    again: json['again'] as String,
    sure: json['sure'] == true,
    removed: json['removed'] == true,
    // A versão 0.8.0 não anotava isto e não cortava na dúvida.
    chosen: json['chosen'] as bool? ?? (json['sure'] == true) != (json['removed'] == true),
    style: json['style'] == true,
  );

  static List<Retake> listFromJson(Object? json) => [
    if (json is List)
      for (final item in json) Retake.fromJson(Map<String, dynamic>.from(item as Map)),
  ];

  /// Do começo da tentativa até a hora em que a pessoa recomeça.
  final TimeRange range;

  /// O que foi dito na tentativa, para a legenda voltar se ela for mantida.
  final List<SubtitleCueData> cues;

  /// O que foi dito no lugar dela.
  final String again;

  /// Falso quando o app ficou na dúvida. Ele corta também, mas avisa.
  final bool sure;
  final bool removed;

  /// A pessoa tocou em Manter ou em Tirar.
  final bool chosen;

  /// Não é uma repetição: saiu porque o estilo escrito pela pessoa pediu.
  final bool style;

  String get text => cues.map((cue) => cue.text).join(' ');

  Retake copyWith({List<SubtitleCueData>? cues, bool? removed, bool? chosen}) => Retake(
    range: range, cues: cues ?? this.cues, again: again, sure: sure, removed: removed ?? this.removed,
    chosen: chosen ?? this.chosen, style: style);

  Map<String, Object> toJson() => {
    ...range.toJson(), 'cues': [for (final cue in cues) cue.toJson()],
    'again': again, 'sure': sure, 'removed': removed, 'chosen': chosen,
    if (style) 'style': true,
  };
}

/// Um lugar em que o som recomeça igual a pouco antes. Falta conferir o texto.
class Restart {
  const Restart({required this.first, required this.start, this.cost = 1});

  /// A fala da primeira vez, sem a pausa do fim.
  final TimeRange first;

  /// Quando a pessoa recomeça.
  final Duration start;

  /// O quanto o som das duas vezes difere, como em [SoundPrint.find].
  final double cost;
}

const _frame = Duration(milliseconds: 10);
int _at(Duration time) => time.inMilliseconds ~/ 10;

/// Procura pelo som os lugares em que alguém parou e recomeçou a frase.
///
/// O Whisper, quando ouve as duas vezes juntas, costuma engolir a que deu errado e
/// escrever a frase uma vez só. O som diz onde separar uma da outra. Quem decide se
/// foi repetição é o texto, em [findRetakes].
List<Restart> findRestarts(Float32List samples, List<TimeRange> speech) {
  if (speech.isEmpty) return const [];
  final voiced = <int>[
    for (final range in speech)
      for (var i = _at(range.start); i < _at(range.end); i++) i,
  ];
  final spoken = voiced.toSet();
  final print = SoundPrint(samples, spoken.contains);
  voiced.removeWhere((frame) => frame >= print.length);
  // Onde a fala volta depois de uma pausa, mesmo curta.
  final starts = <int>[
    for (final (i, range) in speech.indexed)
      if (i == 0 || range.start - speech[i - 1].end >= const Duration(milliseconds: 150)) _at(range.start),
  ];
  List<int> between(int from, int to, [int? count]) {
    final low = _lowerBound(voiced, from);
    var high = _lowerBound(voiced, to);
    if (count != null) high = min(high, low + count);
    return high > low ? voiced.sublist(low, high) : const [];
  }

  final found = <({int from, int start, double cost})>[];
  for (final start in starts.skip(1)) {
    int? from;
    var to = 0;
    var cost = 1.0;
    for (final (length, limit) in const [(45, 0.78), (70, 0.80), (100, 0.82)]) {
      final query = between(start, start + length * 2, length);
      if (query.length < 45) continue;
      // De trás para a frente: vale a vez mais perto desta.
      var low = max(from ?? 0, start - 1500);
      while (true) {
        final place = between(low, start);
        if (place.length < query.length * 0.55) break;
        final match = print.find(query, place);
        if (match.cost > limit) break;
        cost = match.cost;
        // Outra vez só conta depois do fim desta, senão seria a mesma, torta.
        if (from == null || match.from >= to - 5) (from, to) = (match.from, match.to);
        low = match.to - 5;
      }
    }
    // Uma tentativa que parou nas primeiras palavras, ou que voltou mudando a
    // frase: só o comecinho é igual, então ela tem que ser curta e vir logo antes.
    if (from == null) {
      final query = between(start, start + 40, 20);
      for (final earlier in starts.reversed) {
        if (earlier >= start) continue;
        final take = between(earlier, start);
        if (take.length > 300) break;
        if (query.length < 20 || take.length < 20 || start - take.last < 25) continue;
        final match = print.find(query, between(earlier, earlier + 40, 40), anchored: true);
        if (match.cost < 0.80) {
          from = earlier;
          cost = match.cost;
          break;
        }
      }
    }
    if (from == null) continue;
    found.add((from: _snap(from, starts, between, samples), start: start, cost: cost));
  }

  final result = <Restart>[];
  for (final item in found) {
    final take = between(item.from, item.start);
    if (take.length < 12) continue;
    result.add(Restart(first: TimeRange(_frame * item.from, _frame * (take.last + 1)), start: _frame * item.start,
      cost: item.cost));
  }
  return result;
}

/// Leva o começo achado para o começo de uma fala, se houver um perto, ou para o
/// ponto mais baixo do som em volta, para o corte não pegar uma sílaba.
int _snap(int from, List<int> starts, List<int> Function(int, int, [int?]) between, Float32List samples) {
  for (final start in starts.reversed) {
    if (start > from + 25) continue;
    if (start >= from || between(start, from).length <= 25) return start;
    break;
  }
  var best = from;
  var lowest = double.infinity;
  for (var frame = max(0, from - 8); frame <= from + 4; frame++) {
    var energy = 0.0;
    for (var i = frame * 160 - 80; i < frame * 160 + 80; i++) {
      if (i >= 0 && i < samples.length) energy += samples[i] * samples[i];
    }
    if (energy < lowest) {
      lowest = energy;
      best = frame;
    }
  }
  return best;
}

int _lowerBound(List<int> sorted, int value) {
  var low = 0, high = sorted.length;
  while (low < high) {
    final middle = (low + high) >> 1;
    if (sorted[middle] < value) {
      low = middle + 1;
    } else {
      high = middle;
    }
  }
  return low;
}

/// Procura no texto as frases que a pessoa começou de novo. [hints] são os
/// lugares em que o som também se repete.
///
/// Vai do fim para o começo: o que vem depois já está limpo quando uma tentativa é
/// comparada com ele. Assim três tentativas seguidas saem uma por uma, e voltar
/// duas frases atrás também aparece.
List<Retake> findRetakes(List<CaptionWord> words, List<TimeRange> speech, {List<Restart> hints = const []}) {
  final said = [for (final word in words) if (plainWord(word.text).isNotEmpty) word];
  final spoken = [for (final word in said) _spoken(word.text)];
  final silence = [
    for (final (i, word) in said.indexed) i == 0 ? const Duration(days: 1) : _silence(said[i - 1], word, speech),
  ];
  // Onde uma frase pode começar: 3 depois de uma pausa, 2 depois de um ponto, 1
  // depois de uma vírgula ou numa palavrinha com maiúscula.
  final edges = [
    for (final (i, word) in said.indexed)
      if (silence[i] >= _stop) 3
      else if (endsSentence(said[i - 1].text)) 2
      else if (_endsClause(said[i - 1].text) ||
          _small(spoken[i]) && RegExp(r'^["“(]*\p{Lu}', unicode: true).hasMatch(word.text)) 1
      else 0,
  ];
  /// O quanto o som das duas vezes difere, ou nada se ele não se repete ali.
  double? sound(int from, int end) {
    bool near(Duration a, Duration b) => (a - b).abs() <= const Duration(milliseconds: 250);
    final first = _startOf(said[from], speech), again = _startOf(said[end], speech);
    final costs = [for (final hint in hints) if (near(hint.first.start, first) && near(hint.start, again)) hint.cost];
    return costs.isEmpty ? null : costs.reduce(min);
  }

  final gone = List.filled(said.length, false);
  final result = <Retake>[];
  // Primeiro só o que começa e recomeça numa frase nova. Depois o resto.
  for (final edge in const [2, 0]) {
    final left = [for (var i = 0; i < said.length; i++) if (!gone[i]) i];
    // O que fica depois de [end].
    final kept = <int>[];
    var end = left.length;
    while (end > 1) {
      kept.insert(0, left[--end]);
      while (end > 0) {
        final start = kept.first;
        if (edges[start] < edge) break;
        var sentence = 1;
        while (sentence < kept.length && !_endsClause(said[kept[sentence - 1]].text) &&
            silence[kept[sentence]] < const Duration(milliseconds: 600)) {
          sentence++;
        }
        final again = [for (final i in kept.take(90)) spoken[i]];
        // A tentativa logo depois desta, se já saiu: a primeira vez pode parecer
        // mais com ela do que com o que ficou.
        final next = left[end - 1] + 1;
        final failed = [for (var i = next; i < start; i++) spoken[i]];
        ({int from, double score, bool sure})? best;
        for (var from = end - 1; from >= 0 && end - from <= 60; from--) {
          final first = left[from];
          if (edges[first] < edge) continue;
          final tried = [for (var i = from; i < end; i++) spoken[left[i]]];
          ({double score, bool sure})? against(List<String> again, int start, {bool chain = false}) => matchTake(tried, again, chain: chain,
            sentence: sentence, pause: silence[start], ended: _finished(said[left[end - 1]].text),
            opens: edges[first] > 0 && edges[start] > 0, sound: sound(first, start),
            fresh: first == 0 || _endsClause(said[first - 1].text) || silence[first] >= const Duration(milliseconds: 400));
          final match = against(again, start) ?? (failed.isEmpty ? null : against([...failed, ...again], next, chain: true));
          if (match != null && (best == null || match.score > best.score)) {
            best = (from: from, score: match.score, sure: match.sure);
          }
        }
        if (best == null) break;
        final from = left[best.from];
        final take = [for (var i = from; i < start; i++) said[i]];
        final range = TimeRange(_startOf(take.first, speech), _startOf(said[start], speech));
        for (var i = from; i < start; i++) {
          gone[i] = true;
        }
        result
          ..removeWhere((other) => other.range.start >= range.start && other.range.end <= range.end)
          ..add(Retake(range: range,
            cues: [for (final phrase in groupPhrases(take)) SubtitleCueData.fromWords(phrase)],
            again: [for (final i in kept.take(take.length + 3)) said[i].text].join(' '),
            sure: best.sure, removed: true));
        end = best.from;
      }
    }
  }
  return result..sort((a, b) => a.range.start.compareTo(b.range.start));
}

/// "sete." acabou, "sete..." ficou no meio.
bool _finished(String word) => endsSentence(word) && !RegExp(r'(\.\.|…)["”’)]*$').hasMatch(word);
bool _endsClause(String word) => RegExp(r'[.!?…,;:]["”’)]*$').hasMatch(word);
const _stop = Duration(milliseconds: 150);

/// O silêncio entre duas palavras seguidas.
Duration _silence(CaptionWord a, CaptionWord b, List<TimeRange> speech) {
  var silence = b.start - a.end;
  for (final range in speech) {
    final start = range.start > a.end ? range.start : a.end, end = range.end < b.start ? range.end : b.start;
    if (end > start) silence -= end - start;
  }
  return silence.isNegative ? Duration.zero : silence;
}

/// O começo da fala em que a palavra abre, ou o dela mesma.
Duration _startOf(CaptionWord word, List<TimeRange> speech) {
  for (final range in speech) {
    if ((range.start - word.start).abs() <= const Duration(milliseconds: 120)) return range.start;
  }
  return word.start;
}

/// Decide pelo texto se [first] foi uma tentativa de dizer o que começa em [again].
///
/// Quem erra diz de novo a mesma coisa, às vezes com outras palavras, e o que
/// ficou da primeira vez não faz falta. Quem repete de propósito muda o final:
/// "Ele não tinha luz. Ele não tinha comida."
///
/// [sentence] é quantas palavras vão de [again] até a primeira vírgula ou pausa, e
/// [pause] é o silêncio antes dela. [ended] diz se [first] acaba com ponto, [opens]
/// se as duas estão num começo, [fresh] se antes de [first] a frase tinha acabado
/// e [sound] o quanto o som difere, se ele também se repete. [chain] diz que [again]
/// já é uma tentativa que saiu.
({double score, bool sure})? matchTake(List<String> first, List<String> again, {
  required int sentence, required Duration pause, bool ended = false, bool opens = true, bool fresh = true,
  double? sound, bool chain = false}) {
  if (first.isEmpty || again.isEmpty) return null;
  final n = first.length;
  final hinted = sound != null;
  // Quanto uma palavra vale por outra: "seguindo" e "seguiam" são quase a mesma.
  double alike(int i, int j) => _alike(first[i], again[j], broken: i == n - 1) ? 1
      : _sameRoot(first[i], again[j]) ? 0.7 : 0;
  int run(int i, int j) {
    var count = 0;
    while (count + i < n && count + j < again.length && alike(count + i, count + j) == 1) {
      count++;
    }
    return count;
  }

  final straight = run(0, 0);
  if (n == 1) {
    // "Muito, muito" é de propósito, "ele... ele" não.
    if (!opens || !fresh || straight == 0 || first[0] != again[0]) return null;
    final alone = _joining.contains(first[0]) ? _stop : const Duration(milliseconds: 500);
    return pause >= alone && (sentence > 1 || _joining.contains(first[0])) ? (score: 0.5, sure: false) : null;
  }
  if (straight == n) {
    // No meio de uma frase, ou curtinha e sem pausa, pode ser ênfase: "mais que um
    // carro. Mais que um carro!"
    if ((!opens || !fresh) && (n < 3 || n == sentence)) return null;
    if (n <= 5 && n == sentence && pause < const Duration(milliseconds: 350)) return null;
    return (score: n + 0.5, sure: n > 2);
  }
  if (!opens) return null;
  // Curtinha e sozinha, ela às vezes é mal entendida: "É o final", "No final".
  if (sound != null && sound < 0.7 && n <= 3 && [for (var j = 0; j < min(n, again.length); j++) j].any((j) => alike(n - 1, j) == 1)) {
    return (score: 1, sure: false);
  }
  // As duas vezes começam iguais, fora uma palavrinha.
  var begins = straight;
  // Com só três palavras, a tentativa tem que ter parado no meio e voltar inteira.
  if (straight == 0 && (n >= 4 || n == 3 && !ended && run(0, 1) == n) && again.length > 1) {
    if (_small(again[0])) begins = max(begins, run(0, 1));
    if (_small(first[0])) begins = max(begins, run(1, 0));
  }
  if (begins == 0 && !hinted) return null;

  double weight(int i) => _small(first[i]) ? 0.5 : 1;
  final reach = min(again.length, n + n ~/ 2 + 3);
  // O melhor jeito de achar, em ordem, as palavras da primeira na segunda.
  final table = List.generate(n + 1, (_) => List.filled(reach + 1, 0.0));
  for (var i = n - 1; i >= 0; i--) {
    for (var j = reach - 1; j >= 0; j--) {
      table[i][j] = max(alike(i, j) > 0 ? table[i + 1][j + 1] + weight(i) * alike(i, j) : 0,
        max(table[i + 1][j], table[i][j + 1]));
    }
  }
  final found = List.filled(n, false);
  var reached = 0;
  for (var i = 0, j = 0; i < n && j < reach;) {
    if (alike(i, j) > 0 && table[i][j] == table[i + 1][j + 1] + weight(i) * alike(i, j)) {
      found[i++] = true;
      reached = ++j;
    } else if (table[i][j] == table[i][j + 1]) {
      j++;
    } else {
      i++;
    }
  }
  // "A primeira porta... A segunda porta": uma lista, não um erro.
  final order = first.where(_ordinals.contains).toSet(), other = again.take(reached).where(_ordinals.contains).toSet();
  if (order.isNotEmpty && other.isNotEmpty && order.intersection(other).isEmpty) return null;
  // O mesmo som, que o Whisper entendeu de dois jeitos. Só quem lê a frase de novo
  // chega tão perto: duas frases com o mesmo começo ficam longe disto.
  if (sound != null && sound < 0.5 && straight > 0 && n > 2) return (score: 1, sure: false);

  var total = 0.0;
  for (var i = 0; i < n; i++) {
    total += weight(i);
  }
  final matched = table[0][0], share = matched / total;
  // Sem o mesmo começo, uma palavra em comum é só o assunto que continua.
  if (matched < (begins == 0 ? 2 : 1.5)) return null;
  final take = (score: matched - 0.8 * (total - matched), sure: share >= 0.8);
  // Onde a primeira vez parou: "e subiu para o" ficou no meio.
  var last = n - 1;
  while (last > 0 && !found[last] && _small(first[last])) {
    last--;
  }
  if (found[last] && share >= (hinted && !ended ? 0.5 : hinted || begins >= 2 ? 0.55 : matched >= 5 ? 0.62 : 0.7)) return take;
  if (begins >= 4 && share >= 0.6) return take;
  // Quem acabou de errar costuma errar de novo.
  if (chain && hinted && begins >= 2 && share >= 0.5) return take;
  if (!hinted && pause < _stop || share < 0.55) return null;
  if (last < n - 1 || !ended) return take;
  // Acabou diferente. Se a segunda é bem mais comprida, a primeira ficou no meio.
  if ((hinted && pause >= const Duration(milliseconds: 350) || begins >= 3 && share >= 0.6) && sentence >= n * 1.5) return take;
  return n >= 6 && share >= 0.8 ? take : null;
}

/// Uma palavrinha como "ele", "que" ou "não", que nunca é um nome.
bool isSmallWord(String word) => _joining.contains(_spoken(word)) || _little.contains(_spoken(word));

bool _small(String word) => word.length <= 2 || _joining.contains(word) || _little.contains(word);

bool _sameRoot(String a, String b) {
  final shortest = min(a.length, b.length);
  if (shortest < 5) return false;
  var same = 0;
  while (same < shortest && a[same] == b[same]) {
    same++;
  }
  return same >= max(3, (shortest * 0.6).ceil());
}

final _ordinals = {
  for (final root in ['primeir', 'segund', 'terceir', 'quart', 'quint', 'sext', 'setim', 'oitav', 'non', 'decim', 'ultim'])
    ...['${root}o', '${root}a'],
};

/// Ninguém repete uma destas sozinha de propósito.
const _joining = {
  'a', 'o', 'e', 'as', 'os', 'um', 'uma', 'de', 'do', 'da', 'em', 'no', 'na', 'ele', 'ela', 'eles', 'elas', 'eu',
  'que', 'mas', 'para', 'pra', 'com', 'por', 'quando', 'se', 'so', 'entao', 'ai', 'isso', 'esse', 'essa', 'foi',
};
const _little = {
  'dos', 'das', 'nos', 'nas', 'uns', 'umas', 'era', 'sao', 'esta', 'ta', 'nao', 'num', 'numa', 'seu', 'sua',
  'dele', 'dela', 'ao', 'mais', 'como', 'pelo', 'pela', 'tinha', 'estava', 'estavam', 'muito', 'este',
};

/// O Whisper escreve o mesmo número ora "7", ora "sete".
String _spoken(String word) {
  final plain = plainWord(word).split('').map((letter) => _plain[letter] ?? letter).join();
  final number = int.tryParse(plain);
  return number != null && number >= 0 && number < _numbers.length ? _numbers[number] : plain;
}

const _plain = {'á': 'a', 'à': 'a', 'â': 'a', 'ã': 'a', 'é': 'e', 'ê': 'e', 'í': 'i', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ú': 'u'};

const _numbers = [
  'zero', 'um', 'dois', 'tres', 'quatro', 'cinco', 'seis', 'sete', 'oito', 'nove', 'dez', 'onze', 'doze',
  'treze', 'quatorze', 'quinze', 'dezesseis', 'dezessete', 'dezoito', 'dezenove', 'vinte',
];

/// Iguais, ou quase: o Whisper troca uma letra ou outra ("ele" e "eles"). Na
/// última palavra da tentativa, vale também uma palavra cortada no meio.
bool _alike(String a, String b, {required bool broken}) {
  if (a == b) return true;
  if (broken && a.length >= 2 && b.startsWith(a)) return true;
  // "lê" e "leu".
  if (a.length >= 2 && b.length >= 2 && (a.length - b.length).abs() == 1 && (a.startsWith(b) || b.startsWith(a))) return true;
  final longest = max(a.length, b.length);
  if (longest < 4) return false;
  return _edits(a, b) <= (longest >= 8 ? 2 : 1);
}

int _edits(String a, String b) {
  var row = [for (var j = 0; j <= b.length; j++) j];
  for (var i = 1; i <= a.length; i++) {
    final next = [i];
    for (var j = 1; j <= b.length; j++) {
      next.add(min(min(next[j - 1], row[j]) + 1, row[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)));
    }
    row = next;
  }
  return row.last;
}

/// As legendas do vídeo: as do texto principal mais as das repetições que ficam.
List<SubtitleCueData> visibleCues(List<SubtitleCueData> cues, List<Retake> retakes) => [
  ...cues,
  for (final retake in retakes)
    if (!retake.removed) ...retake.cues,
]..sort((a, b) => a.start.compareTo(b.start));

/// Mantém o que a pessoa já tinha decidido sobre as mesmas repetições.
List<Retake> keepChoices(List<Retake> fresh, List<Retake> old) {
  bool near(Duration a, Duration b) => (a - b).abs() < const Duration(milliseconds: 200);
  return [
    for (final retake in fresh)
      if (old.where((o) => o.chosen && near(o.range.start, retake.range.start) && near(o.range.end, retake.range.end))
          .firstOrNull case final o?)
        retake.copyWith(removed: o.removed, chosen: true)
      else
        retake,
  ];
}

extension RetakeCuts on EditTimeline {
  /// O mesmo plano sem a tentativa em [range].
  EditTimeline withoutRetake(TimeRange range, List<TimeRange> speech, CutPace pace) {
    final area = _area(range, speech, pace);
    return EditTimeline(sourceDuration: sourceDuration, keepRanges: [
      for (final piece in speechOutside(keepRanges, [area]))
        if (piece.duration >= const Duration(milliseconds: 40)) piece,
    ]);
  }

  /// O mesmo plano com a tentativa de volta, já sem as pausas dela.
  EditTimeline withRetake(TimeRange range, List<TimeRange> speech, CutPace pace) {
    final area = _area(range, speech, pace);
    final whole = EditTimeline.fromSpeech(sourceDuration: sourceDuration, speechRanges: speech, pace: pace);
    var result = this;
    for (final piece in whole.keepRanges) {
      final start = piece.start > area.start ? piece.start : area.start;
      final end = piece.end < area.end ? piece.end : area.end;
      if (end > start) result = result.keeping(TimeRange(start, end));
    }
    return result;
  }

  /// O que sai junto com a tentativa: ela, a pausa depois e o respiro antes, sem
  /// encostar no fim da fala anterior nem no começo da que fica.
  static TimeRange _area(TimeRange range, List<TimeRange> speech, CutPace pace) {
    var before = Duration.zero;
    var inside = range.start;
    for (final piece in speech) {
      if (piece.start < range.start) before = piece.end < range.start ? piece.end : range.start;
      if (piece.start < range.end && piece.end > range.start) {
        inside = piece.end < range.end ? piece.end : range.end;
      }
    }
    var start = range.start - pace.leadIn;
    if (start < before + pace.tail) start = before + pace.tail < range.start ? before + pace.tail : range.start;
    if (before == Duration.zero && start.isNegative) start = Duration.zero;
    var end = range.end - pace.leadIn;
    if (end < inside) end = inside;
    return TimeRange(start, end);
  }
}

/// Os cortes das pausas e das repetições, para um ritmo.
EditTimeline planCuts({required Duration sourceDuration, required List<TimeRange> speech, required CutPace pace,
  required List<Retake> retakes}) {
  var timeline = EditTimeline.fromSpeech(sourceDuration: sourceDuration, speechRanges: speech, pace: pace);
  for (final retake in retakes) {
    if (retake.removed) timeline = timeline.withoutRetake(retake.range, speech, pace);
  }
  return timeline;
}

/// As pausas cortadas, sem as que saíram junto com uma repetição.
List<TimeRange> removedPauses(EditTimeline timeline, List<Retake> retakes) => [
  for (final range in timeline.removedRanges)
    if (!retakes.any((r) => r.removed && r.range.start < range.end && r.range.end > range.start &&
        range.end - r.range.start > const Duration(milliseconds: 200) && range.start < r.range.end - const Duration(milliseconds: 200)))
      range,
];

typedef RetakeState = ({EditTimeline timeline, List<SubtitleCueData> cues, List<Retake> retakes});

/// Tira ou traz de volta a repetição [index], com a legenda dela.
RetakeState switchRetake(RetakeState state, int index,
  {required bool removed, required List<TimeRange> speech, required CutPace pace}) {
  final retake = state.retakes[index];
  if (retake.removed == removed) return state;
  bool inside(SubtitleCueData cue) => cue.start >= retake.range.start && cue.start < retake.range.end;
  final cues = removed
      ? [for (final cue in state.cues) if (!inside(cue)) cue]
      : ([...state.cues, ...retake.cues]..sort((a, b) => a.start.compareTo(b.start)));
  // Uma correção feita no texto enquanto ela estava no vídeo não se perde.
  final own = removed ? [for (final cue in state.cues) if (inside(cue)) cue] : retake.cues;
  return (
    timeline: removed
        ? state.timeline.withoutRetake(retake.range, speech, pace)
        : state.timeline.withRetake(retake.range, speech, pace),
    cues: cues,
    retakes: [
      for (final (i, item) in state.retakes.indexed)
        i == index ? item.copyWith(removed: removed, chosen: true, cues: own.isEmpty ? retake.cues : own) : item,
    ],
  );
}
