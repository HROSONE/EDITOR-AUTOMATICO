import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import 'app_updater.dart';

class InstallerCancelled implements Exception {
  const InstallerCancelled();
}

/// Baixa o instalador da versão mais nova, para mandar o arquivo a outra pessoa.
///
/// O instalador que está neste celular não serve: quem atualizou só o código
/// ainda tem nele a versão antiga.
class AppInstaller {
  AppInstaller({this.directory, this.manifestUrl = AppBuild.updateUrl});

  final Directory? directory;
  final String manifestUrl;
  final HttpClient _http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
    _http.close(force: true);
  }

  /// Devolve o arquivo já conferido. Fica guardado só o da versão mais nova.
  Future<File> fetch({void Function(int received, int total)? onProgress}) async {
    final folder = directory ?? Directory('${(await getTemporaryDirectory()).path}/instalador');
    File? partial;
    try {
      final manifest = jsonDecode(await utf8.decodeStream(await _open(Uri.parse(manifestUrl)))) as Map;
      final info = manifest['instalador'];
      if (info is! Map) throw const FormatException('A versão publicada não diz qual é o instalador.');
      final bytes = info['bytes'] as int, sum = '${info['sha256']}';
      final version = '${manifest['versao']}'.replaceAll(RegExp('[^0-9A-Za-z.-]'), '');
      await folder.create(recursive: true);
      // É com este nome que ele chega à outra pessoa, e só com .apk no fim o Android instala.
      final ready = File('${folder.path}/editor-automatico-$version.apk');
      await for (final entry in folder.list()) {
        if (entry is File && entry.path != ready.path) await entry.delete();
      }
      if (await ready.exists()) {
        if (await ready.length() == bytes && '${await sha256.bind(ready.openRead()).first}' == sum) return ready;
        await ready.delete();
      }
      partial = File('${folder.path}/baixando');
      final response = await _open(Uri.parse(manifestUrl).resolve('${info['arquivo']}'));
      final out = partial.openWrite();
      var received = 0;
      try {
        await out.addStream(response.map((chunk) {
          received += chunk.length;
          onProgress?.call(received, bytes);
          return chunk;
        }));
      } finally {
        await out.close();
      }
      if (received != bytes || '${await sha256.bind(partial.openRead()).first}' != sum) {
        throw const FileSystemException('O arquivo chegou com defeito. Tente de novo.');
      }
      if (_cancelled) throw const InstallerCancelled();
      return await partial.rename(ready.path);
    } on Object {
      if (partial != null && await partial.exists()) await partial.delete();
      if (_cancelled) throw const InstallerCancelled();
      rethrow;
    } finally {
      _http.close(force: true);
    }
  }

  Future<HttpClientResponse> _open(Uri url) async {
    final request = await _http.getUrl(url);
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) throw HttpException('HTTP ${response.statusCode}', uri: url);
    return response;
  }
}
