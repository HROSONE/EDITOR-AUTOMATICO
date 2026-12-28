import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'pages/automatic_transcription_page.dart';
import 'pages/narration_page.dart';
import 'services/app_updater.dart';
import 'widgets/update_banner.dart';
import 'widgets/video_preview.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const EditorAutomaticoApp());
}

class VideoProject {
  const VideoProject({required this.id, required this.title, required this.path, required this.addedAt,
    this.isAudio = false});
  final String id;
  final String title;
  final String path;
  final DateTime addedAt;

  /// Uma narração. Os projetos das versões antigas são todos de vídeo.
  final bool isAudio;

  Map<String, Object?> toJson() => {
    'id': id, 'title': title, 'path': path, 'addedAt': addedAt.toIso8601String(),
    if (isAudio) 'kind': 'audio',
  };

  factory VideoProject.fromJson(Map<String, dynamic> json) => VideoProject(
    id: json['id'] as String,
    title: json['title'] as String,
    path: json['path'] as String,
    addedAt: DateTime.parse(json['addedAt'] as String),
    isAudio: json['kind'] == 'audio',
  );
}

class ProjectStore {
  static const _key = 'saved_video_projects_v1';

  Future<List<VideoProject>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return [];
    try {
      final items = jsonDecode(raw) as List<dynamic>;
      return items.map((item) => VideoProject.fromJson(Map<String, dynamic>.from(item as Map)))
        .where((project) => File(project.path).existsSync()).toList()
        ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
    } on Object {
      return [];
    }
  }

  Future<void> save(List<VideoProject> projects) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(projects.map((p) => p.toJson()).toList()));
  }
}

class EditorAutomaticoApp extends StatelessWidget {
  const EditorAutomaticoApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Editor Automático',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF8B6CFF), brightness: Brightness.dark),
      scaffoldBackgroundColor: const Color(0xFF101014),
      useMaterial3: true,
    ),
    home: const EditorHomePage(),
  );
}

class EditorHomePage extends StatefulWidget {
  const EditorHomePage({super.key});
  @override
  State<EditorHomePage> createState() => _EditorHomePageState();
}

