import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

import '../pages/record_page.dart';
import '../pages/voice_page.dart';
import '../services/voice_recorder.dart';
import '../widgets/edit_caption_dialog.dart';
import '../widgets/gemini_consent.dart';
import '../widgets/video_preview.dart';
import 'assembly.dart';
import 'assembly_sheets.dart';
import 'effect_pack.dart';
import 'effects_panel.dart';
import 'follow_panel.dart';
import 'motion_panels.dart';
import 'palette.dart';
import '../services/gallery.dart';
import 'studio_controller.dart';
import 'studio_ears.dart';
import 'studio_eyes.dart';
import 'style_plan.dart';
import 'studio_files.dart';
import 'studio_panels.dart';
import 'studio_project.dart';
import 'studio_stage.dart';
import 'timeline_view.dart';

enum _NewSound { record, write, voice, music }

typedef PickedFile = ({String path, String name});

/// Abre a galeria ou os arquivos do celular.
abstract class StudioPicker {
  const StudioPicker();

  /// Vídeos e fotos, pela galeria.
  Future<List<PickedFile>> pictures();

  /// Vídeos e fotos, pela tela de arquivos.
  Future<List<PickedFile>> pictureFiles();
  Future<PickedFile?> sound();
}

class PhonePicker extends StudioPicker {
  const PhonePicker();

  Future<List<PickedFile>> _pick(FileType type, {required bool several}) async {
    // Sem isto o seletor espreme cada foto antes de entregar.
    final result = await FilePicker.platform.pickFiles(type: type, allowMultiple: several,
      allowCompression: false, compressionQuality: 0);
    return [for (final file in result?.files ?? const <PlatformFile>[])
      if (file.path case final path?) (path: path, name: file.name)];
  }

  @override
  Future<List<PickedFile>> pictures() async {
    try {
      return await const PhoneGallery().pick();
    } on NoGallery {
      return pictureFiles();
    }
  }

  @override
  Future<List<PickedFile>> pictureFiles() => _pick(FileType.media, several: true);
  @override
  Future<PickedFile?> sound() async => (await _pick(FileType.audio, several: false)).firstOrNull;
}

/// Nem tudo aparece na galeria: o que veio por outro aplicativo pode estar só nos arquivos.
const picturesHint = 'Não achou na galeria?';
const filesButton = 'Abrir arquivos';

enum _Panel { none, cut, caption, effects, volume, speed, follow, place, format, moves, joins }

/// O editor: a prévia em cima, a linha do tempo no meio e os botões embaixo.
class StudioPage extends StatefulWidget {
  const StudioPage({super.key, required this.files, required this.title, this.onRenamed, this.picked = const [],
    this.picker = const PhonePicker(), this.ears, this.eyes, this.effects, this.saveToDevice,
    this.microphone = const PhoneMicrophone()});
  final Microphone microphone;
  final StudioFiles files;
  final String title;
  final Future<void> Function(String title)? onRenamed;

  /// O que a pessoa acabou de escolher na galeria, para um projeto novo.
  final List<PickedFile> picked;
  final StudioPicker picker;
  final StudioEars? ears;
  final StudioEyes? eyes;
  final EffectPack? effects;
  final Future<SavedVideo?> Function(File file, String name)? saveToDevice;

  @override
  State<StudioPage> createState() => _StudioPageState();
}

class _StudioPageState extends State<StudioPage> with TickerProviderStateMixin, WidgetsBindingObserver {
  late final StudioController _c = StudioController(widget.files, this, ears: widget.ears, eyes: widget.eyes,
    saveToDevice: widget.saveToDevice);
  late final EffectPack _effects = widget.effects ?? EffectPack();
  String _effectKind = EffectsPanel.categories.first;
  late String _title = widget.title;
  _Panel _panel = _Panel.none;

  /// O item que o painel aberto está mudando.
  String? _target;
  bool _loading = true;
  bool _picking = false;

