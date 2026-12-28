import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:editor_automatico/services/app_updater.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory folder;
  late HttpServer server;
  late Map<String, List<int>> served;
  final code = List<int>.generate(200000, (i) => (i * 7) % 251);
  final packed = gzip.encode(code);

  String manifest({int build = 12, String base = 'b1', String? sha}) => jsonEncode({
    'build': build, 'versao': '0.5.1', 'base': base, 'novidades': 'Teste', 'pagina': 'https://exemplo.invalid',
    'codigo': {'android_arm64': {
      'arquivo': 'codigo.gz', 'bytes': packed.length,
      'sha256': sha ?? '${sha256.convert(packed)}', 'sha256Codigo': '${sha256.convert(code)}',
    }},
  });

  AppUpdater updater() => AppUpdater(directory: folder, currentBuild: 10, currentBase: 'b1', abi: 'android_arm64',
    manifestUrl: 'http://127.0.0.1:${server.port}/atualizacao.json');

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('atualizacao');
    served = {'/codigo.gz': packed};
    server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) async {
      final body = served[request.uri.path];
      if (body == null) request.response.statusCode = 404;
      if (body != null) request.response.add(body);
      await request.response.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
    await folder.delete(recursive: true);
  });

  test('downloads only the app code and activates it', () async {
    served['/atualizacao.json'] = utf8.encode(manifest());
    await File('${folder.path}/codigo-9.so').writeAsString('antigo');
    await File('${folder.path}/confirmada').writeAsString('10');
    final update = (await updater().check())!;
    expect(update.partial, isTrue);
    await updater().download(update);
    expect(await File('${folder.path}/codigo-12.so').readAsBytes(), code);
    expect(await File('${folder.path}/ativa').readAsString(), '12\nb1\n${sha256.convert(code)}\n');
    expect(File('${folder.path}/codigo-9.so').existsSync(), isFalse);
    expect(File('${folder.path}/confirmada').existsSync(), isFalse);
  });

  test('refuses a damaged download and stays on the current version', () async {
    served['/atualizacao.json'] = utf8.encode(manifest(sha: 'a' * 64));
    final update = (await updater().check())!;
    await expectLater(updater().download(update), throwsStateError);
    expect(File('${folder.path}/ativa').existsSync(), isFalse);
  });

  test('says when the full installer is needed', () async {
    served['/atualizacao.json'] = utf8.encode(manifest(base: 'b2'));
    expect((await updater().check())!.partial, isFalse);
  });

  test('ignores the current version and one that failed to open', () async {
    served['/atualizacao.json'] = utf8.encode(manifest(build: 10));
    expect(await updater().check(), isNull);
    served['/atualizacao.json'] = utf8.encode(manifest());
    await File('${folder.path}/recusada').writeAsString('12');
    expect(await updater().check(), isNull);
  });
}
