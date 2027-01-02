import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../services/project_covers.dart';
import '../services/project_store.dart';
import '../services/speech_engine.dart';
import '../services/voice_recorder.dart';
import '../studio/media_tools.dart';
import '../studio/palette.dart';
import '../studio/studio_files.dart';
import '../studio/studio_page.dart';
import '../studio/studio_project.dart';
import '../widgets/share_app_sheet.dart';
import '../widgets/update_banner.dart';
import 'narration_page.dart';
import 'record_page.dart';
import 'settings_page.dart';
import 'video_editor_page.dart';
import 'voice_page.dart';

class EditorHomePage extends StatefulWidget {
  const EditorHomePage({super.key, this.picker = const PhonePicker(), this.tools,
    this.microphone = const PhoneMicrophone()});
  final Microphone microphone;
  final StudioPicker picker;
  final MediaTools? tools;

  @override
  State<EditorHomePage> createState() => _EditorHomePageState();
}

enum _Busy { none, video, audio }
enum _AudioChoice { record, write, pick }

class _EditorHomePageState extends State<EditorHomePage> {
  final _store = ProjectStore();
  late final MediaTools _tools = widget.tools ?? PhoneMediaTools();
  late final _covers = ProjectCovers(_tools);
  final _scroll = ScrollController();
  final _faces = <String, ProjectFace>{};
  List<VideoProject> _projects = [];
  bool _loading = true;
  bool _past = false;
  int _round = 0;
  _Busy _busy = _Busy.none;
  String? _error;

  @override
  void initState() {
    super.initState();
    // As horas do celular são escuras em cima do azul e claras depois dele.
    _scroll.addListener(() {
      final past = _scroll.offset > 250;
      if (past != _past) setState(() => _past = past);
    });
    unawaited(_loadProjects());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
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
    final round = ++_round;
    for (final project in projects) {
      final ProjectFace face;
      try {
        face = await _covers.of(project);
      } on Object {
        continue;
      }
      if (!mounted || round != _round) return;
      final cover = face.cover;
      if (cover != null) await FileImage(cover).evict();
      if (!mounted || round != _round) return;
      setState(() => _faces[project.id] = face);
    }
  }

  Future<void> _add(VideoProject project) async {
    final updated = [project, ..._projects];
    await _store.save(updated);
    if (mounted) setState(() => _projects = updated);
  }

