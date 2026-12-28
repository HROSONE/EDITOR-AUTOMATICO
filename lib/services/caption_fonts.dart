/// Fontes de legenda que vão dentro do app. Todas têm licença aberta (SIL OFL,
/// textos em assets/licencas) e foram conferidas com os acentos do português.
enum CaptionFont {
  limpa('Limpa', 'Poppins', 'Poppins-Bold.ttf', bold: true, scale: 0.95),
  forte('Forte', 'Anton', 'Anton-Regular.ttf'),
  alta('Alta', 'Bebas Neue', 'BebasNeue-Regular.ttf', scale: 1.15),
  divertida('Divertida', 'Titan One', 'TitanOne-Regular.ttf', scale: 0.82),
  quadrinhos('Quadrinhos', 'Bangers', 'Bangers-Regular.ttf', scale: 1.2),
  manuscrita('Manuscrita', 'Pacifico', 'Pacifico-Regular.ttf', scale: 1.2);

  const CaptionFont(this.label, this.family, this.fileName, {this.bold = false, this.scale = 1});
  final String label;

  /// Nome gravado dentro do arquivo da fonte; é por ele que o vídeo a encontra.
  final String family;
  final String fileName;
  final bool bold;

  /// Compensa fontes que parecem maiores ou menores no mesmo tamanho.
  final double scale;

  String get asset => 'assets/fontes/$fileName';

  static CaptionFont fromName(Object? name) =>
      values.firstWhere((font) => font.name == name, orElse: () => limpa);

  /// Aparência no vídeo final. Os tamanhos são para a altura 288 que o FFmpeg
  /// usa como referência ao ler um SRT.
  String forceStyle({required bool portrait}) {
    final size = ((portrait ? 16.0 : 20.0) * scale).toStringAsFixed(1);
    return 'FontName=$family,FontSize=$size,Bold=${bold ? 1 : 0},'
        'PrimaryColour=&H00FFFFFF,OutlineColour=&H00000000,BorderStyle=1,'
        'Outline=${portrait ? '1.3' : '1.6'},Shadow=0,Alignment=2,'
        'MarginL=24,MarginR=24,MarginV=${portrait ? 62 : 20}';
  }
}