class _EditorHomePageState extends State<EditorHomePage> {
  final _store = ProjectStore();
  List<VideoProject> _projects = [];
  bool _loading = true;
  bool _importing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadProjects();
  }

  Future<void> _loadProjects() async {
    List<VideoProject> projects;
    try {
      projects = await _store.load();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() { _loading = false; _error = 'Não foi possível carregar os projetos: $error'; });
      return;
    }
    if (!mounted) return;
    setState(() { _projects = projects; _loading = false; });
  }

  Future<void> _import({required bool audio}) async {
    if (_importing) return;
    setState(() { _importing = true; _error = null; });
    try {
      final result = await FilePicker.platform.pickFiles(
        type: audio ? FileType.audio : FileType.video, allowMultiple: false, withData: false);
      if (result == null || result.files.isEmpty) {
        // A tela de arquivos do Android abre nos recentes, que muitas vezes não mostram áudio.
        if (audio && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            duration: Duration(seconds: 8),
            content: Text('Não achou o áudio? Na tela de arquivos, toque nos três risquinhos no alto e escolha “Áudio” ou “Downloads”.'),
          ));
        }
        return;
      }
      final picked = result.files.single;
      final sourcePath = picked.path;
      if (sourcePath == null || sourcePath.isEmpty) {
        throw const FileSystemException('O seletor não forneceu um caminho acessível para o arquivo.');
      }
      final source = File(sourcePath);
      if (!await source.exists()) throw const FileSystemException('O arquivo selecionado não existe.');
      final appDir = await getApplicationDocumentsDirectory();
      final mediaDir = Directory('${appDir.path}/${audio ? 'audios' : 'videos'}');
      await mediaDir.create(recursive: true);
      final ext = (picked.extension ?? '').toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
      final id = DateTime.now().microsecondsSinceEpoch.toString();
      final destination = File('${mediaDir.path}/$id.${ext.isNotEmpty ? ext : audio ? 'm4a' : 'mp4'}');
      await source.copy(destination.path);
      final project = VideoProject(id: id, title: picked.name, path: destination.path,
        addedAt: DateTime.now(), isAudio: audio);
      final updated = [project, ..._projects];
      await _store.save(updated);
      if (!mounted) return;
      setState(() => _projects = updated);
      await _openProject(project);
    } on Object catch (error) {
      if (mounted) setState(() => _error = 'Não foi possível importar o ${audio ? 'áudio' : 'vídeo'}: $error');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _openProject(VideoProject project) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => project.isAudio
        ? NarrationPage(audioPath: project.path, projectId: project.id, title: project.title)
        : VideoEditorPage(project: project)));
    await _loadProjects();
  }

  Future<void> _deleteProject(VideoProject project) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Excluir projeto?'),
        content: Text('${project.isAudio ? 'A narração' : 'O vídeo'} “${project.title}” ${project.isAudio ? 'será removida' : 'será removido'} do aplicativo.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Excluir')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final file = File(project.path);
      if (await file.exists()) await file.delete();
      final support = await getApplicationSupportDirectory();
      final projectWork = Directory('${support.path}/automatic_editor/${project.id}');
      if (await projectWork.exists()) await projectWork.delete(recursive: true);
      final updated = _projects.where((p) => p.id != project.id).toList();
      await _store.save(updated);
      if (mounted) setState(() => _projects = updated);
    } on Object catch (error) {
      if (mounted) setState(() => _error = 'Não foi possível excluir: $error');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Editor Automático'), actions: [
      IconButton(tooltip: 'Sobre', onPressed: () => showAboutDialog(
        context: context, applicationName: 'Editor Automático', applicationVersion: AppBuild.version,
        applicationLegalese: 'Processamento local. Seus arquivos não são enviados automaticamente.',
      ), icon: const Icon(Icons.info_outline)),
    ]),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: _importing ? null : () => _import(audio: false),
      icon: _importing
        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
        : const Icon(Icons.add),
      label: Text(_importing ? 'Importando…' : 'Importar vídeo'),
    ),
    body: SafeArea(child: _loading
      ? const Center(child: CircularProgressIndicator())
      : RefreshIndicator(onRefresh: _loadProjects, child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 100),
        children: [
          const UpdateBanner(),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [Color(0xFF30244F), Color(0xFF1B1A28)]),
              borderRadius: BorderRadius.circular(20),
            ),
            child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.movie_filter_outlined, size: 38),
              SizedBox(height: 14),
              Text('Seu vídeo. Seu dispositivo. Seu controle.', style: TextStyle(fontSize: 23, fontWeight: FontWeight.w600)),
              SizedBox(height: 8),
              Text('Importe um arquivo, assista e prepare seu projeto. Os arquivos ficam armazenados localmente no aplicativo.'),
            ]),
          ),
          const SizedBox(height: 14),
          Card(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
              leading: const Icon(Icons.mic_none, size: 30),
              title: const Text('Subir narração'),
              subtitle: const Text('Mande só o áudio. O app corta as pausas e devolve a narração pronta.'),
              onTap: _importing ? null : () => _import(audio: true),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 14),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          const SizedBox(height: 26),
          Row(children: [
            Text('Seus projetos', style: Theme.of(context).textTheme.titleLarge),
            const Spacer(),
            Text('${_projects.length}'),
          ]),
          const SizedBox(height: 12),
          if (_projects.isEmpty)
            const Card(child: Padding(
              padding: EdgeInsets.all(28),
              child: Column(children: [
                Icon(Icons.video_library_outlined, size: 42),
                SizedBox(height: 12),
                Text('Nenhum projeto por aqui ainda.'),
                Text('Suba uma narração ou importe um vídeo.'),
              ]),
            ))
          else
            ..._projects.map((project) => Card(
              margin: const EdgeInsets.only(bottom: 9),
              child: ListTile(
                leading: CircleAvatar(child: Icon(project.isAudio ? Icons.mic_none : Icons.play_arrow)),
                title: Text(project.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text('Adicionado em ${project.addedAt.day.toString().padLeft(2, '0')}/${project.addedAt.month.toString().padLeft(2, '0')}/${project.addedAt.year}'),
                onTap: () => _openProject(project),
                trailing: PopupMenuButton<String>(
                  onSelected: (value) { if (value == 'delete') _deleteProject(project); },
                  itemBuilder: (_) => const [PopupMenuItem(value: 'delete', child: Text('Excluir projeto'))],
                ),
              ),
            )),
        ],
      )),
    ),
  );
}

class SubtitleCue {
  SubtitleCue({required this.start, required this.end, required this.text});
  final Duration start;
  final Duration end;
  final String text;
}

class VideoEditorPage extends StatefulWidget {
  const VideoEditorPage({super.key, required this.project});
  final VideoProject project;
  @override
  State<VideoEditorPage> createState() => _VideoEditorPageState();
}

