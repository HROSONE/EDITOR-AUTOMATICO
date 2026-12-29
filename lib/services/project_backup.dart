import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'project_store.dart';

/// Um erro que a pessoa consegue entender.
class BackupProblem implements Exception {
  const BackupProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

/// O que voltou de um arquivo guardado.
typedef Restored = ({List<VideoProject> projects, int already});

/// Guarda os projetos num arquivo só, fora do app, e traz de volta. O arquivo é
/// um .tar comum: abre em qualquer computador, e não passa inteiro pela memória.
class ProjectBackup {
  ProjectBackup({required this.documents, required this.support});

  final Directory documents;
  final Directory support;
  bool _cancelled = false;

  static const _index = 'projetos.json', _end = 'fim';
  static const _docs = 'documentos/', _work = 'trabalho/';

  /// O app refaz sozinho.
  static const _remade = {'miniaturas', 'ondas', 'ritmo'};

  String get _workRoot => '${support.path}/automatic_editor/';

  void cancel() => _cancelled = true;

  void _check() {
    if (_cancelled) throw const BackupProblem('Cancelado.');
  }

  static String _safeId(String id) => id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');

  /// O endereço dentro do arquivo guardado, ou nulo se o projeto está em outro lugar.
  String? _inside(String path) => path.startsWith(_workRoot) ? '$_work${path.substring(_workRoot.length)}'
      : path.startsWith('${documents.path}/') ? '$_docs${path.substring(documents.path.length + 1)}' : null;

  /// O contrário de [_inside]. Um arquivo estranho não pode escrever fora das pastas do app.
  String _outside(String name) {
    final bad = name.split('/').any((part) => part.isEmpty || part == '.' || part == '..') || name.contains('\x00');
    if (!bad && name.startsWith(_work)) return '$_workRoot${name.substring(_work.length)}';
    if (!bad && name.startsWith(_docs)) return '${documents.path}/${name.substring(_docs.length)}';
    throw const BackupProblem(_notOurs);
  }

  static const _notOurs = 'Esse arquivo não é de projetos guardados pelo app.';
  static const _broken = 'Esse arquivo está incompleto. Tente com outra cópia dele.';

  Future<Map<String, File>> _filesOf(VideoProject project) async {
    final files = <String, File>{};
    if (_inside(project.path) case final name?) files[name] = File(project.path);
    final work = Directory('$_workRoot${_safeId(project.id)}');
    if (await work.exists()) {
      await for (final item in work.list(recursive: true, followLinks: false)) {
        if (item is! File || item.path.endsWith('.tmp')) continue;
        final inWork = item.path.substring(work.path.length + 1);
        if (_remade.contains(inWork.split('/').first)) continue;
        files[_inside(item.path)!] = item;
      }
    }
    return files;
  }

  /// Quanto o arquivo vai ocupar.
  Future<int> sizeOf(List<VideoProject> projects) async {
    var total = 4096;
    for (final project in projects) {
      for (final file in (await _filesOf(project)).values) {
        total += 1024 + await file.length();
      }
    }
    return total;
  }

