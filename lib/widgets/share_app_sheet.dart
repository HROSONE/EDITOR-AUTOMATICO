import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../services/app_installer.dart';
import '../services/app_updater.dart';
import '../studio/palette.dart';

const _hello = 'Editor Automático para Android: corta as pausas, tira as frases repetidas e põe a legenda no vídeo.';

Future<void> showShareApp(BuildContext context, {AppInstaller Function() installer = AppInstaller.new}) =>
    showModalBottomSheet<void>(context: context, showDragHandle: true, backgroundColor: Palette.surface,
      isScrollControlled: true, builder: (_) => ShareAppSheet(installer: installer));

/// Mandar o app para outra pessoa: o link, ou o próprio arquivo de instalar.
class ShareAppSheet extends StatefulWidget {
  const ShareAppSheet({super.key, this.installer = AppInstaller.new});
  final AppInstaller Function() installer;

  @override
  State<ShareAppSheet> createState() => _ShareAppSheetState();
}

class _ShareAppSheetState extends State<ShareAppSheet> {
  AppInstaller? _running;
  (int, int)? _progress;
  String? _error;

  @override
  void dispose() {
    // Fechar a janela também desiste do que estava baixando.
    _running?.cancel();
    super.dispose();
  }

  void _link() {
    Navigator.pop(context);
    unawaited(Share.share('$_hello\n\nToque no link para baixar e depois abra o arquivo para instalar:\n${AppBuild.installerUrl}'));
  }

  Future<void> _file() async {
    final installer = widget.installer();
    setState(() { _running = installer; _progress = null; _error = null; });
    try {
      var shown = -1;
      final file = await installer.fetch(onProgress: (received, total) {
        final percent = total > 0 ? received * 100 ~/ total : 0;
        if (percent == shown || !mounted) return;
        shown = percent;
        setState(() => _progress = (received, total));
      });
      if (!mounted) return;
      setState(() => _running = null);
      Navigator.pop(context);
      await Share.shareXFiles([XFile(file.path, mimeType: 'application/vnd.android.package-archive')]);
    } on InstallerCancelled {
      if (mounted) setState(() => _running = null);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _running = null;
        _error = error is SocketException || error is HandshakeException || error is TimeoutException || error is HttpException
          ? 'Não deu para baixar. Confira a internet e tente de novo.'
          : error is FileSystemException && error.osError == null ? error.message : 'Não deu para preparar o arquivo: $error';
      });
    }
  }

  String _mb(int bytes) => '${(bytes / 1000000).round()}';

  @override
  Widget build(BuildContext context) {
    final progress = _progress;
    return SafeArea(child: Padding(padding: const EdgeInsets.fromLTRB(8, 0, 8, 16), child: Column(
      mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text('Compartilhar app', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
        if (_running == null) ...[
          ListTile(leading: const Icon(Icons.link), title: const Text('Mandar o link'),
            subtitle: const Text('A pessoa toca e baixa a versão mais nova.'), onTap: _link),
          ListTile(leading: const Icon(Icons.android), title: const Text('Mandar o arquivo APK'),
            subtitle: const Text('Baixa cerca de 60 MB antes de mandar.'), onTap: _file),
          if (_error != null) Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
        ] else Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SizedBox(height: 8),
            Text(progress == null ? 'Preparando o arquivo…' : 'Baixando o arquivo: ${_mb(progress.$1)} de ${_mb(progress.$2)} MB'),
            const SizedBox(height: 12),
            LinearProgressIndicator(value: progress == null || progress.$2 <= 0 ? null : progress.$1 / progress.$2),
            const SizedBox(height: 8),
            Align(alignment: Alignment.centerRight,
              child: TextButton(onPressed: () => _running?.cancel(), child: const Text('Cancelar'))),
          ])),
      ])));
  }
}