  Future<void> _createVideo({bool fromFiles = false}) async {
    if (_busy != _Busy.none) return;
    setState(() { _busy = _Busy.video; _error = null; });
    try {
      final picked = await (fromFiles ? widget.picker.pictureFiles() : widget.picker.pictures());
      if (!mounted) return;
      if (picked.isEmpty) {
        if (!fromFiles) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(duration: const Duration(seconds: 8), persist: false,
            content: const Text(picturesHint),
            action: SnackBarAction(label: filesButton, onPressed: () => _createVideo(fromFiles: true))));
        }
        return;
      }
      final now = DateTime.now();
      final id = now.microsecondsSinceEpoch.toString();
      final files = StudioFiles(await SpeechEngine.projectDirectory(id), _tools);
      await files.save(const StudioProject());
      final project = VideoProject(id: id, title: _newName(now), path: files.projectFile.path, addedAt: now, isStudio: true);
      await _add(project);
      if (!mounted) return;
      setState(() => _busy = _Busy.none);
      await _open(project, picked: picked);
      // Nada entrou: não deixa um projeto vazio para trás.
      final made = await files.load();
      final kept = Directory('${files.folder.path}/midia');
      if (made != null && made.media.isEmpty && (!await kept.exists() || await kept.list().isEmpty)) {
        await _remove(project);
        await _loadProjects();
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = 'Não foi possível criar o vídeo: $error');
    } finally {
      if (mounted) setState(() => _busy = _Busy.none);
    }
  }

  String _newName(DateTime now) {
    final base = 'Vídeo de ${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}';
    final used = {for (final project in _projects) project.title};
    for (var i = 1; ; i++) {
      final name = i == 1 ? base : '$base ($i)';
      if (!used.contains(name)) return name;
    }
  }

  Future<void> _createAudio() async {
    if (_busy != _Busy.none) return;
    final choice = await showModalBottomSheet<_AudioChoice>(
      context: context, backgroundColor: Palette.surface, showDragHandle: true, isScrollControlled: true,
      builder: (context) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(leading: const Icon(Icons.mic, color: Palette.red, size: 30), title: const Text('Gravar agora'),
          subtitle: const Text('Você fala, e depois o app corta as pausas e tira as frases repetidas.'),
          onTap: () => Navigator.pop(context, _AudioChoice.record)),
        ListTile(leading: const Icon(Icons.record_voice_over_outlined, color: Palette.blue, size: 30),
          title: const Text('Escrever e o app fala'),
          subtitle: const Text('Gera narração do roteiro: 30+ vozes Gemini ou 4 offline.'),
          onTap: () => Navigator.pop(context, _AudioChoice.write)),
        ListTile(leading: const Icon(Icons.graphic_eq, color: Palette.voice, size: 30), title: const Text('Escolher um áudio'),
          subtitle: const Text('Uma gravação que já está no celular.'),
          onTap: () => Navigator.pop(context, _AudioChoice.pick)),
        const SizedBox(height: 12),
      ])));
    if (choice == null || !mounted) return;
    setState(() { _busy = _Busy.audio; _error = null; });
    try {
      if (choice == _AudioChoice.record) {
        final recorded = await recordVoice(context, _tools, microphone: widget.microphone);
        if (recorded == null) return;
        final project = await _keepAudio(File(recorded.file.path), recorded.file.name, 'm4a');
        await recorded.take.discard();
        if (mounted) await _open(project);
        return;
      }
      if (choice == _AudioChoice.write) {
        final written = await writeNarration(context, tools: _tools);
        if (written == null) return;
        final ext = written.name.toLowerCase().endsWith('.m4a') ? 'm4a' : 'wav';
        final project = await _keepAudio(File(written.path), written.name, ext);
        await _discardTempNarration(written.path);
        if (mounted) await _open(project);
        return;
      }
      final result = await FilePicker.platform.pickFiles(type: FileType.audio, allowMultiple: false, withData: false);
      if (result == null || result.files.isEmpty) {
        // A tela de arquivos do Android abre nos recentes, que muitas vezes não mostram áudio.
        if (mounted) {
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
      final project = await _keepAudio(source, picked.name, picked.extension ?? '');
      if (mounted) await _open(project);
    } on Object catch (error) {
      if (mounted) setState(() => _error = 'Não foi possível importar o áudio: $error');
    } finally {
      if (mounted) setState(() => _busy = _Busy.none);
    }
  }

  Future<void> _openNarration() async {
    if (_busy != _Busy.none) return;
    final written = await writeNarration(context, tools: _tools);
    if (written == null || !mounted) return;
    setState(() { _busy = _Busy.audio; _error = null; });
    try {
      final ext = written.name.toLowerCase().endsWith('.m4a') ? 'm4a' : 'wav';
      final project = await _keepAudio(File(written.path), written.name, ext);
      await _discardTempNarration(written.path);
      if (mounted) await _open(project);
    } on Object catch (error) {
      if (mounted) setState(() => _error = 'Não foi possível importar a narração: $error');
    } finally {
      if (mounted) setState(() => _busy = _Busy.none);
    }
  }

  Future<void> _discardTempNarration(String path) async {
    if (!path.contains('/narracoes/')) return;
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } on Object {
      // Melhor esforço: o áudio já está copiado nos projetos.
    }
  }

  Future<VideoProject> _keepAudio(File source, String name, String extension) async {
    final folder = Directory('${(await getApplicationDocumentsDirectory()).path}/audios');
    await folder.create(recursive: true);
    final ext = extension.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final destination = File('${folder.path}/$id.${ext.isNotEmpty ? ext : 'm4a'}');
    await source.copy(destination.path);
    final project = VideoProject(id: id, title: name, path: destination.path, addedAt: DateTime.now(), isAudio: true);
    await _add(project);
    return project;
  }

  Future<void> _open(VideoProject project, {List<PickedFile> picked = const []}) async {
    final folder = project.isStudio ? await SpeechEngine.projectDirectory(project.id) : null;
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => folder != null
        ? StudioPage(files: StudioFiles(folder, _tools), title: project.title, picked: picked, picker: widget.picker,
            onRenamed: (title) => _rename(project, title))
        : project.isAudio
          ? NarrationPage(audioPath: project.path, projectId: project.id, title: project.title)
          : VideoEditorPage(project: project)));
    // Os projetos relidos trazem a capa e a duração novas.
    unawaited(_loadProjects());
  }

  Future<void> _rename(VideoProject project, String title) async {
    final updated = [for (final other in _projects) other.id == project.id ? other.renamed(title) : other];
    await _store.save(updated);
    if (mounted) setState(() => _projects = updated);
  }

  Future<void> _remove(VideoProject project) async {
    final file = File(project.path);
    if (await file.exists()) await file.delete();
    final support = await getApplicationSupportDirectory();
    final work = Directory('${support.path}/automatic_editor/${project.id}');
    if (await work.exists()) await work.delete(recursive: true);
    final updated = _projects.where((other) => other.id != project.id).toList();
    await _store.save(updated);
    if (mounted) setState(() => _projects = updated);
  }

  Future<void> _delete(VideoProject project) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Excluir projeto?'),
        content: Text('“${project.title}” será removido do aplicativo. O que você já salvou na galeria continua lá.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Excluir')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _remove(project);
    } on Object catch (error) {
      if (mounted) setState(() => _error = 'Não foi possível excluir: $error');
    }
  }

  Future<void> _menu(VideoProject project, String choice) async {
    if (choice == 'delete') return _delete(project);
    final name = await askProjectName(context, project.title);
    if (name != null && mounted) await _rename(project, name);
  }

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: (_past ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(statusBarColor: Colors.transparent),
    child: Scaffold(body: CustomScrollView(controller: _scroll, slivers: [
      SliverToBoxAdapter(child: _hero()),
      if (_error != null) SliverPadding(padding: const EdgeInsets.fromLTRB(20, 16, 20, 0), sliver: SliverToBoxAdapter(
        child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)))),
      SliverPadding(padding: const EdgeInsets.fromLTRB(20, 26, 20, 12), sliver: SliverToBoxAdapter(child: Row(children: [
        const Text('Seus projetos', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        const Spacer(),
        if (_projects.isNotEmpty) Text('${_projects.length}', style: const TextStyle(color: Palette.muted)),
      ]))),
      if (_loading)
        const SliverToBoxAdapter(child: Center(child: CircularProgressIndicator()))
      else if (_projects.isEmpty)
        const SliverPadding(padding: EdgeInsets.symmetric(horizontal: 20), sliver: SliverToBoxAdapter(
          child: Text('Seu primeiro projeto vai aparecer aqui.', style: TextStyle(color: Palette.muted))))
      else
        SliverPadding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.paddingOf(context).bottom),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 120, crossAxisSpacing: 10, mainAxisSpacing: 16, childAspectRatio: 0.62),
            itemCount: _projects.length,
            itemBuilder: (context, index) => _ProjectTile(project: _projects[index], face: _faces[_projects[index].id],
              onOpen: () => _open(_projects[index]), onChoice: (choice) => _menu(_projects[index], choice)))),
    ])));

  Widget _hero() => Stack(children: [
    const Positioned(left: 0, right: 0, top: 0, bottom: 122, child: CustomPaint(painter: _Grid())),
    Padding(padding: EdgeInsets.fromLTRB(20, MediaQuery.paddingOf(context).top + 14, 20, 0), child: Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        const UpdateBanner(),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Expanded(child: FittedBox(alignment: Alignment.centerLeft, fit: BoxFit.scaleDown, child: _Logo())),
          IconButton.filled(tooltip: 'Ajustes', icon: const Icon(Icons.settings_outlined),
            style: IconButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Palette.navy,
              fixedSize: const Size.square(46), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
            onPressed: () async {
              await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SettingsPage()));
              // Projetos guardados podem ter voltado.
              unawaited(_loadProjects());
            }),
        ]),
        const Text('Corta as pausas, tira as frases repetidas e põe a legenda por você.',
          style: TextStyle(color: Palette.navy, fontSize: 15.5, height: 1.32, fontWeight: FontWeight.w600)),
        const SizedBox(height: 20),
        Row(children: [
          Expanded(child: _Square(icon: Icons.movie_creation_outlined, title: 'Criar vídeo',
            text: 'Com vídeos e fotos da galeria', color: Palette.red, ink: Colors.white,
            busy: _busy == _Busy.video, onTap: _busy == _Busy.none ? _createVideo : null)),
          const SizedBox(width: 12),
          Expanded(child: _Square(icon: Icons.graphic_eq, title: 'Só áudio',
            text: 'Grave, escolha ou escreva o roteiro', color: Palette.paper, ink: Palette.navy,
            busy: _busy == _Busy.audio, onTap: _busy == _Busy.none ? _createAudio : null)),
        ]),
        const SizedBox(height: 12),
        Material(
          color: Palette.surface,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: _busy == _Busy.none ? _openNarration : null,
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: Palette.voiceDark,
                  child: Icon(Icons.face_retouching_natural, color: Palette.voice, size: 22),
                ),
                SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Narração', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, color: Palette.paper)),
                      Text('Gemini (online) e 4 vozes offline PT-BR', style: TextStyle(fontSize: 12.5, color: Palette.muted)),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, size: 20, color: Palette.muted),
              ]),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Material(color: Palette.surface, borderRadius: BorderRadius.circular(14), clipBehavior: Clip.antiAlias,
          child: InkWell(onTap: () => showShareApp(context), child: const Padding(padding: EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            child: Row(children: [
              Icon(Icons.share_outlined, size: 20, color: Palette.paper),
              SizedBox(width: 12),
              Expanded(child: Text('Compartilhar app', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600))),
              Icon(Icons.chevron_right, size: 20, color: Palette.muted),
            ])))),
      ])),
  ]);
}

