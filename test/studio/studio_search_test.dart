import 'dart:async';
import 'dart:io';

import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/narration_service.dart';
import 'package:editor_automatico/services/retakes.dart';
import 'package:editor_automatico/services/speech_engine.dart';
import 'package:editor_automatico/services/transcription_models.dart';
import 'package:editor_automatico/studio/studio_controller.dart';
import 'package:editor_automatico/studio/studio_ears.dart';
import 'package:editor_automatico/studio/studio_files.dart';
import 'package:editor_automatico/studio/studio_project.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'host_tools.dart';

Duration ms(int value) => Duration(milliseconds: value);
TimeRange range(int start, int end) => TimeRange(ms(start), ms(end));

class _NoPlayer extends VideoPlayerPlatform {
  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async => throw PlatformException(code: 'sem player');
}

RecognizedCue _cue(int start, int end, String text) => RecognizedCue(start: ms(start), end: ms(end), text: text,
  confidence: 1, words: [CaptionWord(start: ms(start), end: ms(end), text: text)]);

/// Escuta só quando o teste manda.
class _SlowEars implements StudioEars {
  @override
  String? notice;
  final asked = <({bool repeatsOnly, List<Retake>? known})>[];
  Completer<void> gate = Completer();
  int stopped = 0;

  @override
  void cancel() {
    stopped++;
    if (!gate.isCompleted) gate.completeError(StateError('Transcrição cancelada.'));
  }

  @override
  Future<Narration> findSpeech(StudioMedia media, CutPace pace, StageCallback onStage, ProgressCallback onProgress) async {
    final speech = [range(500, 2500), range(3500, 5500), range(6500, 9000)];
    return Narration(speech: speech, pace: pace,
      timeline: EditTimeline.fromSpeech(sourceDuration: media.duration, speechRanges: speech, pace: pace));
  }

  @override
  Future<Recognition> write(StudioMedia media, Narration heard, TranscriptionModel model, StageCallback onStage,
    ProgressCallback onProgress, {required bool repeatsOnly}) async {
    asked.add((repeatsOnly: repeatsOnly, known: heard.draft ? heard.retakes : null));
    onStage('Escutando a fala, parte 1 de 3.');
    await gate.future;
    return Recognition(modelPath: '', measuredWords: true, draft: repeatsOnly,
      cues: [_cue(3500, 5500, repeatsOnly ? 'rascunho' : 'certo'), _cue(6500, 9000, 'fim')],
      retakes: heard.retakes ?? [Retake(range: range(500, 3500), cues: const [], again: 'de novo', sure: true, removed: true)]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _SlowEars ears;
  late StudioController c;
  late Directory folder;

  setUp(() async {
    folder = Directory.systemTemp.createTempSync();
    SharedPreferences.setMockInitialValues({'transcription_model': 'grande'});
    VideoPlayerPlatform.instance = _NoPlayer();
    final voice = '${folder.path}/voz.m4a';
    final made = Process.runSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'sine=200:d=10', voice]);
    expect(made.exitCode, 0);
    ears = _SlowEars();
    c = StudioController(StudioFiles(Directory('${folder.path}/p'), HostMediaTools()), const TestVSync(), ears: ears);
    await c.load();
    expect(await c.addSound((path: voice, name: 'voz'), voice: true), isNull);
  });
  tearDown(() async {
    c.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException {
      // O som da prévia ainda estava sendo guardado.
    }
  });
  Future<void> until(bool Function() ready) async {
    for (var i = 0; i < 100 && !ready(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(ready(), isTrue);
  }

  test('dá para editar enquanto o app procura as repetidas', skip: !HostMediaTools.available, () async {
    final done = c.cutRetakes(c.targets(null));
    await until(() => ears.asked.isNotEmpty);
    expect((c.job, c.search?.stage), (null, 'Escutando a fala, parte 1 de 3.'));

    // Divide e apaga o fim. Outra busca e o corte de pausas esperam.
    c.player.seek(ms(7500));
    expect(c.split(c.project.sounds.single.id), isTrue);
    c.remove(c.project.sounds.last.id);
    expect(await c.makeCaptions(), contains('Espere'));
    expect(await c.cutPauses(c.targets(null)), contains('Espere'));

    // Com o dedo arrastando, o corte só entra quando ele solta.
    c.grab();
    ears.gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(c.search, isNotNull);
    c.drop();
    expect(await done, 'Tirei 1 frase repetida.');
    final sound = c.project.sounds.single;
    expect(sound.keep.first.start, greaterThan(ms(2500)));
    expect(sound.keep.last.end, lessThanOrEqualTo(ms(7500)));
    expect((ears.asked.single.repeatsOnly, c.project.heard.values.single.draft, c.search), (true, true, null));

    // Desfazer volta só o corte.
    c.undo();
    expect(c.project.sounds.single.keep.single, range(0, 7500));
    c.redo();

    // A legenda não usa o rascunho: o modelo escolhido escreve o que ficou.
    ears.gate = Completer()..complete();
    expect(await c.makeCaptions(), isNull);
    expect(ears.asked.last.repeatsOnly, isFalse);
    expect(ears.asked.last.known, hasLength(1));
    expect(c.project.placedCues.first.cue.text, 'certo');
    expect(c.project.sounds.single.keep, sound.keep);
  });

  test('cancelar a busca não mexe no projeto, e o rascunho não vira legenda', skip: !HostMediaTools.available, () async {
    final before = c.project.sounds.single.keep;
    final done = c.cutRetakes(c.targets(null));
    await until(() => ears.asked.isNotEmpty);
    // Cancelar outro trabalho não para quem escuta.
    c.cancelJob();
    expect((ears.stopped, c.search?.stage), (0, 'Escutando a fala, parte 1 de 3.'));
    c.cancelSearch();
    expect(await done, 'Cancelado.');
    expect((c.project.sounds.single.keep, c.search), (before, null));

    ears.gate = Completer()..complete();
    await c.cutRetakes(c.targets(null));
    expect(c.project.copyWith(captions: true).placedCues, isEmpty);
  });
}