  /// O recado curto aparece em cima da prévia, para não tapar os botões.
  String? _said;
  VoidCallback? _offer;
  Timer? _hush;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hush?.cancel();
    _effects.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // O Android ainda copia o que foi escolhido, e um vídeo grande demora.
      if (_picking) _say('Trazendo o que você escolheu…', stay: true);
      return;
    }
    unawaited(_c.player.pause());
    unawaited(_c.flush());
  }

  Future<void> _load() async {
    try {
      await _c.load();
    } on Object {
      if (mounted) setState(() { _loading = false; _error = 'Não consegui abrir este projeto.'; });
      return;
    }
    if (!mounted) return;
    setState(() => _loading = false);
    if (widget.picked.isNotEmpty) await _tell(_c.addClips(widget.picked));
  }

  void _say(String text, {bool stay = false, VoidCallback? offer}) {
    if (!mounted) return;
    _hush?.cancel();
    _hush = stay ? null : Timer(Duration(seconds: text.length > 90 || offer != null ? 8 : 4), () {
      if (mounted) setState(() => _said = null);
    });
    setState(() { _said = text; _offer = offer; });
  }

  Future<void> _tell(Future<String?> message) async {
    final text = await message;
    if (text != null) _say(text);
  }

  void _open(_Panel panel, {String? target}) {
    _c.setMark(null);
    setState(() {
      _panel = panel;
      _target = target;
    });
  }

  /// A prévia tem que estar em cima do vídeo para dar para tocar em alguém nele.
  void _follow(MainClip clip) {
    unawaited(_c.player.pause());
    if (_c.motionHere?.clip.id != clip.id) _c.player.seek(_c.project.startOf(clip));
    _open(_Panel.follow, target: clip.id);
  }
  void _close() => _open(_Panel.none);

  Future<T?> _choose<T>(Future<T?> Function() pick) async {
    if (_picking) return null;
    _picking = true;
    unawaited(_c.player.pause());
    try {
      final picked = await pick();
      if (mounted) setState(() => _said = null);
      return picked;
    } on Object {
      _say('Não consegui abrir a galeria. Tente de novo.');
      return null;
    } finally {
      _picking = false;
    }
  }

  /// Quem não achou na galeria pode ir aos arquivos pelo aviso.
  Future<List<PickedFile>?> _pictures(bool files, Future<void> Function({bool files}) again) async {
    final picked = await _choose<List<PickedFile>>(files ? widget.picker.pictureFiles : widget.picker.pictures);
    if (picked == null || !mounted) return null;
    if (picked.isNotEmpty) return picked;
    if (!files) _say(picturesHint, offer: () => again(files: true));
    return null;
  }

  Future<void> _addClips({bool files = false}) async {
    final picked = await _pictures(files, _addClips);
    if (picked == null) return;
    await _tell(_c.addClips(picked));
  }

  Future<void> _addLayer({bool files = false}) async {
    final picked = await _pictures(files, _addLayer);
    if (picked == null) return;
    final before = _c.project.layers.length;
    await _tell(_c.addLayers(picked));
    if (mounted && _c.project.layers.length > before) _say('Arraste a camada em cima do vídeo. Com dois dedos ela cresce.');
  }

  Future<void> _addSound() async {
    final choice = await showModalBottomSheet<_NewSound>(
      context: context, backgroundColor: Palette.surface, showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(leading: const Icon(Icons.mic, color: Palette.red, size: 30), title: const Text('Gravar narração'),
          subtitle: const Text('Você fala agora, e a voz entra no vídeo.'),
          onTap: () => Navigator.pop(context, _NewSound.record)),
        ListTile(leading: const Icon(Icons.record_voice_over_outlined, color: Palette.blue, size: 30),
          title: const Text('Escrever e o app fala'),
          subtitle: const Text('Gera uma narração a partir do roteiro com 30+ vozes do Gemini.'),
          onTap: () => Navigator.pop(context, _NewSound.write)),
        ListTile(leading: const Icon(Icons.graphic_eq, color: Palette.voice, size: 30), title: const Text('Narração pronta'),
          subtitle: const Text('Uma voz que já está no celular. Dá para cortar as pausas e fazer a legenda dela.'),
          onTap: () => Navigator.pop(context, _NewSound.voice)),
        ListTile(leading: const Icon(Icons.music_note, color: Palette.music, size: 30), title: const Text('Música'),
          subtitle: const Text('Fica tocando no fundo, mais baixa que a fala.'),
          onTap: () => Navigator.pop(context, _NewSound.music)),
        const SizedBox(height: 12),
      ])));
    if (choice == null || !mounted) return;
    if (choice == _NewSound.record) return _recordVoice();
    if (choice == _NewSound.write) {
      unawaited(_c.player.pause());
      final written = await writeNarration(context, tools: _c.files.tools);
      if (written == null || !mounted) return;
      await _tell(_c.addSound(written, voice: true));
      return;
    }
    final voice = choice == _NewSound.voice;
    final picked = await _choose<PickedFile>(widget.picker.sound);
    if (!mounted) return;
    // A tela de arquivos do Android abre nos recentes, que muitas vezes não mostram áudio.
    if (picked == null) {
      return _say('Não achou o áudio? Na tela de arquivos, toque nos três risquinhos no alto e escolha “Áudio” ou “Downloads”.');
    }
    await _tell(_c.addSound(picked, voice: voice));
  }

  Future<void> _recordVoice() async {
    unawaited(_c.player.pause());
    final recorded = await recordVoice(context, _c.files.tools, microphone: widget.microphone);
    if (recorded == null || !mounted) return;
    final before = _c.project.sounds.length;
    await _tell(_c.addSound(recorded.file, voice: true));
    // Se não entrou, a gravação continua guardada para tentar de novo.
    if (_c.project.sounds.length > before) await recorded.take.discard();
  }

  /// A tesoura pergunta: montar o vídeo todo ou só cortar as pausas.
  Future<void> _build() async {
    final all = await showModalBottomSheet<bool>(context: context, backgroundColor: Palette.surface, showDragHandle: true,
      isScrollControlled: true, builder: (_) => const BuildChoiceSheet());
    if (all == null || !mounted) return;
    if (!all) return _cut(null);
    final steps = await showModalBottomSheet<Set<AssemblyStep>>(context: context, backgroundColor: Palette.surface,
      showDragHandle: true, isScrollControlled: true, builder: (_) => const AssemblySheet());
    if (steps == null || !mounted) return;
    final wants = steps.contains(AssemblyStep.style) && steps.any(AssemblyStep.styled.contains) &&
        (await VideoStyle.load()).isNotEmpty;
    if (!mounted || wants && !await askGemini(context, GeminiUse.style)) return;
    final styled = wants && await _c.stylist.style != null;
    if (!mounted) return;
    final listens = styled || steps.contains(AssemblyStep.captions) || steps.contains(AssemblyStep.retakes);
    if (listens && !await askGemini(context, GeminiUse.sound) || !mounted) return;
    if (steps.contains(AssemblyStep.eyes) && !await askGemini(context, GeminiUse.pictures) || !mounted) return;
    _close();
    await _tell(_c.assemble(steps, _effects));
  }

  /// Um toque já corta; o painel mostra o que saiu e deixa ajustar.
  Future<void> _cut(String? id) async {
    final items = _c.targets(id);
    if (items.isEmpty) return _say('Coloque um vídeo com fala ou uma narração primeiro.');
    _open(_Panel.cut, target: id);
    if (!items.every(_c.isCut)) await _tell(_c.cutPauses(items));
  }

  Future<void> _editCue(PlacedCue placed) async {
    unawaited(_c.player.pause());
    _c.player.seek(placed.cue.start + (placed.cue.end - placed.cue.start) * 0.5);
    final old = _c.textOf(placed);
    final text = await showDialog<String>(context: context, builder: (_) => EditCaptionDialog(text: old));
    if (text != null && text != old && mounted) _c.rewrite(placed, text);
  }

  Future<void> _rename() async {
    final name = await askProjectName(context, _title);
    if (name == null || !mounted) return;
    setState(() => _title = name);
    await widget.onRenamed?.call(name);
  }

  Future<void> _export() async {
    if (_c.project.duration == Duration.zero) return _say('Coloque um vídeo ou uma foto primeiro.');
    _c.select(null);
    _close();
    final name = _title.replaceAll(RegExp(r'[^\p{L}\p{N} _-]', unicode: true), '').trim();
    final safeName = name.isEmpty ? 'video' : name;
    final result = await _c.export(safeName);
    if (!mounted) return;
    final file = result.file;
    if (file == null) return _say(result.problem ?? 'Não deu certo.');
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => _ResultPage(file: file, title: _title, saved: result.saved,
        saveToDevice: () => _c.saveToDevice(file, safeName))));
  }

  Future<void> _leave() async {
    if (_c.job == null && _panel != _Panel.none) return _close();
    if (_c.job != null || _c.search != null) {
      final stop = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
        title: const Text('Sair agora?'),
        content: const Text('O que está sendo feito agora vai parar. O resto do projeto fica guardado.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Continuar aqui')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Sair')),
        ]));
      if (stop != true || !mounted) return;
    } else if (_c.selected != null) {
      return _c.select(null);
    }
    await _c.flush();
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _fullscreen() => Navigator.of(context).push(MaterialPageRoute<void>(
    fullscreenDialog: true, builder: (_) => _FullscreenStage(controller: _c)));

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(value: SystemUiOverlayStyle.light, child: PopScope(
    canPop: false,
    onPopInvokedWithResult: (popped, _) { if (!popped) unawaited(_leave()); },
    child: Scaffold(
      body: SafeArea(child: _loading
        ? const Center(child: CircularProgressIndicator())
        : _error != null
          ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(_error!), TextButton(onPressed: () => Navigator.pop(context), child: const Text('Voltar'))]))
          : LayoutBuilder(builder: (context, constraints) {
              // Numa tela baixa a linha encolhe, para sobrar prévia.
              final timeline = min(236.0, max(150.0, constraints.maxHeight * 0.32));
              return ListenableBuilder(listenable: _c, builder: (context, _) => Column(children: [
                _topBar(),
                Expanded(child: ColoredBox(color: Palette.stage, child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Stack(fit: StackFit.expand, children: [
                    StudioStage(controller: _c, touchable: _c.job == null,
                      marking: _panel == _Panel.follow ? _target : null,
                      showCaption: _panel == _Panel.caption && _c.job == null),
                    if (_said case final text?) _Said(text, offer: _offer),
                  ])))),
                _Transport(controller: _c, onFullscreen: _fullscreen,
                  onPoint: _panel == _Panel.none && _c.selected is MainClip ? _point : null),
                if (_c.search case final search?) ListeningBar(job: search, onCancel: _c.cancelSearch),
                SizedBox(height: _panel == _Panel.effects && _c.job == null
                    ? max(timeline + 96, min(432, constraints.maxHeight * 0.55)) : timeline + 96, child: _bottom(timeline)),
              ]));
            })),
    )));

  Widget _topBar() => Padding(padding: const EdgeInsets.fromLTRB(4, 4, 12, 6), child: Row(children: [
    IconButton(tooltip: 'Voltar', onPressed: _leave, icon: const Icon(Icons.arrow_back)),
    Expanded(child: Align(alignment: Alignment.centerLeft, child: InkWell(
      onTap: widget.onRenamed == null ? null : _rename, borderRadius: BorderRadius.circular(8),
      child: Padding(padding: const EdgeInsets.all(8), child: Text(_title, maxLines: 1, overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)))))),
    const SizedBox(width: 8),
    FilledButton(onPressed: _c.job == null && _c.project.duration > Duration.zero ? _export : null,
      child: const Text('Salvar vídeo', style: TextStyle(fontWeight: FontWeight.w700))),
  ]));

  Widget _bottom(double timeline) {
    final job = _c.job;
    if (job != null) return JobPanel(job: job, onCancel: _c.cancelJob);
    if (_panel != _Panel.none) {
      final panel = _openPanel();
      if (panel != null) return panel;
    }
    return Column(children: [
      SizedBox(height: timeline, child: TimelineView(controller: _c, onAdd: _addClips, onCue: _editCue)),
      SizedBox(height: 96, child: SingleChildScrollView(
        // Com a chave, a barra volta do painel no lugar em que estava.
        key: PageStorageKey('ferramentas ${_c.selected?.id}'), scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(6, 11, 6, 0),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: _tools()))),
    ]);
  }

  /// Nulo quando o item do painel não existe mais.
  Widget? _openPanel() {
    final item = _c.project.find(_target);
    switch (_panel) {
      case _Panel.none:
        return null;
      case _Panel.cut:
        final items = _c.targets(_target);
        return items.isEmpty ? null : CutPanel(controller: _c, items: items, onClose: _close, onTell: _tell);
      case _Panel.caption:
        return CaptionPanel(controller: _c, onClose: _close, onTell: _tell);
      case _Panel.effects:
        return EffectsPanel(pack: _effects, category: _effectKind, onClose: _close, onListen: _c.player.pause,
          onCategory: (name) => setState(() => _effectKind = name),
          onPlace: (effect) {
            _close();
            unawaited(_tell(_c.addEffect(effect, _effects.take)));
          });
      case _Panel.format:
        return FormatPanel(controller: _c, onClose: _close);
      case _Panel.moves:
        return MovesPanel(controller: _c, onClose: _close, onSay: _say);
      case _Panel.joins:
        return JoinsPanel(controller: _c, onClose: _close, onSay: _say);
      case _Panel.volume:
        return item == null ? null : SliderPanel(controller: _c, title: 'Volume', value: item.volume, most: 2,
          icons: (Icons.volume_mute, Icons.volume_up), apply: item.withVolume, onClose: _close,
          help: 'Em 100% o som fica como veio. Em 0% fica mudo.');
      case _Panel.speed:
        return item == null ? null : SpeedPanel(controller: _c, item: item, onClose: _close);
      case _Panel.follow:
        return item is! MainClip ? null : FollowPanel(controller: _c, item: item, onClose: _close,
          onFollow: () => unawaited(_tell(_c.follow())));
      case _Panel.place:
        return item is! LayerItem ? null : SliderPanel(controller: _c, title: 'Tamanho e lugar', value: item.size,
          least: 0.08, most: 2, icons: (Icons.photo_size_select_small, Icons.photo_size_select_large),
          apply: (value) => item.copyWith(size: value), onClose: _close,
          help: 'Para mudar de lugar, arraste a camada em cima do vídeo.',
          extra: Wrap(spacing: 8, children: [
            ActionChip(label: const Text('Tela inteira'), onPressed: () {
              final canvas = _c.project.canvas.aspectRatio, own = _c.project.mediaOf(item).aspect;
              _c.change(item.copyWith(x: 0.5, y: 0.5, size: max(1, own / canvas)));
            }),
            ActionChip(label: const Text('No meio'), onPressed: () => _c.change(item.copyWith(x: 0.5, y: 0.5))),
          ]));
    }
  }

  void _point() {
    final marked = _c.togglePoint();
    if (marked == null) return _say('Leve o risco branco até o vídeo que você tocou.');
    if (!marked) return _say('Ponto tirado.');
    _say((_c.selected! as MainClip).points.length == 1
        ? 'Ponto marcado. Agora mude o tamanho com dois dedos.'
        : 'Outro ponto marcado. A imagem vai de um até o outro.');
  }

  void _split(StudioItem item) {
    if (!_c.split(item.id)) _say('Leve o risco branco até onde você quer dividir.');
  }

  List<Widget> _tools() {
    final item = _c.selected;
    if (item == null) {
      return [
        _Tool(Icons.content_cut, 'Montar ou cortar', _build, strong: true),
        _Tool(Icons.subtitles_outlined, 'Legenda', () => _open(_Panel.caption), color: Palette.caption),
        _Tool(Icons.graphic_eq, 'Efeitos sonoros', () => _open(_Panel.effects), color: Palette.effect),
        _Tool(Icons.music_note, 'Música ou voz', _addSound, color: Palette.voice),
        _Tool(Icons.layers_outlined, 'Camada', _addLayer, color: Palette.layer),
        _Tool(Icons.aspect_ratio, 'Formato', () => _open(_Panel.format)),
        // Os menos usados ficam no fim, para quem arrasta para o lado.
        _Tool(Icons.zoom_in, 'Zoom e giro', () => _open(_Panel.moves), color: Palette.blue),
        _Tool(Icons.compare_arrows, 'Transição', () => _open(_Panel.joins), color: Palette.blue),
      ];
    }
    final media = _c.project.mediaOf(item);
    final volume = _Tool(item.volume <= 0 ? Icons.volume_off : Icons.volume_up_outlined, 'Volume',
      () => _open(_Panel.volume, target: item.id));
    return [
      if (item is SoundItem && item.voice) ...[
        _Tool(Icons.content_cut, 'Cortar narração', () => _cut(item.id), strong: true),
        _Tool(Icons.subtitles_outlined, 'Legenda desta voz', () => _open(_Panel.caption)),
      ],
      if (item is SoundItem && item.effect)
        _Tool(Icons.graphic_eq, 'Outro efeito', () => _open(_Panel.effects), strong: true),
      if (item is MainClip && media.hasSound)
        _Tool(Icons.content_cut, 'Corte automático', () => _cut(item.id), strong: true),
      if (item is LayerItem)
        _Tool(Icons.open_in_full, 'Tamanho e lugar', () => _open(_Panel.place, target: item.id)),
      if (item is! SoundItem && media.kind == MediaKind.video)
        _Tool(Icons.speed, 'Velocidade', () => _open(_Panel.speed, target: item.id), color: Palette.blue),
      if (item is MainClip && media.kind == MediaKind.video)
        _Tool(Icons.center_focus_strong, 'Seguir', () => _follow(item), color: Palette.blue),
      _Tool(Icons.vertical_split_outlined, 'Dividir', () => _split(item)),
      if (media.hasSound) volume,
      if (item is MainClip && (media.aspect / _c.project.canvas.aspectRatio - 1).abs() > 0.02)
        _Tool(item.fill ? Icons.fit_screen_outlined : Icons.fullscreen, item.fill ? 'Mostrar inteiro' : 'Encher a tela',
          () => _c.change(item.copyWith(fill: !item.fill))),
      _Tool(Icons.copy, 'Duplicar', () => _c.duplicate(item.id)),
      _Tool(Icons.delete_outline, 'Apagar', () => _c.remove(item.id)),
    ];
  }
}

