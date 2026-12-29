import 'dart:io';

import 'package:editor_automatico/studio/studio_files.dart';
import 'package:editor_automatico/widgets/video_preview.dart';
import 'package:flutter_test/flutter_test.dart';

import 'host_tools.dart';

/// Um FFprobe que não conta que o vídeo é para girar, como o do celular às vezes faz.
class _Forgetful extends HostMediaTools {
  @override
  Future<Map<dynamic, dynamic>?> probe(String path) async {
    final info = await super.probe(path);
    for (final stream in (info?['streams'] as List?) ?? const []) {
      (stream as Map).remove('side_data_list');
    }
    return info;
  }
}

void main() {
  test('um vídeo gravado em pé entra em pé', skip: !HostMediaTools.available, () async {
    final folder = Directory.systemTemp.createTempSync();
    addTearDown(() => folder.deleteSync(recursive: true));
    void run(List<String> arguments) {
      final result = Process.runSync('ffmpeg', ['-v', 'error', ...arguments]);
      if (result.exitCode != 0) throw StateError('${result.stderr}');
    }
    run(['-f', 'lavfi', '-i', 'testsrc2=s=640x360:r=30:d=1', '-pix_fmt', 'yuv420p', '${folder.path}/deitado.mp4']);
    run(['-display_rotation', '90', '-i', '${folder.path}/deitado.mp4', '-c', 'copy', '${folder.path}/em_pe.mp4']);
    final media = await StudioFiles(Directory('${folder.path}/p'), _Forgetful()).bring('${folder.path}/em_pe.mp4', 'em_pe.mp4');
    expect((media.width, media.height), (360, 640));
    expect(Directory('${folder.path}/p/midia').listSync().length, 1);
  });

  test('a faixa tem uma imagem por segundo, mesmo com um só quadro completo no arquivo', skip: !HostMediaTools.available, () async {
    final folder = Directory.systemTemp.createTempSync();
    addTearDown(() => folder.deleteSync(recursive: true));
    final result = Process.runSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=s=640x360:r=30:d=6',
      '-pix_fmt', 'yuv420p', '-c:v', 'libx264', '-g', '250', '${folder.path}/v.mp4']);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final files = StudioFiles(Directory('${folder.path}/p'), HostMediaTools());
    final media = await files.bring('${folder.path}/v.mp4', 'v.mp4');
    expect((await files.thumbs(media)).length, 6);
  });

  test('a sobra do último bloco fica fora da tela', () {
    expect(WholeVideo.extra(1280), 1);
    expect(1080 * WholeVideo.extra(1080), closeTo(1088, 1e-6));
    expect(WholeVideo.extra(0), 1);
  });
}
