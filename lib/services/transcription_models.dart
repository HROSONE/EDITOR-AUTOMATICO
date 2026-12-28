/// Modelos de transcrição do whisper.cpp que o app sabe baixar.
///
/// O pacote do Whisper só traz os dois menores no catálogo dele. Estes vêm do
/// mesmo repositório oficial, presos à mesma revisão, e o SHA-256 é conferido
/// depois do download.
enum TranscriptionModel {
  grande(
    label: 'Grande',
    description: 'Erra bem menos. Baixa 574 MB uma vez só e demora mais pra transcrever.',
    fileName: 'ggml-large-v3-turbo-q5_0.bin',
    sha256: '394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2',
    bytes: 574041195,
    alignmentPreset: 14,
  ),
  leve(
    label: 'Leve',
    description: 'Baixa 190 MB e é mais rápido, mas erra mais. Use se o grande travar.',
    fileName: 'ggml-small-q5_1.bin',
    sha256: 'ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb',
    bytes: 190085487,
    alignmentPreset: 8,
  );

  const TranscriptionModel({
    required this.label, required this.description, required this.fileName,
    required this.sha256, required this.bytes, required this.alignmentPreset,
  });

  static const _revision = '5359861c739e955e79d9a303bcbc70fb988958b1';

  final String label;
  final String description;
  final String fileName;
  final String sha256;
  final int bytes;

  /// Número deste modelo na lista do whisper.cpp (whisper_alignment_heads_preset),
  /// que ele usa para medir a hora de cada palavra.
  final int alignmentPreset;

  Uri get uri => Uri.parse(
      'https://huggingface.co/ggerganov/whisper.cpp/resolve/$_revision/$fileName');

  int get megabytes => (bytes / 1000000).round();

  static TranscriptionModel? fromName(Object? name) {
    for (final model in values) {
      if (model.name == name) return model;
    }
    return null;
  }
}
