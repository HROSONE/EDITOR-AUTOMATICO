import 'dart:convert';
import 'dart:io';

import 'package:editor_automatico/services/project_backup.dart';
import 'package:editor_automatico/services/project_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  setUp(() async => root = await Directory.systemTemp.createTemp('guardar'));
  tearDown(() => root.delete(recursive: true));

  ProjectBackup phone(String name) => ProjectBackup(
    documents: Directory('${root.path}/$name/docs')..createSync(recursive: true),
    support: Directory('${root.path}/$name/files')..createSync(recursive: true));

  void put(String path, String text) => File(path)..createSync(recursive: true)..writeAsStringSync(text);

  /// Um projeto de cada tipo.
  List<VideoProject> fill(ProjectBackup phone) {
    final work = '${phone.support.path}/automatic_editor', docs = phone.documents.path;
    put('$work/1/studio.json', '{"a":1}');
    put('$work/1/midia/v.mp4', 'v' * 70000);
    put('$work/1/miniaturas/v/0001.jpg', 'mini');
    put('$work/1/studio.json.tmp', 'lixo');
    put('$docs/audios/2.m4a', 'som');
    put('$work/2/narracao.json', jsonEncode({'finishedPath': '$work/2/pronta.m4a'}));
    put('$work/2/pronta.m4a', 'pronta');
    put('$docs/videos/3.mp4', '');
    final at = DateTime(2026, 12, 29);
    return [
      VideoProject(id: '1', title: 'Vídeo de 29/12', path: '$work/1/studio.json', addedAt: at, isStudio: true),
      VideoProject(id: '2', title: 'narração.m4a', path: '$docs/audios/2.m4a', addedAt: at, isAudio: true),
      VideoProject(id: '3', title: 'Antigo', path: '$docs/videos/3.mp4', addedAt: at),
    ];
  }

  test('guarda e traz de volta em outro lugar, com os endereços certos', () async {
    final old = phone('velho'), fresh = phone('novo');
    final projects = fill(old);
    final file = File('${root.path}/p.tar');
    final steps = <double>[];
    await old.save(projects, file, onProgress: steps.add);
    expect(steps.last, inInclusiveRange(.8, 1));
    expect(await file.length(), lessThanOrEqualTo(await old.sizeOf(projects) + 2048));
    // Um programa comum abre.
    final listed = await Process.run('tar', ['-tf', file.path]);
    expect(listed.exitCode, 0, reason: '${listed.stderr}');
    expect('${listed.stdout}'.trim().split('\n'), containsAll(['trabalho/1/midia/v.mp4', 'documentos/audios/2.m4a']));
    expect('${listed.stdout}', isNot(anyOf(contains('miniaturas'), contains('.tmp'))));

    final back = await fresh.restore(file, const []);
    expect(back.already, 0);
    expect(back.projects.map((p) => p.title), projects.map((p) => p.title));
    expect(back.projects.map((p) => [p.isAudio, p.isStudio]), projects.map((p) => [p.isAudio, p.isStudio]));
    for (final project in back.projects) {
      expect(project.path, startsWith('${root.path}/novo/'));
      expect(File(project.path).existsSync(), isTrue);
    }
    final work = '${fresh.support.path}/automatic_editor';
    expect(File('$work/1/midia/v.mp4').readAsStringSync(), 'v' * 70000);
    expect(jsonDecode(File('$work/2/narracao.json').readAsStringSync()), {'finishedPath': '$work/2/pronta.m4a'});
  });

  test('não mexe no que já está no app', () async {
    final here = phone('velho');
    final projects = fill(here);
    final file = File('${root.path}/p.tar');
    await here.save(projects, file);
    File(projects.first.path).writeAsStringSync('{"a":2}');
    File(projects.last.path).deleteSync();
    final back = await here.restore(file, projects.sublist(0, 2));
    expect(back.already, 2);
    expect(back.projects.single.id, '3');
    expect(File(projects.first.path).readAsStringSync(), '{"a":2}');
  });

  test('recusa arquivo cortado ou de outra coisa, sem deixar resto', () async {
    final old = phone('velho'), fresh = phone('novo');
    final file = File('${root.path}/p.tar');
    await old.save(fill(old), file);
    final whole = file.readAsBytesSync();
    Future<void> refuses(List<int> bytes, String text) async {
      final other = File('${root.path}/x')..writeAsBytesSync(bytes);
      await expectLater(fresh.restore(other, const []), throwsA(isA<BackupProblem>().having((p) => p.message, 'message', contains(text))));
      expect(fresh.support.listSync(recursive: true).whereType<File>(), isEmpty);
      expect(fresh.documents.listSync(recursive: true).whereType<File>(), isEmpty);
    }
    await refuses(whole.sublist(0, whole.length - 4000), 'incompleto');
    await refuses(whole.sublist(0, 60000), 'incompleto');
    await refuses(List.filled(5000, 65), 'não é de projetos');
    await refuses(const [], 'não é de projetos');
  });

  test('não escreve fora das pastas do app', () async {
    final fresh = phone('novo');
    Directory('${root.path}/mal/trabalho/1').createSync(recursive: true);
    put('${root.path}/mal/trabalho/1/a', 'a');
    put('${root.path}/mal/projetos.json', jsonEncode({'formato': 1, 'documentos': '/x', 'trabalho': '/y/', 'projetos': [
      {'id': '1', 'title': 'a', 'path': 'trabalho/1/../../../fora', 'addedAt': '2026-12-29'},
    ]}));
    put('${root.path}/mal/fim', '');
    final made = await Process.run('tar', ['--format=ustar', '-cf', '${root.path}/mal.tar', '--transform', r's,trabalho/1/a,trabalho/1/../../../fora,',
      '-P', 'projetos.json', 'trabalho/1/a', 'fim'], workingDirectory: '${root.path}/mal');
    expect(made.exitCode, 0, reason: '${made.stderr}');
    await expectLater(fresh.restore(File('${root.path}/mal.tar'), const []), throwsA(isA<BackupProblem>()));
    expect(File('${root.path}/novo/fora').existsSync(), isFalse);
    expect(File('${root.path}/fora').existsSync(), isFalse);
  });

  test('cancelar não deixa um arquivo pela metade', () async {
    final old = phone('velho');
    final file = File('${root.path}/p.tar');
    await expectLater(old.save(fill(old), file, onProgress: (_) => old.cancel()), throwsA(isA<BackupProblem>()));
    expect(file.existsSync(), isFalse);
  });
}
