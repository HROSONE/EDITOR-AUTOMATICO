import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:editor_automatico/services/gemini.dart';
import 'package:editor_automatico/services/gemini_tts.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _fakeWav(List<int> pcm) {
  final header = ByteData(44);
  // RIFF
  header.setUint8(0, 0x52);
  header.setUint8(1, 0x49);
  header.setUint8(2, 0x46);
  header.setUint8(3, 0x46);
  header.setUint32(4, 36 + pcm.length, Endian.little);
  // WAVE
  header.setUint8(8, 0x57);
  header.setUint8(9, 0x41);
  header.setUint8(10, 0x56);
  header.setUint8(11, 0x45);
  // fmt 
  header.setUint8(12, 0x66);
  header.setUint8(13, 0x6D);
  header.setUint8(14, 0x74);
  header.setUint8(15, 0x20);
  header.setUint32(16, 16, Endian.little);
  header.setUint16(20, 1, Endian.little); // PCM
  header.setUint16(22, 1, Endian.little); // mono
  header.setUint32(24, 24000, Endian.little);
  header.setUint32(28, 48000, Endian.little);
  header.setUint16(32, 2, Endian.little);
  header.setUint16(34, 16, Endian.little);
  // data
  header.setUint8(36, 0x64);
  header.setUint8(37, 0x61);
  header.setUint8(38, 0x74);
  header.setUint8(39, 0x61);
  header.setUint32(40, pcm.length, Endian.little);
  return Uint8List.fromList([...header.buffer.asUint8List(), ...pcm]);
}

void main() {
  group('gemini_tts helpers', () {
    test('tem 30 vozes de estúdio com IDs únicos', () {
      expect(defaultTtsVoices.length, 30);
      final ids = {for (final voice in defaultTtsVoices) voice.id};
      expect(ids.length, 30);
    });

    test('divide roteiros longos preservando parágrafos e frases', () {
      final p1 = 'A' * 60;
      final p2 = 'B' * 60;
      final parts = splitScriptForTts('$p1\n\n$p2', maxChars: 80);
      expect(parts, [p1, p2]);

      final sentence1 = 'Primeira frase completa.';
      final sentence2 = 'Segunda frase completa.';
      final bySentence = splitScriptForTts('$sentence1 $sentence2', maxChars: 30);
      expect(bySentence, [sentence1, sentence2]);
    });

    test('junta dois arquivos WAV mantendo o cabeçalho válido', () {
      final wav1 = _fakeWav([1, 2, 3, 4]);
      final wav2 = _fakeWav([5, 6, 7, 8, 9, 10]);
      final merged = joinWavBytes([wav1, wav2]);
      expect(merged.length, 44 + 10);
      final view = ByteData.sublistView(merged);
      expect(view.getUint32(4, Endian.little), 36 + 10);
      expect(view.getUint32(40, Endian.little), 10);
      expect(merged.sublist(44), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
    });

    test('estima duração proporcional ao texto', () {
      expect(estimateNarrationDuration(''), Duration.zero);
      expect(estimateNarrationDuration('a' * 140), const Duration(seconds: 10));
    });
  });

  group('Gemini TTS API', () {
    late HttpServer server;
    final requests = <({String method, String path, Map<String, dynamic>? body})>[];
    late Future<void> Function(HttpRequest request, int callIndex) handler;

    setUp(() async {
      requests.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final rawBody = await utf8.decodeStream(request);
        requests.add((
          method: request.method,
          path: request.uri.toString(),
          body: rawBody.isEmpty ? null : jsonDecode(rawBody) as Map<String, dynamic>,
        ));
        await handler(request, requests.length);
      });
    });

    tearDown(() async {
      await server.close(force: true);
    });

    Gemini makeGemini() => Gemini(
          'fake-key',
          address: 'http://127.0.0.1:${server.port}/v1beta',
          breath: Duration.zero,
        );

    test('speak envia speech_metadata.style e extrai áudio base64', () async {
      final expected = _fakeWav([10, 20, 30, 40]);
      handler = (request, _) async {
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'steps': [
              {
                'type': 'model_output',
                'content': [
                  {'type': 'audio', 'mime_type': 'audio/wav', 'data': base64Encode(expected)},
                ],
              },
            ],
          }));
        await request.response.close();
      };

      final gemini = makeGemini();
      try {
        final audio = await gemini.speak('Olá, mundo!', voice: 'Kore', style: 'animado');
        expect(audio, expected);
      } finally {
        gemini.close();
      }

      expect(requests.length, 1);
      expect(requests.single.method, 'POST');
      expect(requests.single.path, '/v1beta/interactions');
      final body = requests.single.body!;
      expect(body['model'], 'gemini-3.8-flash-tts');
      expect(body['response_format'], {'type': 'audio'});
      expect(body['generation_config'], {
        'speech_config': [
          {'voice': 'Kore'},
        ],
      });
      final content = ((body['input'] as List).first as Map)['content'] as List;
      expect(content.first, {
        'type': 'text',
        'text': 'Olá, mundo!',
        'annotations': [
          {'type': 'speech_metadata', 'style': 'animado'},
        ],
      });
    });

    test('speak cai para gemini-3.8-flash-lite-tts quando o principal recusa', () async {
      final expected = _fakeWav([7, 8]);
      handler = (request, call) async {
        if (call == 1) {
          request.response
            ..statusCode = 404
            ..write('not found');
        } else {
          request.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'steps': [
                {
                  'type': 'model_output',
                  'content': [
                    {'type': 'audio', 'data': base64Encode(expected)},
                  ],
                },
              ],
            }));
        }
        await request.response.close();
      };

      final gemini = makeGemini();
      try {
        final audio = await gemini.speak('Teste', voice: 'Puck');
        expect(audio, expected);
      } finally {
        gemini.close();
      }

      expect(requests.length, 2);
      expect(requests[0].body!['model'], 'gemini-3.8-flash-tts');
      expect(requests[1].body!['model'], 'gemini-3.8-flash-lite-tts');
      // Sem estilo, não manda annotations.
      final content = ((requests[1].body!['input'] as List).first as Map)['content'] as List;
      expect((content.first as Map).containsKey('annotations'), isFalse);
    });

    test('speak falha com mensagem clara quando a resposta não traz áudio', () async {
      handler = (request, _) async {
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'steps': []}));
        await request.response.close();
      };

      final gemini = makeGemini();
      try {
        await expectLater(
          gemini.speak('Sem som', voice: 'Charon'),
          throwsA(isA<GeminiProblem>()),
        );
      } finally {
        gemini.close();
      }
    });

    test('listVoices consulta /v1beta/voices e mapeia vozes extras', () async {
      handler = (request, _) async {
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'voices': [
              {
                'id': 'voice_pt_01',
                'display_name': 'Lucas BR',
                'description': 'Narrador paulista natural',
                'gender': 'male',
                'accent': 'pt-BR',
              },
            ],
          }));
        await request.response.close();
      };

      final gemini = makeGemini();
      try {
        final voices = await gemini.listVoices(languageCode: 'pt-BR');
        expect(voices.length, 1);
        expect(voices.single.id, 'voice_pt_01');
        expect(voices.single.name, 'Lucas BR');
        expect(voices.single.fromLibrary, isTrue);
        expect(voices.single.subtitle, 'Narrador paulista natural');
      } finally {
        gemini.close();
      }

      expect(requests.single.method, 'GET');
      expect(requests.single.path, '/v1beta/voices?language_code=pt-BR&page_size=100');
    });
  });
}
