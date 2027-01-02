import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import '../narrator/narrator.dart';
import '../narrator/speech_style.dart';
import '../narrator/speech_text.dart';
import '../narrator/voice_catalog.dart';
import '../narrator/voice_engine.dart';
import '../narrator/voice_shelf.dart';
import '../services/device_bridge.dart';
import '../services/gemini.dart';
import '../services/gemini_tts.dart';
import '../studio/media_tools.dart';
import '../studio/palette.dart';
import '../studio/studio_page.dart';
import 'settings_page.dart';

/// As duas seções de narração: Gemini (online) e Vozes offline (Piper/Claude).
enum NarrationEngine { gemini, offline }

/// Abre a tela para escrever um roteiro e gerar uma narração (Gemini online ou vozes offline).
Future<PickedFile?> writeNarration(
  BuildContext context, {
  MediaTools? tools,
  NarrationEngine initialEngine = NarrationEngine.gemini,
}) =>
    Navigator.of(context).push<PickedFile>(
      MaterialPageRoute(
        builder: (_) => VoicePage(tools: tools, initialEngine: initialEngine),
      ),
    );

class VoicePage extends StatefulWidget {
  const VoicePage({
    super.key,
    this.tools,
    this.initialEngine = NarrationEngine.gemini,
    this.geminiFactory,
    this.hasKeyOverride,
    this.folder,
    this.voices = narratorVoices,
    this.shelf,
    this.narrator,
  });

  final MediaTools? tools;
  final NarrationEngine initialEngine;

  /// Fábrica opcional usada nos testes para injetar um Gemini falso.
  final Gemini Function(String key)? geminiFactory;

  /// Permite simular nos testes se a chave do Gemini já está configurada.
  final bool? hasKeyOverride;

  /// Pasta onde o arquivo gerado será salvo temporariamente.
  final Directory? folder;

  /// Vozes offline disponíveis (padrão: Faber, Cadu, Jeff, Edresson).
  final List<NarratorVoice> voices;
  final VoiceShelf? shelf;
  final Narrator? narrator;

