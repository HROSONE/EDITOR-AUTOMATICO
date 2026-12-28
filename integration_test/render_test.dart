import 'dart:io';

import 'package:editor_automatico/services/automatic_editor_service.dart';
import 'package:editor_automatico/services/caption_fonts.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:ffmpeg_kit_flutter_new_video/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/return_code.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

/// Gera um vídeo em pé, corta, põe legenda em cada fonte e confere o resultado.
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
        videoPath: '$folder/amostra.mp4', originalSrt: SrtCodec.write([cue]),
        projectId: 'teste', timeline: timeline, font: font, onStage: (_) {},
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
  }, timeout: const Timeout(Duration(minutes: 8)));
}
