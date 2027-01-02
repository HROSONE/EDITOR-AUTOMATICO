import 'dart:typed_data';

/// Uma voz disponível para narrar roteiros com o Gemini 3.8 TTS.
class TtsVoice {
  const TtsVoice({
    required this.id,
    required this.name,
    required this.trait,
    this.category = 'Narradores',
    this.description = '',
    this.fromLibrary = false,
  });

  /// ID exato enviado para a API (nome da voz pronta ou ID `voice_...` da biblioteca).
  final String id;
  final String name;
  final String trait;
  final String category;
  final String description;
  final bool fromLibrary;

  String get subtitle => description.isNotEmpty ? description : trait;
}

/// Categorias exibidas nos filtros de seleção de voz.
const ttsVoiceCategories = <String>[
  'Todas',
  'Narradores',
  'Energia',
  'Calmas',
  'Firmes',
  'Expressivas',
  'Biblioteca',
];

/// Estilo de interpretação da narração.
class TtsStyle {
  const TtsStyle(this.id, this.label, this.instruction);

  final String id;
  final String label;
  final String instruction;

  static const presets = <TtsStyle>[
    TtsStyle('normal', 'Natural', ''),
    TtsStyle('animado', 'Animado', 'energetic, upbeat, enthusiastic Brazilian Portuguese narrator'),
    TtsStyle('calmo', 'Calmo', 'calm, warm, relaxed storytelling tone in Brazilian Portuguese'),
    TtsStyle('serio', 'Sério', 'serious, clear, confident news presenter tone in Brazilian Portuguese'),
    TtsStyle('suspense', 'Suspense', 'dramatic, tense, suspenseful storytelling tone in Brazilian Portuguese'),
    TtsStyle('sussurro', 'Sussurro', 'whispered, intimate, quiet tone in Brazilian Portuguese'),
    TtsStyle('epico', 'Épico', 'deep, cinematic, epic documentary narrator in Brazilian Portuguese'),
  ];

  static TtsStyle byId(String? id) =>
      presets.firstWhere((style) => style.id == id, orElse: () => presets.first);
}

/// As 30 vozes de estúdio do Gemini 3.8 TTS disponíveis direto no app, organizadas por categoria.
const defaultTtsVoices = <TtsVoice>[
  // Narradores
  TtsVoice(id: 'Charon', name: 'Charon', category: 'Narradores', trait: 'Informativo e claro'),
  TtsVoice(id: 'Rasalgethi', name: 'Rasalgethi', category: 'Narradores', trait: 'Narrador didático'),
  TtsVoice(id: 'Orus', name: 'Orus', category: 'Narradores', trait: 'Firme e profundo'),
  TtsVoice(id: 'Gacrux', name: 'Gacrux', category: 'Narradores', trait: 'Madura e segura'),
  TtsVoice(id: 'Sadaltager', name: 'Sadaltager', category: 'Narradores', trait: 'Especialista'),

  // Energia
  TtsVoice(id: 'Puck', name: 'Puck', category: 'Energia', trait: 'Animado e dinâmico'),
  TtsVoice(id: 'Fenrir', name: 'Fenrir', category: 'Energia', trait: 'Empolgado e forte'),
  TtsVoice(id: 'Laomedeia', name: 'Laomedeia', category: 'Energia', trait: 'Vibrante e animada'),
  TtsVoice(id: 'Sadachbia', name: 'Sadachbia', category: 'Energia', trait: 'Viva e energética'),
  TtsVoice(id: 'Zephyr', name: 'Zephyr', category: 'Energia', trait: 'Brilhante e leve'),
  TtsVoice(id: 'Autonoe', name: 'Autonoe', category: 'Energia', trait: 'Alegre e clara'),

  // Calmas
  TtsVoice(id: 'Umbriel', name: 'Umbriel', category: 'Calmas', trait: 'Tranquila'),
  TtsVoice(id: 'Algieba', name: 'Algieba', category: 'Calmas', trait: 'Macia e envolvente'),
  TtsVoice(id: 'Despina', name: 'Despina', category: 'Calmas', trait: 'Aveludada e calma'),
  TtsVoice(id: 'Achernar', name: 'Achernar', category: 'Calmas', trait: 'Doce e suave'),
  TtsVoice(id: 'Vindemiatrix', name: 'Vindemiatrix', category: 'Calmas', trait: 'Gentil e acolhedora'),
  TtsVoice(id: 'Sulafat', name: 'Sulafat', category: 'Calmas', trait: 'Calorosa e serena'),
  TtsVoice(id: 'Aoede', name: 'Aoede', category: 'Calmas', trait: 'Suave e solta'),

  // Firmes
  TtsVoice(id: 'Kore', name: 'Kore', category: 'Firmes', trait: 'Firme e marcante'),
  TtsVoice(id: 'Iapetus', name: 'Iapetus', category: 'Firmes', trait: 'Nítida e direta'),
  TtsVoice(id: 'Erinome', name: 'Erinome', category: 'Firmes', trait: 'Limpa e articulada'),
  TtsVoice(id: 'Alnilam', name: 'Alnilam', category: 'Firmes', trait: 'Sério e firme'),
  TtsVoice(id: 'Schedar', name: 'Schedar', category: 'Firmes', trait: 'Equilibrada'),
  TtsVoice(id: 'Pulcherrima', name: 'Pulcherrima', category: 'Firmes', trait: 'Direta e presente'),

  // Expressivas
  TtsVoice(id: 'Leda', name: 'Leda', category: 'Expressivas', trait: 'Jovem e expressiva'),
  TtsVoice(id: 'Callirrhoe', name: 'Callirrhoe', category: 'Expressivas', trait: 'Descontraída'),
  TtsVoice(id: 'Enceladus', name: 'Enceladus', category: 'Expressivas', trait: 'Sussurrada e íntima'),
  TtsVoice(id: 'Algenib', name: 'Algenib', category: 'Expressivas', trait: 'Rouca e dramática'),
  TtsVoice(id: 'Achird', name: 'Achird', category: 'Expressivas', trait: 'Amigável'),
  TtsVoice(id: 'Zubenelgenubi', name: 'Zubenelgenubi', category: 'Expressivas', trait: 'Casual e natural'),
];

