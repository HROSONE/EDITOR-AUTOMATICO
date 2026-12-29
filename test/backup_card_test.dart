import 'dart:io';

import 'package:editor_automatico/services/project_store.dart';
import 'package:editor_automatico/widgets/backup_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('guarda em Downloads, e volta depois de instalar o app de novo', (tester) async {
    await tester.runAsync(() async {
      final root = await Directory.systemTemp.createTemp('cartao');
      final downloads = await Directory('${root.path}/Download').create();
      var phone = 'antes';
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => (await Directory('${root.path}/$phone/${call.method}').create(recursive: true)).path);
      SharedPreferences.setMockInitialValues({});
      final studio = File('${root.path}/antes/getApplicationSupportDirectory/automatic_editor/7/studio.json');
      await studio.create(recursive: true);
      await studio.writeAsString('{}');
      await ProjectStore().save([VideoProject(id: '7', title: 'Meu vídeo', path: studio.path, addedAt: DateTime(2026), isStudio: true)]);

      Future<void> until(Pattern text) async {
        for (var i = 0; i < 200 && find.textContaining(text).evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
        expect(find.textContaining(text), findsOneWidget);
      }
      Future<void> sheet(String text) async {
        await until(text);
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }
      Widget card(String folder, {List<String>? sent}) => MaterialApp(home: Scaffold(body: SingleChildScrollView(
        child: BackupCard(key: ValueKey(folder), downloads: folder, pick: () async => downloads.listSync().single.path,
          send: (path) async { sent?.add(path); expect(File(path).existsSync(), isTrue); }))));

      await tester.pumpWidget(card(downloads.path));
      await tester.tap(find.text('Guardar agora'));
      await until('1 projeto guardado em Downloads');
      // O mesmo app enxerga o arquivo dele e mostra na lista.
      await tester.tap(find.text('Trazer de volta'));
      await sheet('Guardado em ');
      expect(find.text('Procurar em outro lugar'), findsOneWidget);
      await tester.tap(find.textContaining('Guardado em '));
      await until('já estão no app');

      // Numa tela baixa, a resposta sobe para onde dá para ler.
      tester.view.physicalSize = const Size(400, 330);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(card('${downloads.path}/'));
      await tester.tap(find.text('Guardar agora'));
      await until('1 projeto guardado em Downloads');
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(tester.getRect(find.textContaining('1 projeto guardado em Downloads')).bottom, lessThanOrEqualTo(330));
      tester.view.reset();
      downloads.listSync().skip(1).toList().forEach((file) => file.deleteSync());
      await tester.pumpWidget(const SizedBox());

      // Onde Downloads não aceita, abre o compartilhar.
      final sent = <String>[];
      await tester.pumpWidget(card('${root.path}/nao-existe/Download', sent: sent));
      await tester.tap(find.text('Guardar agora'));
      await until('Confira se o arquivo chegou');
      expect(sent.single, endsWith('.tar'));

      // O app instalado do zero.
      phone = 'depois';
      SharedPreferences.setMockInitialValues({});
      expect(await ProjectStore().load(), isEmpty);
      // O Android esconde do app novo o que o antigo criou: vai pela tela de arquivos.
      final hidden = (await Directory('${root.path}/vazia').create()).path;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: BackupCard(downloads: hidden, pick: () async => null))));
      await tester.tap(find.text('Trazer de volta'));
      await sheet('Toque no arquivo que começa com “projetos-editor”');
      await tester.tap(find.text('Escolher o arquivo'));
      await until('Nenhum arquivo foi escolhido');
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(card(hidden));
      await tester.tap(find.text('Trazer de volta'));
      await sheet('Escolher o arquivo');
      await tester.tap(find.text('Escolher o arquivo'));
      await until('1 projeto voltou.');
      final back = (await ProjectStore().load()).single;
      expect((back.title, back.isStudio), ('Meu vídeo', true));
      expect(back.path, contains('/depois/'));
      expect(downloads.listSync(), hasLength(1));
      await root.delete(recursive: true);
    });
  });
}
