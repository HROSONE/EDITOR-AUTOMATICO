/// Do texto escrito até os sons da fala: tira o que não se lê, arruma números,
/// devolve acentos esquecidos e separa em frases. Vem do Script Lab, da
/// Mentoria Jarvis (`locutor.js` e `voz.js`).
library;

import 'dart:math';

import 'speech_style.dart';

/// Um pedaço da fala, com o jeito dele.
class SpeechPiece {
  const SpeechPiece(this.style, this.text);
  final SpeechStyle style;
  final String text;
}

const _marks = {
  '\u0300': 'aàeèiìoòuùAÀEÈIÌOÒUÙ',
  '\u0301': 'aáeéiíoóuúAÁEÉIÍOÓUÚyýcć',
  '\u0302': 'aâeêiîoôuûAÂEÊIÎOÔUÛ',
  '\u0303': 'aãeẽiĩoõuũnñAÃEẼIĨOÕUŨNÑ',
  '\u0308': 'aäeëiïoöuüAÄEËIÏOÖUÜ',
  '\u0327': 'cçCÇ',
};
final _split = {for (final MapEntry(key: mark, value: pairs) in _marks.entries)
  for (var i = 0; i < pairs.length; i += 2) pairs[i + 1]: '${pairs[i]}$mark'};
final _join = {for (final MapEntry(:key, :value) in _split.entries) value: key};
final _joinable = RegExp('[a-zA-Z][\u0300-\u0303\u0308\u0327]');

/// Letra e acento separados ("ã" vira "a" e til), que é como a voz aprendeu.
String splitAccents(String text) => text.split('').map((c) => _split[c] ?? c).join();

/// O contrário: alguns teclados e sites mandam a letra e o acento soltos.
String joinAccents(String text) => text.replaceAllMapped(_joinable, (m) => _join[m[0]] ?? m[0]!);

String _plain(String text) => splitAccents(text).replaceAll(RegExp('[\u0300-\u036f]'), '').toLowerCase().trim();

final _word = RegExp(r'\p{L}+', unicode: true);
final _says = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// Palavra de fora, do jeito que a gente fala.
const _foreign = {
  'script': 'iscripti', 'lab': 'lébi', 'app': 'épi', 'ok': 'oquei', 'youtube': 'iutubi', 'short': 'chórti',
  'shorts': 'chórtis', 'online': 'onláini', 'link': 'linqui', 'site': 'sáiti',
};

const _short = {'dr': 'doutor', 'dra': 'doutora', 'sr': 'senhor', 'sra': 'senhora', 'prof': 'professor', 'profa': 'professora'};
const _units = {
  'km/h': ('quilômetro por hora', 'quilômetros por hora'), 'km': ('quilômetro', 'quilômetros'), 'm': ('metro', 'metros'),
  'cm': ('centímetro', 'centímetros'), 'mm': ('milímetro', 'milímetros'), 'kg': ('quilo', 'quilos'), 'g': ('grama', 'gramas'),
  'mg': ('miligrama', 'miligramas'), 'l': ('litro', 'litros'), 'ml': ('mililitro', 'mililitros'),
  '°c': ('grau', 'graus'), 'ºc': ('grau', 'graus'), '°': ('grau', 'graus'),
};
const _number = r'\d+(?: (?:vírgula|ponto) \d+)?';

