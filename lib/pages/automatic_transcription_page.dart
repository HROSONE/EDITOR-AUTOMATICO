import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import '../services/automatic_editor_service.dart';
import '../services/caption_fonts.dart';
import '../services/caption_look.dart';
import '../services/caption_words.dart';
import '../services/device_bridge.dart';
import '../services/edit_timeline.dart';
import '../services/transcription_models.dart';
import '../widgets/caption_font_picker.dart';
import '../widgets/caption_stage.dart';
import '../widgets/video_preview.dart';

class AutomaticTranscriptionPage extends StatefulWidget {
  const AutomaticTranscriptionPage({
    super.key,
    required this.videoPath,
    required this.projectId,
    required this.title,
    required this.sourceDuration,
  });

  final String videoPath;
  final String projectId;
  final String title;
  final Duration sourceDuration;

  @override
  State<AutomaticTranscriptionPage> createState() => _AutomaticTranscriptionPageState();
}

class _AutomaticTranscriptionPageState extends State<AutomaticTranscriptionPage> {
  static const _modelKey = 'transcription_model';
  static const _paceKey = 'cut_pace';
  static const _fontKey = 'caption_font';
  static const _styleKey = 'caption_style';
  static const _placeKey = 'caption_place';

  final _service = AutomaticEditorService();
  bool _busy = false;
  bool _rendering = false;
  bool _restoring = true;
  String _stage = 'O vídeo será processado no próprio aparelho.';
  String? _error;
  AutomaticTranscription? _result;
  File? _renderedMp4;
  VideoPlayerController? _previewController;
  VideoPlayerController? _sourceController;
  double _progress = 0;
  TranscriptionModel _model = TranscriptionModel.grande;
  CutPace _pace = CutPace.normal;
  CaptionLook _look = const CaptionLook();
  Timer? _clockTimer;
  Duration _elapsed = Duration.zero;

  List<SubtitleCueData> get _cues => _result?.cues ?? const [];

  @override
  void initState() {
    super.initState();
    _restoreState();
  }

  @override
  void dispose() {
    if (_busy || _rendering) {
      _service.cancel();
      DeviceBridge.keepScreenOn(false);
    }
    _clockTimer?.cancel();
    _previewController?.dispose();
    _sourceController?.dispose();
    super.dispose();
  }

