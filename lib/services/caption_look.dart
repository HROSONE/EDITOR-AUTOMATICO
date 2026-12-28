import 'dart:math';
import 'dart:ui';

import 'caption_fonts.dart';
import 'caption_words.dart';
import 'edit_timeline.dart';

/// Jeito de a legenda aparecer. A prévia e o vídeo final usam as mesmas contas,
/// então o que se vê na tela é o que sai no arquivo.
enum CaptionStyle {
  frase('Frase', 'A frase inteira, parada.', size: 1, lines: 3),
  animada('Animada', 'As palavras vão pulando na tela conforme são faladas.', size: 1.25),
  duas('Duas palavras', 'Duas palavras grandes por vez.', size: 2, count: 2),
  uma('Uma palavra', 'Uma palavra bem grande por vez.', size: 2.7, count: 1),
  karaoke('Karaokê', 'A palavra falada fica amarela e cresce.', size: 1.35, space: 0.5);

  const CaptionStyle(this.label, this.description,
    {required this.size, this.count, this.lines = 2, this.space = 0.27});
  final String label;
  final String description;

  /// Tamanho em relação à frase comum.
  final double size;

  /// Palavras por vez; nulo quando segue as frases.
  final int? count;
  final int lines;

  /// Espaço entre as palavras, em relação ao tamanho da letra.
  final double space;

  static CaptionStyle fromName(Object? name) =>
      values.firstWhere((style) => style.name == name, orElse: () => frase);
}

/// Onde fica o meio da legenda, de 0 a 1 na largura e na altura do vídeo.
class CaptionPlace {
  const CaptionPlace(this.x, this.y);
  final double x;
  final double y;

  static const top = CaptionPlace(0.5, 0.14);
  static const middle = CaptionPlace(0.5, 0.5);
  static CaptionPlace bottom(Size video) => CaptionPlace(0.5, video.height > video.width ? 0.76 : 0.88);

  /// Aceita só o que [toText] escreveu; qualquer outra coisa vira o lugar padrão.
  static CaptionPlace? fromText(Object? text) {
    if (text is! String) return null;
    final parts = text.split(';').map(double.tryParse).toList();
    if (parts.length != 2 || parts.any((v) => v == null || !v.isFinite || v < 0 || v > 1)) return null;
    return CaptionPlace(parts[0]!, parts[1]!);
  }

  String toText() => '${x.toStringAsFixed(4)};${y.toStringAsFixed(4)}';

  @override
  bool operator ==(Object other) => other is CaptionPlace && other.x == x && other.y == y;
  @override
  int get hashCode => Object.hash(x, y);
}

class CaptionLook {
  const CaptionLook({this.font = CaptionFont.limpa, this.style = CaptionStyle.frase, this.place});
  final CaptionFont font;
  final CaptionStyle style;

  /// Nulo é embaixo, o lugar de costume.
  final CaptionPlace? place;
}

class PlacedWord {
  const PlacedWord({required this.word, required this.visual, required this.width, required this.grown});
  final CaptionWord word;

  /// Meio da palavra na tela, em pontos do vídeo.
  final Offset visual;
  final double width;

  /// Quanto ela cresce quando é falada, no karaokê.
  final double grown;
}

/// Um quadro de legenda: as palavras que ficam juntas na tela.
class CaptionBlock {
  const CaptionBlock({required this.start, required this.end, required this.words,
    required this.fontSize, required this.outline, required this.bounds});
  final Duration start;
  final Duration end;
  final List<PlacedWord> words;
  final double fontSize;
  final double outline;
  final Rect bounds;
}

typedef WordLook = ({double opacity, double scale, double yellow});

const captionYellow = Color(0xFFFFE100);
const _popFrom = 0.6;
const _popOver = 1.12;
const _popUp = 100;
const _popDown = 80;
const _fade = 60;
const _grow = 90;

/// Largura de um texto na fonte escolhida, para uma letra de tamanho 1.
typedef MeasureText = double Function(String text, CaptionFont font);