  @override
  State<VoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends State<VoicePage> {
  static const _prefEngine = 'tts_engine';
  static const _prefScript = 'tts_script';
  static const _prefVoice = 'tts_voice';
  static const _prefStyle = 'tts_style';
  static const _prefCustomStyle = 'tts_custom_style';
  static const _prefOfflineVoice = 'tts_offline_voice';
  static const _prefOfflineStyle = 'tts_offline_style';
  static const _prefOfflineDepth = 'tts_offline_depth';

  final _script = TextEditingController();
  final _customStyle = TextEditingController();

  bool _loading = true;
  late NarrationEngine _engine = widget.initialEngine;
  String _key = '';
  bool _hasKey = false;

  // Seção 1: Gemini (online)
  List<TtsVoice> _geminiVoices = List<TtsVoice>.from(defaultTtsVoices);
  TtsVoice _geminiVoice = defaultTtsVoices.first;
  TtsStyle _geminiStyle = TtsStyle.presets.first;
  bool _loadingMoreVoices = false;
  bool _loadedLibrary = false;
  String? _libraryMessage;

  // Seção 2: Offline (Piper / Claude)
  late final VoiceShelf _shelf = widget.shelf ?? VoiceShelf();
  late final Narrator _narrator = widget.narrator ?? Narrator(widget.tools ?? PhoneMediaTools(), _openSpeaker);
  late NarratorVoice _offlineVoice = widget.voices.first;
  String _offlineStyle = 'normal';
  String _offlineDepth = 'normal';
  (int done, int count) _offlineStep = (0, 0);

  bool _generating = false;
  String? _status;
  String? _error;
  Gemini? _activeGemini;
  Timer? _saveTimer;
  int _lastScriptLen = 0;

  File? _generated;
  String? _generatedVoiceName;
  String? _generatedExt;
  bool _returningFile = false;
  VideoPlayerController? _player;
  final _playerState = ValueNotifier<({bool playing, Duration position, Duration duration})>(
    (playing: false, position: Duration.zero, duration: Duration.zero),
  );

  @override
  void initState() {
    super.initState();
    _script.addListener(_onScriptChanged);
    _shelf.addListener(_onShelfChanged);
    unawaited(_load());
  }

  void _onScriptChanged() {
    if (!mounted) return;
    final len = _script.text.trim().length;
    if (len != _lastScriptLen) {
      _lastScriptLen = len;
      setState(() {});
    }
    if (!_loading) {
      _saveTimer?.cancel();
      _saveTimer = Timer(const Duration(milliseconds: 500), () => unawaited(_savePrefs()));
    }
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    if (!_loading) unawaited(_savePrefs());
    _script.removeListener(_onScriptChanged);
    _shelf.removeListener(_onShelfChanged);
    if (widget.shelf == null) _shelf.dispose();
    _activeGemini?.close();
    if (widget.narrator == null) unawaited(_narrator.close());
    final unused = _returningFile ? null : _generated;
    if (unused != null) unawaited(_deleteTempFile(unused));
    unawaited(_disposePlayer());
    _playerState.dispose();
    _script.dispose();
    _customStyle.dispose();
    super.dispose();
  }

  Future<void> _deleteTempFile(File file) async {
    try {
      if (file.path.contains('/narracoes/') && await file.exists()) {
        await file.delete();
      }
    } on Object {
      // Melhor esforço na limpeza do cache.
    }
  }

  void _onShelfChanged() {
    if (mounted) setState(() {});
  }

  Future<Speaker> _openSpeaker(NarratorVoice voice) async {
    final where = await _shelf.folders(voice);
    return PhoneSpeaker.open(engine: where.engine, voice: where.voice);
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final savedEngine = prefs.getString(_prefEngine);
    final savedScript = prefs.getString(_prefScript) ?? '';
    final savedVoiceId = prefs.getString(_prefVoice) ?? '';
    final savedStyleId = prefs.getString(_prefStyle) ?? '';
    final savedCustomStyle = prefs.getString(_prefCustomStyle) ?? '';
    final savedOfflineVoice = prefs.getString(_prefOfflineVoice) ?? '';
    final savedOfflineStyle = prefs.getString(_prefOfflineStyle) ?? '';
    final savedOfflineDepth = prefs.getString(_prefOfflineDepth) ?? '';

    final String key;
    final bool hasKey;
    if (widget.hasKeyOverride != null) {
      hasKey = widget.hasKeyOverride!;
      key = hasKey ? 'test-key' : '';
    } else {
      final settings = await GeminiSettings.load();
      key = settings.key;
      hasKey = settings.hasKey;
    }

    unawaited(_shelf.look().catchError((Object _) {}));
    if (!mounted) return;
    _script.text = savedScript;
    _customStyle.text = savedCustomStyle;
    _lastScriptLen = savedScript.trim().length;
    setState(() {
      if (widget.initialEngine == NarrationEngine.gemini && savedEngine == 'offline') {
        _engine = NarrationEngine.offline;
      }
      _key = key;
      _hasKey = hasKey;
      _geminiVoice = _geminiVoices.firstWhere((v) => v.id == savedVoiceId, orElse: () => _geminiVoices.first);
      _geminiStyle = TtsStyle.byId(savedStyleId);
      _offlineVoice = widget.voices.firstWhere((v) => v.id == savedOfflineVoice, orElse: () => widget.voices.first);
      if (speechStyles.containsKey(savedOfflineStyle)) _offlineStyle = savedOfflineStyle;
      if (speechDepths.containsKey(savedOfflineDepth)) _offlineDepth = savedOfflineDepth;
      _loading = false;
    });
  }

  Future<void> _savePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefEngine, _engine.name);
    await prefs.setString(_prefScript, _script.text);
    await prefs.setString(_prefVoice, _geminiVoice.id);
    await prefs.setString(_prefStyle, _geminiStyle.id);
    await prefs.setString(_prefCustomStyle, _customStyle.text.trim());
    await prefs.setString(_prefOfflineVoice, _offlineVoice.id);
    await prefs.setString(_prefOfflineStyle, _offlineStyle);
    await prefs.setString(_prefOfflineDepth, _offlineDepth);
  }

  Gemini _createGemini() => widget.geminiFactory?.call(_key) ?? Gemini(_key);

  Future<void> _openSettings() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SettingsPage()));
    if (!mounted) return;
    await _load();
  }

  String _effectiveStyle() {
    final custom = _customStyle.text.trim();
    if (custom.isNotEmpty) return custom;
    return _geminiStyle.instruction;
  }

  Future<({bool ok, String? message, List<TtsVoice> voices})> _loadMoreVoices() async {
    if (_loadingMoreVoices || !_hasKey) {
      return (ok: false, message: null, voices: _geminiVoices);
    }
    setState(() {
      _loadingMoreVoices = true;
      _libraryMessage = null;
    });
    final gemini = _createGemini();
    try {
      final extra = await gemini.listVoices(languageCode: 'pt-BR');
      if (!mounted) return (ok: false, message: null, voices: _geminiVoices);
      final existing = {for (final voice in _geminiVoices) voice.id};
      final added = [for (final voice in extra) if (existing.add(voice.id)) voice];
      final msg = added.isEmpty
          ? 'Nenhuma voz extra encontrada para pt-BR nesta chave agora.'
          : '${added.length} voz(es) extra adicionada(s) da biblioteca Gemini.';
      setState(() {
        _geminiVoices = [..._geminiVoices, ...added];
        _loadedLibrary = true;
        _libraryMessage = msg;
      });
      return (ok: true, message: msg, voices: _geminiVoices);
    } on GeminiProblem catch (problem) {
      if (mounted) setState(() => _libraryMessage = problem.message);
      return (ok: false, message: problem.message, voices: _geminiVoices);
    } on Object {
      const msg = 'Não consegui carregar a biblioteca de vozes agora.';
      if (mounted) setState(() => _libraryMessage = msg);
      return (ok: false, message: msg, voices: _geminiVoices);
    } finally {
      gemini.close();
      if (mounted) setState(() => _loadingMoreVoices = false);
    }
  }

  Future<void> _pickGeminiVoice() async {
    final chosen = await showModalBottomSheet<TtsVoice>(
      context: context,
      backgroundColor: Palette.surface,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => _GeminiVoicePickerSheet(
        voices: _geminiVoices,
        selected: _geminiVoice,
        canLoadMore: _hasKey && !_loadedLibrary,
        loadingMore: _loadingMoreVoices,
        initialMessage: _libraryMessage,
        onLoadMore: _loadMoreVoices,
      ),
    );
    if (chosen == null || !mounted) return;
    setState(() => _geminiVoice = chosen);
    unawaited(_savePrefs());
  }

  Future<void> _generate() async {
    if (_engine == NarrationEngine.offline) {
      await _generateOffline();
    } else {
      await _generateGemini();
    }
  }

  Future<void> _generateGemini() async {
    final text = _script.text.trim();
    if (text.isEmpty) {
      setState(() => _error = 'Escreva o roteiro antes de gerar a narração.');
      return;
    }
    if (!_hasKey) {
      setState(() => _error = 'Configure sua chave do Gemini nos Ajustes primeiro.');
      return;
    }
    FocusScope.of(context).unfocus();
    unawaited(_savePrefs());
    await _disposePlayer();

    final previous = _generated;
    if (previous != null) unawaited(_deleteTempFile(previous));

    final chunks = splitScriptForTts(text);
    final style = _effectiveStyle();
    final voice = _geminiVoice;
    final gemini = _createGemini();
    _activeGemini = gemini;

    setState(() {
      _generating = true;
      _error = null;
      _generated = null;
      _status = chunks.length > 1 ? 'Gerando parte 1 de ${chunks.length}…' : 'Gerando narração com ${voice.name}…';
    });
    unawaited(DeviceBridge.keepScreenOn(true));

    try {
      final parts = <Uint8List>[];
      for (var i = 0; i < chunks.length; i++) {
        if (!mounted || _activeGemini != gemini) return;
        setState(() {
          _status = chunks.length > 1
              ? 'Gerando parte ${i + 1} de ${chunks.length}…'
              : 'Gerando narração com ${voice.name}…';
        });
        final audio = await gemini.speak(chunks[i], voice: voice.id, style: style);
        parts.add(audio);
      }
      final wav = joinWavBytes(parts);
      final folder = widget.folder ?? Directory('${(await getTemporaryDirectory()).path}/narracoes');
      await folder.create(recursive: true);
      final file = File('${folder.path}/narracao_${DateTime.now().microsecondsSinceEpoch}.wav');
      await file.writeAsBytes(wav, flush: true);

      if (!mounted || _activeGemini != gemini) {
        unawaited(_deleteTempFile(file));
        return;
      }
      setState(() {
        _generated = file;
        _generatedVoiceName = voice.name;
        _generatedExt = 'wav';
        _status = null;
      });
      unawaited(_openPlayer(file));
    } on GeminiProblem catch (problem) {
      if (mounted && _activeGemini == gemini) {
        setState(() => _error = problem.message);
      }
    } on Object catch (error) {
      if (mounted && _activeGemini == gemini) {
        setState(() => _error = 'Não consegui gerar a narração: $error');
      }
    } finally {
      gemini.close();
      unawaited(DeviceBridge.keepScreenOn(false));
      if (_activeGemini == gemini) _activeGemini = null;
      if (mounted) setState(() => _generating = false);
    }
  }

  Future<void> _generateOffline() async {
    final text = _script.text.trim();
    if (text.isEmpty) {
      setState(() => _error = 'Escreva o roteiro antes de gerar a narração.');
      return;
    }
    if (_shelf.engine == null) {
      setState(() => _error = 'As vozes offline ainda não funcionam neste tipo de celular.');
      return;
    }
    FocusScope.of(context).unfocus();
    unawaited(_savePrefs());
    await _disposePlayer();
    final previous = _generated;
    if (previous != null) unawaited(_deleteTempFile(previous));

    final voice = _offlineVoice;
    setState(() {
      _generating = true;
      _error = null;
      _generated = null;
      _offlineStep = (0, 0);
      _status = null;
    });
    unawaited(DeviceBridge.keepScreenOn(true));

    try {
      if (!_shelf.has(voice)) {
        final ok = await _shelf.fetch(voice);
        if (!mounted || !ok) {
          if (mounted && _shelf.problem != null) setState(() => _error = _shelf.problem);
          return;
        }
      }
      final folder = widget.folder ?? Directory('${(await getTemporaryDirectory()).path}/narracoes');
      await folder.create(recursive: true);
      final target = File('${folder.path}/voz_${voice.id}_${DateTime.now().microsecondsSinceEpoch}.m4a');
      final made = await _narrator.make(
        text,
        voice: voice,
        style: speechStyles[_offlineStyle]!,
        depth: speechDepths[_offlineDepth]!,
        to: target,
        onStep: (done, count) {
          if (mounted) setState(() => _offlineStep = (done, count));
        },
      );
      if (!mounted || made == null) {
        if (made != null) unawaited(_deleteTempFile(made));
        return;
      }
      setState(() {
        _generated = made;
        _generatedVoiceName = voice.name;
        _generatedExt = 'm4a';
      });
      unawaited(_openPlayer(made));
    } on Object catch (error) {
      if (mounted) setState(() => _error = 'Não consegui gerar a voz offline: $error');
    } finally {
      unawaited(DeviceBridge.keepScreenOn(false));
      if (mounted) setState(() => _generating = false);
    }
  }

  void _cancel() {
    if (_engine == NarrationEngine.offline) {
      _shelf.cancel();
      _narrator.stop();
    } else {
      final active = _activeGemini;
      _activeGemini = null;
      active?.close();
    }
    setState(() {
      _generating = false;
      _status = 'Cancelado.';
    });
  }

  Future<void> _openPlayer(File file) async {
    try {
      final player = VideoPlayerController.file(file);
      await player.initialize();
      if (!mounted || _generated?.path != file.path) {
        await player.dispose();
        return;
      }
      player.addListener(() {
        if (!mounted || _player != player) return;
        final value = player.value;
        _playerState.value = (
          playing: value.isPlaying,
          position: value.position,
          duration: value.duration,
        );
      });
      _playerState.value = (
        playing: false,
        position: Duration.zero,
        duration: player.value.duration,
      );
      setState(() => _player = player);
    } on Object {
      // Em alguns ambientes (ex: testes sem codec), a prévia não abre mas o arquivo continua pronto.
    }
  }

  Future<void> _disposePlayer() async {
    final player = _player;
    _player = null;
    if (mounted) {
      _playerState.value = (playing: false, position: Duration.zero, duration: Duration.zero);
    }
    await player?.dispose();
  }

  Future<void> _togglePlay() async {
    final player = _player;
    if (player == null) return;
    if (player.value.isPlaying) {
      await player.pause();
    } else {
      if (player.value.position >= player.value.duration && player.value.duration > Duration.zero) {
        await player.seekTo(Duration.zero);
      }
      await player.play();
    }
  }

  Future<void> _share() async {
    final file = _generated;
    if (file == null) return;
    final name = _generatedVoiceName ?? (_engine == NarrationEngine.offline ? _offlineVoice.name : _geminiVoice.name);
    final ext = _generatedExt ?? 'wav';
    await Share.shareXFiles(
      [XFile(file.path, mimeType: ext == 'm4a' ? 'audio/mp4' : 'audio/wav', name: 'Narracao - $name.$ext')],
      text: 'Narração ($name)',
    );
  }

  void _use() {
    final file = _generated;
    if (file == null) return;
    _returningFile = true;
    final name = _generatedVoiceName ?? (_engine == NarrationEngine.offline ? _offlineVoice.name : _geminiVoice.name);
    final ext = _generatedExt ?? 'wav';
    Navigator.of(context).pop<PickedFile>((path: file.path, name: 'Narracao - $name.$ext'));
  }

  Future<void> _showOfflineCredits() async {
    final licenses = await _shelf.licenses();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Palette.surface,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('De quem são as vozes offline', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              for (final line in [for (final voice in widget.voices) voice.credit, ...voiceCredits])
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(line, style: const TextStyle(color: Palette.muted, height: 1.4)),
                ),
              if (licenses != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(licenses, style: const TextStyle(color: Palette.muted, fontSize: 12, height: 1.35)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  static String _size(int bytes) => '${(bytes / (1000 * 1000)).round()} MB';

  static String _formatDuration(Duration d) {
    final total = d.inSeconds;
    final m = total ~/ 60;
    final s = total % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final chars = _script.text.trim().length;
    final isOffline = _engine == NarrationEngine.offline;
    final estimate = isOffline
        ? speechEstimate(_script.text, speechStyles[_offlineStyle]!)
        : estimateNarrationDuration(_script.text);
    final canGenerate = chars > 0 && (isOffline ? _shelf.engine != null : _hasKey);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Narração'),
        actions: [
          if (isOffline)
            IconButton(
              tooltip: 'De quem são as vozes',
              onPressed: _showOfflineCredits,
              icon: const Icon(Icons.info_outline),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
              children: [
                // Duas seções: Gemini (online) e Vozes Offline (Piper / Claude)
                SegmentedButton<NarrationEngine>(
                  segments: const [
                    ButtonSegment(
                      value: NarrationEngine.gemini,
                      icon: Icon(Icons.auto_awesome),
                      label: Text('Gemini (Online)'),
                    ),
                    ButtonSegment(
                      value: NarrationEngine.offline,
                      icon: Icon(Icons.offline_bolt_outlined),
                      label: Text('Offline (Vozes)'),
                    ),
                  ],
                  selected: {_engine},
                  onSelectionChanged: _generating
                      ? null
                      : (selection) {
                          setState(() {
                            _engine = selection.first;
                            _error = null;
                          });
                          unawaited(_savePrefs());
                        },
                ),
                const SizedBox(height: 16),
                if (!isOffline && !_hasKey) ...[
                  _MissingKeyCard(onOpenSettings: _openSettings),
                  const SizedBox(height: 16),
                ],
                const Text(
                  'Roteiro',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Palette.paper),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _script,
                  enabled: !_generating,
                  maxLines: 6,
                  minLines: 4,
                  textInputAction: TextInputAction.newline,
                  decoration: InputDecoration(
                    hintText: 'Cole ou escreva o texto que o app vai narrar…',
                    filled: true,
                    fillColor: Palette.surface,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Palette.line),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Palette.line),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Text(
                      '$chars caractere${chars == 1 ? '' : 's'}',
                      style: const TextStyle(fontSize: 12.5, color: Palette.muted),
                    ),
                    if (chars > 0) ...[
                      const Text(' • ', style: TextStyle(fontSize: 12.5, color: Palette.muted)),
                      Text(
                        '~${_formatDuration(estimate)}',
                        style: const TextStyle(fontSize: 12.5, color: Palette.muted),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 20),
                if (isOffline) ..._buildOfflineControls() else ..._buildGeminiControls(),
                const SizedBox(height: 18),
                if (_error != null) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Palette.red.withAlpha(32),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Palette.red.withAlpha(90)),
                    ),
                    child: Text(_error!, style: const TextStyle(color: Palette.paper, fontSize: 13.5)),
                  ),
                  const SizedBox(height: 14),
                ],
                if (_generating) ...[
                  _buildProgressCard(isOffline),
                ] else
                  FilledButton.icon(
                    onPressed: canGenerate ? _generate : null,
                    icon: Icon(isOffline ? Icons.record_voice_over : Icons.auto_awesome),
                    style: FilledButton.styleFrom(
                      backgroundColor: Palette.red,
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(50),
                    ),
                    label: Text(
                      isOffline
                          ? (_shelf.engine == null
                              ? 'Voz offline indisponível neste celular'
                              : _shelf.has(_offlineVoice)
                                  ? 'Fazer a voz'
                                  : 'Baixar a voz e falar (${_size(_shelf.missing(_offlineVoice))})')
                          : (_generated == null ? 'Gerar narração' : 'Gerar de novo'),
                    ),
                  ),
                if (_generated != null) ...[
                  const SizedBox(height: 20),
                  _buildReadyCard(),
                ],
              ],
            ),
    );
  }

  Widget _buildProgressCard(bool isOffline) {
    final downloading = isOffline && _shelf.loading != null;
    final (done, count) = _offlineStep;
    final label = isOffline
        ? (downloading
            ? 'Baixando a voz, só desta vez: ${(_shelf.progress * 100).round()}%'
            : count == 0
                ? 'Abrindo a voz…'
                : done == count
                    ? 'Juntando tudo…'
                    : 'Falando a frase ${done + 1} de $count')
        : (_status ?? 'Gerando…');
    final value = isOffline ? (downloading ? _shelf.progress : count == 0 ? null : done / count) : null;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Palette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Palette.line),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: Text(label, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600))),
              TextButton(onPressed: _cancel, child: const Text('Parar')),
            ],
          ),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: value, minHeight: 6, borderRadius: BorderRadius.circular(3), color: Palette.voice),
        ],
      ),
    );
  }

  List<Widget> _buildGeminiControls() => [
        const Text(
          'Voz Gemini',
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Palette.paper),
        ),
        const SizedBox(height: 8),
        Material(
          color: Palette.surface,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: _generating ? null : _pickGeminiVoice,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(color: Palette.voiceDark, borderRadius: BorderRadius.circular(10)),
                    child: const Icon(Icons.record_voice_over, color: Palette.voice),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _geminiVoice.name,
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Palette.paper),
                        ),
                        Text(
                          '${_geminiVoice.category} • ${_geminiVoice.subtitle}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13, color: Palette.muted),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '${_geminiVoices.length} vozes',
                    style: const TextStyle(fontSize: 12.5, color: Palette.blue, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.chevron_right, color: Palette.muted),
                ],
              ),
            ),
          ),
        ),
        if (_libraryMessage != null) ...[
          const SizedBox(height: 6),
          Text(_libraryMessage!, style: const TextStyle(fontSize: 12.5, color: Palette.muted)),
        ],
        const SizedBox(height: 20),
        const Text(
          'Jeito de falar',
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Palette.paper),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final preset in TtsStyle.presets)
              ChoiceChip(
                label: Text(preset.label),
                selected: _geminiStyle.id == preset.id && _customStyle.text.trim().isEmpty,
                onSelected: _generating
                    ? null
                    : (_) {
                        setState(() {
                          _geminiStyle = preset;
                          _customStyle.clear();
                        });
                        unawaited(_savePrefs());
                      },
              ),
          ],
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _customStyle,
          enabled: !_generating,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: 'Ou descreva o tom (ex: narrador de futebol empolgado)',
            filled: true,
            fillColor: Palette.surface,
            isDense: true,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: Palette.line),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: Palette.line),
            ),
          ),
        ),
        const SizedBox(height: 12),
        const Text(
          'O roteiro é enviado ao Google com a sua chave grátis do Gemini (3.8 Flash TTS).',
          style: TextStyle(fontSize: 12.5, color: Palette.muted),
        ),
      ];

  List<Widget> _buildOfflineControls() => [
        Text(
          'Voz offline (${widget.voices.length} em português)',
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Palette.paper),
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final voice in widget.voices)
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: _offlineVoiceCard(voice),
                ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        const Text(
          'Tom',
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Palette.paper),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final entry in speechDepths.entries)
              ChoiceChip(
                label: Text(entry.value.name),
                selected: entry.key == _offlineDepth,
                onSelected: _generating
                    ? null
                    : (_) {
                        setState(() => _offlineDepth = entry.key);
                        unawaited(_savePrefs());
                      },
              ),
          ],
        ),
        const SizedBox(height: 18),
        const Text(
          'Jeito de falar',
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Palette.paper),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final entry in speechStyles.entries)
              ChoiceChip(
                label: Text(entry.value.name),
                selected: entry.key == _offlineStyle,
                onSelected: _generating
                    ? null
                    : (_) {
                        setState(() => _offlineStyle = entry.key);
                        unawaited(_savePrefs());
                      },
              ),
          ],
        ),
        const SizedBox(height: 10),
        const Text(
          'Para mudar só uma parte, comece a linha com o jeito. Exemplo: “mistério: Alguém bateu na porta.”',
          style: TextStyle(color: Palette.muted, fontSize: 12.5, height: 1.35),
        ),
      ];

  Widget _offlineVoiceCard(NarratorVoice voice) {
    final chosen = voice == _offlineVoice;
    final here = _shelf.has(voice);
    return Semantics(
      button: true,
      selected: chosen,
      child: Material(
        color: chosen ? Palette.voiceDark : Palette.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: chosen ? Palette.voice : Palette.line, width: chosen ? 2 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key('voz-${voice.id}'),
          onTap: _generating
              ? null
              : () {
                  setState(() => _offlineVoice = voice);
                  unawaited(_savePrefs());
                },
          child: Container(
            width: 132,
            padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  voice.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                Text(
                  voice.about,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, color: Palette.muted),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(here ? Icons.check_circle : Icons.download, size: 15, color: here ? Palette.voice : Palette.muted),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        here ? 'No celular' : _size(_shelf.missing(voice)),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, color: Palette.muted),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildReadyCard() {
    final name = _generatedVoiceName ?? (_engine == NarrationEngine.offline ? _offlineVoice.name : _geminiVoice.name);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Palette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Palette.voice.withAlpha(120)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.check_circle, color: Palette.voice, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Narração pronta ($name)',
                  style: const TextStyle(fontWeight: FontWeight.w700, color: Palette.paper),
                ),
              ),
            ],
          ),
          if (_player != null) ...[
            const SizedBox(height: 8),
            ValueListenableBuilder<({bool playing, Duration position, Duration duration})>(
              valueListenable: _playerState,
              builder: (context, state, _) => Row(
                children: [
                  IconButton.filled(
                    onPressed: _togglePlay,
                    icon: Icon(state.playing ? Icons.pause : Icons.play_arrow),
                    style: IconButton.styleFrom(
                      backgroundColor: Palette.voice,
                      foregroundColor: Palette.navy,
                    ),
                  ),
                  Expanded(
                    child: Slider(
                      value: state.duration.inMilliseconds > 0
                          ? state.position.inMilliseconds.clamp(0, state.duration.inMilliseconds).toDouble()
                          : 0,
                      max: state.duration.inMilliseconds > 0 ? state.duration.inMilliseconds.toDouble() : 1,
                      onChanged: (ms) => _player?.seekTo(Duration(milliseconds: ms.round())),
                    ),
                  ),
                  Text(
                    '${_formatDuration(state.position)} / ${_formatDuration(state.duration)}',
                    style: const TextStyle(fontSize: 12, color: Palette.muted),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _use,
            icon: const Icon(Icons.check),
            style: FilledButton.styleFrom(
              backgroundColor: Palette.voice,
              foregroundColor: Palette.navy,
              minimumSize: const Size.fromHeight(48),
            ),
            label: const Text('Usar no projeto'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _share,
            icon: const Icon(Icons.share_outlined),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46)),
            label: const Text('Salvar ou compartilhar áudio'),
          ),
        ],
      ),
    );
  }
}