/// Divide um roteiro longo em partes que preservam parágrafos e frases inteiras.
List<String> splitScriptForTts(String text, {int maxChars = 2500}) {
  final cleaned = text.replaceAll('\r\n', '\n').trim();
  if (cleaned.isEmpty) return const [];
  if (cleaned.length <= maxChars) return [cleaned];

  final chunks = <String>[];
  final buffer = StringBuffer();

  void flush() {
    final part = buffer.toString().trim();
    if (part.isNotEmpty) chunks.add(part);
    buffer.clear();
  }

  for (final paragraph in cleaned.split(RegExp(r'\n{2,}'))) {
    final p = paragraph.trim();
    if (p.isEmpty) continue;
    if (buffer.isNotEmpty && buffer.length + 2 + p.length <= maxChars) {
      buffer.write('\n\n$p');
      continue;
    }
    if (p.length <= maxChars) {
      flush();
      buffer.write(p);
      continue;
    }
    // Parágrafo maior que o limite: quebra por frases.
    for (final sentence in p.split(RegExp(r'(?<=[.!?…])\s+'))) {
      final s = sentence.trim();
      if (s.isEmpty) continue;
      if (buffer.isNotEmpty && buffer.length + 1 + s.length <= maxChars) {
        buffer.write(' $s');
      } else if (s.length <= maxChars) {
        flush();
        buffer.write(s);
      } else {
        // Frase gigantesca sem pontuação: quebra por palavras.
        flush();
        for (final word in s.split(RegExp(r'\s+'))) {
          if (buffer.isNotEmpty && buffer.length + 1 + word.length > maxChars) flush();
          if (buffer.isNotEmpty) buffer.write(' ');
          buffer.write(word);
        }
      }
    }
  }
  flush();
  return chunks;
}

/// Junta vários áudios WAV PCM (como os de 24 kHz mono 16 bits do Gemini TTS)
/// em um único arquivo WAV contínuo.
Uint8List joinWavBytes(List<Uint8List> wavs) {
  if (wavs.isEmpty) return Uint8List(0);
  if (wavs.length == 1) return wavs.first;

  Uint8List? headerTemplate;
  int? dataSizeOffset;
  final pcmParts = <Uint8List>[];
  var totalPcm = 0;

  for (final wav in wavs) {
    final range = _findWavData(wav);
    if (range == null) {
      // Formato inesperado: devolve o primeiro sem corromper.
      return wavs.first;
    }
    if (headerTemplate == null) {
      headerTemplate = Uint8List.fromList(wav.sublist(0, range.start));
      dataSizeOffset = range.sizeOffset;
    }
    final pcm = wav.sublist(range.start, range.end);
    pcmParts.add(pcm);
    totalPcm += pcm.length;
  }

  final out = Uint8List(headerTemplate!.length + totalPcm);
  out.setRange(0, headerTemplate.length, headerTemplate);
  var cursor = headerTemplate.length;
  for (final part in pcmParts) {
    out.setRange(cursor, cursor + part.length, part);
    cursor += part.length;
  }
  final view = ByteData.sublistView(out);
  if (out.length >= 8) {
    view.setUint32(4, out.length - 8, Endian.little);
  }
  if (dataSizeOffset != null && dataSizeOffset + 4 <= out.length) {
    view.setUint32(dataSizeOffset, totalPcm, Endian.little);
  }
  return out;
}

({int start, int end, int sizeOffset})? _findWavData(Uint8List bytes) {
  if (bytes.length < 44) return null;
  if (String.fromCharCodes(bytes.sublist(0, 4)) != 'RIFF' ||
      String.fromCharCodes(bytes.sublist(8, 12)) != 'WAVE') {
    return null;
  }
  final view = ByteData.sublistView(bytes);
  var offset = 12;
  while (offset + 8 <= bytes.length) {
    final chunkId = String.fromCharCodes(bytes.sublist(offset, offset + 4));
    final chunkSize = view.getUint32(offset + 4, Endian.little);
    final dataStart = offset + 8;
    if (chunkId == 'data') {
      final dataEnd = (dataStart + chunkSize).clamp(dataStart, bytes.length);
      return (start: dataStart, end: dataEnd, sizeOffset: offset + 4);
    }
    offset = dataStart + chunkSize + (chunkSize.isOdd ? 1 : 0);
  }
  return null;
}

/// Duração aproximada de leitura em voz alta (cerca de 14 caracteres/s em português).
Duration estimateNarrationDuration(String text) {
  final chars = text.trim().length;
  if (chars == 0) return Duration.zero;
  return Duration(milliseconds: (chars / 14 * 1000).round());
}
