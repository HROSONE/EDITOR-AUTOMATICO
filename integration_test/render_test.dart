import 'dart:io';
import 'dart:typed_data';

import 'package:editor_automatico/services/automatic_editor_service.dart';
import 'package:editor_automatico/services/caption_fonts.dart';
import 'package:editor_automatico/services/caption_look.dart';
import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/gallery.dart';
import 'package:editor_automatico/services/narration_service.dart';
import 'package:ffmpeg_kit_flutter_new_video/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/return_code.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

/// Gera um vídeo em pé, corta, põe legenda em cada fonte e confere o resultado.
/// Depois faz o mesmo com uma narração só de áudio.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> ffmpeg(String command) async {
    final session = await FFmpegKit.execute(command);
    if (!ReturnCode.isSuccess(await session.getReturnCode())) fail('$command\n${await session.getOutput()}');
  }

  testWidgets('corta e põe a fonte escolhida no vídeo', (tester) async {
    final folder = (await getTemporaryDirectory()).path;
    // Imagem parada e lisa: qualquer diferença entre os quadros é a legenda.
    await ffmpeg('-y -f lavfi -i color=c=0x305070:s=360x640:r=30:d=6 -f lavfi -i sine=f=440:d=6 '
        '-c:v mpeg4 -q:v 3 -c:a aac $folder/amostra.mp4');
    const timeline = EditTimeline(sourceDuration: Duration(seconds: 6), keepRanges: [
      TimeRange(Duration(seconds: 1), Duration(seconds: 2)),
      TimeRange(Duration(seconds: 3), Duration(milliseconds: 3700)),
      TimeRange(Duration(milliseconds: 4200), Duration(milliseconds: 5500)),
    ]);
    const cue = SubtitleCueData(start: Duration(seconds: 1), end: Duration(seconds: 2), text: 'Não é só isso, três ações');

    Future<List<int>> frame(File video, String at) async {
      await ffmpeg('-y -ss $at -i ${video.path} -frames:v 1 -f rawvideo -pix_fmt gray $folder/quadro.raw');
      return File('$folder/quadro.raw').readAsBytes();
    }

    // Conta os pontos bem claros, que só a letra branca tem.
    int bright(List<int> pixels) => pixels.where((p) => p > 220).length;

    final looks = <List<int>>[];
    for (final font in CaptionFont.values) {
      final file = await AutomaticEditorService().renderEditedMp4(
        videoPath: '$folder/amostra.mp4', cues: const [cue],
        projectId: 'teste', timeline: timeline, look: CaptionLook(font: font), onStage: (_) {},
      );
      final info = (await FFprobeKit.getMediaInformation(file.path)).getMediaInformation()!;
      expect(double.parse(info.getDuration()!), closeTo(3.0, 0.1));
      final withCaption = await frame(file, '0.5');
      final withoutCaption = await frame(file, '1.5');
      expect(bright(withCaption), greaterThan(300), reason: '${font.name}: legenda não apareceu');
      expect(bright(withoutCaption), 0, reason: '${font.name}: legenda fora de hora');
      for (final other in looks) {
        var different = 0;
        for (var i = 0; i < other.length; i++) {
          if ((other[i] - withCaption[i]).abs() > 60) different++;
        }
        expect(different, greaterThan(150), reason: '${font.name} saiu igual a outra fonte');
      }
      looks.add(withCaption);
    }

    // Os estilos, com a hora de cada palavra, no alto da tela.
    final spoken = SubtitleCueData.fromWords(const [
      CaptionWord(start: Duration(seconds: 1), end: Duration(milliseconds: 1400), text: 'Não'),
      CaptionWord(start: Duration(milliseconds: 1400), end: Duration(milliseconds: 1700), text: 'é'),
      CaptionWord(start: Duration(milliseconds: 1700), end: Duration(seconds: 2), text: 'ação'),
    ]);
    // Pontos amarelos e brancos de um quadro, e a linha média deles.
    Future<({int yellow, int white, double row})> colors(File video, String at) async {
      await ffmpeg('-y -ss $at -i ${video.path} -frames:v 1 -f rawvideo -pix_fmt rgb24 $folder/cores.raw');
      final rgb = await File('$folder/cores.raw').readAsBytes();
      var yellow = 0, white = 0, rows = 0;
      for (var i = 0; i < rgb.length; i += 3) {
        if (rgb[i] < 200 || rgb[i + 1] < 180) continue;
        rgb[i + 2] < 110 ? yellow++ : white++;
        rows += i ~/ 3 ~/ 360;
      }
      return (yellow: yellow, white: white, row: rows / (yellow + white + 0.001));
    }

    final seen = <CaptionStyle, List<({int yellow, int white, double row})>>{};
    for (final style in CaptionStyle.values.skip(1)) {
      final file = await AutomaticEditorService().renderEditedMp4(
        videoPath: '$folder/amostra.mp4', cues: [spoken], projectId: 'teste', timeline: timeline,
        look: CaptionLook(style: style, place: CaptionPlace.top), onStage: (_) {},
      );
      seen[style] = [for (final at in ['0.3', '0.9']) await colors(file, at)];
      expect(seen[style]!.last.row, inInclusiveRange(60, 125), reason: '${style.name} fora do alto da tela');
    }
    final karaoke = seen.remove(CaptionStyle.karaoke)!;
    expect(karaoke.every((frame) => frame.yellow > 60 && frame.white > 60), isTrue, reason: '$karaoke');
    expect(seen.values.expand((frames) => frames).every((frame) => frame.yellow < 20), isTrue, reason: '$seen');
    final animated = seen[CaptionStyle.animada]!;
    expect(animated.last.white, greaterThan(animated.first.white * 1.5), reason: '$animated');
  }, timeout: const Timeout(Duration(minutes: 8)));

  testWidgets('corta as pausas de uma narração e o áudio pronto toca', (tester) async {
    final folder = (await getTemporaryDirectory()).path;
    // Um tom por segundo, cada um diferente: 200, 400, 600… até 6 segundos.
    await ffmpeg("-y -f lavfi -i aevalsrc='0.3*sin(2*PI*200*(1+floor(t))*t)':s=48000:d=6 -c:a aac $folder/narracao.m4a");
    const speech = [
      TimeRange(Duration(milliseconds: 1100), Duration(milliseconds: 1900)),
      TimeRange(Duration(milliseconds: 4100), Duration(milliseconds: 4900)),
    ];
    final narration = await NarrationService().finish(
      const Narration(speech: speech, pace: CutPace.normal,
        timeline: EditTimeline(sourceDuration: Duration(seconds: 6), keepRanges: speech)),
      audioPath: '$folder/narracao.m4a', projectId: 'teste_narracao', title: "Minha 'fala'.m4a", onStage: (_) {},
    );
    expect(narration.finishedPath, endsWith("Minha 'fala' - pronta.m4a"));

    // Conta as voltas da onda para saber qual tom ficou em cada parte.
    await File(narration.finishedPath!).copy('$folder/pronta.m4a');
    await ffmpeg('-y -i $folder/pronta.m4a -ac 1 -ar 16000 -f s16le $folder/pronta.raw');
    final sound = Int16List.sublistView(await File('$folder/pronta.raw').readAsBytes());
    expect(sound.length / 16000, closeTo(1.6, 0.05));
    double tone(double from) {
      var crossings = 0;
      final first = (from * 16000).round();
      for (var i = first; i < first + 8000; i++) {
        if ((sound[i] < 0) != (sound[i + 1] < 0)) crossings++;
      }
      return crossings.toDouble();
    }
    expect(tone(0.15), closeTo(400, 10));
    expect(tone(0.95), closeTo(1000, 10));

    final player = VideoPlayerController.file(File(narration.finishedPath!));
    await player.initialize();
    expect(player.value.duration.inMilliseconds, closeTo(1600, 60));
    await player.play();
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(await player.position, greaterThan(const Duration(milliseconds: 200)));
    await player.dispose();
    expect((await NarrationService().load('teste_narracao'))?.toJson(), narration.toJson());
  });

  testWidgets('salva o vídeo exportado direto na Galeria do Android', (tester) async {
    final folder = (await getTemporaryDirectory()).path;
    final sample = File('$folder/para_galeria.mp4');
    await ffmpeg('-y -f lavfi -i color=c=0x204060:s=360x640:r=30:d=1 -f lavfi -i sine=f=440:d=1 '
        '-c:v mpeg4 -q:v 3 -c:a aac ${sample.path}');
    final saved = await const PhoneGallery().saveVideo(sample, name: 'Teste Galeria');
    expect(saved, isNotNull);
    expect(saved!.place, 'Movies/Editor Automático');
    expect(saved.name, endsWith('.mp4'));
  });
}
