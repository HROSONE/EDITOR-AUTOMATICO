import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// A versão 0.17.0 baixava uma voz pronta para narrar textos, e ela saiu do app.
/// Isto devolve o espaço que ela ocupava. As narrações já feitas estão nos
/// projetos e não são tocadas.
Future<void> removeOldVoice() async {
  try {
    final folder = Directory('${(await getApplicationSupportDirectory()).path}/vozes');
    if (await folder.exists()) await folder.delete(recursive: true);
  } on Object {
    // Tenta de novo na próxima vez que o app abrir.
  }
}