class _MissingKeyCard extends StatelessWidget {
  const _MissingKeyCard({required this.onOpenSettings});
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Palette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Palette.caption.withAlpha(110)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.key_outlined, color: Palette.caption, size: 20),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Configure sua chave grátis do Gemini',
                  style: TextStyle(fontWeight: FontWeight.w700, color: Palette.paper),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            'Ou mude para a aba Offline (Vozes) acima para usar Faber, Cadu, Jeff e Edresson sem internet.',
            style: TextStyle(fontSize: 13, color: Palette.muted),
          ),
          const SizedBox(height: 10),
          FilledButton.tonalIcon(
            onPressed: onOpenSettings,
            icon: const Icon(Icons.settings_outlined),
            label: const Text('Abrir Ajustes'),
          ),
        ],
      ),
    );
  }
}

class _GeminiVoicePickerSheet extends StatefulWidget {
  const _GeminiVoicePickerSheet({
    required this.voices,
    required this.selected,
    required this.canLoadMore,
    required this.loadingMore,
    required this.initialMessage,
    required this.onLoadMore,
  });

  final List<TtsVoice> voices;
  final TtsVoice selected;
  final bool canLoadMore;
  final bool loadingMore;
  final String? initialMessage;
  final Future<({bool ok, String? message, List<TtsVoice> voices})> Function() onLoadMore;

