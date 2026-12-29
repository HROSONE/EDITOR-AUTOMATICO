import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../services/device_bridge.dart';
import '../services/gallery.dart';
import '../services/project_backup.dart';
import '../services/project_store.dart';
import '../studio/palette.dart';

/// Guardar os projetos fora do app e trazer de volta, para trocar de celular ou
/// instalar o app do zero sem perder nada.
class BackupCard extends StatefulWidget {
  const BackupCard({super.key, this.downloads = '/storage/emulated/0/Download', this.pick = _pickFile, this.send = _sendFile});

  /// A pasta Downloads do celular. O Android 11 em diante deixa o app criar arquivos
  /// nela sem pedir nada, e eles ficam lá quando o app é removido.
  final String downloads;
  final Future<String?> Function() pick;

  /// Onde Downloads não aceita, a pessoa escolhe para onde mandar.
  final Future<void> Function(String path) send;

  static Future<String?> _pickFile() async {
    try {
      return await const PhoneGallery().pickBackup();
    } on CopyFailed {
      throw const BackupProblem('Não consegui copiar esse arquivo. Veja se há espaço livre no celular e tente de novo.');
    } on NoGallery {
      return (await FilePicker.platform.pickFiles(type: FileType.any, allowMultiple: false, withData: false))?.files.firstOrNull?.path;
    }
  }

  static Future<void> _sendFile(String path) => Share.shareXFiles([XFile(path, mimeType: 'application/x-tar')]);

  @override
  State<BackupCard> createState() => _BackupCardState();
}

class _BackupCardState extends State<BackupCard> {
  ProjectBackup? _running;
  bool _busy = false;
  String _doing = '';
  double? _done;
  String? _message;
  bool _failed = false;
  final _answer = GlobalKey();

  @override
  void dispose() {
    _running?.cancel();
    super.dispose();
  }

  Future<void> _run(String doing, Future<String?> Function(ProjectBackup backup) work) async {
    if (_busy) return;
    setState(() { _busy = true; _doing = doing; _done = null; _message = null; _failed = false; });
    ProjectBackup? backup;
    String? message;
    var failed = false;
    try {
      backup = ProjectBackup(documents: await getApplicationDocumentsDirectory(), support: await getApplicationSupportDirectory());
      if (!mounted) return;
      setState(() => _running = backup);
      await DeviceBridge.keepScreenOn(true);
      message = await work(backup);
    } on BackupProblem catch (problem) {
      message = problem.message == 'Cancelado.' ? null : problem.message;
      failed = true;
    } on Object catch (error) {
      message = 'Não deu certo: $error';
      failed = true;
    } finally {
      await DeviceBridge.keepScreenOn(false);
    }
    if (!mounted) return;
    setState(() { _busy = false; _running = null; _message = message; _failed = failed; });
    // Em tela pequena a resposta nasce embaixo da dobra.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_answer.currentContext case final place? when place.mounted) {
        Scrollable.ensureVisible(place, duration: const Duration(milliseconds: 250),
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
      }
    });
  }

  void _step(double done) {
    if (mounted && (_done == null || (done * 100).floor() != (_done! * 100).floor())) setState(() => _done = done);
  }

  Future<void> _save() => _run('Guardando os projetos', (backup) async {
    final projects = await ProjectStore().load();
    if (projects.isEmpty) throw const BackupProblem('Ainda não há projetos para guardar.');
    final free = await DeviceBridge.freeStorageBytes(), size = await backup.sizeOf(projects);
    if (free != null && free < size + (50 << 20)) {
      throw BackupProblem('Falta espaço no celular: os projetos ocupam ${_size(size)} e há ${_size(free)} livres.');
    }
    final count = projects.length == 1 ? '1 projeto guardado' : '${projects.length} projetos guardados';
    try {
      final file = await _free(widget.downloads);
      await backup.save(projects, file, onProgress: _step);
      return '$count em Downloads, no arquivo ${file.uri.pathSegments.last}. Ele continua lá mesmo se você tirar o app.';
    } on FileSystemException {
      final folder = Directory('${(await getTemporaryDirectory()).path}/guardar');
      if (await folder.exists()) await folder.delete(recursive: true);
      await folder.create(recursive: true);
      final file = await _free(folder.path);
      await backup.save(projects, file, onProgress: _step);
      if (!mounted) return null;
      await widget.send(file.path);
      return 'Confira se o arquivo chegou onde você mandou antes de tirar o app do celular.';
    }
  });

  /// Um nome que ainda não existe na pasta.
  Future<File> _free(String folder) async {
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final base = 'projetos-editor-${now.year}-${two(now.month)}-${two(now.day)}';
    for (var i = 1; ; i++) {
      final file = File('$folder/$base${i == 1 ? '' : '-$i'}.tar');
      if (!await file.exists()) return file;
    }
  }

  /// Os arquivos guardados que o Android deixa este app ler. Depois de instalar o
  /// app de novo ele esconde os antigos, e só a tela de arquivos chega neles.
  Future<List<_Saved>> _saved() async {
    final found = <_Saved>[];
    try {
      await for (final file in Directory(widget.downloads).list()) {
        if (file is! File || !_name.hasMatch(file.uri.pathSegments.last)) continue;
        try {
          await (await file.open()).close();
          final about = await file.stat();
          found.add((file: file, at: about.modified, size: about.size));
        } on FileSystemException {
          continue;
        }
      }
    } on FileSystemException {
      return found;
    }
    return found..sort((a, b) => b.at.compareTo(a.at));
  }

  static final _name = RegExp(r'^projetos-editor-.*\.tar$');

  Future<void> _bring() async {
    if (_busy) return;
    final saved = await _saved();
    if (!mounted) return;
    final choice = await showModalBottomSheet<_Choice>(context: context, isScrollControlled: true, showDragHandle: true,
      backgroundColor: Palette.surface, builder: (_) => _BringSheet(saved: saved));
    if (choice == null || !mounted) return;
    await _restore(choice.file);
  }

  Future<void> _restore(File? chosen) => _run('Trazendo os projetos', (backup) async {
    final path = chosen?.path ?? await widget.pick();
    if (!mounted) return null;
    if (path == null) {
      throw const BackupProblem('Nenhum arquivo foi escolhido, e nada mudou. Toque em “Trazer de volta” para tentar de novo.');
    }
    final store = ProjectStore(), file = File(path);
    try {
      final current = await store.load();
      final back = await backup.restore(file, current, onProgress: _step);
      await store.save([...current, ...back.projects]);
      final count = back.projects.length;
      return [
        if (count == 1) '1 projeto voltou.' else if (count > 1) '$count projetos voltaram.',
        if (count == 0) 'Todos os projetos desse arquivo já estão no app.'
        else if (back.already == 1) '1 já estava no app e ficou como estava.'
        else if (back.already > 1) '${back.already} já estavam no app e ficaram como estavam.',
      ].join(' ');
    } finally {
      // O seletor entrega uma cópia temporária, que pode ser enorme.
      final cache = await getTemporaryDirectory();
      if (path.startsWith('${cache.path}/') && await file.exists()) await file.delete();
    }
  });

  static String _size(int bytes) => bytes >= 1e9 ? '${(bytes / 1e9).toStringAsFixed(1).replaceAll('.', ',')} GB'
      : '${(bytes / 1e6).ceil()} MB';

  @override
  Widget build(BuildContext context) {
    final done = _done;
    return Material(color: Palette.surface, borderRadius: BorderRadius.circular(18), child: Padding(
      padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Container(width: 40, height: 40, decoration: BoxDecoration(color: Palette.voice, borderRadius: BorderRadius.circular(12)),
            child: const Icon(Icons.inventory_2_outlined, color: Palette.navy, size: 22)),
          const SizedBox(width: 12),
          Expanded(child: Semantics(container: true, header: true,
            child: const Text('Guardar os projetos', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)))),
        ]),
        const SizedBox(height: 14),
        const Text('Põe todos os seus projetos num arquivo só, fora do app. Serve para trocar de celular ou instalar o app '
            'de novo sem perder nada. A chave do Gemini não vai junto.', style: TextStyle(height: 1.4)),
        const SizedBox(height: 16),
        if (!_busy) ...[
          FilledButton.icon(style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
            onPressed: _save, icon: const Icon(Icons.download_outlined), label: const Text('Guardar agora')),
          const SizedBox(height: 8),
          OutlinedButton.icon(style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
            onPressed: _bring, icon: const Icon(Icons.restore), label: const Text('Trazer de volta')),
        ] else ...[
          Semantics(container: true, child: Text(done == null ? '$_doing…' : '$_doing: ${(done * 100).floor()}%')),
          const SizedBox(height: 12),
          LinearProgressIndicator(value: done),
          Align(alignment: Alignment.centerRight,
            child: TextButton(onPressed: () => _running?.cancel(), child: const Text('Cancelar'))),
        ],
        if (_message case final message?) Semantics(key: _answer, container: true, liveRegion: true, child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12), child: Text(message, style: TextStyle(height: 1.4,
            color: _failed ? Theme.of(context).colorScheme.error : Palette.voice)))),
      ])));
  }
}