/// Pede um nome para o projeto. Nulo se a pessoa desistir.
Future<String?> askProjectName(BuildContext context, String old) => showDialog<String>(
  context: context, builder: (_) => _NameDialog(old: old));

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.old});
  final String old;
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _text = TextEditingController(text: widget.old)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.old.length);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done() {
    final name = _text.text.trim();
    Navigator.pop(context, name.isEmpty || name == widget.old ? null : name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Nome do projeto'),
    content: TextField(controller: _text, autofocus: true, maxLength: 60, onSubmitted: (_) => _done(),
      textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(border: OutlineInputBorder())),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
      FilledButton(onPressed: _done, child: const Text('Salvar')),
    ]);
}

class _Tool extends StatelessWidget {
  const _Tool(this.icon, this.label, this.onTap, {this.strong = false, this.color = Colors.white});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool strong;
  final Color color;

  @override
  Widget build(BuildContext context) => Semantics(button: true, label: label, excludeSemantics: true, onTap: onTap,
    child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(12),
      child: SizedBox(width: 74, height: 80, child: Column(children: [
        Container(width: 46, height: 38, decoration: BoxDecoration(color: strong ? Palette.red : Palette.surface,
          borderRadius: BorderRadius.circular(12)), child: Icon(icon, size: 22, color: color)),
        const SizedBox(height: 5),
        Text(label, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis,
          textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.15),
          style: const TextStyle(fontSize: 11, height: 1.15, fontWeight: FontWeight.w600)),
      ]))));
}

