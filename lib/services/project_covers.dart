import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../studio/media_tools.dart';
import '../studio/studio_files.dart';
import '../studio/studio_project.dart';
import 'project_store.dart';

/// O que a tela inicial mostra de um projeto: uma imagem e quanto dura.
class ProjectFace {
  const ProjectFace({this.cover, this.duration});
  final File? cover;
  final Duration? duration;
}

/// Acha a capa e a duração de cada projeto, uma por vez, e guarda a capa pronta.
class ProjectCovers {
  ProjectCovers(this.tools);
  final MediaTools tools;

  Future<ProjectFace> of(VideoProject project) async {
    final support = await getApplicationSupportDirectory();
    final work = Directory('${support.path}/automatic_editor/${project.id}');
    if (!project.isStudio) {
      final duration = await _planned(File('${work.path}/${project.isAudio ? 'narracao' : 'project_state'}.json'));
      return ProjectFace(duration: duration,
        cover: project.isAudio ? null : await _cover(project.path, File('${work.path}/capa.jpg'), '0.5', null));
    }
    final files = StudioFiles(work, tools);
    final StudioProject? plan;
    try {
      plan = await files.load();
    } on Object {
      return const ProjectFace();
    }
    if (plan == null || plan.clips.isEmpty) return ProjectFace(duration: plan?.duration);
    final first = plan.clips.first;
    final media = plan.mediaOf(first);
    final photo = media.kind == MediaKind.photo;
    // A capa acompanha o primeiro vídeo: troca quando ele troca ou é cortado.
    final start = first.keep.first.start + const Duration(milliseconds: 100);
    return ProjectFace(duration: plan.duration, cover: await _cover(files.pathOf(media), File('${work.path}/capa.jpg'),
      photo ? null : '${start.inMilliseconds / 1000}', '${media.id} ${start.inMilliseconds}'));
  }

  Future<Duration?> _planned(File file) async {
    try {
      final timeline = (jsonDecode(await file.readAsString()) as Map)['timeline'] as Map;
      return Duration(milliseconds: [
        for (final range in timeline['keepRanges'] as List) ((range as Map)['endMs'] as int) - (range['startMs'] as int),
      ].fold(0, (a, b) => a + b));
    } on Object {
      return null;
    }
  }

  Future<File?> _cover(String source, File cover, String? at, String? mark) async {
    final note = File('${cover.path}.txt');
    try {
      final same = await note.exists() && await note.readAsString() == (mark ?? '');
      if (same) return await cover.exists() ? cover : null;
      await cover.parent.create(recursive: true);
      // Um nome novo a cada troca não serve aqui, então a imagem velha sai antes.
      if (await cover.exists()) await cover.delete();
      try {
        await tools.ffmpeg([if (at != null) ...['-ss', at], '-i', source, '-frames:v', '1',
          '-vf', 'scale=360:-2', '-q:v', '4', cover.path]);
      } finally {
        await note.writeAsString(mark ?? '');
      }
      return await cover.exists() ? cover : null;
    } on Object {
      return null;
    }
  }
}
