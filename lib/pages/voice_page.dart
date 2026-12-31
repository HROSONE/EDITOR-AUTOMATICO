import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import '../narrator/narrator.dart';
import '../narrator/speech_style.dart';
import '../narrator/speech_text.dart';
import '../narrator/voice_catalog.dart';
import '../narrator/voice_engine.dart';
import '../narrator/voice_shelf.dart';
import '../services/device_bridge.dart';
import '../studio/media_tools.dart';
import '../studio/palette.dart';
import '../studio/studio_page.dart';

/// Abre a tela em que a pessoa escreve e o app fala. Volta com o áudio que ela
/// decidiu usar, ou nulo. Quem recebe guarda uma cópia.
Future<PickedFile?> writeNarration(BuildContext context, MediaTools tools) =>
    Navigator.of(context).push(MaterialPageRoute<PickedFile>(builder: (_) => VoicePage(tools: tools)));

class VoicePage extends StatefulWidget {
  const VoicePage({super.key, required this.tools, this.voices = narratorVoices, this.shelf, this.open, this.folder});
  final MediaTools tools;
  final List<NarratorVoice> voices;
  final VoiceShelf? shelf;
  final OpenSpeaker? open;
  final Directory? folder;

  @override
  State<VoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends State<VoicePage> with WidgetsBindingObserver {
  static const _memory = 'narrador';
  late final VoiceShelf _shelf = widget.shelf ?? VoiceShelf();
  late final Narrator _narrator = Narrator(widget.tools, widget.open ?? (voice) async {
    final at = await _shelf.folders(voice);
    return PhoneSpeaker.open(engine: at.engine, voice: at.voice);
  });
  final _text = TextEditingController();
  late NarratorVoice _voice = widget.voices.first;
  String _style = 'normal', _depth = 'grave';
  Timer? _saving;

  bool _working = false;
  (int, int) _step = (0, 0);
  String? _message;
  File? _file;

  /// De qual texto e de qual jeito saiu o áudio pronto.
  String? _madeFrom;
  VideoPlayerController? _player;

  String get _recipe => jsonEncode([_text.text, _voice.id, _style, _depth]);
  bool get _ready => _file != null && _madeFrom == _recipe;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _shelf.addListener(_changed);
    unawaited(_shelf.look());
    unawaited(_recall());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_saving?.isActive ?? false) unawaited(_save());
    _saving?.cancel();
    _shelf.removeListener(_changed);
    if (widget.shelf == null) _shelf.dispose();
    unawaited(_narrator.close());
    unawaited(_player?.dispose());
    unawaited(DeviceBridge.keepScreenOn(false));
    _text.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) unawaited(_player?.pause());
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _recall() async {
    try {
      final saved = jsonDecode((await SharedPreferences.getInstance()).getString(_memory) ?? '{}') as Map;
      if (!mounted || _text.text.isNotEmpty) return;
      setState(() {
        _text.text = saved['texto'] as String? ?? '';
        _voice = widget.voices.where((voice) => voice.id == saved['voz']).firstOrNull ?? _voice;
        if (speechStyles.containsKey(saved['jeito'])) _style = saved['jeito'] as String;
        if (speechDepths.containsKey(saved['altura'])) _depth = saved['altura'] as String;
      });
    } on Object {
      // Um rascunho estragado não impede de escrever outro.
    }
  }

  Future<void> _save() {
    final now = jsonEncode({'texto': _text.text, 'voz': _voice.id, 'jeito': _style, 'altura': _depth});
    return SharedPreferences.getInstance().then((memory) => memory.setString(_memory, now));
  }

  void _edit(VoidCallback change) {
    setState(() { change(); _message = null; });
    if (!_ready) unawaited(_player?.pause());
    _saving?.cancel();
    _saving = Timer(const Duration(milliseconds: 500), _save);
  }

  Future<void> _make() async {
    if (_working) return;
    FocusScope.of(context).unfocus();
    if (speechPieces(_text.text, speechStyles[_style]!).isEmpty) {
      return setState(() => _message = 'Escreva primeiro o que a voz vai falar.');
    }
    setState(() { _working = true; _message = null; _step = (0, 0); });
    unawaited(_player?.pause());
    unawaited(DeviceBridge.keepScreenOn(true));
    try {
      if (!_shelf.has(_voice) && !await _shelf.fetch(_voice)) {
        if (mounted) setState(() => _message = _shelf.problem);
        return;
      }
      if (!mounted || !_working) return;
      final folder = widget.folder ?? Directory('${(await getApplicationSupportDirectory()).path}/narracao');
      final recipe = _recipe;
      final file = await _narrator.make(_text.text, voice: _voice, style: speechStyles[_style]!, depth: speechDepths[_depth]!,
        // Dois nomes: o tocador ainda pode estar com o áudio de antes aberto.
        to: File('${folder.path}/${_file?.path.endsWith('voz-a.m4a') ?? false ? 'voz-b' : 'voz-a'}.m4a'),
        onStep: (done, count) { if (mounted) setState(() => _step = (done, count)); });
      if (file == null || !mounted) return;
      final before = _player;
      setState(() { _file = file; _madeFrom = recipe; _player = null; });
      unawaited(before?.dispose());
      unawaited(_load(file));
    } on Object {
      if (mounted) setState(() => _message = 'Não consegui fazer a voz. Feche outros apps e tente de novo.');
    } finally {
      unawaited(DeviceBridge.keepScreenOn(false));
      if (mounted) setState(() => _working = false);
    }
  }

  /// Sem ouvir ainda dá para usar.
  Future<void> _load(File file) async {
    final player = VideoPlayerController.file(file);
    try {
      await player.initialize();
      if (!mounted || _file != file) return await player.dispose();
      player.addListener(_changed);
      setState(() => _player = player);
      await player.play();
    } on Object {
      await player.dispose();
    }
  }

  void _stop() {
    _shelf.cancel();
    _narrator.stop();
    setState(() => _working = false);
  }

  Future<void> _listen() async {
    final player = _player!;
    if (player.value.isPlaying) return player.pause();
    if (player.value.position >= player.value.duration) await player.seekTo(Duration.zero);
    await player.play();
  }

  void _use() {
    // O nome do projeto sai do começo do texto.
    final words = _text.text.replaceAll(RegExp(r'[/\\:*?"<>|\s]+'), ' ').trim().split(' ');
    final name = words.take(6).join(' ');
    Navigator.of(context).pop((path: _file!.path,
      name: '${name.length > 48 ? name.substring(0, 48).trim() : name}${words.length > 6 ? '…' : ''}.m4a'));
  }

  static String _time(Duration value) => '${value.inMinutes}:${(value.inSeconds % 60).toString().padLeft(2, '0')}';
  Future<void> _licenses() async {
    final text = await _shelf.licenses();
    if (!mounted || text == null) return;
    final parts = text.split(RegExp(r'\n\s*\n'));
    unawaited(Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => Scaffold(
      appBar: AppBar(title: const Text('Licenças da voz')),
      body: SafeArea(child: ListView.builder(padding: const EdgeInsets.all(20), itemCount: parts.length,
        itemBuilder: (_, i) => Padding(padding: const EdgeInsets.only(bottom: 12),
          child: Text(parts[i], style: const TextStyle(color: Palette.muted, fontSize: 13, height: 1.4)))))))));
  }

  static String _size(int bytes) => '${(bytes / 1000000).ceil()} MB';

  void _credits() => showModalBottomSheet<void>(context: context, backgroundColor: Palette.surface, showDragHandle: true, isScrollControlled: true,
    builder: (context) => SafeArea(child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('De quem são as vozes', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        for (final line in [for (final voice in widget.voices) voice.credit, ...voiceCredits]) Padding(padding: const EdgeInsets.only(top: 12),
          child: Text(line, style: const TextStyle(color: Palette.muted, height: 1.4))),
        // Os textos chegam junto com a primeira voz.
        if (widget.voices.any(_shelf.has)) Padding(padding: const EdgeInsets.only(top: 8), child: TextButton(
          onPressed: _licenses, style: TextButton.styleFrom(padding: EdgeInsets.zero), child: const Text('Ler as licenças completas'))),
      ]))));

  Widget _title(String text) => Padding(padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
    child: Text(text, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)));

  Widget _choices(Map<String, String> all, String chosen, void Function(String) onPick) => SingleChildScrollView(
    scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 20),
    child: Row(children: [for (final entry in all.entries) Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(
      label: Text(entry.value), selected: entry.key == chosen, showCheckmark: false,
      selectedColor: Palette.blue, backgroundColor: Palette.surface, side: BorderSide.none,
      labelStyle: TextStyle(color: entry.key == chosen ? Palette.navy : Palette.paper, fontWeight: FontWeight.w600),
      onSelected: _working ? null : (_) => _edit(() => onPick(entry.key))))]));

  Widget _voiceCard(NarratorVoice voice) {
    final chosen = voice == _voice, here = _shelf.has(voice);
    return Semantics(button: true, selected: chosen, child: Material(color: chosen ? Palette.voiceDark : Palette.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: chosen ? Palette.voice : Palette.line, width: chosen ? 2 : 1)),
      clipBehavior: Clip.antiAlias, child: InkWell(key: Key('voz-${voice.id}'), onTap: _working ? null : () => _edit(() => _voice = voice),
        child: Container(width: 128, padding: const EdgeInsets.fromLTRB(14, 11, 14, 11), child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(voice.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            Text(voice.about, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, color: Palette.muted)),
            const SizedBox(height: 8),
            Row(children: [
              Icon(here ? Icons.check_circle : Icons.download, size: 15, color: here ? Palette.voice : Palette.muted),
              const SizedBox(width: 5),
              Flexible(child: Text(here ? 'No celular' : _size(_shelf.missing(voice)), maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Palette.muted))),
            ]),
          ])))));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Escrever narração'), actions: [
      IconButton(tooltip: 'De quem são as vozes', onPressed: _credits, icon: const Icon(Icons.info_outline))]),
    body: SafeArea(child: Column(children: [
      Expanded(child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.fromLTRB(20, 4, 20, 0), child: TextField(
          controller: _text, enabled: !_working, minLines: 7, maxLines: 14, textCapitalization: TextCapitalization.sentences,
          onChanged: (_) => _edit(() {}), style: const TextStyle(fontSize: 16, height: 1.4),
          decoration: InputDecoration(hintText: 'Escreva ou cole aqui o que a voz vai falar.', filled: true, fillColor: Palette.surface,
            contentPadding: const EdgeInsets.all(16),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none)))),
        Padding(padding: const EdgeInsets.fromLTRB(22, 6, 12, 0), child: SizedBox(height: 36, child: Row(children: [
          Expanded(child: Text(_text.text.trim().isEmpty ? '' : 'Mais ou menos ${_time(speechEstimate(_text.text, speechStyles[_style]!))} de fala',
            style: const TextStyle(color: Palette.muted, fontSize: 13))),
          if (_text.text.isNotEmpty && !_working) TextButton(onPressed: () => _edit(_text.clear), child: const Text('Limpar')),
        ]))),
        _title('Voz'),
        SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(children: [for (final voice in widget.voices) Padding(padding: const EdgeInsets.only(right: 10), child: _voiceCard(voice))])),
        _title('Tom'),
        _choices({for (final e in speechDepths.entries) e.key: e.value.name}, _depth, (key) => _depth = key),
        _title('Jeito de falar'),
        _choices({for (final e in speechStyles.entries) e.key: e.value.name}, _style, (key) => _style = key),
        const Padding(padding: EdgeInsets.fromLTRB(20, 10, 20, 20), child: Text(
          'Para mudar só uma parte, comece a linha com o jeito. Exemplo: “mistério: Alguém bateu na porta.”',
          style: TextStyle(color: Palette.muted, fontSize: 13, height: 1.35))),
      ]))),
      Container(width: double.infinity, padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
        decoration: const BoxDecoration(color: Palette.track, border: Border(top: BorderSide(color: Palette.line))),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (_message case final message?) Padding(padding: const EdgeInsets.only(bottom: 10), child: Semantics(liveRegion: true,
            child: Text(message, textAlign: TextAlign.center, style: const TextStyle(color: Palette.caption, fontSize: 14.5, height: 1.35)))),
          if (_working) _progress() else if (_ready) ..._review() else _makeButton(),
        ])),
    ])));

  Widget _makeButton() => SizedBox(width: double.infinity, height: 54, child: FilledButton.icon(onPressed: _make,
    icon: const Icon(Icons.record_voice_over), label: Text(_shelf.has(_voice) ? 'Fazer a voz' : 'Baixar a voz e falar (${_size(_shelf.missing(_voice))})',
      style: const TextStyle(fontSize: 16))));

  Widget _progress() {
    final loading = _shelf.loading != null;
    final (done, count) = _step;
    return Row(children: [
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(loading ? 'Baixando a voz, só desta vez: ${(_shelf.progress * 100).round()}%'
            : count == 0 ? 'Abrindo a voz…' : done == count ? 'Juntando tudo…' : 'Falando a frase ${done + 1} de $count',
          style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 10),
        LinearProgressIndicator(value: loading ? _shelf.progress : count == 0 ? null : done / count,
          minHeight: 6, borderRadius: BorderRadius.circular(3), color: Palette.voice),
      ])),
      const SizedBox(width: 12),
      TextButton(onPressed: _stop, child: const Text('Parar')),
    ]);
  }

  List<Widget> _review() {
    final player = _player;
    return [
      if (player != null) Row(children: [
        IconButton.filled(tooltip: player.value.isPlaying ? 'Pausar' : 'Ouvir', onPressed: _listen,
          icon: Icon(player.value.isPlaying ? Icons.pause : Icons.play_arrow, size: 30)),
        Expanded(child: Slider(max: player.value.duration.inMilliseconds.toDouble().clamp(1, double.infinity),
          value: player.value.position.inMilliseconds.clamp(0, player.value.duration.inMilliseconds).toDouble(),
          onChanged: (to) => player.seekTo(Duration(milliseconds: to.round())))),
        Text('${_time(player.value.position)} / ${_time(player.value.duration)}', style: const TextStyle(color: Palette.muted)),
      ]),
      const SizedBox(height: 8),
      SizedBox(width: double.infinity, height: 54, child: FilledButton.icon(onPressed: _use,
        icon: const Icon(Icons.check), label: const Text('Usar esta narração', style: TextStyle(fontSize: 16)))),
    ];
  }
}
