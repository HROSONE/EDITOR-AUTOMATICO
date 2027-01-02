import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import '../services/device_bridge.dart';
import '../services/edit_timeline.dart';
import '../services/gallery.dart';
import '../services/narration_service.dart';
import '../services/retakes.dart';
import '../services/speech_engine.dart';
import '../services/transcription_models.dart';
import '../widgets/edit_widgets.dart';
import '../widgets/gemini_consent.dart';
import '../widgets/retakes_section.dart';
import '../widgets/video_preview.dart';

/// Uma narração em áudio: corta as pausas sozinha ao abrir e mostra o resultado
/// para ouvir, salvar e copiar o texto.
class NarrationPage extends StatefulWidget {
  const NarrationPage({super.key, required this.audioPath, required this.projectId, required this.title});
  final String audioPath;
  final String projectId;
  final String title;

  @override
  State<NarrationPage> createState() => _NarrationPageState();
}

class _NarrationPageState extends State<NarrationPage> {
  // As mesmas escolhas da tela de vídeo.
  static const _modelKey = 'transcription_model';
  static const _paceKey = 'cut_pace';

  final _service = NarrationService();
  Narration? _narration;
  VideoPlayerController? _player;
  int _playerToken = 0;
  TranscriptionModel _model = TranscriptionModel.grande;
  CutPace _pace = CutPace.normal;
  TranscriptStyle _transcriptStyle = TranscriptStyle.frase;
  bool _busy = true;
  String _stage = 'Abrindo a narração…';
  String? _error;
  double _progress = 0;
  Timer? _clockTimer;
  Duration _elapsed = Duration.zero;

  @override
  void initState() {
    super.initState();
    _open();
  }

  @override
  void dispose() {
    if (_busy) {
      _service.cancel();
      DeviceBridge.keepScreenOn(false);
    }
    _clockTimer?.cancel();
    _player?.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    final prefs = await SharedPreferences.getInstance();
    final savedModel = prefs.getString(_modelKey);
    _model = savedModel == null
        ? await SpeechEngine.recommendedModel()
        : TranscriptionModel.fromName(savedModel) ?? TranscriptionModel.grande;
    _pace = CutPace.fromName(prefs.getString(_paceKey));
    final saved = await _service.load(widget.projectId);
    if (!mounted) return;
    final path = saved?.finishedPath;
    if (saved == null || path == null || !File(path).existsSync()) return _cut();
    setState(() {
      _pace = saved.pace;
      _narration = saved;
      _busy = false;
    });
    await _loadPlayer();
  }

  Future<void> _cut() => _work((onStage, onProgress) => _service.cut(
    audioPath: widget.audioPath, projectId: widget.projectId, title: widget.title,
    pace: _pace, onStage: onStage, onProgress: onProgress));

  Future<void> _finish(Narration narration) => _work((onStage, _) => _service.finish(narration,
    audioPath: widget.audioPath, projectId: widget.projectId, title: widget.title, onStage: onStage));

  Future<void> _setPace(CutPace pace) async {
    final current = _narration;
    if (pace == _pace) return;
    setState(() => _pace = pace);
    await _savePreference(_paceKey, pace.name);
    await (current == null ? _cut() : _finish(current.withPace(pace)));
    // Se não deu certo, o áudio que está aí ainda é o do ritmo anterior.
    if (mounted && _narration != null) setState(() => _pace = _narration!.pace);
  }

  Future<void> _transcribe({bool repeatsOnly = false}) async {
    final current = _narration;
    if (current == null || !await askGemini(context, GeminiUse.sound) || !mounted) return;
    await _work((onStage, onProgress) => _service.transcribe(current,
      audioPath: widget.audioPath, projectId: widget.projectId, title: widget.title,
      model: _model, repeatsOnly: repeatsOnly, onStage: onStage, onProgress: onProgress));
    if (_service.notice case final notice? when mounted && _error == null) _say(notice);
  }