/// Distribui as legendas num vídeo de tamanho [video].
List<CaptionBlock> layoutCaptions({
  required List<SubtitleCueData> cues, required CaptionLook look, required Size video,
  required MeasureText measure, List<TimeRange> speech = const [],
}) {
  final style = look.style;
  final phrases = [
    for (final cue in cues)
      cue.words.isNotEmpty ? cue.words : spreadWords(splitWords(cue.text), cue.start, cue.end, speech),
  ].where((words) => words.isNotEmpty).toList();
  final groups = style.count == null ? phrases
      : groupByCount([for (final phrase in phrases) ...phrase], style.count!);

  // Palavras que caíram num corte ficam com tempo zero; cada uma ganha um pouco.
  const minimum = Duration(milliseconds: 80);
  final timed = <List<CaptionWord>>[];
  var last = const Duration(days: -1);
  for (final group in groups) {
    final words = <CaptionWord>[];
    for (final word in group) {
      final start = word.start < last + minimum ? last + minimum : word.start;
      words.add(CaptionWord(start: start, end: word.end < start + minimum ? start + minimum : word.end, text: word.text));
      last = start;
    }
    timed.add(words);
  }

  final place = look.place ?? CaptionPlace.bottom(video);
  final portrait = video.height > video.width;
  final base = video.height * (portrait ? 16 : 20) / 288 * look.font.scale * look.font.emPerSize;
  final edge = min(video.width, video.height) * 0.04;
  final widest = video.width * 0.875;
  final result = <CaptionBlock>[];
  for (var g = 0; g < timed.length; g++) {
    final words = timed[g];
    final start = words.first.start;
    var end = words.last.end;
    if (g + 1 < timed.length) {
      final next = timed[g + 1].first.start;
      // Sem piscar entre uma legenda e outra quando a fala é seguida.
      if (end > next || next - end < const Duration(milliseconds: 350)) end = next;
    }

    var size = base * style.size;
    final widths = [for (final word in words) measure(word.text, look.font)];
    final longest = widths.reduce(max);
    if (longest * size > widest) size = widest / longest;
    var lines = _wrap(widths, style.space, widest / size);
    while (lines.length > style.lines && size > base * 0.75) {
      size *= 0.94;
      lines = _wrap(widths, style.space, widest / size);
    }

    final lineHeight = size * look.font.lineHeight;
    double lineWidth(List<int> line) =>
        line.fold(0.0, (sum, i) => sum + widths[i] * size) + (line.length - 1) * style.space * size;
    final blockWidth = lines.map(lineWidth).reduce(max);
    final blockHeight = lineHeight * lines.length;
    double inside(double center, double extent, double total) => extent + 2 * edge >= total
        ? total / 2 : center.clamp(edge + extent / 2, total - edge - extent / 2).toDouble();
    final center = Offset(
      inside(place.x * video.width, blockWidth, video.width),
      inside(place.y * video.height, blockHeight, video.height),
    );
    final placed = <PlacedWord>[];
    for (final (row, line) in lines.indexed) {
      var x = center.dx - lineWidth(line) / 2;
      final y = center.dy + (row - (lines.length - 1) / 2) * lineHeight;
      for (final i in line) {
        final width = widths[i] * size;
        placed.add(PlacedWord(
          word: words[i], visual: Offset(x + width / 2, y), width: width,
          // Cresce o quanto der sem encostar nas vizinhas.
          grown: min(1.24, 1 + 2 * (style.space - 0.18) * size / width),
        ));
        x += width + style.space * size;
      }
    }
    result.add(CaptionBlock(
      start: start, end: end, words: placed, fontSize: size,
      outline: video.height * (portrait ? 1.3 : 1.6) / 288 * pow(size / base, 0.6),
      bounds: Rect.fromCenter(center: center, width: blockWidth, height: blockHeight),
    ));
  }
  return result;
}

/// Quebra em linhas de larguras parecidas, com o menor número de linhas.
List<List<int>> _wrap(List<double> widths, double space, double limit) {
  List<List<int>> fill(double limit) {
    final lines = <List<int>>[];
    var used = 0.0;
    for (var i = 0; i < widths.length; i++) {
      if (lines.isEmpty || used + space + widths[i] > limit) {
        lines.add([i]);
        used = widths[i];
      } else {
        lines.last.add(i);
        used += space + widths[i];
      }
    }
    return lines;
  }

  final count = fill(limit).length;
  var low = widths.reduce(max);
  var high = max(limit, low);
  if (fill(low).length <= count) return fill(low);
  for (var i = 0; i < 20; i++) {
    final middle = (low + high) / 2;
    if (fill(middle).length <= count) {
      high = middle;
    } else {
      low = middle;
    }
  }
  return fill(high);
}

