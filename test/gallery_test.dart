import 'dart:io';

import 'package:editor_automatico/services/gallery.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a cópia tem um nome seguro e com o final certo', () {
    expect(galleryName('VID_20261229.mp4', 'video/mp4', 0), 'VID_20261229.mp4');
    expect(galleryName('1000000033', 'video/quicktime', 0), '1000000033.mov');
    expect(galleryName(null, 'image/png', 2), 'foto-3.png');
    expect(galleryName(null, 'video/estranho', 0), 'video-1.mp4');
    expect(galleryName('../../fora.jpg', 'image/jpeg', 0), 'fora.jpg');
    expect(galleryName('..', 'image/jpeg', 0), 'foto-1.jpg');
  });

  test('o nome do vídeo exportado fica limpo e termina com .mp4', () {
    expect(videoFileName('Meu vídeo! / #1'), 'Meu vídeo 1.mp4');
    expect(videoFileName('Pronto.MP4'), 'Pronto.mp4');
    expect(videoFileName('   ...///   '), 'video.mp4');
  });

  test('o nome do áudio exportado preserva extensão suportada e limpa caracteres inseguros', () {
    expect(safeAudioFileName('Narração #1!.M4A'), 'Narração 1.m4a');
    expect(safeAudioFileName('Locução/final.wav'), 'Locuçãofinal.wav');
    expect(safeAudioFileName('Trilha.mp3'), 'Trilha.mp3');
    expect(safeAudioFileName('estranho.ogg'), 'estranho.m4a');
    expect(safeAudioFileName('   !!!.wav'), 'narracao.wav');
  });

  test('salva o vídeo na pasta do aparelho sem sobrescrever o anterior', () async {
    final folder = Directory.systemTemp.createTempSync('galeria');
    addTearDown(() => folder.deleteSync(recursive: true));
    final source = File('${folder.path}/origem.mp4')..writeAsBytesSync([1, 2, 3, 4, 5]);
    final dest = '${folder.path}/Movies/Editor Automático';

    final first = await const PhoneGallery().saveVideo(source, name: 'Meu Vídeo', fallbackFolders: [dest]);
    expect(first, (place: 'Movies/Editor Automático', name: 'Meu Vídeo.mp4'));
    expect(File('$dest/Meu Vídeo.mp4').readAsBytesSync(), [1, 2, 3, 4, 5]);

    final second = await const PhoneGallery().saveVideo(source, name: 'Meu Vídeo', fallbackFolders: [dest]);
    expect(second, (place: 'Movies/Editor Automático', name: 'Meu Vídeo (2).mp4'));
    expect(File('$dest/Meu Vídeo (2).mp4').readAsBytesSync(), [1, 2, 3, 4, 5]);
  });

  test('fora do Android usa a tela de arquivos', () async {
    expect(const PhoneGallery().pick(), throwsA(isA<NoGallery>()));
    expect(const PhoneGallery().pickBackup(), throwsA(isA<NoGallery>()));
    expect(await const PhoneGallery().saveVideo(File('nao-existe.mp4'), name: 'x'), isNull);
  });
}