class _VideoEditorPageState extends State<VideoEditorPage> {
  VideoPlayerController? _controller;
  bool _loading = true;
  String? _error;
  final List<SubtitleCue> _cues = [];

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    try {
      final controller = VideoPlayerController.file(File(widget.project.path));
      _controller = controller;
      await controller.initialize();
      await controller.setLooping(false);
      if (mounted) setState(() => _loading = false);
    } on Object catch (error) {
      if (mounted) setState(() { _loading = false; _error = 'Não foi possível abrir o vídeo: $error'; });
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _addCue() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    final textController = TextEditingController();
    final start = controller.value.position;
    final end = Duration(milliseconds: (start.inMilliseconds + 2500).clamp(0, controller.value.duration.inMilliseconds).toInt());
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nova legenda'),
        content: TextField(controller: textController, autofocus: true, maxLines: 3,
          decoration: const InputDecoration(hintText: 'Digite o texto', border: OutlineInputBorder())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, textController.text.trim()), child: const Text('Adicionar')),
        ],
      ),
    );
    textController.dispose();
    if (result == null || result.isEmpty || !mounted) return;
    setState(() {
      _cues.add(SubtitleCue(start: start, end: end, text: result));
      _cues.sort((a, b) => a.start.compareTo(b.start));
    });
  }

  String _srtTime(Duration value) {
    final h = value.inHours.toString().padLeft(2, '0');
    final m = (value.inMinutes % 60).toString().padLeft(2, '0');
    final s = (value.inSeconds % 60).toString().padLeft(2, '0');
    final ms = (value.inMilliseconds % 1000).toString().padLeft(3, '0');
    return '$h:$m:$s,$ms';
  }

  Future<void> _exportSrt() async {
    if (_cues.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Adicione pelo menos uma legenda primeiro.')));
      return;
    }
    try {
      final dir = await getApplicationDocumentsDirectory();
      final base = widget.project.title.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
      final file = File('${dir.path}/${base}_legendas.srt');
      final out = StringBuffer();
      for (var i = 0; i < _cues.length; i++) {
        final cue = _cues[i];
        out.writeln(i + 1);
        out.writeln('${_srtTime(cue.start)} --> ${_srtTime(cue.end)}');
        out.writeln(cue.text);
        out.writeln();
      }
      await file.writeAsString(out.toString(), flush: true);
      await Share.shareXFiles([XFile(file.path, mimeType: 'application/x-subrip')], text: 'Legendas de ${widget.project.title}');
    } on Object catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Falha ao exportar SRT: $error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Scaffold(
      appBar: AppBar(title: Text(widget.project.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [IconButton(tooltip: 'Exportar SRT', onPressed: _exportSrt, icon: const Icon(Icons.file_download_outlined))]),
      body: SafeArea(child: ListView(padding: const EdgeInsets.all(16), children: [
        if (controller != null && controller.value.isInitialized)
          VideoPreview(controller: controller)
        else
          AspectRatio(aspectRatio: 16 / 9, child: DecoratedBox(
            decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(14)),
            child: Center(child: _loading
              ? const CircularProgressIndicator()
              : _error != null
                ? Padding(padding: const EdgeInsets.all(16), child: Text(_error!, textAlign: TextAlign.center))
                : const Icon(Icons.videocam_off, size: 48)),
          )),
        const SizedBox(height: 18),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: _loading || _error != null
                ? null
                : () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => AutomaticTranscriptionPage(
                      videoPath: widget.project.path,
                      projectId: widget.project.id,
                      title: widget.project.title,
                      sourceDuration: controller!.value.duration,
                    ),
                  )),
            icon: const Icon(Icons.auto_awesome),
            label: const Text('Gerar legendas automaticamente'),
          ),
        ),
        const SizedBox(height: 18),
        Row(children: [
          Expanded(child: Text('Legendas', style: Theme.of(context).textTheme.titleLarge)),
          FilledButton.tonalIcon(onPressed: _loading || _error != null ? null : _addCue,
            icon: const Icon(Icons.add), label: const Text('Adicionar')),
        ]),
        if (_cues.isEmpty)
          const Padding(padding: EdgeInsets.symmetric(vertical: 22),
            child: Text('Nenhuma legenda adicionada a esta revisão. Use “Gerar legendas automaticamente” para transcrever o vídeo; a edição manual é opcional.', textAlign: TextAlign.center))
        else
          ..._cues.asMap().entries.map((entry) {
            final index = entry.key;
            final cue = entry.value;
            return Card(child: ListTile(
              leading: Text('${index + 1}'),
              title: Text(cue.text),
              subtitle: Text('${formatClock(cue.start)} – ${formatClock(cue.end)}'),
              onTap: () => controller?.seekTo(cue.start),
              trailing: IconButton(tooltip: 'Excluir legenda', onPressed: () => setState(() => _cues.removeAt(index)), icon: const Icon(Icons.delete_outline)),
            ));
          }),
        const SizedBox(height: 16),
        const Card(child: Padding(padding: EdgeInsets.all(14),
          child: Text('A análise automática cria um plano de cortes e sincroniza as legendas com o vídeo final. A revisão manual é opcional.'))),
      ])),
    );
  }
}
