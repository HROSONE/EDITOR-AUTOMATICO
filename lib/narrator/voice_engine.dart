import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

// ignore: depend_on_referenced_packages
import 'package:ffi/ffi.dart';

import 'speech_sound.dart';
import 'speech_style.dart';
import 'speech_text.dart';

/// Quem transforma uma frase em som. Nos testes, uma voz de mentira.
abstract class Speaker {
  int get rate;

  /// [bare] diz que o texto inteiro veio sem acento.
  Future<Float32List> speak(String sentence, SpeechTuning tuning, {required bool bare});
  Future<void> close();
}

/// A voz de verdade, num canto separado para a tela não travar.
class PhoneSpeaker implements Speaker {
  PhoneSpeaker._(this._work, this._answers, this._isolate, this.rate);

  /// [engine] e [voice] são as pastas que o app baixou.
  static Future<PhoneSpeaker> open({required String engine, required String voice}) async {
    final port = ReceivePort();
    final answers = StreamIterator<Object?>(port);
    final isolate = await Isolate.spawn(_serve, (port.sendPort, engine, voice), onError: port.sendPort, onExit: port.sendPort);
    await answers.moveNext();
    if (answers.current case (final SendPort work, final int rate)) return PhoneSpeaker._(work, answers, isolate, rate);
    final reason = answers.current;
    port.close();
    throw StateError('A voz não abriu: $reason');
  }

  final SendPort _work;
  final StreamIterator<Object?> _answers;
  final Isolate _isolate;
  Future<void> _line = Future.value();
  bool _closed = false;

  @override
  final int rate;

  @override
  Future<Float32List> speak(String sentence, SpeechTuning tuning, {required bool bare}) {
    final result = _line.then((_) async {
      if (_closed) throw StateError('A voz foi fechada.');
      _work.send((sentence, tuning, bare));
      if (!await _answers.moveNext()) throw StateError('A voz parou.');
      if (_answers.current case final TransferableTypedData sound) return sound.materialize().asFloat32List();
      throw StateError('A voz falhou: ${_answers.current}');
    });
    _line = result.then((_) {}, onError: (_) {});
    return result;
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _line;
    // Ele mesmo devolve a memória e sai.
    _work.send(null);
    await _answers.moveNext().timeout(const Duration(seconds: 5), onTimeout: () { _isolate.kill(); return false; });
    await _answers.cancel();
  }
}

void _serve((SendPort, String, String) start) {
  final (answer, engine, voice) = start;
  final _Voice open;
  try {
    open = _Voice(engine, voice);
  } on Object catch (error) {
    Isolate.exit(answer, '$error');
  }
  final work = ReceivePort();
  answer.send((work.sendPort, open.rate));
  work.listen((message) {
    if (message case (final String sentence, final SpeechTuning tuning, final bool bare)) {
      try {
        answer.send(TransferableTypedData.fromList([open.speak(sentence, tuning, bare)]));
      } on Object catch (error) {
        answer.send('$error');
      }
    } else {
      open.close();
      work.close();
    }
  });
}

typedef _SpeakC = Int32 Function(Pointer<Void>, Pointer<Int64>, Int32, Float, Float, Float, Pointer<Pointer<Float>>, Pointer<Utf8>, Int32);
typedef _SpeakDart = int Function(Pointer<Void>, Pointer<Int64>, int, double, double, double, Pointer<Pointer<Float>>, Pointer<Utf8>, int);

/// A conversa com a `libvoz.so` (`tool/voz/voz.c`).
class _Voice {
  _Voice(String engine, String voice) : _library = DynamicLibrary.open('$engine/libvoz.so') {
    final about = jsonDecode(File('$voice/voz.json').readAsStringSync()) as Map;
    rate = about['taxa'] as int;
    _known = {for (final MapEntry(:key, :value) in (about['sons'] as Map).entries) key as String: (value as List).cast<int>()};
    _accents = AccentList.fromJson(jsonDecode(File('$engine/acentos.json').readAsStringSync()) as List);
    _handle = using((arena) {
      final ready = _library.lookupFunction<Int32 Function(Pointer<Utf8>, Pointer<Utf8>), int Function(Pointer<Utf8>, Pointer<Utf8>)>('voz_prepara')(
        engine.toNativeUtf8(allocator: arena), '${about['lingua']}'.toNativeUtf8(allocator: arena));
      if (ready != 0) throw StateError('eSpeak NG $ready');
      final problem = arena<Uint8>(_textSize).cast<Utf8>();
      final base = DynamicLibrary.open('$engine/libonnxruntime.so').lookup<Void>('OrtGetApiBase');
      final handle = _library.lookupFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>, Int32, Pointer<Utf8>, Int32),
        Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>, int, Pointer<Utf8>, int)>('voz_abre')(
        base, '$voice/voz.onnx'.toNativeUtf8(allocator: arena), Platform.numberOfProcessors >= 6 ? 4 : 2, problem, _textSize);
      if (handle == nullptr) throw StateError(problem.toDartString());
      return handle;
    });
  }

  static const _textSize = 16384;
  final DynamicLibrary _library;
  late final int rate;
  late final Map<String, List<int>> _known;
  late final AccentList _accents;
  late final Pointer<Void> _handle;

  late final _sounds = _library.lookupFunction<Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Int32), int Function(Pointer<Utf8>, Pointer<Utf8>, int)>('voz_sons');
  late final _speak = _library.lookupFunction<_SpeakC, _SpeakDart>('voz_fala');
  late final _free = _library.lookupFunction<Void Function(Pointer<Float>), void Function(Pointer<Float>)>('voz_solta');

  String _read(String clause) => using((arena) {
    final out = arena<Uint8>(_textSize).cast<Utf8>();
    if (_sounds(clause.toNativeUtf8(allocator: arena), out, _textSize) < 0) throw StateError('frase comprida demais');
    return out.toDartString();
  });

  Float32List speak(String sentence, SpeechTuning tuning, bool bare) {
    final sounds = speechSounds(_accents.fix(sentence, bare: bare), _read);
    if (sounds.isEmpty) return Float32List(0);
    final ids = soundIds(sounds, _known);
    final raw = using((arena) {
      final input = arena<Int64>(ids.length), output = arena<Pointer<Float>>(), problem = arena<Uint8>(_textSize).cast<Utf8>();
      input.asTypedList(ids.length).setAll(0, ids);
      // Uma voz mais fina toca mais depressa, então antes a fala é feita mais devagar.
      final n = _speak(_handle, input, ids.length, tuning.loose, tuning.stretch * tuning.pitch, .333, output, problem, _textSize);
      if (n < 0) throw StateError(problem.toDartString());
      final copy = Float32List.fromList(output.value.asTypedList(n));
      _free(output.value);
      return copy;
    });
    return resize(liven(raw, rate, life: tuning.life, tone: tuning.tone, down: tuning.down,
      question: RegExp(r'\?\s*$').hasMatch(sentence)), tuning.pitch);
  }

  void close() => _library.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('voz_fecha')(_handle);
}
