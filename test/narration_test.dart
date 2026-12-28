import 'dart:convert';
import 'dart:io';

import 'package:editor_automatico/main.dart';
import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/narration_service.dart';
import 'package:editor_automatico/services/speech_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Duration ms(int value) => Duration(milliseconds: value);
TimeRange range(int start, int end) => TimeRange(ms(start), ms(end));

void main() {
  // Duas falas com uma pausa de 2 segundos no meio.
  final speech = [range(1000, 2000), range(4000, 5000)];
  Narration narration() => Narration(speech: speech, pace: CutPace.normal,
    timeline: EditTimeline.fromSpeech(sourceDuration: ms(6000), speechRanges: speech));

  Recognition heard(List<(int, int, String, double)> cues) => Recognition(modelPath: '', measuredWords: true, cues: [
    for (final (start, end, text, confidence) in cues)
      RecognizedCue(start: ms(start), end: ms(end), text: text, confidence: confidence, words: [
        CaptionWord(start: ms(start), end: ms(end), text: text),
      ]),
  ]);

  test('a transcrição usa os tempos do áudio cortado e acompanha o ritmo', () {
    final result = narration().withRecognition(heard([(1000, 2000, 'Olá.', 0.9), (4000, 5000, 'Tchau.', 0.9)]));
    // Sobra 0,05 s antes e 0,08 s depois de cada fala.
    expect(result.transcript(TranscriptStyle.frase), '00:00,05 - 00:01,05  Olá.\n00:01,18 - 00:02,18  Tchau.');
    expect(result.transcript(TranscriptStyle.palavra), '00:00,05  Olá.\n00:01,18  Tchau.');
    expect(result.withPace(CutPace.suave).transcript(TranscriptStyle.palavra), '00:00,12  Olá.\n00:01,42  Tchau.');
  });

  test('uma pausa mantida atrasa o texto que vem depois dela', () {
    final before = narration();
    final kept = before.copyWith(timeline: before.timeline.keeping(range(2080, 3950)))
      .withRecognition(heard([(1000, 2000, 'Olá.', 0.9), (4000, 5000, 'Tchau.', 0.9)]));
    expect(kept.timeline.keepRanges, [range(950, 5080)]);
    expect(kept.transcript(TranscriptStyle.palavra), '00:00,05  Olá.\n00:03,05  Tchau.');
  });

  test('uma fala que o detector perdeu volta para o áudio', () {
    final result = narration().withRecognition(heard([
      (1000, 2000, 'Olá.', 0.9), (2800, 3200, 'sim', 0.9), (4000, 5000, 'Tchau.', 0.9),
    ]));
    expect(result.timeline.keepRanges, [range(950, 2080), range(2750, 3280), range(3950, 5080)]);
    // Um chute no silêncio não traz a pausa de volta.
    final guess = narration().withRecognition(heard([(1000, 2000, 'Olá.', 0.9), (2800, 3200, 'E aí', 0.2)]));
    expect(guess.timeline.keepRanges, narration().timeline.keepRanges);
    expect(guess.transcript(TranscriptStyle.palavra), isNot(contains('E aí')));
  });

  test('a narração salva abre igual', () {
    final result = narration().withRecognition(heard([(1000, 2000, 'Olá.', 0.9)])).copyWith(finishedPath: '/a.m4a');
    final opened = Narration.fromJson(jsonDecode(jsonEncode(result.toJson())) as Map<String, dynamic>);
    expect(opened.toJson(), result.toJson());
    expect(opened.transcript(TranscriptStyle.frase), result.transcript(TranscriptStyle.frase));
  });

  test('o tempo e o nome do arquivo', () {
    expect(formatHundredths(ms(127340)), '02:07,34');
    expect(formatHundredths(ms(59996)), '01:00,00');
    expect(finishedName('Espirro e rasgo.m4a'), 'Espirro e rasgo - pronta.m4a');
    expect(finishedName('a/b: "c"?.mp3'), 'a b   c - pronta.m4a');
    expect(finishedName('.m4a'), 'Narração - pronta.m4a');
    expect(finishedName('${'x' * 300}.wav').length, 73);
  });

  test('projetos da versão antiga continuam sendo de vídeo', () {
    final old = VideoProject.fromJson({
      'id': '1', 'title': 'a.mp4', 'path': '/a.mp4', 'addedAt': '2026-12-20T10:00:00.000',
    });
    expect(old.isAudio, isFalse);
    expect(old.toJson().keys, ['id', 'title', 'path', 'addedAt']);
    final audio = VideoProject(id: '2', title: 'a.m4a', path: '/a.m4a', addedAt: DateTime(2026), isAudio: true);
    expect(VideoProject.fromJson(audio.toJson()).isAudio, isTrue);
  });

  testWidgets('a narração e o vídeo aparecem na lista, cada um do seu jeito', (tester) async {
    final folder = Directory.systemTemp.createTempSync();
    addTearDown(() => folder.deleteSync(recursive: true));
    final video = File('${folder.path}/v.mp4')..writeAsStringSync('');
    final audio = File('${folder.path}/n.m4a')..writeAsStringSync('');
    SharedPreferences.setMockInitialValues({'saved_video_projects_v1': jsonEncode([
      {'id': '1', 'title': 'velho.mp4', 'path': video.path, 'addedAt': '2026-12-20T10:00:00.000'},
      {'id': '2', 'title': 'fala.m4a', 'path': audio.path, 'addedAt': '2026-12-21T10:00:00.000', 'kind': 'audio'},
    ])});
    await tester.pumpWidget(const EditorAutomaticoApp());
    await tester.pumpAndSettle();
    expect(find.text('Subir narração'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('velho.mp4'), 200);
    Finder icon(String title, IconData icon) =>
        find.descendant(of: find.widgetWithText(ListTile, title), matching: find.byIcon(icon));
    expect(icon('velho.mp4', Icons.play_arrow), findsOneWidget);
    expect(icon('fala.m4a', Icons.mic_none), findsOneWidget);
  });
}