/// Escreve por extenso o que a voz leria errado ou cortaria no meio.
String readable(String text) {
  var t = joinAccents(text)
    .replaceAll(RegExp('[*_#~`|<>"“”„«»\u200b-\u200f\ufe0f]'), '')
    .replaceAll(RegExp('[\u2190-\u2bff\u{1f000}-\u{1faff}]', unicode: true), ' ')
    .replaceAll('\u00a0', ' ')
    .replaceAll(RegExp(r'\s*[(\[]\s*'), ', ').replaceAll(RegExp(r'\s*[)\]](?=\s*[.,!?;:…])'), '')
    .replaceAll(RegExp(r'\s*[)\]]\s*'), ', ')
    .replaceAll(RegExp(r'[ \t]+[-–—]+[ \t]+'), ', ').replaceAll(RegExp(r'^[ \t]*[-–—•]+[ \t]*', multiLine: true), '')
    .replaceAll(RegExp(r'^\s*,\s*', multiLine: true), '');
  t = t.replaceAllMapped(RegExp(r'\b(dra?|sra?|profa?)\.', caseSensitive: false), (m) => _short[m[1]!.toLowerCase()]!);
  // 1.500 é um número só.
  t = t.replaceAllMapped(RegExp(r'(?<![\d.,])\d{1,3}(?:\.\d{3})+(?!\d)'), (m) => m[0]!.replaceAll('.', ''));
  t = t.replaceAllMapped(RegExp(r'(\d{1,2})[h:](\d{2})(?!\d)'), (m) => m[2] == '00' ? '${m[1]} horas' : '${m[1]} e ${int.parse(m[2]!)}')
    .replaceAllMapped(RegExp(r'\b(\d{1,2})h\b'), (m) => '${m[1]} ${m[1] == '1' ? 'hora' : 'horas'}');
  t = t.replaceAllMapped(RegExp(r'R\$\s*(\d+),(\d{2})(?!\d)'), (m) {
    final cents = int.parse(m[2]!);
    return '${m[1]} ${m[1] == '1' ? 'real' : 'reais'}${cents == 0 ? '' : ' e $cents ${cents == 1 ? 'centavo' : 'centavos'}'}';
  });
  t = t.replaceAllMapped(RegExp(r'(\d),(?=\d)'), (m) => '${m[1]} vírgula ').replaceAllMapped(RegExp(r'(\d)\.(?=\d)'), (m) => '${m[1]} ponto ');
  t = t.replaceAllMapped(RegExp('R\\\$\\s*($_number)(\\s+(?:milhão|milhões|bilhão|bilhões|trilhão|trilhões))?'),
    (m) => m[2] != null ? '${m[1]}${m[2]} de reais' : '${m[1]} ${m[1] == '1' ? 'real' : 'reais'}');
  t = t.replaceAllMapped(RegExp('(?<!\\d)($_number)\\s?(km/h|km|cm|mm|kg|mg|ml|[°º][cC]|°|m|g|l)(?![\\p{L}\\d²³])', unicode: true, caseSensitive: false), (m) {
    final unit = _units[m[2]!.toLowerCase()]!;
    return '${m[1]} ${m[1] == '1' ? unit.$1 : unit.$2}';
  });
  return t.replaceAll(RegExp(r'[ \t]+'), ' ').replaceAll(RegExp(r' +(?=[,.!?;:])'), '').replaceAll(RegExp(r',(?=[.!?;:])'), '');
}

/// Separa o texto em frases. Uma linha que começa com "triste:" muda o jeito dela.
List<SpeechPiece> speechPieces(String text, SpeechStyle usual) {
  final pieces = <SpeechPiece>[];
  for (final line in readable(text).split('\n')) {
    final named = RegExp(r'^\s*(\p{L}+)\s*:\s*(.*)$', unicode: true).firstMatch(line);
    final chosen = named == null ? null : speechStyles[_plain(named[1]!)];
    final style = chosen ?? usual;
    for (final sentence in RegExp(r'[^.!?…]+[.!?…]*').allMatches((chosen == null ? line : named![2]!).trim())) {
      var rest = sentence[0]!.trim();
      if (!_says.hasMatch(rest)) continue;
      while (rest.length > 220) {
        var cut = rest.lastIndexOf(',', 220);
        if (cut < 60) cut = rest.lastIndexOf(' ', 220);
        if (cut < 1) cut = 220;
        pieces.add(SpeechPiece(style, rest.substring(0, cut + 1).trim()));
        rest = rest.substring(cut + 1).trim();
      }
      if (rest.isNotEmpty) pieces.add(SpeechPiece(style, rest.replaceAll('…', '.')));
    }
  }
  // Frase curtinha sozinha sai ruim: junta com a vizinha do mesmo jeito.
  final joined = <SpeechPiece>[];
  for (final piece in pieces) {
    final last = joined.lastOrNull;
    if (last != null && identical(last.style, piece.style) && min(last.text.length, piece.text.length) < 22 &&
        last.text.length + piece.text.length < 220) {
      joined.last = SpeechPiece(last.style, '${last.text}${RegExp(r'[.!?,;:]$').hasMatch(last.text) ? ' ' : '. '}${piece.text}');
    } else {
      joined.add(piece);
    }
  }
  return joined;
}

