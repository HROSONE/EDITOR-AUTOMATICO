/// Fontes de legenda que vão dentro do app. Todas têm licença aberta (SIL OFL,
/// textos em assets/licencas) e foram conferidas com os acentos do português.
enum CaptionFont {
  limpa('Limpa', 'Poppins', 'Poppins-Bold.ttf', bold: true, scale: 0.95,
    emPerSize: 0.56754, ascent: 0.64415, capHeight: 0.70),
  forte('Forte', 'Anton', 'Anton-Regular.ttf',
    emPerSize: 0.5769, ascent: 0.81014, capHeight: 0.86),
  alta('Alta', 'Bebas Neue', 'BebasNeue-Regular.ttf', scale: 1.15,
    emPerSize: 0.76923, ascent: 0.73077, capHeight: 0.70, lineHeight: 1.1),
  divertida('Divertida', 'Titan One', 'TitanOne-Regular.ttf', scale: 0.82,
    emPerSize: 0.87336, ascent: 0.84716, capHeight: 0.70),
  quadrinhos('Quadrinhos', 'Bangers', 'Bangers-Regular.ttf', scale: 1.2,
    emPerSize: 0.56915, ascent: 0.79738, capHeight: 0.72, lineHeight: 1.15),
  manuscrita('Manuscrita', 'Pacifico', 'Pacifico-Regular.ttf', scale: 1.2,
    emPerSize: 0.5168, ascent: 0.76382, capHeight: 0.70, lineHeight: 1.45);

  const CaptionFont(this.label, this.family, this.fileName, {
    this.bold = false, this.scale = 1, required this.emPerSize, required this.ascent,
    required this.capHeight, this.lineHeight = 1.25,
  });
  final String label;

  /// Nome gravado dentro do arquivo da fonte; é por ele que o vídeo a encontra.
  final String family;
  final String fileName;
  final bool bold;

  /// Compensa fontes que parecem maiores ou menores no mesmo tamanho.
  final double scale;

  /// Medidas lidas do arquivo da fonte. O FFmpeg conta o tamanho pela altura
  /// total da linha e a tela do celular pela letra; [emPerSize] converte um no
  /// outro, e [ascent] é a parte dessa altura que fica acima da linha de base.
  final double emPerSize;
  final double ascent;
  final double capHeight;
  final double lineHeight;

  String get asset => 'assets/fontes/$fileName';

  static CaptionFont fromName(Object? name) =>
      values.firstWhere((font) => font.name == name, orElse: () => limpa);
}
