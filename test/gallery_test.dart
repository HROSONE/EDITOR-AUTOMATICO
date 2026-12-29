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

  test('fora do Android usa a tela de arquivos', () {
    expect(const PhoneGallery().pick(), throwsA(isA<NoGallery>()));
    expect(const PhoneGallery().pickBackup(), throwsA(isA<NoGallery>()));
  });
}
