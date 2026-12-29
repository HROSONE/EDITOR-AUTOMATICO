import 'package:flutter/material.dart';

/// Corrige uma legenda. Devolve o texto novo, vazio para apagar ou nulo se desistir.
class EditCaptionDialog extends StatefulWidget {
  const EditCaptionDialog({super.key, required this.text});
  final String text;

  @override
  State<EditCaptionDialog> createState() => _EditCaptionDialogState();
}

class _EditCaptionDialogState extends State<EditCaptionDialog> {
  late final _controller = TextEditingController(text: widget.text);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Corrigir legenda'),
    content: TextField(
      controller: _controller, autofocus: true, minLines: 1, maxLines: 4,
      textCapitalization: TextCapitalization.sentences,
      decoration: const InputDecoration(border: OutlineInputBorder()),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context, ''), child: const Text('Apagar')),
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
      // Uma linha em branco no meio quebraria o arquivo de legenda.
      FilledButton(
        onPressed: () => Navigator.pop(context,
          _controller.text.split('\n').map((line) => line.trim()).where((line) => line.isNotEmpty).join('\n')),
        child: const Text('Salvar'),
      ),
    ],
  );
}
