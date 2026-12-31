import 'dart:async';

import 'package:flutter/material.dart';

import 'pages/home_page.dart';
import 'portugues.dart';
import 'services/old_voice.dart';
import 'studio/palette.dart';

export 'services/project_store.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  unawaited(removeOldVoice());
  runApp(const EditorAutomaticoApp());
}

class EditorAutomaticoApp extends StatelessWidget {
  const EditorAutomaticoApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Editor Automático',
    debugShowCheckedModeBanner: false,
    theme: Palette.theme,
    localizationsDelegates: const [TextosEmPortugues.delegate],
    home: const EditorHomePage(),
  );
}
