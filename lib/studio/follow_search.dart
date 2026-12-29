import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:ui';

import '../services/edit_timeline.dart';
import 'follow.dart';
import 'media_tools.dart';
import 'studio_files.dart';
import 'studio_project.dart';
import 'tracker.dart';

/// Procura o caminho de um personagem pelo vídeo. As imagens saem do FFmpeg em
/// pedaços pequenos, e a procura corre fora da tela, para o app não travar.
class FollowSearch {
  FollowSearch(this.files, this.media, this.mark, this.end);
  final StudioFiles files;
  final StudioMedia media;
  final FollowMark mark;

  /// Até onde procurar, na hora do arquivo.
  final Duration end;

  /// O lado menor da imagem em que a procura é feita.
  static const _short = 320;

  /// Quantas imagens saem de cada vez.
  static const _piece = 5 * Follow.rate;

  Isolate? _worker;
  Completer<Trail>? _done;
  bool _canceled = false;

  void cancel() {
    _canceled = true;
    _worker?.kill(priority: Isolate.immediate);
    files.tools.cancel();
    if (_done case final done? when !done.isCompleted) done.completeError(const CanceledWork());
  }

  /// O caminho achado, ou nulo se ele se perdeu logo no começo.
  Future<Follow?> run({required double zoom, void Function(double done)? onProgress}) async {
    final scale = min(1.0, _short / min(media.width, media.height));
    final width = max(2, (media.width * scale / 2).round() * 2), height = max(2, (media.height * scale / 2).round() * 2);
    final count = max(1, ((end - mark.source).inMicroseconds * Follow.rate / 1e6).ceil());
    final folder = Directory('${files.folder.path}/seguir');
    final pieces = <int, Future<String?>>{};

    Future<String?> cut(int piece) async {
      if (_canceled || piece * _piece >= count) return null;
      final from = mark.source + Duration(microseconds: piece * _piece * 1000000 ~/ Follow.rate);
      final path = '${folder.path}/$piece.yuv';
      await files.tools.ffmpeg([
        '-ss', (from.inMicroseconds / 1e6).toStringAsFixed(6), '-i', files.pathOf(media), '-map', '0:v:0', '-an',
        '-vf', 'fps=${Follow.rate}:start_time=0,scale=$width:$height:flags=area,format=yuv420p',
        '-frames:v', '${min(_piece, count - piece * _piece)}', '-f', 'rawvideo', path]);
      return path;
    }

    if (await folder.exists()) await folder.delete(recursive: true);
    await folder.create(recursive: true);
    final inbox = ReceivePort();
    try {
      final done = _done = Completer<Trail>();
      inbox.listen((message) async {
        switch (message) {
          case (final int piece, final SendPort answer):
            try {
              final path = await (pieces[piece] ??= cut(piece));
              // O seguinte já vai saindo enquanto este é olhado.
              if (path != null) (pieces[piece + 1] ??= cut(piece + 1)).ignore();
              final old = File('${folder.path}/${piece - 1}.yuv');
              if (await old.exists()) await old.delete();
              answer.send(path);
            } on Object catch (error, trace) {
              if (!done.isCompleted) done.completeError(error, trace);
            }
          case final int at:
            onProgress?.call(at / count);
          case final Trail trail:
            if (!done.isCompleted) done.complete(trail);
          case [final Object error, final Object? trace]:
            if (!done.isCompleted) done.completeError(StateError('$error'), StackTrace.fromString('$trace'));
        }
      });
      if (_canceled) throw const CanceledWork();
      _worker = await Isolate.spawn(_look, (port: inbox.sendPort, width: width, height: height, count: count,
        piece: _piece, x: mark.place.dx * width, y: mark.place.dy * height, size: mark.size * width),
        onError: inbox.sendPort);
      if (_canceled) throw const CanceledWork();
      final trail = await done.future;
      // Menos de um terço de segundo não serve para nada.
      if (trail.stop != null && trail.places.length < Follow.rate / 3) return null;
      final last = mark.source + Duration(microseconds: (trail.places.length - 1) * 1000000 ~/ Follow.rate);
      return Follow(span: TimeRange(mark.source, trail.stop == null ? end : last < end ? last : end), zoom: zoom,
        stop: trail.stop, path: [for (final place in trail.places) Offset(place.x / width, place.y / height)]);
    } finally {
      _worker?.kill(priority: Isolate.immediate);
      inbox.close();
      // Um pedaço que ainda estava saindo escreveria na pasta depois de apagada.
      await Future.wait([for (final piece in pieces.values) piece.then((_) {}, onError: (_) {})]);
      if (await folder.exists()) await folder.delete(recursive: true);
    }
  }
}

typedef _Order = ({SendPort port, int width, int height, int count, int piece, double x, double y, double size});

/// O trabalho de olhar, que corre separado.
Future<void> _look(_Order order) async {
  RandomAccessFile? open;
  var piece = -1;
  final bytes = SmallFrame.bytesFor(order.width, order.height);
  Future<SmallFrame?> frame(int index) async {
    if (index ~/ order.piece != piece) {
      piece = index ~/ order.piece;
      open?.closeSync();
      open = null;
      final answer = ReceivePort();
      order.port.send((piece, answer.sendPort));
      final path = await answer.first as String?;
      if (path == null) return null;
      open = File(path).openSync();
    }
    final read = open?.readSync(bytes);
    return read == null || read.length < bytes ? null : SmallFrame(order.width, order.height, read);
  }

  final trail = await Follower(frame, count: order.count, patience: Follow.rate * 2 ~/ 3)
    .run(order.x, order.y, order.size, onProgress: (at) { if (at % 5 == 0) order.port.send(at); });
  open?.closeSync();
  order.port.send(trail);
}
