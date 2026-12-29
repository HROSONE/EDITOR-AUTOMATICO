import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

String formatClock(Duration value) =>
    '${value.inMinutes.toString().padLeft(2, '0')}:${(value.inSeconds % 60).toString().padLeft(2, '0')}';

void togglePlayback(VideoPlayerController controller) {
  final value = controller.value;
  if (value.isPlaying) {
    controller.pause();
    return;
  }
  // No fim do vídeo, tocar de novo recomeça em vez de não fazer nada.
  if (value.position >= value.duration) controller.seekTo(Duration.zero);
  controller.play();
}

/// O vídeo sem o fio verde na borda. O arquivo guarda a imagem em blocos de 16, e
/// há aparelho que mostra também a sobra do último bloco: ela fica fora da tela.
class WholeVideo extends StatelessWidget {
  const WholeVideo(this.controller, {super.key});
  final VideoPlayerController controller;

  static double extra(double side) => side <= 0 ? 1 : (side / 16).ceil() * 16 / side;

  @override
  Widget build(BuildContext context) {
    final size = controller.value.size;
    return ClipRect(child: Transform.scale(scaleX: extra(size.width), scaleY: extra(size.height),
      alignment: Alignment.topLeft, child: VideoPlayer(controller)));
  }
}

/// Vídeo com os controles embaixo e o botão de tela cheia.
class VideoPreview extends StatelessWidget {
  const VideoPreview({super.key, required this.controller});
  final VideoPlayerController controller;

  @override
  Widget build(BuildContext context) => Column(children: [
    ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.55),
      child: Center(
        child: AspectRatio(
          aspectRatio: controller.value.aspectRatio,
          child: GestureDetector(
            onTap: () => togglePlayback(controller),
            child: ClipRRect(borderRadius: BorderRadius.circular(12), child: WholeVideo(controller)),
          ),
        ),
      ),
    ),
    VideoControls(
      controller: controller,
      trailing: IconButton(
        tooltip: 'Tela cheia',
        icon: const Icon(Icons.fullscreen),
        onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => FullscreenVideoPage(controller: controller),
        )),
      ),
    ),
  ]);
}

class VideoControls extends StatelessWidget {
  const VideoControls({super.key, required this.controller, this.trailing});
  final VideoPlayerController controller;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<VideoPlayerValue>(
    valueListenable: controller,
    builder: (context, value, _) {
      final max = value.duration.inMilliseconds.toDouble().clamp(1, double.infinity).toDouble();
      return Row(children: [
        IconButton.filled(
          tooltip: value.isPlaying ? 'Pausar' : 'Tocar',
          onPressed: () => togglePlayback(controller),
          icon: Icon(value.isPlaying ? Icons.pause : Icons.play_arrow),
        ),
        const SizedBox(width: 8),
        Text(formatClock(value.position)),
        Expanded(child: Slider(
          value: value.position.inMilliseconds.toDouble().clamp(0, max).toDouble(),
          max: max,
          onChanged: (position) => controller.seekTo(Duration(milliseconds: position.round())),
        )),
        Text(formatClock(value.duration)),
        if (trailing case final Widget extra) extra,
      ]);
    },
  );
}

/// O vídeo sozinho na tela inteira. Um toque mostra ou esconde os controles.
class FullscreenVideoPage extends StatefulWidget {
  const FullscreenVideoPage({super.key, required this.controller});
  final VideoPlayerController controller;

  @override
  State<FullscreenVideoPage> createState() => _FullscreenVideoPageState();
}

class _FullscreenVideoPageState extends State<FullscreenVideoPage> {
  bool _showControls = true;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    // Vídeo deitado vira a tela junto; vídeo em pé continua em pé.
    if (widget.controller.value.aspectRatio > 1) {
      SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    }
    if (!widget.controller.value.isPlaying) togglePlayback(widget.controller);
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(const []);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    body: Stack(children: [
      Positioned.fill(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _showControls = !_showControls),
          child: Center(child: AspectRatio(
            aspectRatio: widget.controller.value.aspectRatio,
            child: WholeVideo(widget.controller),
          )),
        ),
      ),
      if (_showControls)
        Positioned(
          left: 0, right: 0, bottom: 0,
          child: ColoredBox(
            color: Colors.black54,
            child: SafeArea(top: false, child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: VideoControls(
                controller: widget.controller,
                trailing: IconButton(
                  tooltip: 'Sair da tela cheia',
                  icon: const Icon(Icons.fullscreen_exit),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
            )),
          ),
        ),
    ]),
  );
}