/// Verdadeiro quando a pessoa escreveu sem acento nenhum, como muita gente faz no celular.
bool withoutAccents(String text) => !RegExp('[à-ÿ]', caseSensitive: false).hasMatch(joinAccents(text));

/// Quanto tempo de fala um texto dá, mais ou menos, antes de fazer a voz.
Duration speechEstimate(String text, SpeechStyle style) {
  final letters = speechPieces(text, style).fold<double>(0, (sum, piece) => sum + piece.text.length / 15.5 * piece.style.stretch + piece.style.pause);
  return Duration(milliseconds: (letters * 1000).round());
}

/// Põe de volta o acento que falta: "insonia" vira "insônia".
class AccentList {
  const AccentList(this.sure, this.doubtful);
  AccentList.fromJson(List<dynamic> json) : this((json[0] as Map).cast(), (json[1] as Map).cast());

  final Map<String, String> sure;

  /// Existem dos dois jeitos ("ele pratica", "a prática"): só mudam num texto todo sem acento.
  final Map<String, String> doubtful;

  String fix(String text, {required bool bare}) => text.replaceAllMapped(_word, (m) {
    final key = m[0]!.toLowerCase();
    return sure[key] ?? (bare ? doubtful[key] : null) ?? m[0]!;
  });
}

/// Os sons de uma frase, prontos para a voz. [sounds] é o eSpeak NG lendo um trecho.
String speechSounds(String sentence, String Function(String clause) sounds) {
  final clauses = <String>[];
  for (final m in RegExp(r'([^.,!?;:]+)([.,!?;:]*)').allMatches(sentence)) {
    if (!_says.hasMatch(m[1]!)) continue;
    final clause = m[1]!.trim().replaceAllMapped(_word, (w) => _foreign[w[0]!.toLowerCase()] ?? w[0]!);
    clauses.add(sounds(clause).trim().replaceAll('\n', ' ') + (m[2]!.isEmpty ? '' : m[2]![0]));
  }
  return tuneSounds(clauses.join(' '));
}

/// Os últimos acertos entre a pronúncia do eSpeak NG e o que a voz aprendeu.
String tuneSounds(String sounds) => splitAccents(sounds.replaceAll(RegExp(r'\([^)]*\)'), ''))
  .replaceAllMapped(RegExp('([iɪ])(?=[ˈˌ]?[aeouɐɛɔʊ])'), (m) => '${m[1]}ʲ')                  // "rio", "meia"
  .replaceAll(RegExp('o\u0303w(?=\\s)'), 'o\u0303ŋ')                                         // "com ar"
  .replaceAll(RegExp(r'eɪŋ(?=\s*[.,!?;:]|\s*$)'), 'eɪm').replaceAll(RegExp(' +'), ' ').trim() // "porém,"
  .replaceAllMapped(RegExp(r'(ˈ[^\s.,!?;:aeiouɐɛɪɔʊ]*a)[ʊw](?!\p{L}?ː)', unicode: true), (m) => '${m[1]}ːʊ'); // "causa", "alta"

/// Os números que a voz entende: começo, cada som seguido de uma pausa, e fim.
List<int> soundIds(String sounds, Map<String, List<int>> known) => [
  1, 0, for (final sound in sounds.split('')) if (known[sound] case final ids?) ...[...ids, 0], 2];
