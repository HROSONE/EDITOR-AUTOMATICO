import 'package:flutter/material.dart';

import '../services/gemini.dart';

/// O que o app quer mandar para o Google.
enum GeminiUse {
  sound('Usar o Gemini para escutar?',
    'O som da sua fala vai para o Google, que escuta bem mais rápido que o celular.', 'Escutar só no celular'),
  pictures('Usar o Gemini para enxergar o vídeo?',
    'Uma versão reduzida do seu vídeo e fotos dele vão para o Google, que enxerga as cenas para acertar o zoom e escolher os efeitos sonoros com o volume certo.', 'Sem enxergar o vídeo'),
  style('Usar o Gemini para seguir o seu estilo?',
    'O texto que você escreveu sobre o seu estilo e tudo o que foi falado neste vídeo, por escrito, vão para o Google. '
        'É ele que decide onde cortar e onde pôr zoom, transição e efeitos.', 'Montar do jeito de sempre');

  const GeminiUse(this.question, this.text, this.no);
  final String question;
  final String text;
  final String no;
}

/// Antes do primeiro envio, avisa para onde vai e espera a pessoa escolher. Quem
/// não tem chave não vê nada, e quem já escolheu muda nos Ajustes.
///
/// Devolve falso se ela fechou sem escolher: aí o trabalho não começa.
Future<bool> askGemini(BuildContext context, GeminiUse use) async {
  final settings = await GeminiSettings.load();
  final known = switch (use) {
    GeminiUse.sound => settings.sound,
    GeminiUse.pictures => settings.pictures,
    GeminiUse.style => settings.style,
  };
  if (!settings.hasKey || known != null || !context.mounted) return true;
  final answer = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
    title: Text(use.question),
    content: SingleChildScrollView(child: Text('${use.text}\n\nNa chave grátis, o Google pode usar o que recebe para '
        'melhorar os produtos dele. Você pode mudar isto nos Ajustes.')),
    actionsOverflowButtonSpacing: 4,
    actions: [
      TextButton(onPressed: () => Navigator.pop(context, false), child: Text(use.no)),
      FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Usar o Gemini')),
    ]));
  if (answer == null) return false;
  final now = await GeminiSettings.load();
  await switch (use) {
    GeminiUse.sound => now.copyWith(sound: answer),
    GeminiUse.pictures => now.copyWith(pictures: answer),
    GeminiUse.style => now.copyWith(style: answer),
  }.save();
  return true;
}

/// Faz [work], que escuta a fala, depois de a pessoa escolher quem escuta.
Future<String?> askThenHear(BuildContext context, Future<String?> Function() work) async =>
    await askGemini(context, GeminiUse.sound) ? await work() : null;
