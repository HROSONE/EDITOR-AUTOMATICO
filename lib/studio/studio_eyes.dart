import 'dart:typed_data';

import '../services/gemini.dart';

/// Quem olha as fotos do vídeo. Nos testes, alguém de mentira.
abstract class StudioEyes {
  /// Verdadeiro se a pessoa tem a chave e deixou mandar fotos.
  Future<bool> get open;
  Future<List<Focus?>> look(List<Uint8List> photos);
  void cancel();
}

/// O Gemini, com a chave da pessoa.
class GeminiEyes implements StudioEyes {
  Gemini? _gemini;

  @override
  Future<bool> get open async {
    final settings = await GeminiSettings.load();
    return settings.hasKey && settings.pictures == true;
  }

  @override
  Future<List<Focus?>> look(List<Uint8List> photos) async {
    final gemini = _gemini = Gemini((await GeminiSettings.load()).key);
    try {
      return await gemini.look(photos);
    } finally {
      gemini.close();
      _gemini = null;
    }
  }

  @override
  void cancel() => _gemini?.close();
}