typedef _Saved = ({File file, DateTime at, int size});

/// O arquivo tocado na lista, ou nenhum para procurar na tela de arquivos.
class _Choice {
  const _Choice(this.file);
  final File? file;
}

class _BringSheet extends StatelessWidget {
  const _BringSheet({required this.saved});
  final List<_Saved> saved;

  static String _when(DateTime at) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(at.day)}/${two(at.month)}/${at.year}, ${two(at.hour)}:${two(at.minute)}';
  }

  @override
  Widget build(BuildContext context) => SafeArea(child: SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Text('Trazer os projetos de volta', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
      const SizedBox(height: 10),
      if (saved.isNotEmpty) ...[
        const Text('Toque no arquivo que você quer trazer. O mais novo está em cima.', style: TextStyle(height: 1.4)),
        const SizedBox(height: 8),
        for (final item in saved) ListTile(contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.inventory_2_outlined, color: Palette.voice),
          title: Text('Guardado em ${_when(item.at)}'),
          subtitle: Text('${_BackupCardState._size(item.size)} · ${item.file.uri.pathSegments.last}'),
          onTap: () => Navigator.pop(context, _Choice(item.file))),
        const SizedBox(height: 8),
        OutlinedButton.icon(style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
          onPressed: () => Navigator.pop(context, const _Choice(null)),
          icon: const Icon(Icons.folder_open_outlined), label: const Text('Procurar em outro lugar')),
      ] else ...[
        const Text('Vai abrir a pasta Downloads do celular. Toque no arquivo que começa com “projetos-editor”.',
          style: TextStyle(height: 1.4)),
        const SizedBox(height: 8),
        const Text('Se ele não aparecer, toque nos três risquinhos no alto e escolha “Downloads”.',
          style: TextStyle(height: 1.4)),
        const SizedBox(height: 16),
        FilledButton.icon(style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
          onPressed: () => Navigator.pop(context, const _Choice(null)),
          icon: const Icon(Icons.folder_open_outlined), label: const Text('Escolher o arquivo')),
      ],
    ])));
}