  /// Faz um trabalho demorado mostrando o andamento. O resultado anterior só sai
  /// quando o novo chega.
  Future<void> _work(Future<Narration> Function(StageCallback, ProgressCallback) job) async {
    await _player?.pause();
    if (!mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _progress = 0;
      _elapsed = Duration.zero;
    });
    DeviceBridge.keepScreenOn(true);
    _clockTimer?.cancel();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _elapsed += const Duration(seconds: 1));
    });
    try {
      final before = _narration?.timeline;
      final result = await job(
        (stage) { if (mounted) setState(() => _stage = stage); },
        (progress) { if (mounted) setState(() => _progress = progress); },
      );
      if (!mounted) return;
      _narration = result;
      if (!identical(before, result.timeline)) await _loadPlayer();
    } on Object catch (error) {
      if (mounted) setState(() => _error = error is StateError ? error.message : '$error');
    } finally {
      _clockTimer?.cancel();
      DeviceBridge.keepScreenOn(false);
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadPlayer() async {
    final path = _narration?.finishedPath;
    if (path == null) return;
    final token = ++_playerToken;
    final previous = _player;
    _player = null;
    await previous?.dispose();
    if (token != _playerToken || !mounted) return;
    final controller = VideoPlayerController.file(File(path));
    try {
      await controller.initialize();
    } on Object catch (error) {
      // Sem esperar: se o player nem chegou a ser criado, isto não termina.
      unawaited(controller.dispose());
      if (token == _playerToken && mounted) {
        setState(() => _error = 'O áudio está pronto, mas não consegui tocar aqui: $error');
      }
      return;
    }
    if (token != _playerToken || !mounted) {
      unawaited(controller.dispose());
      return;
    }
    setState(() => _player = controller);
  }

  Future<void> _savePreference(String key, String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, value);
  }

  void _say(String message) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));

  Future<void> _saveToPhone() async {
    final file = File(_narration!.finishedPath!);
    final fileName = file.uri.pathSegments.last;
    try {
      final saved = await const PhoneGallery().saveAudio(file, name: fileName, mimeType: 'audio/mp4');
      if (saved != null) {
        if (mounted) _say('Narração salva em ${saved.place} (${saved.name}).');
        return;
      }
    } on Object {
      // Tenta o seletor de arquivos como alternativa.
    }
    try {
      final saved = await FilePicker.platform.saveFile(
        fileName: fileName, type: FileType.audio, bytes: await file.readAsBytes());
      if (saved != null && mounted) _say('Narração salva.');
    } on Object {
      if (mounted) _say('Não consegui salvar por aqui. Use Compartilhar.');
    }
  }

  Future<void> _share() => Share.shareXFiles([XFile(_narration!.finishedPath!, mimeType: 'audio/mp4')]);

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) _say('Transcrição copiada.');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final narration = _narration;
    final player = _player;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: SafeArea(child: ListView(padding: const EdgeInsets.all(18), children: [
        if (_busy) ...[
          LinearProgressIndicator(value: _progress > 0 ? _progress : null),
          const SizedBox(height: 8),
          Text(_stage),
          Text('Tempo: ${formatClock(_elapsed)}', style: theme.textTheme.bodySmall),
          if (_clockTimer?.isActive ?? false) ...[
            const SizedBox(height: 6),
            OutlinedButton.icon(
              onPressed: _service.cancel,
              icon: const Icon(Icons.cancel_outlined),
              label: const Text('Cancelar'),
            ),
          ],
          const SizedBox(height: 16),
        ],
        if (_error != null) ...[
          Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          const SizedBox(height: 12),
        ],
        if (narration == null && !_busy)
          FilledButton.icon(
            onPressed: _cut,
            icon: const Icon(Icons.refresh),
            label: const Text('Tentar de novo'),
          ),
        if (narration != null) ...[
          Text('Narração pronta', style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          Text('Tinha ${formatSeconds(narration.timeline.sourceDuration)} e ficou com '
              '${formatSeconds(narration.timeline.outputDuration)}.'),
          const SizedBox(height: 8),
          if (player != null) VideoControls(controller: player),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: FilledButton.icon(
              onPressed: _busy ? null : _saveToPhone,
              icon: const Icon(Icons.download),
              label: const Text('Salvar'),
            )),
            const SizedBox(width: 10),
            Expanded(child: FilledButton.tonalIcon(
              onPressed: _busy ? null : _share,
              icon: const Icon(Icons.share),
              label: const Text('Compartilhar'),
            )),
          ]),
          const SizedBox(height: 20),
          ChoiceRow<CutPace>(
            title: 'Ritmo dos cortes',
            description: _pace.description,
            values: CutPace.values,
            selected: _pace,
            label: (value) => value.label,
            onChanged: _busy ? null : _setPace,
          ),
          const SizedBox(height: 8),
          CutsTile(
            pauses: removedPauses(narration.timeline, narration.retakes ?? const []),
            onRestore: _busy ? null
                : (pause) => _finish(narration.copyWith(timeline: narration.timeline.keeping(pause))),
          ),
          const SizedBox(height: 12),
          if (narration.retakes case final retakes?)
            RetakesSection(
              retakes: retakes,
              mediaPath: widget.audioPath,
              onListen: () => player?.pause(),
              onChanged: _busy ? null : (index, removed) => _finish(narration.withRetake(index, removed: removed)),
            )
          else ...[
            Text('Frases repetidas', style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            const Text('Errou e falou de novo? Eu acho as repetições pelo que você disse e deixo só a última. '
                'Você vê cada uma e pode manter.'),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _busy ? null : () => _transcribe(repeatsOnly: true),
              icon: const Icon(Icons.content_cut),
              label: const Text('Procurar repetições'),
            ),
          ],
          const SizedBox(height: 20),
          Text('Transcrição', style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          const Text('O texto todo com o tempo de cada fala, já contando os cortes.'),
          const SizedBox(height: 12),
          if (narration.cues.isNotEmpty) ..._transcript(theme, narration),
          if (narration.draft) const Padding(padding: EdgeInsets.only(bottom: 12), child: Text(
            'Este texto saiu rápido, só para achar as repetições, e pode ter erros. '
            'O modelo grande escreve melhor, mas demora mais.')),
          ChoiceRow<TranscriptionModel>(
            title: 'Modelo',
            description: _model.description,
            values: TranscriptionModel.values,
            selected: _model,
            label: (value) => '${value.label} (${value.megabytes} MB)',
            onChanged: _busy ? null : (value) {
              setState(() => _model = value);
              _savePreference(_modelKey, value.name);
            },
          ),
          const SizedBox(height: 12),
          if (narration.cues.isEmpty)
            FilledButton.icon(
              onPressed: _busy ? null : _transcribe,
              icon: const Icon(Icons.notes),
              label: const Text('Transcrever'),
            )
          else
            OutlinedButton.icon(
              onPressed: _busy ? null : _transcribe,
              icon: const Icon(Icons.refresh),
              label: Text(narration.draft ? 'Escrever melhor' : 'Transcrever de novo'),
            ),
        ],
      ])),
    );
  }

  List<Widget> _transcript(ThemeData theme, Narration narration) {
    final text = narration.transcript(_transcriptStyle);
    return [
      ChoiceRow<TranscriptStyle>(
        title: 'Tempos',
        values: TranscriptStyle.values,
        selected: _transcriptStyle,
        label: (value) => value.label,
        onChanged: (value) => setState(() => _transcriptStyle = value),
      ),
      const SizedBox(height: 8),
      Container(
        width: double.infinity,
        constraints: const BoxConstraints(maxHeight: 280),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHigh, borderRadius: BorderRadius.circular(12)),
        child: SingleChildScrollView(padding: const EdgeInsets.all(12), child: SelectableText(text)),
      ),
      const SizedBox(height: 10),
      SizedBox(width: double.infinity, child: FilledButton.icon(
        onPressed: () => _copy(text),
        icon: const Icon(Icons.copy),
        label: const Text('Copiar transcrição'),
      )),
      const SizedBox(height: 20),
    ];
  }
}
