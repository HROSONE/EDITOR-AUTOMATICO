import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../services/device_bridge.dart';
import '../services/voice_recorder.dart';
import '../studio/media_tools.dart';
import '../studio/palette.dart';
import '../studio/studio_page.dart';

/// Abre o gravador. Volta com a gravação que a pessoa decidiu usar, ou nulo.
/// Quem recebe chama [VoiceTake.discard] depois de guardar o arquivo.
Future<({PickedFile file, VoiceTake take})?> recordVoice(BuildContext context, MediaTools tools,
    {Microphone microphone = const PhoneMicrophone()}) =>
  Navigator.of(context).push(MaterialPageRoute<({PickedFile file, VoiceTake take})>(
    builder: (_) => RecordPage(tools: tools, microphone: microphone)));

class RecordPage extends StatefulWidget {
  const RecordPage({super.key, required this.tools, this.microphone = const PhoneMicrophone(), this.take});
  final MediaTools tools;
  final Microphone microphone;
  final Future<VoiceTake>? take;

  @override
  State<RecordPage> createState() => _RecordPageState();
}

enum _Step { ready, recording, paused, closing, done }

class _RecordPageState extends State<RecordPage> with WidgetsBindingObserver {
  VoiceTake? _take;
  _Step _step = _Step.ready;
  Duration _length = Duration.zero;
  final _levels = <double>[];
  Timer? _clock;
  int _silent = 0;
  late final Future<void> _opened;
  bool _working = false;
  String? _message;
  bool _denied = false;
  File? _file;
  VideoPlayerController? _player;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _opened = _open();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clock?.cancel();
    _player?.dispose();
    if (_step == _Step.recording) unawaited(widget.microphone.stop());
    unawaited(DeviceBridge.keepScreenOn(false));
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Fora da tela o Android entrega só silêncio.
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      unawaited(_player?.pause());
      if (_step == _Step.recording) unawaited(_pause('Pausei porque você saiu do app. Toque em “Continuar” para seguir.'));
    }
  }

  Future<void> _open() async {
    final take = await (widget.take ?? VoiceTake.open(widget.tools));
    final length = await take.length();
    if (!mounted) return;
    setState(() {
      _take = take;
      _length = length;
      if (length >= const Duration(seconds: 1)) {
        _step = _Step.paused;
        _message = 'Achei uma gravação que ainda não tinha sido usada. Dá para continuar de onde parou.';
      }
    });
    if (length > Duration.zero && length < const Duration(seconds: 1)) await _startOver();
  }

  Future<void> _record() async {
    if (_working) return;
    _working = true;
    try {
      await _opened;
      final take = _take;
      if (take == null || !mounted) return;
      final started = await widget.microphone.start(take.path);
      if (!mounted) return unawaited(widget.microphone.stop());
      if (started != MicrophoneStart.recording) {
        setState(() {
          _denied = started == MicrophoneStart.denied;
          _message = _denied ? 'Para gravar, o app precisa do microfone. Toque em “Liberar microfone”, abra “Permissões” e deixe ligado.'
              : 'Não consegui abrir o microfone. Feche outro app que esteja usando ele e tente de novo.';
        });
        return;
      }
      _silent = 0;
      setState(() { _step = _Step.recording; _message = null; _denied = false; });
      unawaited(DeviceBridge.keepScreenOn(true));
      _clock = Timer.periodic(const Duration(milliseconds: 100), (_) => unawaited(_tick()));
    } finally {
      _working = false;
    }
  }

  Future<void> _tick() async {
    final level = await widget.microphone.level();
    final length = await _take!.length();
    if (!mounted || _step != _Step.recording) return;
    if (level == null) return _pause('A gravação parou. Veja se o celular ainda tem espaço. O que você já falou está guardado.');
    _silent = level == 0 ? _silent + 1 : 0;
    setState(() {
      if (length > _length) _length = length;
      _levels.add(level);
      if (_levels.length > 60) _levels.removeAt(0);
      // Um microfone de verdade nunca dá zero por tanto tempo.
      _message = _silent > 25 ? 'Não estou ouvindo nada. Veja se o microfone do celular está ligado.' : null;
    });
  }

  Future<void> _pause([String? message]) async {
    _clock?.cancel();
    setState(() { _step = _Step.paused; _message = message; });
    unawaited(DeviceBridge.keepScreenOn(false));
    await widget.microphone.stop();
    final length = await _take!.length();
    if (mounted) setState(() => _length = length);
  }

  Future<void> _finish() async {
    if (_step == _Step.recording) await _pause();
    if (!mounted) return;
    if (_length < const Duration(seconds: 1)) return setState(() => _message = 'Ficou curto demais. Toque em “Continuar” e fale mais um pouco.');
    setState(() { _step = _Step.closing; _message = null; });
    try {
      final file = await _take!.finish();
      if (!mounted) return;
      setState(() { _file = file; _step = _Step.done; });
    } on Object {
      if (mounted) setState(() { _step = _Step.paused; _message = 'Não consegui fechar a gravação. Ela continua guardada. Toque em “Pronto” de novo.'; });
      return;
    }
    // Sem ouvir ainda dá para usar.
    final player = VideoPlayerController.file(_file!);
    try {
      await player.initialize();
      if (!mounted) return await player.dispose();
      player.addListener(() { if (mounted) setState(() {}); });
      setState(() => _player = player);
    } on Object {
      await player.dispose();
    }
  }

  Future<void> _listen() async {
    final player = _player!;
    if (player.value.isPlaying) return player.pause();
    if (player.value.position >= player.value.duration) await player.seekTo(Duration.zero);
    await player.play();
  }

  Future<void> _dropPlayer() async {
    final player = _player;
    _player = null;
    await player?.dispose();
  }

  Future<void> _goOn() async {
    await _dropPlayer();
    if (!mounted) return;
    setState(() { _step = _Step.paused; _file = null; });
    await _record();
  }

  Future<bool> _confirmed(String title, String yes) async => await showDialog<bool>(context: context, builder: (context) => AlertDialog(
    title: Text(title), content: Text('Você vai perder ${_time(_length)} de gravação.'),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
      FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(yes)),
    ])) ?? false;

  Future<void> _startOver() async {
    await _dropPlayer();
    await _take!.discard();
    if (mounted) setState(() { _step = _Step.ready; _length = Duration.zero; _levels.clear(); _message = null; _file = null; });
  }

  Future<void> _leave() async {
    if (_step == _Step.closing) return;
    if (_step == _Step.recording) await _pause();
    if (!mounted) return;
    if (_length > Duration.zero) {
      if (!await _confirmed('Sair sem usar a gravação?', 'Jogar fora')) return;
      await _startOver();
    }
    if (mounted) Navigator.of(context).pop();
  }

  void _use() {
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final name = 'Gravação ${two(now.day)}-${two(now.month)} ${two(now.hour)}h${two(now.minute)}.m4a';
    Navigator.of(context).pop((file: (path: _file!.path, name: name), take: _take!));
  }

  static String _time(Duration value) => '${value.inMinutes}:${(value.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _length == Duration.zero && _step == _Step.ready,
    onPopInvokedWithResult: (popped, _) { if (!popped) unawaited(_leave()); },
    child: Scaffold(
      appBar: AppBar(title: const Text('Gravar narração')),
      body: SafeArea(child: LayoutBuilder(builder: (context, box) => SingleChildScrollView(child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: box.maxHeight),
        child: Padding(padding: const EdgeInsets.fromLTRB(24, 12, 24, 28), child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            SizedBox(height: 92, child: _message == null ? null : Center(child: Semantics(liveRegion: true, child: Text(_message!,
              textAlign: TextAlign.center, maxLines: 4, style: const TextStyle(color: Palette.caption, fontSize: 14.5, height: 1.35))))),
            Column(children: [
              Text(_time(_length), style: const TextStyle(fontFamily: 'Anton', fontSize: 76, height: 1.2)),
              Text(switch (_step) {
                _Step.ready => 'Pode errar e repetir a frase. Depois o app tira as repetidas.',
                _Step.recording => 'Gravando',
                _Step.paused => 'Pausado',
                _Step.closing => 'Fechando a gravação…',
                _Step.done => 'Gravação pronta',
              }, textAlign: TextAlign.center, style: TextStyle(fontSize: 15, height: 1.35,
                color: _step == _Step.recording ? Palette.red : Palette.muted, fontWeight: FontWeight.w600)),
              const SizedBox(height: 28),
              SizedBox(height: 72, width: double.infinity, child: _step == _Step.done ? _review()
                  : CustomPaint(painter: _Wave(List.of(_levels), live: _step == _Step.recording))),
              const SizedBox(height: 28),
            ]),
            _buttons(),
          ])))))),
    ));

  Widget _review() {
    final player = _player;
    if (player == null) return const SizedBox();
    final value = player.value;
    return Row(children: [
      IconButton.filled(tooltip: value.isPlaying ? 'Pausar' : 'Ouvir', onPressed: _listen,
        icon: Icon(value.isPlaying ? Icons.pause : Icons.play_arrow, size: 30)),
      Expanded(child: Slider(max: value.duration.inMilliseconds.toDouble().clamp(1, double.infinity),
        value: value.position.inMilliseconds.clamp(0, value.duration.inMilliseconds).toDouble(),
        onChanged: (to) => player.seekTo(Duration(milliseconds: to.round())))),
      Text(_time(value.position), style: const TextStyle(color: Palette.muted)),
    ]);
  }

  Widget _buttons() {
    if (_step == _Step.closing) return const SizedBox(height: 132, child: Center(child: CircularProgressIndicator()));
    if (_step == _Step.done) {
      return Column(children: [
        SizedBox(width: double.infinity, height: 54, child: FilledButton.icon(onPressed: _use,
          icon: const Icon(Icons.check), label: const Text('Usar esta gravação', style: TextStyle(fontSize: 16)))),
        const SizedBox(height: 8),
        Wrap(alignment: WrapAlignment.spaceEvenly, spacing: 8, children: [
          TextButton.icon(onPressed: _goOn, icon: const Icon(Icons.mic), label: const Text('Continuar gravando')),
          TextButton.icon(onPressed: () async { if (await _confirmed('Gravar tudo de novo?', 'Gravar de novo')) await _startOver(); },
            icon: const Icon(Icons.replay), label: const Text('Gravar de novo')),
        ]),
      ]);
    }
    final recording = _step == _Step.recording;
    final started = _step != _Step.ready;
    return Column(children: [
      if (_denied) const Padding(padding: EdgeInsets.only(bottom: 14), child: OutlinedButton(
        onPressed: DeviceBridge.openAppSettings, child: Text('Liberar microfone'))),
      Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
        SizedBox(width: 84, child: recording || !started ? null : TextButton(
          onPressed: () async { if (await _confirmed('Gravar tudo de novo?', 'Gravar de novo')) await _startOver(); },
          child: const Text('Gravar de novo', textAlign: TextAlign.center))),
        Column(children: [
          Semantics(container: true, button: true, label: recording ? 'Pausar' : started ? 'Continuar' : 'Gravar', excludeSemantics: true,
            onTap: recording ? _pause : _record,
            child: Material(color: Palette.red, shape: const CircleBorder(side: BorderSide(color: Colors.white, width: 4)),
              clipBehavior: Clip.antiAlias, child: InkWell(key: const Key('gravar'), onTap: recording ? _pause : _record,
                child: SizedBox.square(dimension: 92, child: Icon(recording ? Icons.pause : Icons.mic, size: 44, color: Colors.white))))),
          const SizedBox(height: 10),
          ExcludeSemantics(child: Text(recording ? 'Pausar' : started ? 'Continuar' : 'Gravar',
            style: const TextStyle(fontWeight: FontWeight.w700))),
        ]),
        SizedBox(width: 84, child: started ? FilledButton.tonal(onPressed: _finish,
          style: FilledButton.styleFrom(padding: EdgeInsets.zero), child: const Text('Pronto')) : null),
      ]),
    ]);
  }
}

/// As barrinhas que mexem com a voz.
class _Wave extends CustomPainter {
  const _Wave(this.levels, {required this.live});
  final List<double> levels;
  final bool live;

  @override
  void paint(Canvas canvas, Size size) {
    const count = 60;
    final step = size.width / count;
    final paint = Paint()..strokeCap = StrokeCap.round..strokeWidth = step * 0.55..color = live ? Palette.voice : Palette.line;
    for (var i = 0; i < count; i++) {
      final at = levels.length - count + i;
      final level = at < 0 ? 0.0 : levels[at];
      // Uma fala comum usa só uma parte da altura: a raiz deixa ela aparecer.
      final half = 1.5 + (size.height / 2 - 4) * min(1, sqrt(level) * 1.2);
      final x = step * (i + 0.5);
      canvas.drawLine(Offset(x, size.height / 2 - half), Offset(x, size.height / 2 + half), paint);
    }
  }

  @override
  bool shouldRepaint(_Wave old) => true;
}
