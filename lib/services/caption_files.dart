import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_video/ffmpeg_kit_config.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'caption_fonts.dart';

/// Copia a fonte escolhida para uma pasta de onde o FFmpeg consegue ler. As
/// do Android ficam de reserva, para os sinais que a fonte não tem.
Future<Directory> installCaptionFont(CaptionFont font) async {
  if (Platform.isAndroid) await FFmpegKitConfig.setFontDirectory('/system/fonts');
  final support = await getApplicationSupportDirectory();
  final directory = Directory('${support.path}/fontes');
  await directory.create(recursive: true);
  final data = await rootBundle.load(font.asset);
  final file = File('${directory.path}/${font.fileName}');
  if (!await file.exists() || await file.length() != data.lengthInBytes) {
    await file.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
  }
  return directory;
}

/// O caminho de um arquivo do jeito que um filtro do FFmpeg entende.
String escapeFilterPath(String path) => path
    .replaceAll(r'\', r'\\').replaceAll(':', r'\:').replaceAll("'", r"\'");
