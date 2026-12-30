import 'dart:io';

import 'package:editor_automatico/main.dart';
import 'package:editor_automatico/pages/settings_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('a janela sobre o app e o menu de colar aparecem em português', (tester) async {
    final folder = Directory.systemTemp.createTempSync('portugues');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'), (_) async => folder.path);
    addTearDown(() => folder.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1080, 5200);
    tester.view.devicePixelRatio = 2.6;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const EditorAutomaticoApp());
    await tester.pump(const Duration(milliseconds: 200));
    final home = tester.element(find.byType(Scaffold).first);
    Navigator.of(home).push(MaterialPageRoute<void>(builder: (_) => const SettingsPage()));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.text('Sobre o app'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Ver licenças'), findsOneWidget);
    expect(find.text('Fechar'), findsOneWidget);
    expect(find.text('Close'), findsNothing);
    expect(find.textContaining('chave do Gemini e aceitar'), findsOneWidget);
    final texts = MaterialLocalizations.of(tester.element(find.text('Fechar')));
    expect(texts.pasteButtonLabel, 'Colar');
    expect(texts.licensesPackageDetailText(2), '2 licenças');
  });
}
