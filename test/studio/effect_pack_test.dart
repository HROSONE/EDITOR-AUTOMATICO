import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:editor_automatico/studio/effect_list.dart';
import 'package:editor_automatico/studio/effect_pack.dart';
import 'package:flutter_test/flutter_test.dart';

import 'host_tools.dart';

void main() {
  final real = File('efeitos/$effectPackFile');
  late Directory folder;
  late HttpServer server;
  var asked = 0;
  var broken = false;
  final bytes = real.readAsBytesSync();

  EffectPack pack({String? url}) => EffectPack(directory: Directory('${folder.path}/efeitos'),
    url: url ?? 'http://127.0.0.1:${server.port}/$effectPackFile');

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('efeitos');
    asked = 0;
    broken = false;
    server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) async {
      asked++;
      request.response.add(broken ? bytes.sublist(1) : bytes);
      await request.response.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
    await folder.delete(recursive: true);
  });

  test('a lista combina com o arquivo publicado', () {
    expect(bytes.length, effectPackSize);
    expect('${sha256.convert(bytes)}', effectPackSha256);
    var end = 0;
    for (final effect in soundEffects) {
      expect(effect.offset, end, reason: effect.id);
      end += effect.length;
      expect(effect.wave, matches(RegExp(r'^\d{28}$')), reason: effect.id);
      expect(effect.milliseconds, greaterThan(100), reason: effect.id);
      // Todo MP3 começa por aqui.
      final head = bytes.sublist(effect.offset, effect.offset + 3);
      expect(head[0] == 0xFF && head[1] & 0xE0 == 0xE0 || String.fromCharCodes(head) == 'ID3', isTrue, reason: effect.id);
    }
    expect(end, effectPackSize);
    expect({for (final effect in soundEffects) effect.id}, hasLength(soundEffects.length));
    expect({for (final effect in soundEffects) '${effect.category}: ${effect.name}'}, hasLength(soundEffects.length));
  });

  test('baixa uma vez, mostra o andamento e entrega cada som', () async {
    final first = pack();
    final seen = <double>[];
    first.addListener(() { if (first.progress case final value?) seen.add(value); });
    await first.prepare();
    expect((first.ready, first.problem, first.progress), (true, null, null));
    expect(seen.last, 1);
    final second = pack();
    await second.prepare();
    expect(second.ready, isTrue);
    expect(asked, 1);
    final effect = soundEffects.firstWhere((effect) => effect.category == 'Soco');
    final file = await second.take(effect);
    expect(file.path, endsWith('.mp3'));
    expect(await file.readAsBytes(), bytes.sublist(effect.offset, effect.offset + effect.length));
    if (HostMediaTools.available) {
      final info = await HostMediaTools().probe(file.path);
      expect(double.parse('${(info!['format'] as Map)['duration']}'), closeTo(effect.seconds, 0.12));
    }
  });

  test('com defeito ou sem internet, avisa e deixa tentar de novo', () async {
    broken = true;
    final running = pack();
    await running.prepare();
    expect((running.ready, running.problem), (false, 'Os sons chegaram com defeito. Tente de novo.'));
    expect(Directory('${folder.path}/efeitos').listSync(), isEmpty);
    broken = false;
    await running.prepare();
    expect((running.ready, running.problem), (true, null));

    await File('${folder.path}/efeitos/$effectPackFile').delete();
    final offline = pack(url: 'http://127.0.0.1:1/$effectPackFile');
    await offline.prepare();
    expect(offline.problem, contains('Confira a internet'));
  });
}
