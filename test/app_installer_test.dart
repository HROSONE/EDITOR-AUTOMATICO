import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:editor_automatico/services/app_installer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory folder;
  late HttpServer server;
  late List<String> asked;
  late bool stall;
  final apk = List<int>.generate(300000, (i) => (i * 11) % 253);
  var version = '0.11.1';
  String? sum;

  AppInstaller installer() => AppInstaller(directory: Directory('${folder.path}/instalador'),
    manifestUrl: 'http://127.0.0.1:${server.port}/baixar/atualizacao.json');
  List<String> kept() => [for (final e in Directory('${folder.path}/instalador').listSync()) e.uri.pathSegments.last];

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('instalador');
    asked = [];
    stall = false;
    version = '0.11.1';
    sum = null;
    server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) async {
      asked.add(request.uri.path);
      if (request.uri.path == '/baixar/atualizacao.json') {
        request.response.write(jsonEncode({'versao': version, 'instalador': {
          'arquivo': 'editor-automatico.apk', 'bytes': apk.length, 'sha256': sum ?? '${sha256.convert(apk)}'}}));
      } else {
        request.response.contentLength = apk.length;
        request.response.add(apk.sublist(0, 100000));
        if (stall) return request.response.flush();
        request.response.add(apk.sublist(100000));
      }
      await request.response.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
    await folder.delete(recursive: true);
  });

  test('baixa o instalador com nome .apk e mostra o andamento', () async {
    final progress = <(int, int)>[];
    final file = await installer().fetch(onProgress: (a, b) => progress.add((a, b)));
    expect(file.path, endsWith('/editor-automatico-0.11.1.apk'));
    expect(await file.readAsBytes(), apk);
    expect(progress.last, (apk.length, apk.length));
    expect(asked.last, '/baixar/editor-automatico.apk');
  });

  test('não baixa de novo a mesma versão e apaga a antiga', () async {
    await installer().fetch();
    await installer().fetch();
    expect(asked.where((path) => path.endsWith('.apk')), hasLength(1));
    version = '0.12.0';
    await installer().fetch();
    expect(kept(), ['editor-automatico-0.12.0.apk']);
  });

  test('não entrega arquivo com defeito', () async {
    sum = 'a' * 64;
    await expectLater(installer().fetch(), throwsA(isA<FileSystemException>()));
    expect(kept(), isEmpty);
  });

  test('cancelar para o download e não deixa resto', () async {
    stall = true;
    final running = installer();
    await expectLater(running.fetch(onProgress: (_, __) => running.cancel()), throwsA(isA<InstallerCancelled>()));
    expect(kept(), isEmpty);
  });
}
