import 'dart:async';

import 'package:flutter/material.dart';

import '../services/app_updater.dart';
import '../services/device_bridge.dart';

/// Procura atualização quando o app abre e mostra um cartão só se houver.
class UpdateBanner extends StatefulWidget {
  const UpdateBanner({super.key, this.updater});
  final AppUpdater? updater;

  @override
  State<UpdateBanner> createState() => _UpdateBannerState();
}

class _UpdateBannerState extends State<UpdateBanner> {
  late final AppUpdater _updater = widget.updater ?? AppUpdater();
  AppUpdate? _update;
  double? _progress;
  bool _ready = false;
  String? _message;
  Timer? _confirmTimer;

  @override
  void initState() {
    super.initState();
    _confirmTimer = Timer(const Duration(seconds: 1), () => _updater.confirmRunning().ignore());
    _check();
  }

  @override
  void dispose() {
    _confirmTimer?.cancel();
    super.dispose();
  }

  Future<void> _check() async {
    try {
      final update = await _updater.check();
      if (mounted && update != null) setState(() => _update = update);
    } on Object {
      // Sem internet não é motivo para incomodar: ele tenta na próxima abertura.
    }
  }

  Future<void> _download() async {
    setState(() { _progress = 0; _message = null; });
    try {
      await _updater.download(_update!, onProgress: (value) {
        if (mounted) setState(() => _progress = value);
      });
      if (mounted) setState(() { _progress = null; _ready = true; });
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _progress = null;
          _message = error is StateError ? error.message : 'Não deu pra baixar agora. Confira a internet e tente de novo.';
        });
      }
    }
  }

  Future<void> _restart() async {
    if (!await DeviceBridge.restart() && mounted) {
      setState(() => _message = 'Feche o app e abra de novo para usar a versão nova.');
    }
  }

  Future<void> _openPage() async {
    if (!await DeviceBridge.openUrl(_update!.page) && mounted) {
      setState(() => _message = 'Abra no navegador: ${_update!.page}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final update = _update;
    if (update == null) return const SizedBox.shrink();
    final String text;
    if (_ready) {
      text = 'Atualização baixada. Reabra o app para usar.';
    } else if (update.partial) {
      text = 'Tem versão nova. São só ${update.size} MB.';
    } else {
      text = 'Tem versão nova, mas esta mudou uma parte do app que precisa do instalador completo.';
    }
    return Card(
      color: Theme.of(context).colorScheme.secondaryContainer,
      margin: const EdgeInsets.only(bottom: 14),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(text, style: Theme.of(context).textTheme.titleMedium),
          if (update.notes.isNotEmpty) ...[const SizedBox(height: 6), Text(update.notes)],
          if (_message != null) ...[const SizedBox(height: 6), Text(_message!)],
          const SizedBox(height: 10),
          if (_progress != null)
            LinearProgressIndicator(value: _progress == 0 ? null : _progress)
          else if (_ready)
            FilledButton(onPressed: _restart, child: const Text('Reabrir agora'))
          else if (update.partial)
            FilledButton(onPressed: _download, child: const Text('Atualizar'))
          else
            FilledButton(onPressed: _openPage, child: const Text('Abrir página do instalador')),
        ]),
      ),
    );
  }
}