  /// Escreve tudo em [target]. Se algo der errado, não deixa um arquivo pela metade.
  Future<void> save(List<VideoProject> projects, File target, {void Function(double done)? onProgress}) async {
    _cancelled = false;
    final total = await sizeOf(projects);
    final files = <String, File>{};
    final list = <Map<String, Object?>>[];
    for (final project in projects) {
      final name = _inside(project.path);
      if (name == null) continue;
      files.addAll(await _filesOf(project));
      list.add({...project.toJson(), 'path': name});
    }
    if (list.isEmpty) throw const BackupProblem('Ainda não há projetos para guardar.');
    final out = await target.open(mode: FileMode.writeOnly);
    try {
      var written = 0;
      Future<void> put(String name, int size, Stream<List<int>> bytes) async {
        await out.writeFrom(_header(name, size));
        var got = 0;
        await for (final some in bytes) {
          _check();
          got += some.length;
          if (got > size) break;
          await out.writeFrom(some);
          written += some.length;
          onProgress?.call(min(1, written / total));
        }
        if (got != size) throw const BackupProblem('Um projeto mudou enquanto era guardado. Tente de novo.');
        await out.writeFrom(Uint8List(_padding(size)));
      }

      final index = utf8.encode(jsonEncode({
        'formato': 1, 'documentos': documents.path, 'trabalho': _workRoot, 'projetos': list,
      }));
      await put(_index, index.length, Stream.value(index));
      for (final MapEntry(key: name, value: file) in files.entries) {
        await put(name, await file.length(), file.openRead());
      }
      await put(_end, 0, const Stream.empty());
      await out.writeFrom(Uint8List(1024));
      await out.flush();
      await out.close();
    } on Object catch (error) {
      try {
        await out.close();
      } on Object {
        // Já fechado.
      }
      if (await target.exists()) await target.delete();
      if (error is FileSystemException && error.osError?.errorCode == 28) {
        throw const BackupProblem('Não há espaço no celular para guardar os projetos.');
      }
      rethrow;
    }
  }

  /// Traz os projetos que ainda não estão no app. Os que já estão ficam como estão.
  Future<Restored> restore(File source, List<VideoProject> current, {void Function(double done)? onProgress}) async {
    _cancelled = false;
    final input = await source.open();
    final made = <String>[];
    try {
      final entries = await _read(input);
      final first = entries.firstOrNull;
      if (first == null || first.name != _index || first.size > 50 << 20) throw const BackupProblem(_notOurs);
      final Map<String, dynamic> index;
      final List<VideoProject> saved;
      try {
        await input.setPosition(first.at);
        index = jsonDecode(utf8.decode(await input.read(first.size))) as Map<String, dynamic>;
        saved = [for (final item in index['projetos'] as List) VideoProject.fromJson(Map<String, dynamic>.from(item as Map))];
      } on Object {
        throw const BackupProblem(_notOurs);
      }
      if (index['formato'] != 1) throw const BackupProblem('Esse arquivo é de uma versão mais nova do app. Atualize o app primeiro.');
      if (entries.last.name != _end) throw const BackupProblem(_broken);

      final here = {for (final project in current) project.id};
      final coming = [for (final project in saved) if (here.add(project.id)) project];
      final wanted = <({String name, int at, int size})>[];
      for (final project in coming) {
        final folder = '$_work${_safeId(project.id)}/';
        final mine = [for (final entry in entries) if (entry.name == project.path || entry.name.startsWith(folder)) entry];
        if (!mine.any((entry) => entry.name == project.path)) throw const BackupProblem(_broken);
        wanted.addAll(mine);
      }
      final total = wanted.fold(1, (sum, entry) => sum + entry.size);
      var done = 0;
      for (final entry in wanted) {
        final file = File(_outside(entry.name));
        // Um arquivo que já existe é de outro projeto: não troca.
        if (await file.exists()) throw const BackupProblem('Já existe no app um projeto com esses arquivos.');
        made.add(file.path);
        await file.parent.create(recursive: true);
        final out = await file.open(mode: FileMode.writeOnly);
        try {
          await input.setPosition(entry.at);
          for (var left = entry.size; left > 0;) {
            _check();
            final some = await input.read(min(left, 1 << 20));
            if (some.isEmpty) throw const BackupProblem(_broken);
            await out.writeFrom(some);
            left -= some.length;
            done += some.length;
            onProgress?.call(done / total);
          }
        } finally {
          await out.close();
        }
        if (file.path.endsWith('.json')) await _move(file, index);
      }
      return (projects: [
        for (final project in coming) VideoProject(id: project.id, title: project.title, path: _outside(project.path),
          addedAt: project.addedAt, isAudio: project.isAudio, isStudio: project.isStudio),
      ], already: saved.length - coming.length);
    } on Object catch (error) {
      for (final path in made) {
        final file = File(path);
        if (await file.exists()) await file.delete();
      }
      if (error is FileSystemException && error.osError?.errorCode == 28) {
        throw const BackupProblem('Não há espaço no celular para trazer os projetos.');
      }
      rethrow;
    } finally {
      await input.close();
    }
  }

