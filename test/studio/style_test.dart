import 'dart:io';
import 'dart:typed_data';

import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/gemini.dart';
import 'package:editor_automatico/services/narration_service.dart';
import 'package:editor_automatico/services/retakes.dart';
import 'package:editor_automatico/studio/auto_motion.dart';
import 'package:editor_automatico/studio/motion.dart';
import 'package:editor_automatico/studio/studio_project.dart';
import 'package:editor_automatico/studio/style_plan.dart';
import 'package:flutter_test/flutter_test.dart';

Duration ms(int value) => Duration(milliseconds: value);
TimeRange range(int from, int to) => TimeRange(ms(from), ms(to));
CaptionWord word(int from, int to, String text) => CaptionWord(start: ms(from), end: ms(to), text: text);

/// Três frases de quatro palavras, com pausas de um segundo no meio.
final _cues = [
  for (final (at, texts) in [(500, ['o', 'gato', 'subiu', 'ontem.']), (3500, ['tipo', 'assim', 'né', 'então.']),
    (6500, ['aí', 'ele', 'caiu', 'feio.'])])
    SubtitleCueData.fromWords([for (final (i, text) in texts.indexed) word(at + i * 500, at + i * 500 + 480, text)]),
];
final _speech = [range(500, 2480), range(3500, 5480), range(6500, 8480)];

Narration _heard({List<Retake> retakes = const []}) => Narration(speech: _speech, pace: CutPace.normal, cues: _cues,
  measuredWords: true, retakes: retakes,
  timeline: EditTimeline.fromSpeech(sourceDuration: ms(9000), speechRanges: _speech));

StudioProject _project({Narration? heard}) => StudioProject(
  media: {'v': StudioMedia(id: 'v', kind: MediaKind.video, file: 'v.mp4', name: 'v', duration: ms(9000), width: 90, height: 160, hasSound: true)},
  clips: [MainClip(id: 'a', media: 'v', keep: [range(0, 9000)])], heard: {'v': heard ?? _heard()});

