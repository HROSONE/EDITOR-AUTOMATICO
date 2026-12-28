import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import '../services/automatic_editor_service.dart';
import '../services/caption_fonts.dart';
import '../services/device_bridge.dart';
import '../services/edit_timeline.dart';
import '../services/transcription_models.dart';
import '../widgets/caption_font_picker.dart';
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

  final _service = AutomaticEditorService();
  bool _busy = false;
  bool _rendering = false;
  bool _restoring = true;
  String _stage = 'O vídeo será processado no próprio aparelho.';
  String? _error;
  AutomaticTranscription? _result;
  List<SubtitleCueData> _cues = const [];
  File? _renderedMp4;
  VideoPlayerController? _previewController;
  double _progress = 0;
  TranscriptionModel _model = TranscriptionModel.grande;
  CutPace _pace = CutPace.normal;
  CaptionFont _font = CaptionFont.limpa;
  Timer? _clockTimer;
  Duration _elapsed = Duration.zero;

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
      _font = CaptionFont.fromName(prefs.getString(_fontKey));

      final saved = await _service.loadProjectState(widget.projectId);
      final timeline = saved?['timeline'];
      if (saved != null && timeline is Map && mounted) {
        final speech = saved['speech'];
        final path = saved['renderedVideoPath'] as String?;
        final srt = saved['srt'] as String;
        if (saved['pace'] != null) _pace = CutPace.fromName(saved['pace']);
        setState(() {
          _result = AutomaticTranscription(
            srt: srt,
            text: saved['text'] as String,
            srtPath: saved['srtPath'] as String,
            audioPath: saved['audioPath'] as String,
            modelPath: saved['modelPath'] as String,
            timeline: EditTimeline.fromJson(Map<String, dynamic>.from(timeline)),
            speechRanges: [
              if (speech is List)
                for (final item in speech) TimeRange.fromJson(Map<String, dynamic>.from(item as Map)),
            ],
            pace: _pace,
          );
          _cues = SrtCodec.parse(srt);
          if (path != null && File(path).existsSync()) _renderedMp4 = File(path);
          _stage = 'Projeto recuperado.';
        });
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
        _cues = SrtCodec.parse(result.srt);
        _stage = 'Pronto. Confira o texto e gere o vídeo.';
      });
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
  Future<void> _change({List<SubtitleCueData>? cues, EditTimeline? timeline, required String stage}) async {
    final current = _result;
    if (current == null) return;
    final newCues = cues ?? _cues;
    final updated = AutomaticTranscription(
      srt: SrtCodec.write(newCues),
      text: newCues.map((cue) => cue.text).join(' '),
      srtPath: current.srtPath,
      audioPath: current.audioPath,
      modelPath: current.modelPath,
      timeline: timeline ?? current.timeline,
      speechRanges: current.speechRanges,
      pace: _pace,
    );
    final previous = _previewController;
    setState(() {
      _result = updated;
      _cues = newCues;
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
        projectId: widget.projectId, transcription: result, renderedVideoPath: _renderedMp4?.path,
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
    await _change(
      cues: [
        ..._cues.take(index),
        if (edited.isNotEmpty) SubtitleCueData(start: cue.start, end: cue.end, text: edited),
        ..._cues.skip(index + 1),
      ],
      stage: edited.isEmpty ? 'Legenda apagada.' : 'Legenda corrigida.',
    );
  }

  Future<void> _setPace(CutPace pace) async {
    setState(() => _pace = pace);
    await _savePreference(_paceKey, pace.name);
    final result = _result;
    if (result == null || result.speechRanges.isEmpty) return;
    await _change(
      timeline: EditTimeline.fromSpeech(
        sourceDuration: widget.sourceDuration, speechRanges: result.speechRanges, pace: pace,
      ),
      stage: 'Cortes refeitos no ritmo ${pace.label.toLowerCase()}.',
    );
  }

  Future<void> _setFont(CaptionFont font) async {
    if (font == _font) return;
    setState(() => _font = font);
    await _savePreference(_fontKey, font.name);
    if (_renderedMp4 != null) await _change(stage: 'Fonte trocada. Gere o vídeo de novo para ela aparecer.');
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
      timeline: EditTimeline(sourceDuration: current.sourceDuration, keepRanges: merged),
      stage: 'Pausa mantida.',
    );
  }

  Future<void> _renderMp4() async {
    final result = _result;
    if (result == null || _rendering || _busy) return;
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
        originalSrt: result.srt,
        projectId: widget.projectId,
        timeline: result.timeline,
        font: _font,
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
    required String title, required String description, required List<T> values, required T selected,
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
    const SizedBox(height: 4),
    Text(description, style: Theme.of(context).textTheme.bodySmall),
  ]);

  @override
  Widget build(BuildContext context) {
    final result = _result;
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
                    const SizedBox(height: 16),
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
                    Text('Fonte da legenda', style: theme.textTheme.titleLarge),
                    const SizedBox(height: 8),
                    CaptionFontPicker(
                      selected: _font,
                      sample: _cues.isEmpty ? 'Sua legenda aqui' : _cues.first.text,
                      onChanged: busy ? null : _setFont,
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