  /// Os projetos antigos anotam endereços inteiros, que podem mudar de um celular para outro.
  Future<void> _move(File file, Map<String, dynamic> index) async {
    final before = {index['trabalho']: _workRoot, '${index['documentos']}/': '${documents.path}/'};
    var text = await file.readAsString();
    for (final MapEntry(key: old, value: now) in before.entries) {
      if (old is String && old.length > 1 && old != now) text = text.replaceAll('"$old', '"$now');
    }
    await file.writeAsString(text, flush: true);
  }

  static int _padding(int size) => (512 - size % 512) % 512;

  static Uint8List _header(String name, int size) {
    final block = Uint8List(512);
    void text(int at, String value) => block.setAll(at, ascii.encode(value));
    var bytes = utf8.encode(name);
    if (bytes.length > 100) {
      // O formato divide os nomes compridos em dois pedaços, numa barra.
      final cut = [for (final (i, byte) in bytes.indexed) if (byte == 0x2f && i <= 155 && bytes.length - i - 1 <= 100) i].firstOrNull;
      if (cut == null) throw const BackupProblem('Um projeto tem um arquivo com nome comprido demais.');
      block.setAll(345, bytes.sublist(0, cut));
      bytes = bytes.sublist(cut + 1);
    }
    block.setAll(0, bytes);
    text(100, '0000644');
    text(108, '0000000');
    text(116, '0000000');
    if (size < 1 << 33) {
      text(124, size.toRadixString(8).padLeft(11, '0'));
    } else {
      block[124] = 0x80;
      ByteData.sublistView(block).setUint64(128, size);
    }
    text(136, (DateTime.now().millisecondsSinceEpoch ~/ 1000).toRadixString(8).padLeft(11, '0'));
    text(148, '        ');
    text(156, '0');
    text(257, 'ustar');
    text(263, '00');
    text(148, '${_sum(block).toRadixString(8).padLeft(6, '0')}\x00 ');
    return block;
  }

  static int _sum(Uint8List block) {
    var sum = 0;
    for (final (i, byte) in block.indexed) {
      sum += i >= 148 && i < 156 ? 32 : byte;
    }
    return sum;
  }

  /// A lista do que há no arquivo, sem ler o conteúdo.
  static Future<List<({String name, int at, int size})>> _read(RandomAccessFile input) async {
    final length = await input.length();
    final entries = <({String name, int at, int size})>[];
    for (var at = 0; at + 512 <= length;) {
      await input.setPosition(at);
      final block = await input.read(512);
      if (block.length < 512 || block.every((byte) => byte == 0)) break;
      String text(int from, int size) {
        final bytes = block.sublist(from, from + size);
        final end = bytes.indexOf(0);
        return utf8.decode(end < 0 ? bytes : bytes.sublist(0, end), allowMalformed: true);
      }
      final sum = int.tryParse(text(148, 7).trim(), radix: 8);
      final size = block[124] == 0x80 ? ByteData.sublistView(block).getUint64(128) : int.tryParse(text(124, 12).trim(), radix: 8);
      if (sum != _sum(block) || size == null || size < 0) {
        throw BackupProblem(entries.isEmpty ? _notOurs : _broken);
      }
      if (size > length - at - 512) throw const BackupProblem(_broken);
      final prefix = text(345, 155);
      entries.add((name: prefix.isEmpty ? text(0, 100) : '$prefix/${text(0, 100)}', at: at + 512, size: size));
      at += 512 + size + _padding(size);
    }
    return entries;
  }
}