class _Transport extends StatelessWidget {
  const _Transport({required this.controller, required this.onFullscreen, this.onPoint});
  final StudioController controller;
  final VoidCallback onFullscreen;

  /// Marca um ponto. Só com um vídeo tocado.
  final VoidCallback? onPoint;

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: controller.player, builder: (context, _) {
    final c = controller;
    final free = c.job == null;
    final play = IconButton(tooltip: c.player.playing ? 'Pausar' : 'Tocar', iconSize: 34, padding: EdgeInsets.zero,
      onPressed: free && c.project.duration > Duration.zero ? c.player.toggle : null,
      icon: Icon(c.player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Palette.paper));
    // Mais juntos quando o botão do ponto entra na fila.
    final close = onPoint == null ? null : IconButton.styleFrom(minimumSize: const Size(40, 46),
      padding: EdgeInsets.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap);
    return SizedBox(height: 46, width: double.infinity, child: Stack(alignment: Alignment.center, children: [
      Positioned(left: 16, child: ValueListenableBuilder(valueListenable: c.player.position, builder: (context, at, _) =>
        Text.rich(TextSpan(style: const TextStyle(fontSize: 12.5, fontFeatures: [FontFeature.tabularFigures()]), children: [
          TextSpan(text: clockText(at), style: const TextStyle(fontWeight: FontWeight.w700)),
          // O botão do ponto precisa do lugar.
          if (onPoint == null)
            TextSpan(text: '  /  ${clockText(c.project.duration)}', style: const TextStyle(color: Palette.muted)),
        ])))),
      if (onPoint == null) play,
      Positioned(right: 4, child: Row(children: [
        if (onPoint != null) ...[
          play,
          ValueListenableBuilder(valueListenable: c.player.position, builder: (context, _, __) =>
            KeyframeButton(marked: c.pointHere != null, onTap: free ? onPoint : null)),
          const SizedBox(width: 4),
        ],
        IconButton(tooltip: 'Desfazer', style: close, onPressed: free && c.canUndo ? c.undo : null, icon: const Icon(Icons.undo, size: 21)),
        IconButton(tooltip: 'Refazer', style: close, onPressed: free && c.canRedo ? c.redo : null, icon: const Icon(Icons.redo, size: 21)),
        IconButton(tooltip: 'Tela cheia', style: close, onPressed: free ? onFullscreen : null, icon: const Icon(Icons.fullscreen, size: 23)),
      ])),
    ]));
  });
}

