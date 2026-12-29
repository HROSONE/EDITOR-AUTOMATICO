import 'package:flutter/material.dart';

import '../services/gemini.dart';

/// O que o app quer mandar para o Google.
enum GeminiUse {
  sound('Usar o Gemini para escutar?',
    'O som da sua fala vai para o Google, que escuta bem mais rápido que o celular.', 'Escutar só no celular'),
  pictures('Usar o Gemini para enxergar o vídeo?',
    'Algumas fotos tiradas do seu vídeo vão para o Google, que diz onde está o assunto para o zoom ir nele.', 'Zoom sempre no meio');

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
  final known = use == GeminiUse.sound ? settings.sound : settings.pictures;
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
  await (use == GeminiUse.sound ? now.copyWith(sound: answer) : now.copyWith(pictures: answer)).save();
  return true;
}

/// Faz [work], que escuta a fala, depois de a pessoa escolher quem escuta.
Future<String?> askThenHear(BuildContext context, Future<String?> Function() work) async =>
    await askGemini(context, GeminiUse.sound) ? await work() : null;