void main() {
  test('a fala vai numerada, com as pausas, e nada além dela', () {
    final script = StyleScript.of(_project());
    expect(script.words, hasLength(12));
    expect(script.text, contains('(0.5 s) 1:o 2:gato 3:subiu 4:ontem.'));
    expect(script.text, contains('(3.5 s, depois de 1.0 s de pausa) 5:tipo'));
    expect(script.text, isNot(contains('v.mp4')));
    final silent = StyleScript.of(_project(heard: Narration(speech: const [], pace: CutPace.normal,
      timeline: EditTimeline(sourceDuration: ms(9000), keepRanges: const []))));
    expect(silent.words, isEmpty);
    expect(silent.text, contains('sem fala'));
  });

  test('um plano torto não estraga nada', () {
    final plan = StylePlan.fromJson({
      'ritmo': 'voando', 'tirar': [{'de': 0, 'ate': 3}, {'de': 5, 'ate': 99}, {'de': 8, 'ate': 5}, 'x', {'de': 5, 'ate': 6}, {'de': 6, 'ate': 7}],
      'pausas': [4, 99, 'a'], 'imagem': 3, 'movimentos': ['piscar'], 'destaques': [{'palavra': 11, 'movimento': 'punch'},
        {'palavra': 40, 'movimento': 'punch'}, {'palavra': 2, 'movimento': 'nada'}], 'transicoes': [],
    }, 12);
    expect(plan.pace, CutPace.normal);
    expect(plan.gone, {5, 6, 7});
    expect(plan.pauses, {4});
    expect(plan.motion, MotionPace.normal);
    expect(plan.moves, MoveKind.values);
    expect(plan.highlights, {11: MoveKind.punch});
    expect(plan.joins, isEmpty);
    expect(() => StylePlan.fromJson([1], 12), throwsA(isA<GeminiProblem>()));
  });

  group('os cortes', () {
    Future<Narration> cut(StylePlan plan, {Narration? heard, List<Retake> before = const []}) async {
      final project = _project(heard: heard);
      return (await cutByStyle({'v': project.heard['v']!}, StyleScript.of(project), plan, {'v': before}, (_) => '/nada'))['v']!;
    }
    String text(Narration narration) => narration.cues.map((cue) => cue.text).join(' ');

    test('o que o estilo tirou sai do vídeo e da legenda, e volta com um toque', () async {
      final styled = await cut(const StylePlan(gone: {5, 6, 7, 8}));
      expect(text(styled), 'o gato subiu ontem. aí ele caiu feio.');
      expect(styled.timeline.keepRanges, hasLength(2));
      expect(styled.timeline.keepRanges.every((kept) => kept.end <= ms(3400) || kept.start >= ms(5480)), isTrue);
      expect((styled.retakes!.single.style, styled.retakes!.single.text), (true, 'tipo assim né então.'));
      // Guardar e abrir mantém, e a pessoa traz de volta.
      final again = Narration.fromJson(styled.toJson().cast());
      final back = again.withRetake(0, removed: false);
      expect(text(back), text(_heard()));
      expect(back.timeline.keepRanges, hasLength(3));
      // Montar de novo respeita o que ela trouxe de volta.
      final kept = await cut(const StylePlan(gone: {5, 6, 7, 8}), before: back.retakes!);
      expect(text(kept), text(_heard()));
      expect(text(again.withoutStyle()), text(_heard()));
      expect(again.withoutStyle().retakes, isEmpty);
    });

    test('no meio da frase, sai entre as palavras e nunca dentro de uma', () async {
      final styled = await cut(const StylePlan(gone: {2, 7}, pace: null));
      expect(text(styled), 'o subiu ontem. tipo assim então. aí ele caiu feio.');
      expect(styled.timeline.keepRanges, hasLength(3));
      expect(styled.timeline.keepRanges.first.start, Duration.zero);
      for (final cue in _cues) {
        for (final (i, word) in cue.words.indexed) {
          final gone = word.text == 'gato' || word.text == 'né';
          final left = styled.timeline.keepRanges.fold(Duration.zero, (total, kept) {
            final from = kept.start > word.start ? kept.start : word.start, to = kept.end < word.end ? kept.end : word.end;
            return to > from ? total + (to - from) : total;
          });
          expect(left, gone ? lessThan(ms(20)) : ms(480), reason: '$i ${word.text}');
        }
      }
    });

    test('textos diferentes dão cortes diferentes', () async {
      Duration length(Narration narration) => narration.timeline.outputDuration;
      final slow = await cut(const StylePlan(pace: null));
      final soft = await cut(const StylePlan(pace: CutPace.suave));
      final suspense = await cut(const StylePlan(pace: CutPace.rapido, pauses: {8}));
      final fast = await cut(const StylePlan(pace: CutPace.rapido, gone: {5, 6, 7, 8}));
      expect(length(slow), ms(9000));
      expect(length(soft), lessThan(length(slow)));
      expect(suspense.timeline.keepRanges.any((kept) => kept.start <= ms(5480) && kept.end >= ms(6500)), isTrue);
      expect(length(fast), lessThan(ms(4300)));
      expect(length(fast), lessThan(length(suspense)));
    });

    test('o corte cai no ponto quieto entre duas palavras', () async {
      final folder = Directory.systemTemp.createTempSync();
      addTearDown(() => folder.deleteSync(recursive: true));
      // Barulho em tudo, menos de 0,93 a 0,97 s: a palavra 2 começa ali, não em 1,0 s.
      final sound = Int16List(9 * 16000);
      for (var i = 0; i < sound.length; i++) {
        sound[i] = i >= 14880 && i < 15520 ? 0 : (i.isEven ? 9000 : -9000);
      }
      final wav = File('${folder.path}/v.wav')..writeAsBytesSync([...List.filled(44, 0), ...sound.buffer.asUint8List()]);
      final project = _project();
      final styled = (await cutByStyle(project.heard, StyleScript.of(project), const StylePlan(gone: {2}), const {}, (_) => wav.path))['v']!;
      expect(styled.retakes!.single.range.start.inMilliseconds, inInclusiveRange(930, 970));
    });
  });

  group('os movimentos', () {
    List<ClipMove> moves(StudioProject project) => project.clips.single.moves;
    void differ(List<ClipMove> moves) {
      for (var i = 1; i < moves.length; i++) {
        if (moves[i].span.start == moves[i - 1].span.end) expect(moves[i].kind, isNot(moves[i - 1].kind));
      }
    }

    test('o destaque começa na palavra e nada se repete em seguida', () {
      final project = _project();
      final script = StyleScript.of(project);
      const plan = StylePlan(highlights: {2: MoveKind.punch, 5: MoveKind.punch, 11: MoveKind.spin});
      final marks = highlightsOf(project, script, plan);
      expect([for (final mark in marks) mark.at], [ms(1000), ms(3500), ms(7500)]);
      final done = moves(withAutoMoves(project, highlights: marks));
      differ(done);
      final kinds = [for (final mark in marks) done.singleWhere((move) => move.span.start == mark.at).kind];
      // O segundo soco viria colado no primeiro, então entra outro movimento.
      expect(kinds, [MoveKind.punch, isNot(MoveKind.punch), MoveKind.spin]);
      final still = moves(withAutoMoves(project, pace: MotionPace.parado, highlights: marks));
      expect([for (final move in still) move.span.start], [ms(1000), ms(3500), ms(7500)]);
      expect(still.every((move) => move.span.duration <= ms(2400)), isTrue);
    });

    test('o ritmo da imagem e os movimentos escolhidos mandam', () {
      final short = _project();
      final project = short.copyWith(heard: const {},
        media: {'v': StudioMedia(id: 'v', kind: MediaKind.video, file: 'v.mp4', name: 'v', duration: ms(40000), width: 90, height: 160, hasSound: true)})
          .withClips([const MainClip(id: 'a', media: 'v', keep: [TimeRange(Duration.zero, Duration(seconds: 40))])]);
      final calm = moves(withAutoMoves(project, pace: MotionPace.calmo));
      final wild = moves(withAutoMoves(project, pace: MotionPace.agitado));
      expect(calm.length, lessThan(moves(withAutoMoves(project)).length));
      expect(wild.length, greaterThan(moves(withAutoMoves(project)).length));
      differ(wild);
      expect(moves(withAutoMoves(project, kinds: const [])), isEmpty);
      final zooms = moves(withAutoMoves(project, pace: MotionPace.agitado, kinds: const [MoveKind.zoomIn, MoveKind.zoomOut]));
      expect({for (final move in zooms) move.kind}, {MoveKind.zoomIn, MoveKind.zoomOut});
      differ(zooms);
      final one = moves(withAutoMoves(project, pace: MotionPace.agitado, kinds: const [MoveKind.punch]));
      expect(one, isNotEmpty);
      for (var i = 1; i < one.length; i++) {
        expect(one[i].span.start, greaterThan(one[i - 1].span.end));
      }
    });
  });
}
