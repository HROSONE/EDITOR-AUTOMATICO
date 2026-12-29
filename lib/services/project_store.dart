import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

class VideoProject {
  const VideoProject({required this.id, required this.title, required this.path, required this.addedAt,
    this.isAudio = false, this.isStudio = false});
  final String id;
  final String title;
  final String path;
  final DateTime addedAt;

  /// Uma narração. Os projetos das versões antigas são todos de vídeo.
  final bool isAudio;

  /// Feito no editor com linha do tempo. O caminho é o do arquivo do projeto.
  final bool isStudio;

  VideoProject renamed(String title) => VideoProject(id: id, title: title, path: path, addedAt: addedAt,
    isAudio: isAudio, isStudio: isStudio);

  Map<String, Object?> toJson() => {
    'id': id, 'title': title, 'path': path, 'addedAt': addedAt.toIso8601String(),
    if (isAudio) 'kind': 'audio' else if (isStudio) 'kind': 'studio',
  };

  factory VideoProject.fromJson(Map<String, dynamic> json) => VideoProject(
    id: json['id'] as String,
    title: json['title'] as String,
    path: json['path'] as String,
    addedAt: DateTime.parse(json['addedAt'] as String),
    isAudio: json['kind'] == 'audio',
    isStudio: json['kind'] == 'studio',
  );
}

class ProjectStore {
  static const _key = 'saved_video_projects_v1';

  Future<List<VideoProject>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return [];
    try {
      final items = jsonDecode(raw) as List<dynamic>;
      return items.map((item) => VideoProject.fromJson(Map<String, dynamic>.from(item as Map)))
        .where((project) => File(project.path).existsSync()).toList()
        ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
    } on Object {
      return [];
    }
  }

  Future<void> save(List<VideoProject> projects) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(projects.map((p) => p.toJson()).toList()));
  }
}
