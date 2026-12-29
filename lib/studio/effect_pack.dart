import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'effect_list.dart';

/// Os efeitos sonoros neste celular. O pacote vem da internet uma vez só, porque
/// a atualização pequena do app leva o código e não leva arquivos.
class EffectPack extends ChangeNotifier {
  EffectPack({this.directory, this.url = _address, this.size = effectPackSize, this.sum = effectPackSha256});

  static const _address = String.fromEnvironment('EFFECTS_URL',
    defaultValue: 'https://raw.githubusercontent.com/HROSONE/EDITOR-AUTOMATICO/main/efeitos/$effectPackFile');

  final Directory? directory;
  final String url;
  final int size;
  final String sum;

  HttpClient? _http;
  bool _gone = false;

  /// Verdadeiro quando os sons já estão no celular.
  bool ready = false;

  /// De 0 a 1 enquanto baixa; nulo parado.
  double? progress;
  String? problem;

  Future<Directory> _folder() async =>
    directory ?? Directory('${(await getApplicationSupportDirectory()).path}/efeitos');
  Future<File> _pack() async => File('${(await _folder()).path}/$effectPackFile');

  void _tell() {
    if (!_gone) notifyListeners();
  }

  /// Deixa os sons prontos, baixando se for a primeira vez.
  Future<void> prepare() async {
    if (ready || progress != null) return;
    progress = 0;
    problem = null;
    _tell();
    File? partial;
    final http = _http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final pack = await _pack();
      // O pacote só ganha o nome certo depois de conferido.
      if (await pack.exists() && await pack.length() == size) {
        ready = true;
        return;
      }
      await pack.parent.create(recursive: true);
      partial = File('${pack.path}.baixando');
      final request = await http.getUrl(Uri.parse(url));
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) throw HttpException('HTTP ${response.statusCode}');
      final out = partial.openWrite();
      var received = 0, shown = 0;
      try {
        await out.addStream(response.timeout(const Duration(seconds: 30)).map((chunk) {
          received += chunk.length;
          final percent = received * 100 ~/ size;
          if (percent != shown) {
            shown = percent;
            progress = (received / size).clamp(0.0, 1.0);
            _tell();
          }
          return chunk;
        }));
      } finally {
        await out.close();
      }
      if (received != size || '${await sha256.bind(partial.openRead()).first}' != sum) {
        throw const FormatException('Os sons chegaram com defeito. Tente de novo.');
      }
      await partial.rename(pack.path);
      ready = true;
    } on FormatException catch (error) {
      problem = error.message;
    } on FileSystemException {
      problem = 'Não consegui guardar os sons. Veja se há espaço no celular.';
    } on Object {
      problem = 'Não deu para baixar os sons. Confira a internet e tente de novo.';
    } finally {
      http.close(force: true);
      progress = null;
      if (partial != null && await partial.exists()) await partial.delete();
      _tell();
    }
  }

  /// Um dos sons, num arquivo MP3 que quem pediu pode mudar de lugar.
  Future<File> take(SoundEffect effect) async {
    final pack = await (await _pack()).open();
    try {
      await pack.setPosition(effect.offset);
      final bytes = await pack.read(effect.length);
      if (bytes.length != effect.length) throw const FormatException('O som não está inteiro.');
      final folder = Directory('${(await _folder()).path}/avulsos');
      await folder.create(recursive: true);
      return await File('${folder.path}/${effect.id}.mp3').writeAsBytes(bytes, flush: true);
    } finally {
      await pack.close();
    }
  }

  @override
  void dispose() {
    _gone = true;
    _http?.close(force: true);
    super.dispose();
  }
}