/// O nome do app com o contorno branco das capas dele.
class _Logo extends StatelessWidget {
  const _Logo();

  Widget _word(String text, Color color) {
    TextStyle style(Paint paint) => TextStyle(fontFamily: 'Anton', fontSize: 46, height: 1.15, foreground: paint);
    return Stack(children: [
      Text(text, style: style(Paint()..style = PaintingStyle.stroke..strokeWidth = 7
        ..strokeJoin = StrokeJoin.round..color = Colors.white)),
      Text(text, style: style(Paint()..color = color)),
    ]);
  }

  @override
  Widget build(BuildContext context) => Semantics(label: 'Editor Automático', header: true, excludeSemantics: true,
    child: MediaQuery.withNoTextScaling(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _word('EDITOR', Palette.navy),
      Transform.translate(offset: const Offset(0, -8), child: _word('AUTOMÁTICO', Palette.red)),
    ])));
}

/// O azul gradeado dos vídeos dele.
class _Grid extends CustomPainter {
  const _Grid();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, Paint()..color = Palette.blue);
    final thin = Paint()..color = Colors.white.withValues(alpha: 0.26)..strokeWidth = 0.8;
    final thick = Paint()..color = Colors.white.withValues(alpha: 0.6)..strokeWidth = 1.6;
    for (var i = 0; i * 18 < size.width; i++) {
      canvas.drawLine(Offset(i * 18, 0), Offset(i * 18, size.height), i % 4 == 2 ? thick : thin);
    }
    for (var i = 0; 6 + i * 18 < size.height; i++) {
      canvas.drawLine(Offset(0, 6 + i * 18), Offset(size.width, 6 + i * 18), i % 4 == 1 ? thick : thin);
    }
  }

  @override
  bool shouldRepaint(_Grid old) => false;
}