/// Como uma palavra aparece no instante [at].
WordLook lookAt(CaptionStyle style, CaptionBlock block, PlacedWord placed, Duration at) {
  switch (style) {
    case CaptionStyle.frase:
      return (opacity: 1, scale: 1, yellow: 0);
    case CaptionStyle.karaoke:
      final since = (at - placed.word.start).inMilliseconds;
      final left = (_spokenUntil(block, placed) - at).inMilliseconds;
      final amount = min(since / _grow, left / _grow + 1).clamp(0.0, 1.0);
      return (opacity: 1, scale: 1 + (placed.grown - 1) * amount, yellow: amount);
    case CaptionStyle.animada:
    case CaptionStyle.duas:
    case CaptionStyle.uma:
      final from = style == CaptionStyle.animada ? placed.word.start : block.start;
      final since = (at - from).inMilliseconds;
      if (since < 0) return (opacity: 0, scale: _popFrom, yellow: 0);
      final scale = since < _popUp
          ? _popFrom + (_popOver - _popFrom) * since / _popUp
          : _popOver - (_popOver - 1) * min(1, (since - _popUp) / _popDown);
      return (opacity: min(1, since / _fade), scale: scale, yellow: 0);
  }
}

/// No karaokê a palavra segue acesa até a próxima, ou até um instante depois da
/// voz parar.
Duration _spokenUntil(CaptionBlock block, PlacedWord placed) {
  final index = block.words.indexOf(placed);
  final next = index + 1 < block.words.length ? block.words[index + 1].word.start : block.end;
  return next - placed.word.end < const Duration(milliseconds: 250) ? next : placed.word.end;
}

/// Escreve as legendas no formato ASS, uma linha por palavra.
String writeAss(List<CaptionBlock> blocks, CaptionLook look, Size video) {
  final font = look.font;
  final out = StringBuffer()
    ..writeln('[Script Info]')
    ..writeln('ScriptType: v4.00+')
    ..writeln('PlayResX: ${video.width.round()}')
    ..writeln('PlayResY: ${video.height.round()}')
    ..writeln('WrapStyle: 2')
    ..writeln('ScaledBorderAndShadow: yes')
    ..writeln()
    ..writeln('[V4+ Styles]')
    ..writeln('Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, '
        'Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, '
        'Alignment, MarginL, MarginR, MarginV, Encoding')
    ..writeln('Style: L,${font.family},40,&H00FFFFFF,&H00FFFFFF,&H00000000,&H00000000,'
        '${font.bold ? -1 : 0},0,0,0,100,100,0,0,1,2,0,5,0,0,0,1')
    ..writeln()
    ..writeln('[Events]')
    ..writeln('Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text');
  String percent(double scale) {
    final value = (scale * 100).toStringAsFixed(1);
    return '\\fscx$value\\fscy$value';
  }

  for (final block in blocks) {
    final size = block.fontSize / font.emPerSize;
    for (final placed in block.words) {
      final from = look.style == CaptionStyle.animada && placed.word.start > block.start
          ? placed.word.start : block.start;
      if (block.end <= from) continue;
      final y = placed.visual.dy + block.fontSize * font.capHeight / 2 - size * (font.ascent - 0.5);
      final tags = StringBuffer('\\pos(${placed.visual.dx.toStringAsFixed(1)},${y.toStringAsFixed(1)})'
          '\\fs${size.toStringAsFixed(1)}\\bord${block.outline.toStringAsFixed(1)}');
      switch (look.style) {
        case CaptionStyle.frase:
          break;
        case CaptionStyle.karaoke:
          final on = (placed.word.start - from).inMilliseconds;
          final off = (_spokenUntil(block, placed) - from).inMilliseconds;
          tags.write('\\t($on,${on + _grow},${percent(placed.grown)}\\1c${_assColor(captionYellow)})');
          tags.write('\\t($off,${off + _grow},${percent(1)}\\1c&HFFFFFF&)');
        case CaptionStyle.animada:
        case CaptionStyle.duas:
        case CaptionStyle.uma:
          tags.write('\\fad($_fade,0)${percent(_popFrom)}'
              '\\t(0,$_popUp,${percent(_popOver)})\\t($_popUp,${_popUp + _popDown},${percent(1)})');
      }
      out.writeln('Dialogue: 0,${_assTime(from)},${_assTime(block.end)},L,,0,0,0,,{$tags}${_assText(placed.word.text)}');
    }
  }
  return out.toString();
}

String _assColor(Color color) {
  String hex(double channel) => (channel * 255).round().toRadixString(16).padLeft(2, '0').toUpperCase();
  return '&H${hex(color.b)}${hex(color.g)}${hex(color.r)}&';
}

String _assTime(Duration value) {
  final hundredths = (value.inMilliseconds / 10).round();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${hundredths ~/ 360000}:${two(hundredths ~/ 6000 % 60)}:${two(hundredths ~/ 100 % 60)}.${two(hundredths % 100)}';
}

/// Chaves e barras são comandos no ASS; no texto viram sinais parecidos.
String _assText(String text) => text
    .replaceAll(r'\', '/').replaceAll('{', '(').replaceAll('}', ')').replaceAll(RegExp(r'\s+'), ' ');
