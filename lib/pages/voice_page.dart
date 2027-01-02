import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import '../services/gemini.dart';
import '../services/gemini_tts.dart';
import '../studio/palette.dart';
import '../studio/studio_page.dart';
import 'settings_page.dart';

/// Abre a tela para escrever um roteiro e gerar uma narração com as vozes do Gemini.
Future<PickedFile?> writeNarration(BuildContext context) =>
    Navigator.of(context).push<PickedFile>(MaterialPageRoute(builder: (_) => const VoicePage()));

class VoicePage extends StatefulWidget {
  const VoicePage({
    super.key,
    this.geminiFactory,
    this.hasKeyOverride,
    this.folder,
  });

  /// Fábrica opcional usada nos testes para injetar um Gemini falso.
  final Gemini Function(String key)? geminiFactory;

  /// Permite simular nos testes se a chave do Gemini já está configurada.
  final bool? hasKeyOverride;

  /// Pasta onde o arquivo WAV gerado será salvo temporariamente.
  final Directory? folder;

  @override
  State<VoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends State<VoicePage> {
  static const _prefScript = 'tts_script';
  static const _prefVoice = 'tts_voice';
  static const _prefStyle = 'tts_style';
  static const _prefCustomStyle = 'tts_custom_style';

  final _script = TextEditingController();
  final _customStyle = TextEditingController();

  bool _loading = true;
  String _key = '';
  bool _hasKey = false;

  List<TtsVoice> _voices = List<TtsVoice>.from(defaultTtsVoices);
  TtsVoice _voice = defaultTtsVoices.first;
  TtsStyle _style = TtsStyle.presets.first;

  bool _loadingMoreVoices = false;
  bool _loadedLibrary = false;
  String? _libraryMessage;

  bool _generating = false;
  String? _status;
  String? _error;
  Gemini? _activeGemini;

  File? _generated;
  String? _generatedVoiceName;
  VideoPlayerController? _player;
  bool _playing = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  @override
  void initState() {
    super.initState();
    _script.addListener(() => setState(() {}));
    unawaited(_load());
  }

  @override
  void dispose() {
    _activeGemini?.close();
    _disposePlayer();
    _script.dispose();
    _customStyle.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final savedScript = prefs.getString(_prefScript) ?? '';
    final savedVoiceId = prefs.getString(_prefVoice) ?? '';
    final savedStyleId = prefs.getString(_prefStyle) ?? '';
    final savedCustomStyle = prefs.getString(_prefCustomStyle) ?? '';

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

    if (!mounted) return;
    _script.text = savedScript;
    _customStyle.text = savedCustomStyle;
    setState(() {
      _key = key;
      _hasKey = hasKey;
      _voice = _voices.firstWhere((v) => v.id == savedVoiceId, orElse: () => _voices.first);
      _style = TtsStyle.byId(savedStyleId);
      _loading = false;
    });
  }

  Future<void> _savePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefScript, _script.text);
    await prefs.setString(_prefVoice, _voice.id);
    await prefs.setString(_prefStyle, _style.id);
    await prefs.setString(_prefCustomStyle, _customStyle.text.trim());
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
    return _style.instruction;
  }

  Future<void> _loadMoreVoices() async {
    if (_loadingMoreVoices || !_hasKey) return;
    setState(() {
      _loadingMoreVoices = true;
      _libraryMessage = null;
    });
    final gemini = _createGemini();
    try {
      final extra = await gemini.listVoices(languageCode: 'pt-BR');
      if (!mounted) return;
      final existing = {for (final voice in _voices) voice.id};
      final added = [for (final voice in extra) if (existing.add(voice.id)) voice];
      setState(() {
        _voices = [..._voices, ...added];
        _loadedLibrary = true;
        _libraryMessage = added.isEmpty
            ? 'Nenhuma voz extra encontrada para pt-BR nesta chave agora.'
            : '${added.length} voz(es) extra adicionada(s) da biblioteca Gemini.';
      });
    } on GeminiProblem catch (problem) {
      if (mounted) setState(() => _libraryMessage = problem.message);
    } on Object {
      if (mounted) setState(() => _libraryMessage = 'Não consegui carregar a biblioteca de vozes agora.');
    } finally {
      gemini.close();
      if (mounted) setState(() => _loadingMoreVoices = false);
    }
  }

  Future<void> _pickVoice() async {
    final chosen = await showModalBottomSheet<TtsVoice>(
      context: context,
      backgroundColor: Palette.surface,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => _VoicePickerSheet(
        voices: _voices,
        selected: _voice,
        canLoadMore: _hasKey && !_loadedLibrary,
        loadingMore: _loadingMoreVoices,
        onLoadMore: () async {
          await _loadMoreVoices();
          return _voices;
        },
      ),
    );
    if (chosen == null || !mounted) return;
    setState(() => _voice = chosen);
    unawaited(_savePrefs());
  }

  Future<void> _generate() async {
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

    final chunks = splitScriptForTts(text);
    final style = _effectiveStyle();
    final voice = _voice;
    final gemini = _createGemini();
    _activeGemini = gemini;

    setState(() {
      _generating = true;
      _error = null;
      _generated = null;
      _status = chunks.length > 1 ? 'Gerando parte 1 de ${chunks.length}…' : 'Gerando narração com ${voice.name}…';
    });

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

      if (!mounted || _activeGemini != gemini) return;
      setState(() {
        _generated = file;
        _generatedVoiceName = voice.name;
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
      if (_activeGemini == gemini) _activeGemini = null;
      if (mounted) setState(() => _generating = false);
    }
  }

  void _cancel() {
    final active = _activeGemini;
    _activeGemini = null;
    active?.close();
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
        if (!mounted) return;
        final value = player.value;
        setState(() {
          _playing = value.isPlaying;
          _position = value.position;
          _duration = value.duration;
        });
      });
      setState(() {
        _player = player;
        _duration = player.value.duration;
        _position = Duration.zero;
        _playing = false;
      });
    } on Object {
      // Em alguns ambientes (ex: testes sem codec), a prévia não abre mas o arquivo continua pronto.
    }
  }

  Future<void> _disposePlayer() async {
    final player = _player;
    _player = null;
    _playing = false;
    _position = Duration.zero;
    _duration = Duration.zero;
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
    final name = _generatedVoiceName ?? _voice.name;
    await Share.shareXFiles(
      [XFile(file.path, mimeType: 'audio/wav', name: 'Narracao - $name.wav')],
      text: 'Narração ($name)',
    );
  }

  void _use() {
    final file = _generated;
    if (file == null) return;
    final name = _generatedVoiceName ?? _voice.name;
    Navigator.of(context).pop<PickedFile>((path: file.path, name: 'Narracao - $name.wav'));
  }

  static String _formatDuration(Duration d) {
    final total = d.inSeconds;
    final m = total ~/ 60;
    final s = total % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final chars = _script.text.trim().length;
    final estimate = estimateNarrationDuration(_script.text);

    return Scaffold(
      appBar: AppBar(title: const Text('Gerar narração')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
              children: [
                if (!_hasKey) _MissingKeyCard(onOpenSettings: _openSettings),
                if (!_hasKey) const SizedBox(height: 16),
                const Text(
                  'Roteiro',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Palette.paper),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _script,
                  enabled: !_generating,
                  maxLines: 7,
                  minLines: 5,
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
                const Text(
                  'Voz',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Palette.paper),
                ),
                const SizedBox(height: 8),
                Material(
                  color: Palette.surface,
                  borderRadius: BorderRadius.circular(14),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: _generating ? null : _pickVoice,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      child: Row(
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: Palette.voiceDark,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.record_voice_over, color: Palette.voice),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _voice.name,
                                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Palette.paper),
                                ),
                                Text(
                                  '${_voice.category} • ${_voice.subtitle}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 13, color: Palette.muted),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            '${_voices.length} vozes',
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
                        selected: _style.id == preset.id && _customStyle.text.trim().isEmpty,
                        onSelected: _generating
                            ? null
                            : (_) {
                                setState(() {
                                  _style = preset;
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
                  Container(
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
                            const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2.2),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(_status ?? 'Gerando…', style: const TextStyle(fontSize: 14)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        TextButton(onPressed: _cancel, child: const Text('Cancelar')),
                      ],
                    ),
                  ),
                ] else
                  FilledButton.icon(
                    onPressed: (_hasKey && chars > 0) ? _generate : null,
                    icon: const Icon(Icons.auto_awesome),
                    style: FilledButton.styleFrom(
                      backgroundColor: Palette.red,
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(50),
                    ),
                    label: Text(_generated == null ? 'Gerar narração' : 'Gerar de novo'),
                  ),
                if (_generated != null) ...[
                  const SizedBox(height: 20),
                  Container(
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
                                'Narração pronta (${_generatedVoiceName ?? _voice.name})',
                                style: const TextStyle(fontWeight: FontWeight.w700, color: Palette.paper),
                              ),
                            ),
                          ],
                        ),
                        if (_player != null) ...[
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              IconButton.filled(
                                onPressed: _togglePlay,
                                icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
                                style: IconButton.styleFrom(
                                  backgroundColor: Palette.voice,
                                  foregroundColor: Palette.navy,
                                ),
                              ),
                              Expanded(
                                child: Slider(
                                  value: _duration.inMilliseconds > 0
                                      ? _position.inMilliseconds.clamp(0, _duration.inMilliseconds).toDouble()
                                      : 0,
                                  max: _duration.inMilliseconds > 0 ? _duration.inMilliseconds.toDouble() : 1,
                                  onChanged: (ms) => _player?.seekTo(Duration(milliseconds: ms.round())),
                                ),
                              ),
                              Text(
                                '${_formatDuration(_position)} / ${_formatDuration(_duration)}',
                                style: const TextStyle(fontSize: 12, color: Palette.muted),
                              ),
                            ],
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
                  ),
                ],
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
            'A narração usa o Gemini 3.8 TTS com 30 vozes de estúdio (e mais vozes da biblioteca do Google). É grátis na API.',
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

class _VoicePickerSheet extends StatefulWidget {
  const _VoicePickerSheet({
    required this.voices,
    required this.selected,
    required this.canLoadMore,
    required this.loadingMore,
    required this.onLoadMore,
  });

  final List<TtsVoice> voices;
  final TtsVoice selected;
  final bool canLoadMore;
  final bool loadingMore;
  final Future<List<TtsVoice>> Function() onLoadMore;

  @override
  State<_VoicePickerSheet> createState() => _VoicePickerSheetState();
}

class _VoicePickerSheetState extends State<_VoicePickerSheet> {
  final _search = TextEditingController();
  late List<TtsVoice> _voices = widget.voices;
  late bool _loadingMore = widget.loadingMore;
  late bool _canLoadMore = widget.canLoadMore;
  String _category = 'Todas';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _loadMore() async {
    if (_loadingMore) return;
    setState(() => _loadingMore = true);
    final updated = await widget.onLoadMore();
    if (!mounted) return;
    setState(() {
      _voices = updated;
      _loadingMore = false;
      _canLoadMore = false;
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
                    'Escolha a voz (${filtered.length} de ${_voices.length})',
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
