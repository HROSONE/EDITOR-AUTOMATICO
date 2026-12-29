import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

/// Dados gravados na montagem do app (tool/ e .github/workflows/android.yml).
class AppBuild {
  static const version = String.fromEnvironment('APP_VERSION', defaultValue: 'teste');
  static const number = int.fromEnvironment('APP_BUILD');

  /// Impressão digital da parte do app que só muda com um instalador novo.
  static const base = String.fromEnvironment('APP_BASE');
  static const updateUrl = String.fromEnvironment('UPDATE_URL',
      defaultValue: 'https://github.com/HROSONE/EDITOR-AUTOMATICO/releases/latest/download/atualizacao.json');

  /// O instalador da versão mais nova, para mandar a outra pessoa. Vai o link e
  /// não o app deste celular, que não leva junto as atualizações pequenas.
  static const installerUrl = 'https://github.com/HROSONE/EDITOR-AUTOMATICO/releases/latest/download/editor-automatico.apk';
}

class AppUpdate {
  const AppUpdate({
    required this.build, required this.version, required this.notes, required this.page,
    required this.partial, this.url, this.sha256 = '', this.bytes = 0, this.codeSha256 = '',
  });
  final int build;
  final String version;
  final String notes;

  /// Página com o instalador completo, para quando só a parte nova não basta.
  final String page;
  final bool partial;
  final Uri? url;
  final String sha256;
  final int bytes;
  final String codeSha256;

  String get size => (bytes / 1000000).toStringAsFixed(1).replaceAll('.', ',');
}

/// Atualiza o app baixando só o código dele, uns poucos MB, em vez do
/// instalador inteiro.
///
/// O código fica na pasta privada do app e entra em uso na próxima abertura,
/// por android_config/MainActivity.kt. É lá que uma atualização que não abre é
/// descartada e o app volta sozinho para a versão do instalador.
class AppUpdater {
  AppUpdater({this.client, this.directory, this.currentBuild = AppBuild.number,
    this.currentBase = AppBuild.base, String? abi, String? manifestUrl})
      : abi = abi ?? Abi.current().toString(),
        manifestUrl = manifestUrl ?? AppBuild.updateUrl;

  final HttpClient? client;
  final Directory? directory;
  final int currentBuild;
  final String currentBase;
  final String abi;
  final String manifestUrl;

  Future<Directory> _folder() async {
    final folder = directory ?? Directory('${(await getApplicationSupportDirectory()).path}/atualizacao');
    await folder.create(recursive: true);
    return folder;
  }

  /// Avisa ao lado Android que esta versão abriu direito.
  Future<void> confirmRunning() async {
    if (currentBuild == 0) return;
    final folder = await _folder();
    await File('${folder.path}/confirmada').writeAsString('$currentBuild', flush: true);
  }

  Future<AppUpdate?> check() async {
    if (currentBuild == 0 || manifestUrl.isEmpty) return null;
    final body = utf8.decode(await _get(Uri.parse(manifestUrl), limit: 100000));
    final update = parse(body);
    if (update == null || !update.partial) return update;
    final failed = File('${(await _folder()).path}/recusada');
    if (await failed.exists() && (await failed.readAsString()).trim() == '${update.build}') return null;
    return update;
  }

  AppUpdate? parse(String body) {
    final json = jsonDecode(body);
    if (json is! Map || json['build'] is! int || (json['build'] as int) <= currentBuild) return null;
    final files = json['codigo'];
    final file = files is Map ? files[abi] : null;
    final partial = currentBase.isNotEmpty && json['base'] == currentBase && file is Map;
    return AppUpdate(
      build: json['build'] as int,
      version: '${json['versao'] ?? ''}',
      notes: '${json['novidades'] ?? ''}',
      page: '${json['pagina'] ?? ''}',
      partial: partial,
      url: partial ? Uri.parse(manifestUrl).resolve('${file['arquivo']}') : null,
      sha256: partial ? '${file['sha256']}' : '',
      bytes: partial ? file['bytes'] as int : 0,
      codeSha256: partial ? '${file['sha256Codigo']}' : '',
    );
  }

  /// Baixa, confere e deixa a atualização pronta para a próxima abertura.
  Future<void> download(AppUpdate update, {void Function(double progress)? onProgress}) async {
    final url = update.url;
    if (!update.partial || url == null) throw StateError('Esta versão precisa do instalador completo.');
    final packed = await _get(url, limit: update.bytes + 1, onBytes: (received) {
      if (update.bytes > 0) onProgress?.call((received / update.bytes).clamp(0.0, 1.0).toDouble());
    });
    if (packed.length != update.bytes || sha256.convert(packed).toString() != update.sha256) {
      throw StateError('A atualização chegou com defeito. Tente de novo.');
    }
    final code = gzip.decode(packed);
    if (sha256.convert(code).toString() != update.codeSha256) {
      throw StateError('A atualização chegou com defeito. Tente de novo.');
    }
    final folder = await _folder();
    final file = File('${folder.path}/codigo-${update.build}.so');
    await file.writeAsBytes(code, flush: true);
    for (final name in ['confirmada', 'tentativas', 'recusada']) {
      final old = File('${folder.path}/$name');
      if (await old.exists()) await old.delete();
    }
    // Trocar este arquivo de uma vez só é o que ativa a versão nova: se faltar
    // bateria antes disto, o app continua na versão atual.
    final pointer = File('${folder.path}/ativa.tmp');
    await pointer.writeAsString('${update.build}\n$currentBase\n${update.codeSha256}\n', flush: true);
    await pointer.rename('${folder.path}/ativa');
    await for (final entry in folder.list()) {
      final name = entry.uri.pathSegments.last;
      // A versão em uso agora continua aberta mesmo apagada; o Android só
      // libera o espaço quando o app fecha.
      if (entry is File && name.startsWith('codigo-') && name != 'codigo-${update.build}.so') {
        await entry.delete();
      }
    }
  }

  Future<List<int>> _get(Uri url, {required int limit, void Function(int received)? onBytes}) async {
    final http = client ?? (HttpClient()..connectionTimeout = const Duration(seconds: 15));
    try {
      final request = await http.getUrl(url);
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) throw HttpException('HTTP ${response.statusCode}', uri: url);
      final bytes = <int>[];
      await for (final chunk in response) {
        bytes.addAll(chunk);
        if (bytes.length > limit) throw const FormatException('Arquivo maior do que o esperado.');
        onBytes?.call(bytes.length);
      }
      return bytes;
    } finally {
      if (client == null) http.close();
    }
  }
}
