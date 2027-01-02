import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../services/device_bridge.dart';
import 'voice_catalog.dart';

/// As vozes neste celular. Cada uma vem da internet uma vez só; a parte que é
/// igual para todas vem junto com a primeira.
class VoiceShelf extends ChangeNotifier {
  VoiceShelf({this.directory, this.address = _address, VoiceFile? engine}) : engine = engine ?? voiceEngine;

  static const _address = String.fromEnvironment('VOICES_URL',
    defaultValue: 'https://github.com/HROSONE/EDITOR-AUTOMATICO/releases/download/vozes');

  final Directory? directory;
  final String address;

  /// Nulo num processador para o qual a voz não foi montada.
  final VoiceFile? engine;

  HttpClient? _http;
  bool _gone = false;
  final _here = <String>{};

  /// A voz que está baixando, e quanto já veio, de 0 a 1.
  NarratorVoice? loading;
  double progress = 0;
  String? problem;

  Future<Directory> _root() async => directory ?? Directory('${(await getApplicationSupportDirectory()).path}/vozes');

  void _tell() {
    if (!_gone) notifyListeners();
  }

  bool has(NarratorVoice voice) => _here.contains(voice.file.folder) && _here.contains(engine?.folder);

  /// Quanto falta baixar para esta voz falar.
  int missing(NarratorVoice voice) => _needs(voice).fold(0, (sum, file) => sum + file.size);
  List<VoiceFile> _needs(NarratorVoice voice) => [for (final file in [if (engine case final engine?) engine, voice.file]) if (!_here.contains(file.folder)) file];

  Future<({String engine, String voice})> folders(NarratorVoice voice) async {
    final root = (await _root()).path;
    return (engine: '$root/${engine!.folder}', voice: '$root/${voice.file.folder}');
  }

  /// Os textos completos das licenças, que vêm junto com a voz.
  Future<String?> licenses() async {
    final file = File('${(await _root()).path}/${engine?.folder}/LICENCAS.txt');
    return await file.exists() ? file.readAsString() : null;
  }

  /// Vê o que já está no celular.
  Future<void> look() async {
    final root = await _root();
    _here.clear();
    if (await root.exists()) {
      await for (final entry in root.list()) {
        // Uma pasta só ganha o nome certo depois de aberta por inteiro.
        if (entry is Directory) _here.add(entry.path.split('/').last);
      }
    }
    _tell();
  }

  /// Baixa o que falta. Verdadeiro quando a voz ficou pronta.
  Future<bool> fetch(NarratorVoice voice) async {
    if (loading != null) return false;
    loading = voice;
    progress = 0;
    problem = null;
    _tell();
    final http = _http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      await look();
      if (engine == null) throw const FormatException('A voz ainda não funciona neste tipo de celular.');
      final root = await (await _root()).create(recursive: true);
      final needs = _needs(voice), total = missing(voice);
      final free = await DeviceBridge.freeStorageBytes();
      // Fechado e aberto ao mesmo tempo, e uma folga.
      if (free != null && free < total * 3) throw FileSystemException('sem espaço', root.path);
      var done = 0;
      for (final file in needs) {
        await _install(http, root, file, done, total);
        done += file.size;
        _here.add(file.folder);
      }
      return true;
    } on FormatException catch (error) {
      problem = error.message;
    } on FileSystemException {
      problem = 'Não consegui guardar a voz. Veja se há espaço no celular.';
    } on Object {
      if (_http != null) problem = 'Não deu para baixar a voz. Confira a internet e tente de novo.';
    } finally {
      http.close(force: true);
      _http = null;
      loading = null;
      _tell();
    }
    return false;
  }

  /// Para o download. O que faltava começa de novo na próxima vez.
  void cancel() {
    final http = _http;
    _http = null;
    http?.close(force: true);
  }

  Future<void> _install(HttpClient http, Directory root, VoiceFile file, int before, int total) async {
    final packed = File('${root.path}/${file.name}.baixando'), opened = Directory('${root.path}/${file.folder}.abrindo');
    try {
      final request = await http.getUrl(Uri.parse('$address/${file.asset}'));
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) throw HttpException('HTTP ${response.statusCode}');
      final out = packed.openWrite();
      var received = 0, shown = -1;
      try {
        await out.addStream(response.timeout(const Duration(seconds: 30)).map((chunk) {
          received += chunk.length;
          final percent = (before + received) * 100 ~/ total;
          if (percent != shown) {
            shown = percent;
            progress = ((before + received) / total).clamp(0.0, 1.0);
            _tell();
          }
          return chunk;
        }));
      } finally {
        await out.close();
      }
      if (received != file.size || '${await sha256.bind(packed.openRead()).first}' != file.sha256) {
        throw const FormatException('A voz chegou com defeito. Tente de novo.');
      }
      if (await opened.exists()) await opened.delete(recursive: true);
      await _openAside(packed.path, opened.path);
      // Uma versão antiga do mesmo arquivo não serve mais.
      final family = '${file.name.split('.').first}-';
      await for (final entry in root.list()) {
        final name = entry.path.split('/').last;
        if (entry is Directory && name != '${file.folder}.abrindo' && name.startsWith(family) &&
            RegExp(r'^[0-9a-f]{8}$').hasMatch(name.substring(family.length))) {
          await entry.delete(recursive: true);
          _here.remove(name);
        }
      }
      await opened.rename('${root.path}/${file.folder}');
    } finally {
      if (await packed.exists()) await packed.delete();
      if (await opened.exists()) await opened.delete(recursive: true);
    }
  }

  @override
  void dispose() {
    _gone = true;
    cancel();
    super.dispose();
  }
}

/// Fora da classe, para o outro isolado receber só os dois caminhos.
Future<void> _openAside(String from, String to) => Isolate.run(() => openVoicePack(from, to));

/// Abre um pacote do `tool/voz/pacote.py`: tudo num gzip só, com a lista de
/// nomes e tamanhos no começo.
Future<void> openVoicePack(String from, String to) async {
  final reader = _Reader(StreamIterator(File(from).openRead().transform(gzip.decoder)));
  final size = ByteData.sublistView(await reader.bytes(4)).getUint32(0, Endian.little);
  final list = jsonDecode(utf8.decode(await reader.bytes(size))) as List;
  for (final [name as String, length as int] in list.cast<List>()) {
    if (name.startsWith('/') || name.split('/').contains('..')) throw const FormatException('Pacote de voz errado.');
    final file = File('$to/$name');
    await file.parent.create(recursive: true);
    final out = await file.open(mode: FileMode.write);
    try {
      await reader.copy(length, out);
      await out.flush();
    } finally {
      await out.close();
    }
  }
}

class _Reader {
  _Reader(this._source);
  final StreamIterator<List<int>> _source;
  Uint8List _rest = Uint8List(0);

  Future<Uint8List> _some(int limit) async {
    while (_rest.isEmpty) {
      if (!await _source.moveNext()) throw const FormatException('Pacote de voz incompleto.');
      _rest = Uint8List.fromList(_source.current);
    }
    final n = limit < _rest.length ? limit : _rest.length, part = Uint8List.sublistView(_rest, 0, n);
    _rest = Uint8List.sublistView(_rest, n);
    return part;
  }

  Future<Uint8List> bytes(int length) async {
    final all = BytesBuilder();
    while (all.length < length) { all.add(await _some(length - all.length)); }
    return all.takeBytes();
  }

  Future<void> copy(int length, RandomAccessFile out) async {
    for (var left = length; left > 0;) {
      final part = await _some(left);
      await out.writeFrom(part);
      left -= part.length;
    }
  }
}