class _Square extends StatelessWidget {
  const _Square({required this.icon, required this.title, required this.text, required this.color, required this.ink,
    required this.busy, required this.onTap});
  final IconData icon;
  final String title;
  final String text;
  final Color color;
  final Color ink;
  final bool busy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => AspectRatio(aspectRatio: 1, child: Material(
    color: color, borderRadius: BorderRadius.circular(20), clipBehavior: Clip.antiAlias,
    child: InkWell(onTap: onTap, child: Padding(padding: const EdgeInsets.all(16), child: Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox.square(dimension: 42, child: busy
          ? Padding(padding: const EdgeInsets.all(6), child: CircularProgressIndicator(color: ink, strokeWidth: 3))
          : Icon(icon, size: 42, color: ink)),
        const Spacer(),
        FittedBox(child: Text(title, style: TextStyle(fontFamily: 'Anton', fontSize: 23, height: 1.2, color: ink))),
        const SizedBox(height: 3),
        Flexible(flex: 3, child: Text(busy ? 'Abrindo…' : text, maxLines: 2, overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12.5, height: 1.25, color: ink.withValues(alpha: 0.85)))),
      ])))));
}

class _ProjectTile extends StatelessWidget {
  const _ProjectTile({required this.project, required this.face, required this.onOpen, required this.onChoice});
  final VideoProject project;
  final ProjectFace? face;
  final VoidCallback onOpen;
  final ValueChanged<String> onChoice;