class _FullscreenStage extends StatefulWidget {
  const _FullscreenStage({required this.controller});
  final StudioController controller;
  @override
  State<_FullscreenStage> createState() => _FullscreenStageState();
}

class _FullscreenStageState extends State<_FullscreenStage> {
  bool _controls = true;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    if (widget.controller.project.canvas.aspectRatio > 1) {
      SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    }
    unawaited(widget.controller.player.play());
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(const []);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(backgroundColor: Colors.black, body: Stack(children: [
    Positioned.fill(child: GestureDetector(behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _controls = !_controls),
      child: StudioStage(controller: widget.controller, touchable: false))),
    if (_controls) Positioned(left: 0, right: 0, bottom: 0, child: ColoredBox(color: Colors.black54,
      child: SafeArea(top: false, child: _Controls(widget.controller)))),
  ]));
}

class _Said extends StatelessWidget {
  const _Said(this.text, {this.offer});
  final String text;
  final VoidCallback? offer;

  @override
  Widget build(BuildContext context) => IgnorePointer(ignoring: offer == null, child: Align(alignment: Alignment.bottomCenter,
    child: Semantics(liveRegion: true, child: Container(
      margin: const EdgeInsets.fromLTRB(20, 0, 20, 10), padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(color: Palette.paper, borderRadius: BorderRadius.circular(12),
        boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 12)]),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(text, textAlign: TextAlign.center,
          style: const TextStyle(color: Palette.navy, fontSize: 13.5, fontWeight: FontWeight.w600)),
        if (offer != null)
          TextButton(onPressed: offer, style: TextButton.styleFrom(foregroundColor: Palette.red),
            child: const Text(filesButton, style: TextStyle(fontWeight: FontWeight.w700))),
      ])))));
}

