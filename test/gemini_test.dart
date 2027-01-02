import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/gemini.dart';
import 'package:editor_automatico/services/speech_engine.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late HttpServer server;
  late Gemini gemini;
  final asked = <({String path, String? key, Map<String, dynamic>? body})>[];
  late (int, Object?) Function(int asked, String path) answer;

  Map<String, Object?> parts(List<Object?> parts) => {'candidates': [{'content': {'parts': parts}}]};

  setUp(() async {
    HttpOverrides.global = null;
    folder = await Directory.systemTemp.createTemp('gemini');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'), (_) async => '${folder.path}/files');
    asked.clear();
    server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) async {
      final text = await utf8.decodeStream(request);
      asked.add((path: request.uri.toString(), key: request.headers.value('x-goog-api-key'),
        body: text.isEmpty ? null : jsonDecode(text) as Map<String, dynamic>));
      final (status, body) = answer(asked.length, request.uri.path);
      request.response.statusCode = status;
      request.response.write(body is String ? body : jsonEncode(body));
      await request.response.close();
    });
    gemini = Gemini('chave-de-teste', address: 'http://127.0.0.1:${server.port}', breath: const Duration(milliseconds: 5));
  });
  tearDown(() async {
    gemini.close();
    await server.close(force: true);
    await folder.delete(recursive: true);
  });

  test('guarda a chave e as escolhas fora da cópia de segurança', () async {
    expect((await GeminiSettings.load()).hasKey, isFalse);
    await GeminiSettings(key: GeminiSettings.cleanKey(' "abc\n123" ')).save();
    var saved = await GeminiSettings.load();
    expect((saved.key, saved.sound, saved.pictures), ('abc123', null, null));
    await saved.copyWith(sound: true, pictures: false).save();
    saved = await GeminiSettings.load();
    expect((saved.key, saved.sound, saved.pictures), ('abc123', true, false));
    expect(File('${folder.path}/no_backup/gemini.json').existsSync(), isTrue);
  });

  test('manda a chave só no cabeçalho e não a mostra no erro', () async {
    answer = (_, __) => (400, {'error': {'status': 'INVALID_ARGUMENT', 'details': [{'reason': 'API_KEY_INVALID'}]}});
    await expectLater(gemini.check(), throwsA(isA<GeminiProblem>()
      .having((problem) => problem.message, 'aviso', allOf(contains('não aceitou a chave'), isNot(contains('chave-de-teste'))))));
    expect((asked.single.key, asked.single.path), ('chave-de-teste', '/models?pageSize=1'));
  });

  test('escreve palavra por palavra, com as repetições', () async {
    answer = (_, __) => (200, parts([{'text': 'Eu fui. Eu fui lá!', 'audioTranscription': {'words': [
      {'word': 'Eu', 'endOffset': '0.200s'},
      {'word': 'fui', 'startOffset': '0.200s', 'endOffset': '0.500s'},
      {'word': 'Eu', 'startOffset': '2s', 'endOffset': '2.150s'},
      {'word': 'fui', 'startOffset': '2.150s', 'endOffset': '2.400s'},
      {'word': 'lá', 'startOffset': '2.400s', 'endOffset': '2.700s'},
    ]}}]));
    final cues = await gemini.transcribe(Uint8List.fromList([1, 2, 3]), 'audio/flac');
    expect(cues.map((cue) => cue.text), ['Eu fui.', 'Eu fui lá!']);
    expect((cues.first.start, cues.last.start, cues.last.end),
      (Duration.zero, const Duration(seconds: 2), const Duration(milliseconds: 2700)));
    final body = asked.single.body!;
    expect((body['generationConfig'] as Map)['audioTranscriptionConfig'],
      {'languageCodes': ['pt-BR'], 'wordTimestamp': true, 'mode': 'VERBATIM'});
    expect(jsonEncode(body), contains('"mimeType":"audio/flac","data":"AQID"'));
  });

  test('palavras que vêm com a mesma hora ficam na ordem em que foram ditas', () async {
    // Mais de 32: daí em diante o sort do Dart embaralha os empates.
    final said = [for (var i = 0; i < 80; i++) 'palavra$i'];
    answer = (_, __) => (200, parts([{'text': said.join(' '), 'audioTranscription': {'words': [
      for (final (i, word) in said.indexed) {'word': word, 'startOffset': '${i ~/ 4}s', 'endOffset': '${i ~/ 4 + 1}s'},
    ]}}]));
    final cues = await gemini.transcribe(Uint8List(1), 'audio/flac');
    expect([for (final cue in cues) ...splitWords(cue.text)], said);
  });

  test('passa para o outro modelo quando um não existe, e espera quando está ocupado', () async {
    answer = (count, _) => count == 1 ? (404, 'não existe') : count == 2 ? (503, 'ocupado') : (200, parts([]));
    expect(await gemini.transcribe(Uint8List(1), 'audio/wav'), isEmpty);
    expect([for (final one in asked) one.path.split('/').last.split(':').first],
      ['gemini-transcribe-1', 'gemini-3.5-transcribe', 'gemini-3.5-transcribe']);
  });

  test('para de insistir no limite de uso', () async {
    answer = (_, __) => (429, 'limite');
    await expectLater(gemini.check(), throwsA(isA<GeminiProblem>().having((p) => p.message, 'aviso', contains('limite'))));
    expect(asked, hasLength(3));
  });

  test('sem a hora das palavras não serve para cortar', () async {
    answer = (_, __) => (200, parts([{'text': 'Eu fui lá.'}]));
    await expectLater(gemini.transcribe(Uint8List(1), 'audio/wav'), throwsA(isA<GeminiProblem>()));
  });

  test('acha o assunto das fotos e ignora o que veio errado', () async {
    answer = (_, __) => (200, parts([{'text': jsonEncode([
      {'foto': 1, 'box_2d': [100, 200, 300, 600]},
      {'foto': 2, 'box_2d': [500, 500, 400, 600]},
      {'foto': 99, 'box_2d': [0, 0, 10, 10]},
    ])}]));
    final found = await gemini.look([for (var i = 0; i < 21; i++) Uint8List(1)]);
    expect(asked, hasLength(2), reason: '20 fotos por pedido');
    expect(found, hasLength(21));
    expect(found[0], (x: .4, y: .2));
    expect(found[1], isNull);
    expect(found[20], (x: .4, y: .2));
  });

  test('uma pergunta com resposta combinada', () async {
    answer = (_, __) => (200, parts([{'text': '{"ritmo":"rapido"}'}]));
    expect(await gemini.decide('Como cortar?', {'type': 'OBJECT'}), {'ritmo': 'rapido'});
    final body = asked.single.body!;
    expect(jsonEncode(body['contents']), contains('Como cortar?'));
    expect((body['generationConfig'] as Map)['responseSchema'], {'type': 'OBJECT'});
    answer = (_, __) => (200, parts([{'text': 'não sei'}]));
    await expectLater(gemini.decide('Como cortar?', {'type': 'OBJECT'}), throwsA(isA<GeminiProblem>()));
  });

  test('uma resposta que não é o combinado vira aviso, não erro', () async {
    answer = (_, __) => (200, parts([{'text': 'não sei'}]));
    await expectLater(gemini.look([Uint8List(1)]), throwsA(isA<GeminiProblem>()));
    answer = (_, __) => (200, 'isto não é json');
    await expectLater(gemini.check(), throwsA(isA<GeminiProblem>()));
  });

  test('fechar para um pedido no meio', () async {
    answer = (_, __) => (503, 'ocupado');
    final slow = Gemini('x', address: gemini.address, breath: const Duration(milliseconds: 200));
    final asking = expectLater(slow.check(), throwsA(isA<GeminiProblem>()));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    slow.close();
    await asking;
    expect(asked, hasLength(1));
  });

  test('legenda curta, quebrada na pausa e no ponto', () {
    CaptionWord word(int start, String text) => CaptionWord(
      start: Duration(milliseconds: start), end: Duration(milliseconds: start + 200), text: text);
    expect(cuesFromWords([word(0, 'Um'), word(200, 'dois.'), word(400, 'Três'), word(1300, 'quatro')]).map((cue) => cue.text),
      ['Um dois.', 'Três', 'quatro']);
    final long = cuesFromWords([for (var i = 0; i < 20; i++) word(i * 200, 'palavra')]);
    expect(long.every((cue) => cue.text.length <= 42), isTrue);
  });

  test('usa o gemini-helium como modelo principal e cai nos reservas grátis', () async {
    answer = (count, _) => count == 1 ? (404, 'indisponível') : (200, parts([
      {'thought': true, 'text': 'pensando nos detalhes...'},
      {'text': '{"ok":true}'},
    ]));
    expect(await gemini.decide('Teste?', {'type': 'OBJECT'}), {'ok': true});
    expect([for (final one in asked) one.path.split('/').last.split(':').first],
      ['gemini-helium', 'gemini-4-hydrogen']);
  });

  test('calcula a maior taxa de quadros possível e divide vídeos compridos em janelas', () {
    expect(Gemini.videoWatchFps(const Duration(seconds: 25)), 12);
    expect(Gemini.videoWatchFps(const Duration(seconds: 120)), 12);
    expect(Gemini.videoWatchFps(const Duration(seconds: 180)), 8);
    expect(Gemini.videoWatchFps(const Duration(seconds: 300)), 6);

    expect(Gemini.videoWindows(const Duration(seconds: 90)), hasLength(1));
    final windows = Gemini.videoWindows(const Duration(seconds: 240));
    expect(windows, [
      (from: Duration.zero, to: const Duration(seconds: 150)),
      (from: const Duration(seconds: 150), to: const Duration(seconds: 240)),
    ]);
  });

  test('assiste vídeo curto direto no pedido com fps alto e tenta sem mediaProcessing se der 400', () async {
    final video = File('${folder.path}/curto.mp4')..writeAsBytesSync([0, 1, 2, 3, 4, 5]);
    answer = (count, _) => count == 1
        ? (400, 'mediaProcessing não aceito')
        : (200, parts([{'text': '{"efeitos":[{"id":"soco-forte"}]}'}]));
    final result = await gemini.watchVideoWindows(
      video,
      duration: const Duration(seconds: 20),
      fps: 12,
      promptFor: (from, to, w, t) => 'Janela $w/$t',
      schema: {'type': 'OBJECT'},
    );
    expect(result, [{'efeitos': [{'id': 'soco-forte'}]}]);
    expect(asked, hasLength(2));
    // Mesmo modelo (gemini-helium), primeiro com mediaProcessing=STATIC, depois sem.
    expect(asked[0].path, contains('gemini-helium:generateContent'));
    expect(asked[1].path, contains('gemini-helium:generateContent'));
    final firstParts = ((asked[0].body!['contents'] as List).first as Map)['parts'] as List;
    expect((firstParts[0] as Map)['mediaProcessing'], 'STATIC');
    expect(((firstParts[0] as Map)['videoMetadata'] as Map)['fps'], 12);
    expect((firstParts[1] as Map)['text'], 'Janela 1/1');
    final secondParts = ((asked[1].body!['contents'] as List).first as Map)['parts'] as List;
    expect((secondParts[0] as Map).containsKey('mediaProcessing'), isFalse);
    expect(((secondParts[0] as Map)['videoMetadata'] as Map)['fps'], 12);
  });

  test('sobe vídeo grande pela Files API, espera ficar ACTIVE, lê por janelas e apaga no fim', () async {
    final uploadServer = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => uploadServer.close(force: true));
    final events = <String>[];
    final windowOffsets = <Map<String, dynamic>>[];
    var polls = 0;

    uploadServer.listen((request) async {
      final path = request.uri.path;
      events.add('${request.method} $path');
      if (request.method == 'POST' && path == '/upload/files') {
        await request.drain<void>();
        request.response.statusCode = 200;
        request.response.headers.set('x-goog-upload-url', 'http://127.0.0.1:${uploadServer.port}/upload-bytes');
        await request.response.close();
        return;
      }
      if (request.method == 'POST' && path == '/upload-bytes') {
        final bytes = await request.fold<List<int>>([], (acc, chunk) => acc..addAll(chunk));
        expect(bytes, [9, 8, 7, 6]);
        request.response.statusCode = 200;
        request.response.write(jsonEncode({
          'file': {'name': 'files/vid123', 'uri': 'https://files.example/vid123', 'state': 'PROCESSING'},
        }));
        await request.response.close();
        return;
      }
      if (request.method == 'GET' && path == '/files/vid123') {
        polls++;
        request.response.statusCode = 200;
        request.response.write(jsonEncode({
          'name': 'files/vid123', 'uri': 'https://files.example/vid123',
          'state': polls < 2 ? 'PROCESSING' : 'ACTIVE',
        }));
        await request.response.close();
        return;
      }
      if (request.method == 'POST' && path.contains(':generateContent')) {
        final body = jsonDecode(await utf8.decodeStream(request)) as Map<String, dynamic>;
        final part0 = ((body['contents'] as List).first as Map)['parts'][0] as Map<String, dynamic>;
        windowOffsets.add(Map<String, dynamic>.from(part0['videoMetadata'] as Map));
        request.response.statusCode = 200;
        request.response.write(jsonEncode(parts([{'text': '{"efeitos":[]}'}])));
        await request.response.close();
        return;
      }
      if (request.method == 'DELETE' && path == '/files/vid123') {
        request.response.statusCode = 200;
        await request.response.close();
        return;
      }
      request.response.statusCode = 404;
      await request.response.close();
    });

    final client = Gemini('chave-de-teste', address: 'http://127.0.0.1:${uploadServer.port}',
      breath: const Duration(milliseconds: 5), pollInterval: const Duration(milliseconds: 5));
    addTearDown(client.close);
    final video = File('${folder.path}/longo.mp4')..writeAsBytesSync([9, 8, 7, 6]);
    final answers = await client.watchVideoWindows(
      video,
      duration: const Duration(seconds: 240),
      fps: 6,
      promptFor: (from, to, w, t) => 'Janela $w/$t',
      schema: {'type': 'OBJECT'},
    );
    expect(answers, hasLength(2));
    expect(polls, 2);
    expect(windowOffsets, [
      {'fps': 6, 'startOffset': '0.000s', 'endOffset': '150.000s'},
      {'fps': 6, 'startOffset': '150.000s', 'endOffset': '240.000s'},
    ]);
    expect(events.first, 'POST /upload/files');
    expect(events.last, 'DELETE /files/vid123');
  });

  test('devolve Cancelado quando fechado durante a espera de nova tentativa', () async {
    final slow = Gemini('chave-de-teste', address: 'http://127.0.0.1:${server.port}',
      breath: const Duration(milliseconds: 120));
    answer = (_, __) {
      Future<void>.delayed(const Duration(milliseconds: 20), slow.close);
      return (429, 'limite');
    };
    await expectLater(
      slow.check(),
      throwsA(isA<GeminiProblem>().having((p) => p.message, 'aviso', 'Cancelado.')),
    );
    expect(asked, hasLength(1));
  });

  test('o som vira um WAV que se lê de volta', () {
    final bytes = wavBytes(Float32List.fromList([0, 1, -1, 2]));
    expect(bytes.length, 52);
    expect(String.fromCharCodes(bytes.sublist(0, 4)), 'RIFF');
    final data = ByteData.sublistView(bytes);
    expect([for (var i = 0; i < 4; i++) data.getInt16(44 + i * 2, Endian.little)], [0, 32767, -32767, 32767]);
  });
}