  @override
  State<_GeminiVoicePickerSheet> createState() => _GeminiVoicePickerSheetState();
}

class _GeminiVoicePickerSheetState extends State<_GeminiVoicePickerSheet> {
  final _search = TextEditingController();
  late List<TtsVoice> _voices = widget.voices;
  late bool _loadingMore = widget.loadingMore;
  late bool _canLoadMore = widget.canLoadMore;
  late String? _message = widget.initialMessage;
  String _category = 'Todas';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _loadMore() async {
    if (_loadingMore) return;
    setState(() {
      _loadingMore = true;
      _message = null;
    });
    final result = await widget.onLoadMore();
    if (!mounted) return;
    setState(() {
      _voices = result.voices;
      _loadingMore = false;
      _message = result.message;
      if (result.ok) _canLoadMore = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim().toLowerCase();
    final hasLibrary = _voices.any((v) => v.fromLibrary);
    final categories = [
      for (final c in ttsVoiceCategories)
        if (c != 'Biblioteca' || hasLibrary) c,
    ];
    final filtered = _voices.where((v) {
      if (_category != 'Todas' && v.category != _category) return false;
      if (query.isEmpty) return true;
      return v.name.toLowerCase().contains(query) ||
          v.category.toLowerCase().contains(query) ||
          v.trait.toLowerCase().contains(query) ||
          v.description.toLowerCase().contains(query);
    }).toList();

    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.80,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Vozes Gemini (${filtered.length} de ${_voices.length})',
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: Palette.paper),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _search,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: 'Buscar por nome, categoria ou estilo…',
                      filled: true,
                      fillColor: Palette.track,
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final cat in categories)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              label: Text(cat),
                              selected: _category == cat,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) => setState(() => _category = cat),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (_canLoadMore) ...[
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _loadingMore ? null : _loadMore,
                      icon: _loadingMore
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.cloud_download_outlined),
                      label: Text(_loadingMore ? 'Carregando mais vozes…' : 'Carregar mais vozes em português'),
                    ),
                  ],
                  if (_message != null) ...[
                    const SizedBox(height: 6),
                    Text(_message!, style: const TextStyle(fontSize: 12.5, color: Palette.muted)),
                  ],
                ],
              ),
            ),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(
                      child: Text(
                        'Nenhuma voz encontrada com esse filtro.',
                        style: TextStyle(color: Palette.muted),
                      ),
                    )
                  : ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final voice = filtered[index];
                        final selected = voice.id == widget.selected.id;
                        return ListTile(
                          leading: Icon(
                            selected ? Icons.check_circle : Icons.record_voice_over_outlined,
                            color: selected ? Palette.voice : Palette.muted,
                          ),
                          title: Text(
                            voice.name,
                            style: TextStyle(
                              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                              color: Palette.paper,
                            ),
                          ),
                          subtitle: Text(
                            '${voice.category} • ${voice.subtitle}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Palette.muted),
                          ),
                          trailing: voice.fromLibrary
                              ? const Chip(
                                  label: Text('Extra', style: TextStyle(fontSize: 11)),
                                  visualDensity: VisualDensity.compact,
                                )
                              : null,
                          onTap: () => Navigator.pop(context, voice),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