/// Tocar, a barra do tempo e sair da tela cheia.
class _Controls extends StatelessWidget {
  const _Controls(this.controller);
  final StudioController controller;

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    return ListenableBuilder(listenable: Listenable.merge([player, player.position]), builder: (context, _) {
      final most = max(1.0, player.duration.inMilliseconds.toDouble());
      return Row(children: [
        IconButton(tooltip: player.playing ? 'Pausar' : 'Tocar', onPressed: player.toggle,
          icon: Icon(player.playing ? Icons.pause : Icons.play_arrow)),
        Text(clockText(player.position.value)),
        Expanded(child: Slider(max: most, value: player.position.value.inMilliseconds.toDouble().clamp(0, most),
          onChanged: (value) => player.seek(Duration(milliseconds: value.round())))),
        Text(clockText(player.duration)),
        IconButton(tooltip: 'Sair da tela cheia', onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.fullscreen_exit)),
      ]);
    });
  }
}

/// O vídeo pronto, já salvo no celular, para ver e compartilhar.
class _ResultPage extends StatefulWidget {
  const _ResultPage({required this.file, required this.title, this.saved, required this.saveToDevice});
  final File file;
  final String title;
  final SavedVideo? saved;
  final Future<SavedVideo?> Function() saveToDevice;
  @override
  State<_ResultPage> createState() => _ResultPageState();
}

