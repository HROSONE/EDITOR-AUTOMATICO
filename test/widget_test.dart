import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:editor_automatico/main.dart';
import 'package:editor_automatico/pages/home_page.dart';
import 'package:editor_automatico/services/app_installer.dart';
import 'package:editor_automatico/studio/palette.dart';
import 'package:editor_automatico/studio/studio_page.dart';
import 'package:editor_automatico/studio/studio_stage.dart';
import 'package:editor_automatico/widgets/share_app_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'studio/host_tools.dart';

class _Picker extends StudioPicker {
  List<PickedFile> next = const [];
  List<PickedFile> inFiles = const [];
  @override
  Future<List<PickedFile>> pictures() async => next;
  @override
  Future<List<PickedFile>> pictureFiles() async => inFiles;
  @override
  Future<PickedFile?> sound() async => null;
}

class _Installer extends AppInstaller {
  final done = Completer<File>();
  @override
  void cancel() => done.completeError(const InstallerCancelled());
  @override
  Future<File> fetch({void Function(int received, int total)? onProgress}) {
    onProgress?.call(14000000, 56000000);
    return done.future;
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('abre mostrando o que o app faz e os dois jeitos de criar', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const EditorAutomaticoApp());
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Editor Automático'), findsOneWidget);
    expect(find.text('Corta as pausas, tira as frases repetidas e põe a legenda por você.'), findsOneWidget);
    expect(find.text('Criar vídeo'), findsOneWidget);
    expect(find.text('Só áudio'), findsOneWidget);
    expect(find.text('Seus projetos'), findsOneWidget);
  });

  testWidgets('compartilhar app manda o link do instalador', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    MethodCall? sent;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/share'), (call) async { sent = call; return 'ok'; });
    await tester.pumpWidget(const EditorAutomaticoApp());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Compartilhar app'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mandar o link'));
    await tester.pumpAndSettle();
    expect(sent?.method, 'share');
    expect((sent!.arguments as Map)['text'], endsWith('/releases/latest/download/editor-automatico.apk'));
  });

  testWidgets('compartilhar app baixa e manda o arquivo, e dá para cancelar', (tester) async {
    MethodCall? sent;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/share'), (call) async { sent = call; return 'ok'; });
    var installer = _Installer();
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => TextButton(
      onPressed: () => showShareApp(context, installer: () => installer = _Installer()), child: const Text('abrir')))));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mandar o arquivo APK'));
    await tester.pump();
    expect(find.text('Baixando o arquivo: 14 de 56 MB'), findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(sent, isNull);
    await tester.tap(find.text('Mandar o arquivo APK'));
    await tester.pump();
    installer.done.completeError(const SocketException('sem rede'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Confira a internet'), findsOneWidget);
    await tester.tap(find.text('Mandar o arquivo APK'));
    await tester.pump();
    installer.done.complete(File('/tmp/editor-automatico-0.11.1.apk'));
    await tester.pumpAndSettle();
    expect(find.text('Mandar o arquivo APK'), findsNothing);
    expect((sent!.arguments as Map)['paths'], ['/tmp/editor-automatico-0.11.1.apk']);
    expect((sent!.arguments as Map)['mimeTypes'], ['application/vnd.android.package-archive']);
  });

  test('os projetos guardados pelas versões antigas continuam valendo', () {
    final video = VideoProject.fromJson({'id': '1', 'title': 'a.mp4', 'path': '/a', 'addedAt': '2026-12-01T00:00:00'});
    expect((video.isAudio, video.isStudio), (false, false));
    final audio = VideoProject.fromJson({'id': '2', 'title': 'b', 'path': '/b', 'addedAt': '2026-12-01T00:00:00', 'kind': 'audio'});
    expect((audio.isAudio, audio.isStudio), (true, false));
    final studio = VideoProject.fromJson(VideoProject(id: '3', title: 'c', path: '/c', addedAt: DateTime(2026), isStudio: true).toJson());
    expect((studio.isAudio, studio.isStudio), (false, true));
  });

  testWidgets('criar vídeo leva à linha do tempo e volta com capa e duração', skip: !HostMediaTools.available, (tester) async {
    final drawings = Platform.environment['DESENHOS'], scenes = Platform.environment['CENAS'];
    final folder = Directory.systemTemp.createTempSync();
    addTearDown(() => folder.deleteSync(recursive: true));
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'), (call) async => folder.path);
    if (drawings != null) {
      final fonts = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
      for (final (family, file) in [('Roboto', '$fonts/Roboto-Regular.ttf'), ('Roboto', '$fonts/Roboto-Bold.ttf'),
          ('MaterialIcons', '$fonts/MaterialIcons-Regular.otf'), ('Anton', 'assets/fontes/Anton-Regular.ttf')]) {
        await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(File(file).readAsBytesSync())))).load();
      }
    }
    String make(String name, List<String> how) {
      final path = '${folder.path}/$name';
      if (scenes != null && File('$scenes/$name').existsSync()) return File('$scenes/$name').copySync(path).path;
      final result = Process.runSync('ffmpeg', ['-v', 'error', ...how, path]);
      if (result.exitCode != 0) throw StateError('${result.stderr}');
      return path;
    }
    final clip = make('um.mp4', ['-f', 'lavfi', '-i', 'testsrc2=s=180x320:r=30:d=4', '-pix_fmt', 'yuv420p']);
    final old = make('dois.mp4', ['-f', 'lavfi', '-i', 'smptebars=s=180x320:r=30:d=3', '-pix_fmt', 'yuv420p']);
    final voice = File('${folder.path}/voz.m4a')..writeAsStringSync('x');
    // O que as versões antigas deixaram no celular.
    SharedPreferences.setMockInitialValues({'saved_video_projects_v1': jsonEncode([
      {'id': '11', 'title': 'Costelas.mp4', 'path': old, 'addedAt': '2026-12-27T10:00:00'},
      {'id': '12', 'title': 'Tiro na barriga.m4a', 'path': voice.path, 'addedAt': '2026-12-28T10:00:00', 'kind': 'audio'},
    ])});
    File('${folder.path}/automatic_editor/12/narracao.json')..createSync(recursive: true)
      ..writeAsStringSync(jsonEncode({'timeline': {'keepRanges': [{'startMs': 0, 'endMs': 40000}, {'startMs': 50000, 'endMs': 78000}]}}));

    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final picker = _Picker();
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(debugShowCheckedModeBanner: false,
      theme: Palette.theme, home: EditorHomePage(picker: picker, tools: HostMediaTools()))));
    Future<void> until(bool Function() ready) async {
      for (var i = 0; i < 300 && !ready(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(ready(), isTrue, reason: '${[for (final text in tester.widgetList<Text>(find.byType(Text))) text.data]} '
        '${find.byType(Image).evaluate().length} imagens');
    }
    bool shows(Finder finder) => finder.evaluate().isNotEmpty;
    await until(() => shows(find.text('1:08')) && shows(find.byType(Image)));
    expect(find.text('Costelas'), findsOneWidget);
    expect(find.text('Tiro na barriga'), findsOneWidget);

    // Desistir na galeria não cria nada.
    await tester.tap(find.text('Criar vídeo'));
    await until(() => !shows(find.text('Abrindo…')));
    expect(find.text('2'), findsOneWidget);

    // Quem não achou na galeria vai aos arquivos pelo aviso.
    picker.inFiles = [(path: clip, name: 'um.mp4')];
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    expect(find.text('Não achou na galeria?'), findsOneWidget);
    await tester.tap(find.text('Abrir arquivos'));
    await until(() => shows(find.byType(StudioStage)) &&
        tester.widget<StudioStage>(find.byType(StudioStage)).controller.project.clips.length == 1);
    await until(() => tester.widget<StudioStage>(find.byType(StudioStage)).controller.job == null);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byTooltip('Voltar'));
    await until(() => shows(find.text('0:04')) && find.byType(Image).evaluate().length == 2 && !shows(find.byType(StudioStage)));
    expect(find.textContaining('Vídeo de '), findsOneWidget);

    // O nome muda pelo menu, e excluir apaga a pasta.
    if (drawings != null) {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        await tester.pump(const Duration(milliseconds: 60));
      }
      Future<void> draw(String name) => tester.runAsync(() async {
        final image = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 2.5);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$drawings/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
      await draw('0-inicio');
      await tester.tap(find.text('Compartilhar app'));
      for (var i = 0; i < 6; i++) { await tester.pump(const Duration(milliseconds: 100)); }
      await draw('0-compartilhar');
      await tester.tapAt(const Offset(20, 60));
      for (var i = 0; i < 6; i++) { await tester.pump(const Duration(milliseconds: 100)); }
    }
    await tester.tap(find.byIcon(Icons.more_vert).first);
    await until(() => shows(find.text('Mudar o nome')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Mudar o nome'));
    await until(() => shows(find.byType(TextField)));
    await tester.enterText(find.byType(TextField), 'O espirro');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Salvar'));
    await until(() => shows(find.text('O espirro')) && !shows(find.byType(TextField)));
    final made = Directory('${folder.path}/automatic_editor').listSync().where((item) => File('${item.path}/studio.json').existsSync());
    expect(made, hasLength(1));
    await tester.tap(find.byIcon(Icons.more_vert).first);
    await until(() => shows(find.text('Excluir projeto')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Excluir projeto'));
    await until(() => shows(find.text('Excluir')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Excluir'));
    await until(() => !shows(find.text('O espirro')));
    expect(made, isEmpty);
    expect(find.text('Costelas'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
