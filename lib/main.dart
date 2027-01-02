import 'package:flutter/material.dart';

import 'pages/home_page.dart';
import 'portugues.dart';
import 'studio/palette.dart';

export 'services/project_store.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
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