  @override
  Widget build(BuildContext context) {
    final duration = face?.duration;
    final name = project.title.replaceFirst(RegExp(r'\.[A-Za-z0-9]{2,4}$'), '');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(child: Material(color: Palette.surface, borderRadius: BorderRadius.circular(12), clipBehavior: Clip.antiAlias,
        child: Stack(fit: StackFit.expand, children: [
          if (face?.cover case final cover?)
            Image.file(cover, key: ValueKey(face), fit: BoxFit.cover, gaplessPlayback: true,
              errorBuilder: (_, __, ___) => const SizedBox())
          else if (project.isAudio)
            const Center(child: Icon(Icons.graphic_eq, size: 44, color: Palette.voice)),
          Material(type: MaterialType.transparency, child: Semantics(label: name, button: true,
            child: InkWell(onTap: onOpen))),
          Positioned(left: 6, bottom: 6, child: IgnorePointer(child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            decoration: BoxDecoration(color: const Color(0xCC0D1322), borderRadius: BorderRadius.circular(6)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(project.isAudio ? Icons.graphic_eq : Icons.movie_creation_outlined, size: 11, color: Palette.paper),
              if (duration != null && duration > Duration.zero) Padding(padding: const EdgeInsets.only(left: 3),
                child: Text('${duration.inMinutes}:${(duration.inSeconds % 60).toString().padLeft(2, '0')}',
                  style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700))),
            ])))),
          Positioned(right: 0, top: 0, child: PopupMenuButton<String>(
            tooltip: 'Opções de $name', onSelected: onChoice,
            icon: const Icon(Icons.more_vert, size: 20, color: Colors.white, shadows: [Shadow(blurRadius: 6)]),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'rename', child: Text('Mudar o nome')),
              PopupMenuItem(value: 'delete', child: Text('Excluir projeto')),
            ])),
        ]))),
      const SizedBox(height: 6),
      ExcludeSemantics(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))),
    ]);
  }
}