  void _startWork() {
    DeviceBridge.keepScreenOn(true);
    _elapsed = Duration.zero;
    _clockTimer?.cancel();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _elapsed += const Duration(seconds: 1));
    });
  }

  void _finishWork() {
    DeviceBridge.keepScreenOn(false);
    _clockTimer?.cancel();
    _clockTimer = null;
  }

  Future<void> _savePreference(String key, String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, value);
  }

  String _describe(Object error) => switch (error) {
    StateError(:final message) => message,
    _ => error.toString(),
  };

  Future<void> _loadPreview(File file) async {
    final previous = _previewController;
    final controller = VideoPlayerController.file(file);
    _previewController = controller;
    await previous?.dispose();
    try {
      await controller.initialize();
      await controller.setLooping(false);
      if (mounted) setState(() {});
    } on Object catch (error) {
      if (mounted) setState(() => _error = 'O vídeo foi criado, mas a prévia não abriu: $error');
    }
  }

  /// Abre o vídeo original para a prévia da legenda. Se não abrir, a prévia fica
  /// sobre um fundo liso.
  Future<void> _loadSource() async {
    if (_sourceController != null) return;
    final controller = VideoPlayerController.file(File(widget.videoPath));
    try {
      await controller.initialize();
    } on Object {
      await controller.dispose();
      return;
    }
    if (!mounted || _sourceController != null) {
      await controller.dispose();
      return;
    }
    setState(() => _sourceController = controller);
    final first = _cues.isEmpty ? Duration.zero : _cues.first.start;
    await controller.seekTo(first);
  }

  Future<void> _clearRendered() async {
    final previous = _previewController;
    _previewController = null;
    _renderedMp4 = null;
    await previous?.dispose();
  }

  Future<void> _restoreState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedModel = prefs.getString(_modelKey);
      _model = savedModel == null
          ? await AutomaticEditorService.recommendedModel()
          : TranscriptionModel.fromName(savedModel) ?? TranscriptionModel.grande;
      _pace = CutPace.fromName(prefs.getString(_paceKey));
      _look = CaptionLook(
        font: CaptionFont.fromName(prefs.getString(_fontKey)),
        style: CaptionStyle.fromName(prefs.getString(_styleKey)),
        place: CaptionPlace.fromText(prefs.getString(_placeKey)),
      );

      final saved = await _service.loadProjectState(widget.projectId);
      if (saved != null && saved['timeline'] is Map && mounted) {
        final project = AutomaticTranscription.fromState(saved);
        final path = saved['renderedVideoPath'] as String?;
        if (saved['pace'] != null) _pace = project.pace;
        if (saved['captionStyle'] != null) {
          _look = CaptionLook(
            font: CaptionFont.fromName(saved['captionFont']),
            style: CaptionStyle.fromName(saved['captionStyle']),
            place: CaptionPlace.fromText(saved['captionPlace']),
          );
        }
        setState(() {
          _result = project;
          if (path != null && File(path).existsSync()) _renderedMp4 = File(path);
          _stage = 'Projeto recuperado.';
        });
        unawaited(_loadSource());
        if (_renderedMp4 != null) await _loadPreview(_renderedMp4!);
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = 'Não foi possível recuperar a edição: $error');
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  Future<void> _run() async {
    if (_busy || _rendering) return;
    if (_result != null) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Refazer a análise?'),
          content: const Text('O texto que você corrigiu e as pausas que você manteve serão trocados pelos novos.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Refazer')),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    // O resultado anterior só sai quando o novo chega: cancelar não perde nada.
    setState(() {
      _busy = true;
      _error = null;
      _progress = 0;
      _stage = 'Iniciando…';
    });
    _startWork();
    try {
      final result = await _service.transcribe(
        videoPath: widget.videoPath,
        projectId: widget.projectId,
        sourceDuration: widget.sourceDuration,
        model: _model,
        pace: _pace,
        onStage: (value) {
          if (mounted) setState(() => _stage = value);
        },
        onProgress: (value) {
          if (mounted) setState(() => _progress = value);
        },
      );
      if (!mounted) return;
      await _clearRendered();
      if (!mounted) return;
      setState(() {
        _result = result;
        _stage = 'Pronto. Confira o texto e gere o vídeo.';
      });
      await _persist();
      unawaited(_loadSource());
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _error = _describe(error);
          _stage = 'Não foi possível concluir.';
        });
      }
    } finally {
      _finishWork();
      if (mounted) setState(() => _busy = false);
    }
  }

  void _cancel() {
    _service.cancel();
    setState(() => _stage = 'Cancelando…');
  }

  /// Guarda uma mudança de texto ou de corte. O vídeo já gerado sai da tela,
  /// porque deixou de corresponder ao que está aqui.
  Future<void> _change({AutomaticTranscription? project, CaptionLook? look, required String stage}) async {
    if (_result == null) return;
    final previous = _previewController;
    setState(() {
      _result = project ?? _result;
      _look = look ?? _look;
      _previewController = null;
      _renderedMp4 = null;
      _stage = stage;
    });
    await previous?.dispose();
    await _persist();
  }

  Future<void> _persist() async {
    final result = _result;
    if (result == null) return;
    try {
      await _service.saveProjectState(
        projectId: widget.projectId, transcription: result, renderedVideoPath: _renderedMp4?.path, look: _look,
      );
    } on Object catch (error) {
      if (mounted) setState(() => _error = 'Não foi possível guardar a mudança: $error');
    }
  }

  Future<void> _editCue(int index) async {
    final edited = await showDialog<String>(
      context: context,
      builder: (_) => _EditCaptionDialog(text: _cues[index].text),
    );
    if (edited == null || !mounted || edited == _cues[index].text) return;
    final cue = _cues[index];
    final words = retimeWords(
      cue.words.isNotEmpty ? cue.words : const [], edited, cue.start, cue.end, _result?.speechRanges ?? const []);
    await _change(
      project: _result?.copyWith(cues: [
        ..._cues.take(index),
        if (words.isNotEmpty) SubtitleCueData(start: cue.start, end: cue.end, text: edited, words: words),
        ..._cues.skip(index + 1),
      ]),
      stage: edited.isEmpty ? 'Legenda apagada.' : 'Legenda corrigida.',
    );
  }

  Future<void> _setPace(CutPace pace) async {
    setState(() => _pace = pace);
    await _savePreference(_paceKey, pace.name);
    final result = _result;
    if (result == null || result.speechRanges.isEmpty) return;
    if (!result.refined) return _refineCuts();
    await _change(
      project: result.copyWith(pace: pace, timeline: EditTimeline.fromSpeech(
        sourceDuration: widget.sourceDuration, speechRanges: result.speechRanges, pace: pace,
      )),
      stage: 'Cortes refeitos no ritmo ${pace.label.toLowerCase()}.',
    );
  }

  Future<void> _refineCuts() async {
    final result = _result;
    if (result == null || _busy || _rendering) return;
    try {
      final refined = await _service.refineCuts(result, sourceDuration: widget.sourceDuration, pace: _pace);
      if (!mounted) return;
      await _change(project: refined, stage: 'Cortes refeitos, agora sem as respirações.');
    } on Object catch (error) {
      if (mounted) setState(() => _error = _describe(error));
    }
  }

  Future<void> _setLook({CaptionFont? font, CaptionStyle? style, CaptionPlace? place}) async {
    final look = CaptionLook(
      font: font ?? _look.font, style: style ?? _look.style, place: place ?? _look.place);
    if (look.font == _look.font && look.style == _look.style && look.place == _look.place) return;
    if (font != null) await _savePreference(_fontKey, font.name);
    if (style != null) await _savePreference(_styleKey, style.name);
    if (place != null) await _savePreference(_placeKey, place.toText());
    if (!mounted) return;
    await _change(look: look, stage: _renderedMp4 == null
        ? 'Legenda ajustada.' : 'Legenda ajustada. Gere o vídeo de novo para ela aparecer.');
  }

  /// Os lugares prontos. O vídeo em pé e o deitado têm um embaixo diferente.
  CaptionPlace get _bottom {
    final aspect = _sourceController?.value.aspectRatio ?? 9 / 16;
    return CaptionPlace.bottom(aspect < 1 ? const Size(9, 16) : const Size(16, 9));
  }

  Future<void> _restorePause(TimeRange pause) async {
    final current = _result?.timeline;
    if (current == null) return;
    final ranges = [...current.keepRanges, pause]..sort((a, b) => a.start.compareTo(b.start));
    final merged = <TimeRange>[];
    for (final range in ranges) {
      if (merged.isEmpty || range.start > merged.last.end) {
        merged.add(range);
      } else {
        final previous = merged.removeLast();
        merged.add(TimeRange(previous.start, range.end > previous.end ? range.end : previous.end));
      }
    }
    await _change(
      project: _result?.copyWith(
        timeline: EditTimeline(sourceDuration: current.sourceDuration, keepRanges: merged)),
      stage: 'Pausa mantida.',
    );
  }

  Future<void> _renderMp4() async {
    final result = _result;
    if (result == null || _rendering || _busy) return;
    await _sourceController?.pause();
    await _clearRendered();
    if (!mounted) return;
    setState(() {
      _rendering = true;
      _error = null;
    });
    _startWork();
    try {
      final file = await _service.renderEditedMp4(
        videoPath: widget.videoPath,
        cues: result.cues,
        speech: result.speechRanges,
        projectId: widget.projectId,
        timeline: result.timeline,
        look: _look,
        onStage: (value) {
          if (mounted) setState(() => _stage = value);
        },
      );
      if (mounted) {
        setState(() => _renderedMp4 = file);
        await _loadPreview(file);
        await _persist();
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = _describe(error));
    } finally {
      _finishWork();
      if (mounted) setState(() => _rendering = false);
    }
  }

  Future<void> _shareMp4() async {
    final file = _renderedMp4;
    if (file == null || !await file.exists()) return;
    await Share.shareXFiles([XFile(file.path, mimeType: 'video/mp4')],
      text: 'Vídeo editado: ${widget.title}');
  }

  Future<void> _shareSrt() async {
    final timeline = _result?.timeline;
    if (timeline == null) return;
    final retimed = SrtCodec.write(timeline.retimeCues(_cues));
    final dir = await getApplicationDocumentsDirectory();
    final safeName = widget.title.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final file = File('${dir.path}/${safeName}_automatico.srt');
    await file.writeAsString(retimed, flush: true);
    await Share.shareXFiles([XFile(file.path, mimeType: 'application/x-subrip')],
      text: 'Legendas sincronizadas: ${widget.title}');
  }

  String _formatTime(Duration value) {
    final m = value.inMinutes.toString().padLeft(2, '0');
    final s = (value.inSeconds % 60).toString().padLeft(2, '0');
    final tenth = (value.inMilliseconds % 1000) ~/ 100;
    return '$m:$s,$tenth';
  }

  String _formatSeconds(Duration value) =>
      '${(value.inMilliseconds / 1000).toStringAsFixed(1).replaceAll('.', ',')} s';

  Widget _choices<T>({
    required String title, String? description, required List<T> values, required T selected,
    required String Function(T) label, required ValueChanged<T>? onChanged,
  }) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(title, style: Theme.of(context).textTheme.titleMedium),
    const SizedBox(height: 6),
    Wrap(spacing: 8, children: [
      for (final value in values)
        ChoiceChip(
          label: Text(label(value)),
          selected: value == selected,
          onSelected: onChanged == null ? null : (_) => onChanged(value),
        ),
    ]),
    if (description != null) ...[
      const SizedBox(height: 4),
      Text(description, style: Theme.of(context).textTheme.bodySmall),
    ],
  ]);

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final source = _sourceController;
    final busy = _busy || _rendering;
    final theme = Theme.of(context);
    final preview = _previewController;
    return Scaffold(
      appBar: AppBar(title: const Text('Edição automática')),
      body: SafeArea(
        child: _restoring
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.all(18),
                children: [
                  _choices<TranscriptionModel>(
                    title: 'Transcrição',
                    description: _model.description,
                    values: TranscriptionModel.values,
                    selected: _model,
                    label: (value) => '${value.label} (${value.megabytes} MB)',
                    onChanged: busy ? null : (value) {
                      setState(() => _model = value);
                      _savePreference(_modelKey, value.name);
                    },
                  ),
                  const SizedBox(height: 16),
                  // Projetos da versão antiga não guardaram as falas, então não
                  // dá para refazer os cortes deles sem analisar de novo.
                  if (result == null || result.speechRanges.isNotEmpty) ...[
                    _choices<CutPace>(
                      title: 'Ritmo dos cortes',
                      description: _pace.description,
                      values: CutPace.values,
                      selected: _pace,
                      label: (value) => value.label,
                      onChanged: busy ? null : _setPace,
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (result == null)
                    FilledButton.icon(
                      onPressed: busy ? null : _run,
                      icon: const Icon(Icons.auto_awesome),
                      label: const Text('Analisar e editar automaticamente'),
                    )
                  else
                    OutlinedButton.icon(
                      onPressed: busy ? null : _run,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Refazer análise automática'),
                    ),
                  if (busy) ...[
                    const SizedBox(height: 10),
                    LinearProgressIndicator(value: _busy && _progress > 0 ? _progress : null),
                    const SizedBox(height: 6),
                    Text('Tempo: ${formatClock(_elapsed)}', style: theme.textTheme.bodySmall),
                    const SizedBox(height: 6),
                    OutlinedButton.icon(
                      onPressed: _cancel,
                      icon: const Icon(Icons.cancel_outlined),
                      label: const Text('Cancelar'),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Text(_stage, style: theme.textTheme.bodySmall),
                  if (_error != null) ...[
                    const SizedBox(height: 10),
                    Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
                  ],
                  if (result != null) ...[
                    const SizedBox(height: 20),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      Chip(label: Text('${_cues.length} legendas')),
                      Chip(label: Text('${result.timeline.removedRanges.length} cortes')),
                      Chip(label: Text('${_formatSeconds(result.timeline.removedDuration)} a menos')),
                    ]),
                    if (!result.refined && result.speechRanges.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: busy ? null : _refineCuts,
                        icon: const Icon(Icons.content_cut),
                        label: const Text('Refazer os cortes, tirando as respirações'),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Text('Aparência da legenda', style: theme.textTheme.titleLarge),
                    const SizedBox(height: 4),
                    const Text('Arraste a legenda com o dedo para mudar de lugar.'),
                    const SizedBox(height: 8),
                    CaptionStage(
                      controller: source,
                      cues: result.cues,
                      speech: result.speechRanges,
                      look: _look,
                      onMoved: busy ? null : (place) => _setLook(place: place),
                    ),
                    const SizedBox(height: 12),
                    _choices<CaptionPlace>(
                      title: 'Lugar',
                      values: [CaptionPlace.top, CaptionPlace.middle, _bottom],
                      selected: _look.place ?? _bottom,
                      label: (value) => value == CaptionPlace.top
                          ? 'Em cima' : value == CaptionPlace.middle ? 'No meio' : 'Embaixo',
                      onChanged: busy ? null : (place) => _setLook(place: place),
                    ),
                    const SizedBox(height: 12),
                    _choices<CaptionStyle>(
                      title: 'Estilo',
                      description: _look.style.description,
                      values: CaptionStyle.values,
                      selected: _look.style,
                      label: (value) => value.label,
                      onChanged: busy ? null : (style) => _setLook(style: style),
                    ),
                    if (!result.measuredWords && _look.style != CaptionStyle.frase) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Neste projeto a hora de cada palavra é aproximada. Para ela acompanhar a fala '
                        'certinho, toque em Refazer análise automática.',
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.tertiary),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Text('Fonte', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 6),
                    CaptionFontPicker(
                      selected: _look.font,
                      onChanged: busy ? null : (font) => _setLook(font: font),
                    ),
                    const SizedBox(height: 20),
                    Text('Texto das legendas', style: theme.textTheme.titleLarge),
                    const SizedBox(height: 4),
                    const Text('Toque numa legenda para corrigir.'),
                    const SizedBox(height: 6),
                    for (final (index, cue) in _cues.indexed)
                      Card(
                        margin: const EdgeInsets.only(bottom: 6),
                        child: ListTile(
                          dense: true,
                          title: Text(cue.text, style: theme.textTheme.bodyLarge),
                          subtitle: Text(_formatTime(cue.start)),
                          trailing: const Icon(Icons.edit_outlined, size: 20),
                          onTap: busy ? null : () => _editCue(index),
                        ),
                      ),
                    const SizedBox(height: 16),
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: const Text('Ver os cortes'),
                      subtitle: Text(result.timeline.removedRanges.isEmpty
                          ? 'Nenhuma pausa será removida.'
                          : 'Se alguma pausa fizer falta, toque em Manter.'),
                      children: [
                        for (final pause in result.timeline.removedRanges)
                          ListTile(
                            dense: true,
                            leading: const Icon(Icons.content_cut, size: 20),
                            title: Text('${_formatTime(pause.start)} a ${_formatTime(pause.end)}'),
                            subtitle: Text('Tira ${_formatSeconds(pause.duration)}'),
                            trailing: TextButton(
                              onPressed: busy ? null : () => _restorePause(pause),
                              child: const Text('Manter'),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: busy ? null : _renderMp4,
                      icon: _rendering
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.movie_creation_outlined),
                      label: Text(_rendering ? 'Gerando o vídeo…' : 'Aplicar cortes e gerar MP4 final'),
                    ),
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: busy ? null : _shareSrt,
                      icon: const Icon(Icons.subtitles_outlined),
                      label: const Text('Exportar só a legenda (SRT)'),
                    ),
                    if (_renderedMp4 != null) ...[
                      const SizedBox(height: 14),
                      Text('Vídeo final', style: theme.textTheme.titleLarge),
                      const SizedBox(height: 8),
                      if (preview != null && preview.value.isInitialized) VideoPreview(controller: preview),
                      const SizedBox(height: 8),
                      FilledButton.tonalIcon(
                        onPressed: _shareMp4,
                        icon: const Icon(Icons.share),
                        label: const Text('Salvar ou compartilhar'),
                      ),
                    ],
                  ],
                ],
              ),
      ),
    );
  }
}

class _EditCaptionDialog extends StatefulWidget {
  const _EditCaptionDialog({required this.text});
  final String text;

  @override
  State<_EditCaptionDialog> createState() => _EditCaptionDialogState();
}

class _EditCaptionDialogState extends State<_EditCaptionDialog> {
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