class _ResultPageState extends State<_ResultPage> {
  late final _video = VideoPlayerController.file(widget.file);
  String? _size;
  late SavedVideo? _saved = widget.saved;
  bool _saving = false;
  bool _previewFailed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    final bytes = await widget.file.length();
    if (mounted) setState(() => _size = '${(bytes / 1e6).toStringAsFixed(1).replaceAll('.', ',')} MB');
    try {
      await _video.initialize();
      if (mounted) setState(() {});
    } on Object {
      // Sem prévia, ainda dá para salvar ou compartilhar.
      if (mounted) setState(() => _previewFailed = true);
    }
  }

  @override
  void dispose() {
    _video.dispose();
    super.dispose();
  }

  Future<void> _saveAgain() async {
    if (_saving) return;
    setState(() => _saving = true);
    final saved = await widget.saveToDevice();
    if (!mounted) return;
    setState(() {
      _saving = false;
      _saved = saved;
    });
    if (saved == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Não consegui salvar direto no celular. Use Compartilhar para enviar o vídeo.')));
    }
  }

  Future<void> _share() async {
    unawaited(_video.pause());
    try {
      await Share.shareXFiles([XFile(widget.file.path, mimeType: 'video/mp4')]);
    } on Object catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Não consegui compartilhar: $error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final saved = _saved;
    return Scaffold(
      appBar: AppBar(title: const Text('Vídeo pronto')),
      body: SafeArea(child: ListView(padding: const EdgeInsets.all(18), children: [
        if (_video.value.isInitialized) VideoPreview(controller: _video)
        else if (_previewFailed) Container(
          height: 180,
          alignment: Alignment.center,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(color: Palette.surface, borderRadius: BorderRadius.circular(14)),
          child: const Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.movie_outlined, size: 36, color: Palette.muted),
            SizedBox(height: 10),
            Text('Não consegui mostrar a prévia aqui, mas o vídeo está pronto.',
              textAlign: TextAlign.center, style: TextStyle(color: Palette.muted)),
          ]),
        )
        else const SizedBox(height: 300, child: Center(child: CircularProgressIndicator())),
        const SizedBox(height: 8),
        Center(child: Text([widget.title, if (_size != null) _size!].join('  ·  '), style: const TextStyle(color: Palette.muted))),
        const SizedBox(height: 14),
        if (saved != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(color: Palette.surface, borderRadius: BorderRadius.circular(14)),
            child: Row(children: [
              const Icon(Icons.check_circle, color: Palette.voice, size: 22),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Salvo na Galeria do celular', style: TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text('${saved.place} · ${saved.name}', style: const TextStyle(fontSize: 12.5, color: Palette.muted)),
              ])),
            ]),
          )
        else
          FilledButton.icon(
            onPressed: _saving ? null : _saveAgain,
            icon: _saving
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.download_outlined),
            style: FilledButton.styleFrom(backgroundColor: Palette.red, foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(50)),
            label: Text(_saving ? 'Salvando no celular…' : 'Salvar no celular'),
          ),
        const SizedBox(height: 12),
        if (saved != null)
          FilledButton.icon(onPressed: _share, icon: const Icon(Icons.share),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)), label: const Text('Compartilhar'))
        else
          FilledButton.tonalIcon(onPressed: _share, icon: const Icon(Icons.share),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)), label: const Text('Compartilhar')),
        const SizedBox(height: 8),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Voltar para a edição')),
      ])),
    );
  }
}
