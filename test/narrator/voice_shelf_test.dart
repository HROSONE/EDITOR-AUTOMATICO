import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:editor_automatico/narrator/voice_catalog.dart';
import 'package:editor_automatico/narrator/voice_shelf.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _pack(Map<String, String> files) {
  final list = utf8.encode(jsonEncode([for (final e in files.entries) [e.key, utf8.encode(e.value).length]]));
  final size = ByteData(4)..setUint32(0, list.length, Endian.little);
  return Uint8List.fromList(gzip.encode([...size.buffer.asUint8List(), ...list, for (final v in files.values) ...utf8.encode(v)]));
}

void main() {
  late Directory folder;
  late HttpServer server;
  late Map<String, List<int>> served;
  var asked = <String>[];
  setUp(() async {
    // O Flutter de teste não deixa usar a internet; aqui ela é deste computador mesmo.
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    folder = await Directory.systemTemp.createTemp('vozes');
    served = {};
    asked = [];
    server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) {
      final name = request.uri.pathSegments.last;
      asked.add(name);
      final bytes = served[name];
      if (bytes == null) {
        request.response.statusCode = 404;
      } else {
        request.response.add(bytes);
      }
      request.response.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
    await folder.delete(recursive: true);
  });

  VoiceFile file(String name, Map<String, String> files) {
    final bytes = _pack(files), file = VoiceFile(name, bytes.length, '${sha256.convert(bytes)}');
    served[file.asset] = bytes;
    return file;
  }
  NarratorVoice voice(VoiceFile file) => NarratorVoice(id: 'a', name: 'A', about: '', credit: '', file: file);
  VoiceShelf shelf(VoiceFile? engine) => VoiceShelf(directory: Directory('${folder.path}/v'), address: 'http://127.0.0.1:${server.port}', engine: engine);

  test('baixa a parte comum uma vez só e abre os arquivos no lugar', () async {
    final engine = file('motor-x.gz', {'libvoz.so': 'biblioteca', 'dados/pt': 'ção'}), one = voice(file('voz-um.gz', {'voz.json': '{}'}));
    final two = voice(file('voz-dois.gz', {'voz.json': '[2]'}));
    final s = shelf(engine);
    await s.look();
    expect(s.has(one), isFalse);
    expect(s.missing(one), engine.size + one.file.size);
    expect(await s.fetch(one), isTrue);
    expect(s.has(one), isTrue);
    expect(s.missing(two), two.file.size);
    final at = await s.folders(one);
    expect(File('${at.engine}/dados/pt').readAsStringSync(), 'ção');
    expect(await s.fetch(two), isTrue);
    expect(asked, [engine.asset, one.file.asset, two.file.asset]);
    expect(engine.asset, matches(RegExp(r'^motor-x-[0-9a-f]{8}\.gz$')));
    final later = shelf(engine);
    await later.look();
    expect(later.has(one) && later.has(two), isTrue);
    expect(Directory('${folder.path}/v').listSync(), hasLength(3));
  });

  test('uma versão nova da voz troca a antiga', () async {
    final engine = file('motor-x.gz', {'a': 'b'});
    final old = voice(file('voz-um.gz', {'voz.json': 'velha'}));
    expect(await shelf(engine).fetch(old), isTrue);
    final fresh = voice(file('voz-um.gz', {'voz.json': 'nova'})), s = shelf(engine);
    await s.look();
    expect(s.has(fresh), isFalse);
    expect(await s.fetch(fresh), isTrue);
    expect(File('${(await s.folders(fresh)).voice}/voz.json').readAsStringSync(), 'nova');
    expect(Directory('${folder.path}/v').listSync(), hasLength(2));
  });

  test('arquivo errado, sem internet e processador sem voz dizem o que houve', () async {
    final engine = file('motor-x.gz', {'a': 'b'}), one = voice(file('voz-um.gz', {'voz.json': '{}'}));
    served[engine.asset] = [...served[engine.asset]!]..[20] ^= 1;
    var s = shelf(engine);
    expect(await s.fetch(one), isFalse);
    expect(s.problem, contains('defeito'));
    expect(Directory('${folder.path}/v').listSync(), isEmpty);
    served.clear();
    expect(await s.fetch(one), isFalse);
    expect(s.problem, contains('internet'));
    expect(s.loading, isNull);
    s = VoiceShelf(directory: folder, address: '');
    if (s.engine == null) {
      expect(await s.fetch(one), isFalse);
      expect(s.problem, contains('tipo de celular'));
    }
  });

  test('um nome que sai da pasta não é aberto', () async {
    final from = File('${folder.path}/x.gz')..writeAsBytesSync(_pack({'../fora': 'x'}));
    await expectLater(openVoicePack(from.path, '${folder.path}/d'), throwsFormatException);
    expect(File('${folder.path}/fora').existsSync(), isFalse);
  });
}
