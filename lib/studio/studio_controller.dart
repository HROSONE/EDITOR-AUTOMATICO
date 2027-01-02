import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/caption_fonts.dart';
import '../services/caption_look.dart';
import '../services/caption_words.dart';
import '../services/device_bridge.dart';
import '../services/edit_timeline.dart';
import '../services/gallery.dart';
import '../services/gemini.dart' show Gemini, GeminiProblem;
import '../services/narration_service.dart';
import '../services/retakes.dart';
import '../services/speech_engine.dart';
import '../services/transcription_models.dart';
import 'assembly.dart';
import 'auto_motion.dart';
import 'effect_list.dart';
import 'effect_pack.dart';
import 'follow.dart';
import 'follow_search.dart';
import 'keep_ranges.dart';
import 'media_tools.dart';
import 'motion.dart';
import 'studio_ears.dart';
import 'studio_eyes.dart';
import 'studio_files.dart';
import 'studio_player.dart';
import 'studio_project.dart';
import 'studio_render.dart';
import 'style_plan.dart';

/// 1:07
String clockText(Duration at) => '${at.inMinutes}:${(at.inSeconds % 60).toString().padLeft(2, '0')}';

/// Um trabalho demorado, com o andamento.
typedef StudioJob = ({String title, String stage, double? progress});

/// As edições do projeto aberto: guarda, desfaz e refaz.
class StudioController extends ChangeNotifier {
  StudioController(this.files, TickerProvider ticker, {StudioEars? ears, StudioEyes? eyes, StudioStylist? stylist,
    Future<SavedVideo?> Function(File file, String name)? saveToDevice})
    : player = StudioPlayer(files, ticker), ears = ears ?? PhoneEars(files), eyes = eyes ?? GeminiEyes(),
      stylist = stylist ?? GeminiStylist(), saveToDevice = saveToDevice ?? _defaultSave;

  static Future<SavedVideo?> _defaultSave(File file, String name) => const PhoneGallery().saveVideo(file, name: name);

  final StudioFiles files;
  final StudioPlayer player;
  final StudioEars ears;
  final StudioEyes eyes;
  final StudioStylist stylist;
  final Future<SavedVideo?> Function(File file, String name) saveToDevice;

  static const _photoTime = Duration(seconds: 3);
  static const longestPhoto = Duration(minutes: 5);
  static const _mostUndos = 60;

  StudioProject _project = const StudioProject();
  StudioProject get project => _project;
  final _undo = <StudioProject>[];
  final _redo = <StudioProject>[];
  StudioProject? _grabbed;
  String? _selected;
  final _front = _Work(), _back = _Work();
  bool _gone = false;
  Timer? _saveTimer;
  Future<void> _saving = Future.value();
  int _ids = 0;
  final _waves = <String, Uint8List>{};
  final _thumbs = <String, List<ui.Image>>{};
  final _asked = <String>{};
  final _listening = <String, Future<Narration>>{};

  CutPace pace = CutPace.normal;
  TranscriptionModel model = TranscriptionModel.grande;

  /// O que ocupa o editor até terminar, como montar o vídeo.
  StudioJob? get job => _front.job;

  /// O que escuta a fala enquanto a pessoa continua editando.
  StudioJob? get search => _back.job;
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  StudioItem? get selected => _project.find(_selected);
  Duration get position => player.position.value;

  String _newId() => '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${_ids++}';

  void _tell() {
    if (!_gone) notifyListeners();
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    pace = CutPace.fromName(prefs.getString('cut_pace'));
    final savedModel = prefs.getString('transcription_model');
    model = TranscriptionModel.fromName(savedModel) ?? await SpeechEngine.recommendedModel();
    final saved = await files.load();
    if (saved != null) {
      _project = saved;
      await _forgetUnused();
    } else {
      _project = StudioProject(look: CaptionLook(
        font: CaptionFont.fromName(prefs.getString('caption_font')),
        style: CaptionStyle.fromName(prefs.getString('caption_style')),
        place: CaptionPlace.fromText(prefs.getString('caption_place'))));
    }
    if (_gone) return;
    player.show(_project);
    _tell();
  }

  /// O que foi apagado do vídeo só sai do celular na próxima vez que o projeto
  /// abre, quando não dá mais para desfazer.
  Future<void> _forgetUnused() async {
    final used = _project.usedMedia;
    final unused = [for (final item in _project.media.values) if (!used.contains(item.id)) item];
    if (unused.isEmpty) return;
    _project = _project.copyWith(
      media: {for (final item in _project.media.values) if (used.contains(item.id)) item.id: item},
      heard: {for (final entry in _project.heard.entries) if (used.contains(entry.key)) entry.key: entry.value});
    await files.save(_project);
    for (final item in unused) {
      for (final entity in <FileSystemEntity>[File(files.pathOf(item)), File(files.wavOf(item)),
        files.thumbsOf(item), files.speechFolder(item), File('${files.folder.path}/ondas/${item.id}')]) {
        try {
          await entity.delete(recursive: true);
        } on FileSystemException {
          // Já não estava lá.
        }
      }
    }
  }

  void _save() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), () => unawaited(_saveNow()));
  }

  /// Uma gravação espera a outra, para a mais nova ser sempre a que fica.
  Future<void> _saveNow() {
    _saveTimer?.cancel();
    _saveTimer = null;
    return _saving = _saving.then((_) async {
      try {
        await files.save(_project);
      } on FileSystemException {
        // Sem espaço agora; a próxima edição tenta de novo.
      }
    });
  }

  /// Guarda já o que mudou, antes de sair da tela ou do app.
  Future<void> flush() => _saveTimer == null ? _saving : _saveNow();

  void _put(StudioProject next) {
    _project = next;
    if (_project.find(_selected) == null) _selected = null;
    player.show(next);
    _save();
    _tell();
  }

  /// Faz uma edição que dá para desfazer.
  void edit(StudioProject next) {
    if (identical(next, _project)) return;
    _undo.add(_grabbed ?? _project);
    if (_undo.length > _mostUndos) _undo.removeAt(0);
    _redo.clear();
    _grabbed = null;
    _put(next);
  }

  /// O projeto de antes de o dedo começar a arrastar.
  StudioProject grab() {
    if (player.playing) unawaited(player.pause());
    return _grabbed ??= _project;
  }

  /// Mostra uma edição enquanto o dedo ainda arrasta.
  void drag(StudioProject next) {
    _grabbed ??= _project;
    _put(next);
  }

  void drop() {
    final before = _grabbed;
    _grabbed = null;
    if (before == null || identical(before, _project)) return;
    final now = _project;
    _project = before;
    edit(now);
  }

  void undo() => _travel(_undo, _redo);
  void redo() => _travel(_redo, _undo);

  void _travel(List<StudioProject> from, List<StudioProject> to) {
    if (from.isEmpty || job != null) return;
    unawaited(player.pause());
    final next = from.removeLast();
    to.add(_project);
    // O que já foi ouvido demora a ouvir de novo, então desfazer não joga fora.
    _put(next.copyWith(
      media: {..._project.media, ...next.media},
      heard: {
        // O que o estilo da pessoa tirou volta junto.
        for (final entry in _project.heard.entries) entry.key: entry.value.withoutStyle(),
        for (final entry in next.heard.entries)
          if (_project.heard[entry.key]?.retakes == null || entry.value.retakes != null) entry.key: entry.value,
      }));
  }

  void select(String? id) {
    if (_selected == id) return;
    _selected = id;
    _tell();
    final item = selected;
    if (item is SoundItem && item.voice) unawaited(_peek(item));
  }

  /// Já procura as pausas da narração tocada, para mostrar em vermelho o que sai.
  Future<void> _peek(SoundItem item) async {
    if (job != null || search != null || _project.heard[item.media] != null) return;
    try {
      await _speechOf(_project.mediaOf(item), (_) {}, (_) {});
    } on Object {
      // Sem internet na primeira vez, por exemplo. O botão tenta de novo e avisa.
    }
  }

  // ---- Trazer arquivos

  /// Traz vídeos e fotos para a faixa principal, na ordem em que foram escolhidos.
  /// Devolve o aviso do que não deu certo.
  Future<String?> addClips(List<({String path, String name})> picked) => _bring(picked, (media) {
    final clip = MainClip(id: _newId(), media: media.id, keep: [
      TimeRange(Duration.zero, media.kind == MediaKind.photo ? _photoTime : media.duration)]);
    final clips = [..._project.clips];
    final after = clips.indexWhere((item) => item.id == _after);
    clips.insert(after < 0 ? clips.length : after + 1, clip);
    _after = clip.id;
    return _project.copyWith(media: {..._project.media, media.id: media}).withClips(clips);
  });
  String? _after;

  Future<String?> addLayers(List<({String path, String name})> picked) => _bring(picked, (media) {
    final length = media.kind == MediaKind.photo ? _photoTime : media.duration;
    final layer = LayerItem(id: _newId(), media: media.id, start: _placeFor(length),
      keep: [TimeRange(Duration.zero, length)], size: media.aspect < 1 ? 0.42 : 0.6);
    _selected = layer.id;
    return _project.copyWith(media: {..._project.media, media.id: media}, layers: [..._project.layers, layer]);
  });

  Duration _placeFor(Duration length) => position >= _project.duration ? Duration.zero : position;

  Future<String?> addSound(({String path, String name}) picked, {required bool voice}) =>
    _bring([picked], soundOnly: true, (media) {
      final start = _placeFor(media.duration);
      final total = _project.duration;
      var keep = [TimeRange(Duration.zero, media.duration)];
      // Música mais longa que o vídeo termina junto com ele.
      if (!voice && total > Duration.zero && start + media.duration > total) {
        keep = trimEnd(keep, start + media.duration - total, media.duration);
      }
      final talks = !voice && _project.speakers.isNotEmpty;
      final sound = SoundItem(id: _newId(), media: media.id, keep: keep, start: start, voice: voice,
        volume: talks ? 0.25 : 1);
      _selected = sound.id;
      return _project.copyWith(media: {..._project.media, media.id: media}, sounds: [..._project.sounds, sound]);
    });

  /// Coloca um efeito do pacote na hora em que a prévia está. O mesmo som usado
  /// de novo não ocupa mais espaço.
  Future<String?> addEffect(SoundEffect effect, Future<File> Function(SoundEffect effect) take) async {
    unawaited(player.pause());
    final name = '${effect.category}: ${effect.name}';
    StudioProject place(StudioMedia media) {
      // No fim do vídeo não sobraria tempo para ouvir.
      final late = _project.duration > Duration.zero && position >= _project.duration;
      final last = _project.duration - media.duration;
      final sound = SoundItem(id: _newId(), media: media.id, keep: [TimeRange(Duration.zero, media.duration)],
        start: !late ? position : last.isNegative ? Duration.zero : last, voice: false, effect: true);
      _selected = sound.id;
      return _project.copyWith(media: {..._project.media, media.id: media}, sounds: [..._project.sounds, sound]);
    }
    final known = _project.media.values.where((media) => media.kind == MediaKind.sound && media.name == name).firstOrNull;
    if (known != null) {
      edit(place(known));
      return null;
    }
    try {
      final file = await take(effect);
      return await _bring([(path: file.path, name: name)], soundOnly: true, title: 'Colocando o efeito', place);
    } on Object {
      return 'Não consegui abrir este efeito. Tente de novo.';
    }
  }

  Future<String?> _bring(List<({String path, String name})> picked,
    StudioProject Function(StudioMedia media) place, {bool soundOnly = false, String? title}) async {
    if (picked.isEmpty) return null;
    _after = _project.clipAt(position)?.clip.id;
    final problems = <String>[];
    await _work(title ?? (soundOnly ? 'Abrindo o áudio' : 'Trazendo da galeria'), (stage, progress) async {
      final before = _project;
      for (final (index, item) in picked.indexed) {
        if (_front.canceled) break;
        stage(picked.length == 1 ? item.name : '${index + 1} de ${picked.length}: ${item.name}');
        progress(index / picked.length);
        try {
          final media = await files.bring(item.path, item.name, soundOnly: soundOnly);
          if (_gone) return;
          _project = place(media);
        } on CanceledWork {
          break;
        } on StateError catch (error) {
          problems.add(error.message);
        } on Object {
          problems.add('Não consegui abrir “${item.name}”. Tente com outro arquivo.');
        }
      }
      final now = _project;
      _project = before;
      if (!identical(now, before)) edit(now);
    });
    final chosen = selected;
    if (chosen is SoundItem && chosen.voice) unawaited(_peek(chosen));
    return problems.isEmpty ? null : problems.join('\n');
  }

  // ---- Editar

  void remove(String id) {
    unawaited(player.pause());
    edit(_project.replacing(id, const []));
  }

  /// Divide na hora em que a prévia está.
  bool split(String id) {
    final item = _project.find(id);
    if (item == null) return false;
    final start = _project.startOf(item);
    final halves = item.splitAt(position - start);
    if (halves == null) return false;
    final second = item.withKeep(halves.$2).withId(_newId());
    final first = item.withKeep(halves.$1);
    edit(_project.replacing(id, [
      // A transição continua na ponta, que ficou com a segunda metade.
      first is MainClip ? first.withJoin(null) : first,
      if (second is FloatingItem) second.withStart(start + first.duration) else second]));
    select(second.id);
    return true;
  }

  void duplicate(String id) {
    final item = _project.find(id);
    if (item == null) return;
    final copy = item.withId(_newId());
    edit(_project.replacing(id, [item is MainClip ? item.withJoin(null) : item, if (copy is FloatingItem) copy.withStart(copy.end) else copy]));
    select(copy.id);
  }

  void change(StudioItem item) => edit(_project.replacing(item.id, [item]));

  /// Muda a velocidade de um vídeo. A prévia continua na mesma cena.
  void setSpeed(String id, double speed, {bool dragging = false}) {
    final item = _project.find(id);
    if (item == null) return;
    final from = _project.startOf(item);
    final here = position >= from && position <= from + item.duration ? item.sourceOf(position - from) : null;
    // Curto demais, o vídeo sumiria.
    final most = max(1.0, keptDuration(item.keep).inMicroseconds / shortestPiece.inMicroseconds);
    final next = item.withSpeed(min(speed.clamp(slowest, fastest), most));
    if (next.speed == item.speed) return;
    if (dragging) {
      drag(grab().replacing(id, [next]));
    } else {
      edit(_project.replacing(id, [next]));
    }
    if (here != null) player.seek(_project.startOf(next) + next.placeOf(here));
  }

  // ---- Movimento da imagem

  List<ClipMotion> _motions = const [];
  StudioProject? _motionsOf;

  /// O movimento de cada item da faixa principal.
  List<ClipMotion> get motions {
    if (!identical(_motionsOf, _project)) {
      _motionsOf = _project;
      _motions = motionOf(_project);
    }
    return _motions;
  }

  ClipMotion? motionOfClip(String id) => motions.where((motion) => motion.clip.id == id).firstOrNull;

  /// O item da faixa principal em que a prévia está. No fim do vídeo é o último.
  ClipMotion? get motionHere {
    if (_project.clips.isEmpty) return null;
    final id = _project.clipAt(position)?.clip.id ??
        (position == _project.clipsEnd ? _project.clips.last.id : null);
    return id == null ? null : motionOfClip(id);
  }

  /// Quanto a prévia já andou dentro deste item.
  Duration placeIn(MainClip clip) {
    final motion = motionOfClip(clip.id);
    if (motion == null) return Duration.zero;
    final at = position - _project.startOf(clip);
    return at.isNegative ? Duration.zero : at > motion.duration ? motion.duration : at;
  }

  /// O ponto marcado em que a prévia está parada, no vídeo tocado.
  ({int index, Duration at, Pose pose})? get pointHere {
    final item = selected;
    final motion = motionHere;
    if (item is! MainClip || motion == null || motion.clip.id != item.id) return null;
    return motion.pointNear(placeIn(item));
  }

  /// Marca um ponto nesta hora do vídeo tocado, ou tira o que já está aqui.
  /// Devolve se marcou, ou nulo se a prévia não está em cima do vídeo.
  bool? togglePoint() {
    final item = selected;
    final motion = motionHere;
    if (item is! MainClip || motion == null || motion.clip.id != item.id) return null;
    unawaited(player.pause());
    if (motion.pointNear(placeIn(item)) case final point?) {
      change(item.copyWith(points: [...item.points]..removeAt(point.index)));
      return false;
    }
    final at = placeIn(item);
    change(item.copyWith(points: [...item.points, Keyframe(item.sourceOf(at), motion.markedAt(at))]));
    return true;
  }

  /// Muda a imagem enquanto os dedos mexem nela. Fora de um ponto, marca outro.
  void pose(Pose pose) {
    final before = grab();
    final item = before.find(_selected);
    if (item is! MainClip) return;
    final motion = motionOf(before).firstWhere((motion) => motion.clip.id == item.id);
    final at = placeIn(item);
    final near = motion.pointNear(at);
    final points = [...item.points];
    if (near != null) {
      points[near.index] = Keyframe(points[near.index].at, pose);
    } else {
      points.add(Keyframe(item.sourceOf(at), pose));
    }
    drag(before.replacing(item.id, [item.copyWith(points: points)]));
  }

  /// O movimento pronto em que a prévia está.
  ({ClipMove move, Duration from, Duration to})? get moveHere {
    final motion = motionHere;
    if (motion == null) return null;
    final at = placeIn(motion.clip);
    return motion.moves.where((move) => at >= move.from && (at < move.to || at == motion.duration)).firstOrNull;
  }

  /// Troca o movimento desta hora, põe um novo ou, com nulo, tira.
  void setMove(MoveKind? kind) {
    final motion = motionHere;
    if (motion == null) return;
    final clip = motion.clip;
    final here = moveHere;
    if (here != null) {
      return change(clip.copyWith(moves: [
        for (final move in clip.moves)
          if (!identical(move, here.move)) move else if (kind != null) move.copyWith(kind: kind),
      ]));
    }
    if (kind == null) return;
    final span = freeSpan(motion, placeIn(clip));
    change(clip.copyWith(moves: [...clip.moves,
      ClipMove(kind: kind, span: TimeRange(clip.sourceOf(span.start), clip.sourceUntil(span.end)))]));
  }

  // ---- Seguir um personagem

  FollowMark? _mark;
  FollowSearch? _seeking;

  /// O círculo em cima de quem a pessoa quer seguir. Só vale na hora em que foi posto.
  FollowMark? get mark {
    final mark = _mark;
    final motion = motionHere;
    if (mark == null || motion == null || motion.clip.id != mark.clip) return null;
    return (motion.clip.sourceOf(placeIn(motion.clip)) - mark.source).inMilliseconds.abs() <= 60 ? mark : null;
  }

  void setMark(FollowMark? mark) {
    if (identical(mark, _mark)) return;
    _mark = mark;
    _tell();
  }

  /// Segue quem está dentro do círculo, daqui até o fim do vídeo. Até onde deu
  /// certo o painel mostra; aqui só volta o que deu errado.
  Future<String?> follow() async {
    final mark = this.mark;
    final clip = mark == null ? null : _project.find(mark.clip);
    if (mark == null || clip is! MainClip) return 'Toque no vídeo, em cima de quem você quer seguir.';
    final motion = motionOfClip(clip.id)!;
    final media = _project.mediaOf(clip);
    // Num vídeo deitado numa tela em pé, encher a tela já é bem perto.
    final cover = max(1 / motion.fitted.width, motion.tall / motion.fitted.height);
    final zoom = clip.follows.lastOrNull?.zoom ?? (cover > 1.2 ? Follow.leastZoom : 1.5);
    Follow? found;
    final problem = await _work('Seguindo o personagem', (stage, progress) async {
      stage('Fica tudo no celular.');
      final search = _seeking = FollowSearch(files, media, mark, clip.keep.last.end);
      try {
        found = await search.run(zoom: zoom, onProgress: progress);
      } finally {
        _seeking = null;
      }
    });
    if (problem != null || _gone) return problem;
    final next = found;
    final now = _project.find(clip.id);
    if (now is! MainClip) return null;
    if (next == null) return 'Não consegui seguir. Ponha o círculo em cima do rosto, ou de algo bem diferente do fundo.';
    _mark = null;
    edit(_project.replacing(now.id, [now.copyWith(follows: withFollow(now.follows, next))]));
    if (next.stop == null) {
      // Já com a imagem perto dele, para dar para ver e ajustar a aproximação.
      final settled = now.placeOf(next.span.start) + ClipMotion.settling;
      player.seek(_project.startOf(now) + (settled < now.duration ? settled : now.placeOf(next.span.start)));
      return null;
    }
    // Para bem onde acabou, pronto para marcar de novo.
    player.seek(_project.startOf(now) + now.placeOf(next.span.end));
    return null;
  }

  /// O quanto a imagem fica perto de quem ela segue.
  void setFollowZoom(String id, double zoom, {bool dragging = false}) {
    final item = _project.find(id);
    if (item is! MainClip) return;
    // Fora do trecho em que segue, mexer na aproximação não mostraria nada.
    final motion = motionOfClip(id);
    final first = motion?.follows.firstOrNull;
    if (motion != null && first != null && motion.followAt(placeIn(item)) == null) {
      final settled = first.from + ClipMotion.settling;
      player.seek(_project.startOf(item) + (settled < first.to ? settled : first.from));
    }
    final next = item.copyWith(follows: [for (final follow in item.follows) follow.withZoom(zoom)]);
    dragging ? drag(grab().replacing(id, [next])) : edit(_project.replacing(id, [next]));
  }

  void stopFollowing(String id) {
    final item = _project.find(id);
    if (item is MainClip && item.follows.isNotEmpty) change(item.copyWith(follows: const []));
  }

  bool get hasMoves => _project.clips.any((clip) => clip.moves.isNotEmpty);

  /// Espalha os movimentos pelo vídeo inteiro, na hora da fala.
  void moveAll() => edit(withAutoMoves(_project));
  void clearMoves() => edit(_project.withClips([for (final clip in _project.clips) clip.copyWith(moves: const [])]));

  /// A emenda mais perto da prévia: o índice do vídeo que vem antes dela.
  int? get joinHere {
    final placed = _project.placedClips;
    int? best;
    var gap = const Duration(days: 1);
    for (var i = 0; i + 1 < placed.length; i++) {
      final away = (placed[i + 1].start - position).abs();
      if (away < gap) {
        gap = away;
        best = i;
      }
    }
    return best;
  }

  void setJoin(int index, JoinKind? kind) => edit(_project.withClips([
    for (final (i, clip) in _project.clips.indexed) i == index ? clip.withJoin(kind) : clip]));

  /// Uma transição diferente em cada emenda.
  void joinAll() => edit(withAutoJoins(_project));
  void clearJoins() => edit(_project.withClips([for (final clip in _project.clips) clip.withJoin(null)]));

  /// Leva um item da faixa principal para outro lugar da fila.
  void moveClip(String id, int to) {
    final clips = [..._project.clips];
    final from = clips.indexWhere((clip) => clip.id == id);
    if (from < 0 || from == to) return;
    clips.insert(to, clips.removeAt(from));
    edit(_project.withClips(clips));
  }

  void setFormat(CanvasFormat format) => edit(_project.copyWith(format: format));

  Future<void> setLook(CaptionLook look) async {
    edit(_project.copyWith(look: look));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('caption_font', look.font.name);
    await prefs.setString('caption_style', look.style.name);
    if (look.place case final place?) await prefs.setString('caption_place', place.toText());
  }

  void removeCaptions() => edit(_project.copyWith(captions: false));

  /// Corrige o texto de uma legenda. Vazio apaga.
  void rewrite(PlacedCue placed, String text) {
    final heard = _project.heard[placed.media]!;
    final cue = heard.cues[placed.index];
    final words = retimeWords(cue.words, text, cue.start, cue.end, heard.speech);
    edit(_project.copyWith(heard: {..._project.heard, placed.media: heard.copyWith(cues: [
      ...heard.cues.take(placed.index),
      if (words.isNotEmpty) SubtitleCueData(start: cue.start, end: cue.end, text: text, words: words),
      ...heard.cues.skip(placed.index + 1),
    ])}));
  }

  /// O texto inteiro de uma legenda, mesmo que um corte esconda parte dela.
  String textOf(PlacedCue placed) => _project.heard[placed.media]!.cues[placed.index].text;

  // ---- Ouvir a fala

  Future<Narration> _speechOf(StudioMedia media, StageCallback stage, ProgressCallback progress) {
    if (_project.heard[media.id] case final heard?) return Future.value(heard);
    return _listening[media.id] ??= () async {
      try {
        final heard = await ears.findSpeech(media, pace, stage, progress);
        if (!_gone) _remember(media.id, heard);
        return heard;
      } finally {
        unawaited(_listening.remove(media.id));
      }
    }();
  }

  /// Guarda o que foi ouvido sem virar uma edição.
  void _remember(String media, Narration heard) {
    _project = _project.copyWith(heard: {..._project.heard, media: heard});
    _save();
    _tell();
  }

  /// Verdadeiro se este item está cortado do jeito que o plano manda.
  bool _follows(StudioItem item, Narration? heard) => heard != null &&
      listEquals(item.keep, keepInside(heard.timeline.keepRanges, spanOf(item.keep)));

  bool isCut(StudioItem item) {
    final heard = _project.heard[item.media];
    return heard != null && heard.speech.isNotEmpty && item.keep.length > 1 && _follows(item, heard);
  }

  /// O que o corte automático tiraria deste item, com os tempos da linha do tempo.
  List<TimeRange> toCut(StudioItem item) {
    final heard = _project.heard[item.media];
    if (heard == null || heard.speech.isEmpty) return const [];
    final plan = keepInside(heard.timeline.keepRanges, spanOf(item.keep));
    if (plan.isEmpty) return const [];
    final start = _project.startOf(item);
    final result = <TimeRange>[];
    void add(Duration from, Duration to) {
      final begin = start + item.placeOf(from), end = start + item.placeOf(to);
      if (end - begin >= const Duration(milliseconds: 40)) result.add(TimeRange(begin, end));
    }
    var at = item.keep.first.start;
    for (final range in plan) {
      add(at, range.start);
      at = range.end;
    }
    add(at, item.keep.last.end);
    return result;
  }

  /// Quem o corte automático pega: o item tocado, ou quem fala no vídeo.
  List<StudioItem> targets(String? id) {
    final item = _project.find(id);
    return item != null ? [item] : _project.speakers;
  }

  StudioProject _applying(StudioProject project, Map<String, Narration> heard, bool Function(StudioItem item) which) {
    var next = project.copyWith(heard: {...project.heard, ...heard});
    for (final item in <StudioItem>[...project.clips, ...project.sounds]) {
      final plan = next.heard[item.media];
      if (plan == null || plan.speech.isEmpty || !which(item)) continue;
      final keep = keepInside(plan.timeline.keepRanges, _reachOf(project, item));
      if (keep.isNotEmpty && !listEquals(keep, item.keep)) next = next.replacing(item.id, [item.withKeep(keep)]);
    }
    return next;
  }

  /// Até onde o item pode voltar. A ponta que o corte automático tirou volta; a que a
  /// pessoa puxou, não.
  TimeRange _reachOf(StudioProject project, StudioItem item) {
    final span = spanOf(item.keep), plan = project.heard[item.media]?.timeline;
    if (plan == null || plan.keepRanges.isEmpty) return span;
    return TimeRange(span.start == plan.keepRanges.first.start ? Duration.zero : span.start,
      span.end == plan.keepRanges.last.end ? plan.sourceDuration : span.end);
  }

  /// O ritmo dos cortes destes itens, que o estilo da pessoa pode ter mudado.
  CutPace paceOf(List<StudioItem> items) {
    final paces = {for (final item in items) if (isCut(item)) _project.heard[item.media]!.pace};
    return paces.length == 1 ? paces.single : pace;
  }

  /// Tira as pausas. Devolve o que dizer à pessoa.
  Future<String> cutPauses(List<StudioItem> items) async {
    if (items.isEmpty) return 'Coloque um vídeo com fala ou uma narração primeiro.';
    if (search != null) return 'Espere eu terminar de escutar para cortar as pausas.';
    final before = _project.duration;
    final ids = {for (final item in items) item.id};
    final done = await _work('Cortando as pausas', (stage, progress) async {
      final heard = <String, Narration>{};
      for (final media in {for (final item in items) item.media}) {
        final speech = await _speechOf(_project.media[media]!, stage, progress);
        heard[media] = speech.withAllRetakes(removed: true).withPace(pace);
      }
      if (heard.values.every((item) => item.speech.isEmpty)) throw StateError('Não encontrei nenhuma fala aí.');
      edit(_applying(_project, heard, (item) => ids.contains(item.id)));
    });
    if (done != null) return done;
    final less = before - _project.duration;
    return less > const Duration(milliseconds: 50)
        ? 'Tirei ${(less.inMilliseconds / 1000).toStringAsFixed(1).replaceAll('.', ',')} segundos de pausas.'
        : 'Pronto, sem pausas.';
  }

  /// Refaz os cortes num ritmo novo.
  Future<void> setPace(CutPace value, List<StudioItem> items) async {
    pace = value;
    _tell();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('cut_pace', value.name);
    final heard = {
      for (final item in items)
        if (_project.heard[item.media] case final speech? when speech.speech.isNotEmpty) item.media: speech.withPace(value),
    };
    final ids = {for (final item in items) if (isCut(item)) item.id};
    if (heard.isNotEmpty) edit(_applying(_project, heard, (item) => ids.contains(item.id)));
  }

  /// Traz as pausas e as repetições de volta.
  void uncut(List<StudioItem> items) {
    var next = _project;
    for (final item in items) {
      next = next.replacing(item.id, [item.withKeep([_reachOf(_project, item)])]);
    }
    edit(next.copyWith(heard: {
      ...next.heard,
      for (final item in items)
        if (next.heard[item.media] case final heard?) item.media: heard.withAllRetakes(removed: false),
    }));
  }

  void setRetake(String media, int index, {required bool removed}) {
    final old = _project.heard[media]!;
    final cut = {for (final item in <StudioItem>[..._project.clips, ..._project.sounds])
      if (item.media == media && _follows(item, old)) item.id};
    edit(_applying(_project, {media: old.withRetake(index, removed: removed)}, (item) => cut.contains(item.id)));
  }

  /// O que a pessoa deve saber sobre a última escuta.
  String? _notice;

  /// Escuta os arquivos que ainda precisam, sem mexer no projeto. O que volta
  /// junta o que foi ouvido ao que o projeto for naquela hora, porque a pessoa
  /// pode ter editado enquanto isso.
  Future<Map<String, Narration> Function()> _hearAll(Iterable<String> medias, StageCallback stage,
    ProgressCallback progress, {required bool repeatsOnly}) async {
    _notice = null;
    final base = <String, Narration>{};
    final words = <String, Recognition>{};
    final all = medias.toList();
    for (final (index, id) in all.indexed) {
      final media = _project.media[id];
      if (media == null) continue;
      final part = all.length > 1 ? 'Arquivo ${index + 1} de ${all.length}. ' : '';
      final heard = base[id] = await _speechOf(media, (text) => stage('$part$text'), progress);
      if (_gone || _back.canceled) throw const CanceledWork();
      if (heard.speech.isEmpty || heard.retakes != null && (repeatsOnly || !heard.draft)) continue;
      words[id] = await ears.write(media, heard, model, (text) => stage('$part$text'), progress, repeatsOnly: repeatsOnly);
      _notice ??= ears.notice;
      if (_gone || _back.canceled) throw const CanceledWork();
    }
    return () => {
      for (final MapEntry(key: id, value: first) in base.entries)
        id: switch ((_project.heard[id] ?? first, words[id])) {
          (final now, final heard?) => now.withRecognition(heard),
          (final now, null) => now,
        },
    };
  }

  /// Espera a pessoa soltar o dedo e o que ocupa o editor terminar.
  Future<void> _free() async {
    while (!_gone && !_back.canceled && (job != null || _grabbed != null)) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    if (_gone || _back.canceled) throw const CanceledWork();
  }

  /// Procura e tira as frases faladas de novo, enquanto a pessoa continua editando.
  Future<String> cutRetakes(List<StudioItem> items) async {
    final ids = {for (final item in items) item.id};
    final medias = {for (final item in items) item.media};
    final others = {for (final item in <StudioItem>[..._project.clips, ..._project.sounds])
      if (!ids.contains(item.id)) item.id};
    var found = 0;
    final done = await _work('Procurando frases repetidas', back: true, (stage, progress) async {
      final merge = await _hearAll(medias, stage, progress, repeatsOnly: true);
      await _free();
      final heard = {for (final entry in merge().entries) entry.key: entry.value.withAllRetakes(removed: true)};
      if (heard.values.every((item) => item.speech.isEmpty)) throw StateError('Não encontrei nenhuma fala aí.');
      found = heard.values.fold(0, (total, item) => total + (item.retakes ?? const []).where((retake) => !retake.style).length);
      // Um pedaço que nasceu de uma divisão enquanto isso também entra.
      edit(_applying(_project, heard, (item) => medias.contains(item.media) && !others.contains(item.id)));
    });
    return done ?? [switch (found) {
      0 => 'Não achei nenhuma frase repetida.',
      1 => 'Tirei 1 frase repetida.',
      _ => 'Tirei $found frases repetidas.',
    }, if (_notice case final notice?) notice].join(' ');
  }

  /// Cria a legenda de quem fala no vídeo, enquanto a pessoa continua editando.
  Future<String?> makeCaptions() async {
    final medias = {for (final item in _project.speakers) item.media};
    if (medias.isEmpty) return 'Coloque um vídeo com fala ou uma narração primeiro.';
    final problem = await _work('Escrevendo a legenda', back: true, (stage, progress) async {
      final merge = await _hearAll(medias, stage, progress, repeatsOnly: false);
      await _free();
      final before = _project.heard, heard = merge();
      if (heard.values.every((item) => item.cues.isEmpty)) throw StateError('Não encontrei fala para legendar.');
      final items = <StudioItem>[..._project.clips, ..._project.sounds];
      final cut = {for (final item in items) if (item.keep.length > 1 && _follows(item, before[item.media])) item.id};
      final plans = {
        for (final entry in heard.entries)
          // Sem corte, a frase repetida continua no vídeo, e por isso na legenda.
          entry.key: before[entry.key]?.retakes != null ? entry.value
              : entry.value.withAllRetakes(removed: items.any((item) => item.media == entry.key && cut.contains(item.id))),
      };
      edit(_applying(_project, plans, (item) => cut.contains(item.id)).copyWith(captions: true));
    });
    return problem ?? _notice;
  }

  bool _assembling = false;

  /// Monta o vídeo com o que a pessoa marcou. Enquanto escuta a fala, ela continua
  /// editando; o resto é rápido e entra tudo como uma edição só, para um toque em
  /// desfazer trazer o vídeo de antes. Devolve o que dizer a ela.
  Future<String> assemble(Set<AssemblyStep> steps, EffectPack effects) async {
    if (_project.clips.isEmpty) return 'Coloque um vídeo ou uma foto primeiro.';
    if (steps.isEmpty) return 'Marque pelo menos uma coisa para o app fazer.';
    if (_assembling) return 'Espere terminar o que está em andamento.';
    _assembling = true;
    _notice = null;
    final notes = <String>[];
    try {
      final problem = await _work('Montando o vídeo', back: true, (stage, progress) async {
        final speakers = {for (final item in _project.speakers) item.media};
        final style = steps.contains(AssemblyStep.style) && steps.any(AssemblyStep.styled.contains) ? await stylist.style : null;
        // Para seguir o estilo, a IA precisa saber tudo o que foi falado.
        final reads = steps.contains(AssemblyStep.captions) || style != null;
        final listens = reads || steps.contains(AssemblyStep.retakes);
        Map<String, Narration> Function() merge = () => const {};
        if (listens) {
          merge = await _hearAll(speakers, stage, progress, repeatsOnly: !reads);
        } else {
          for (final media in speakers) {
            await _speechOf(_project.media[media]!, stage, progress);
          }
        }
        await _free();
        final done = await _work('Montando o vídeo',
          (stage, progress) => _assemble(steps, effects, speakers, merge(), style, notes, stage, progress));
        if (_front.canceled) throw const CanceledWork();
        if (done != null) throw StateError(done);
      });
      if (problem != null) return problem;
    } finally {
      _assembling = false;
    }
    return ['Montei o vídeo. Confira e mude o que quiser.', ...notes].join(' ');
  }

  Future<void> _assemble(Set<AssemblyStep> steps, EffectPack effects, Set<String> speakers, Map<String, Narration> heard,
    String? style, List<String> notes, StageCallback stage, ProgressCallback progress) async {
    void check() {
      if (_gone || _front.canceled) throw const CanceledWork();
    }
    stage('Cortando a fala…');
    final again = steps.contains(AssemblyStep.retakes);
    final cuts = steps.contains(AssemblyStep.pauses);
    // Montar de novo começa sem o que o estilo tirou da outra vez.
    final before = {for (final media in speakers) media: [
      for (final retake in _project.heard[media]?.retakes ?? const <Retake>[]) if (retake.style) retake]};
    if (cuts) heard = {for (final entry in heard.entries) entry.key: entry.value.withoutStyle()};
    var plans = {
      for (final media in speakers)
        if (heard[media] ?? _project.heard[media] case final plan?)
          // Sem pedir para tirar as repetidas, vale o que ela já tinha escolhido.
          media: (again || _project.heard[media]?.retakes == null ? plan.withAllRetakes(removed: again) : plan).withPace(pace),
    };
    final script = StyleScript.of(_project.copyWith(heard: {..._project.heard, ...plans}));
    final needsStylePlan = style != null &&
        steps.any(const {AssemblyStep.pauses, AssemblyStep.moves, AssemblyStep.joins}.contains);
    final plan = needsStylePlan ? await _planned(style, script, notes, stage) : null;
    check();
    if (plan != null && cuts && script.words.isNotEmpty) {
      if (plan.gone.length == script.words.length) {
        notes.add('Pelo seu estilo, nada da fala ficaria, então cortei só as pausas.');
      } else {
        plans = await cutByStyle(plans, script, plan, before, (media) => files.wavOf(_project.media[media]!));
        check();
      }
    }
    var next = _applying(_project, plans, (item) => cuts && speakers.contains(item.media));
    if (cuts) next = _withoutEmptied(next, plans);
    if (speakers.isNotEmpty && plans.values.every((item) => item.speech.isEmpty) &&
        steps.any((step) => step.index <= AssemblyStep.captions.index)) {
      notes.add('Não achei fala, então ficou sem corte e sem legenda.');
    } else if (steps.contains(AssemblyStep.captions) && plans.values.any((item) => item.cues.isNotEmpty)) {
      next = next.copyWith(captions: true);
    }
    if (_notice case final notice?) notes.add(notice);

    if (steps.contains(AssemblyStep.moves)) {
      next = plan == null ? withAutoMoves(next)
          : withAutoMoves(next, pace: plan.motion, kinds: plan.moves, highlights: highlightsOf(next, script, plan));
    }
    final canSee = steps.contains(AssemblyStep.eyes) && await eyes.open;
    if (steps.contains(AssemblyStep.moves) && canSee) {
      check();
      final glimpses = glimpsesOf(next);
      final photos = <Uint8List>[];
      try {
        for (final (index, glimpse) in glimpses.indexed) {
          stage('Tirando fotos do vídeo…');
          progress(index / glimpses.length);
          photos.add(await files.glimpse(glimpse.media, glimpse.at));
          check();
        }
        stage('O Gemini está olhando o vídeo…');
        next = withFocus(next, glimpses, await eyes.look(photos));
      } on CanceledWork {
        rethrow;
      } on GeminiProblem catch (problem) {
        check();
        notes.add('${problem.message} O zoom ficou no meio.');
      } on Object {
        check();
        notes.add('Não consegui tirar as fotos do vídeo. O zoom ficou no meio.');
      }
      check();
    }
    if (steps.contains(AssemblyStep.joins)) next = plan == null ? withAutoJoins(next) : withAutoJoins(next, kinds: plan.joins);
    var aiSounds = false;
    if (steps.contains(AssemblyStep.effects)) {
      List<PlannedSound> sounds;
      if (canSee && next.duration > Duration.zero) {
        check();
        final fps = Gemini.videoWatchFps(next.duration);
        File? preview;
        try {
          stage('Preparando o vídeo para o Gemini enxergar…');
          preview = await files.watchVideo(next, fps: fps, excludeSoundPrefix: assemblyMark, onProgress: progress);
          check();
          stage('O Gemini está assistindo ao vídeo para pôr os efeitos…');
          sounds = await eyes.directSounds(preview, project: next, fps: fps, style: style);
          aiSounds = true;
        } on CanceledWork {
          rethrow;
        } on GeminiProblem catch (problem) {
          check();
          notes.add('${problem.message} Os efeitos ficaram no jeito simples.');
          sounds = planSounds(next);
        } on Object {
          check();
          notes.add('Não consegui mostrar o vídeo para o Gemini. Os efeitos ficaram no jeito simples.');
          sounds = planSounds(next);
        } finally {
          if (preview != null && await preview.exists()) {
            try {
              await preview.delete();
            } on FileSystemException {
              // Já saiu.
            }
          }
        }
        check();
      } else {
        sounds = planSounds(next);
      }
      stage('Colocando os efeitos sonoros…');
      if (sounds.isNotEmpty) await effects.prepare();
      check();
      if (sounds.isNotEmpty && !effects.ready) {
        notes.add('${effects.problem ?? 'Não consegui baixar os sons.'} Ficou sem efeitos sonoros.');
      } else {
        final media = <String, StudioMedia>{};
        final wanted = {for (final sound in sounds) sound.effect.id: sound.effect};
        for (final (index, effect) in wanted.values.indexed) {
          progress(index / wanted.length);
          final name = '${effect.category}: ${effect.name}';
          media[effect.id] = next.media.values
              .where((media) => media.kind == MediaKind.sound && media.name == name).firstOrNull ??
              await files.bring((await effects.take(effect)).path, name, soundOnly: true);
          check();
        }
        next = withSounds(next, sounds, media);
      }
    }
    check();
    if (plan != null || (style != null && aiSounds)) {
      final gone = plans.values.expand((item) => item.retakes ?? const <Retake>[])
          .where((retake) => retake.style && retake.removed).length;
      notes.insert(0, switch (gone) {
        0 => 'Segui o seu estilo.',
        1 => 'Segui o seu estilo e tirei 1 trecho da fala.',
        _ => 'Segui o seu estilo e tirei $gone trechos da fala.',
      });
    }
    edit(next);
  }

  /// O plano pelo estilo da pessoa, ou nulo para montar do jeito de sempre.
  Future<StylePlan?> _planned(String style, StyleScript script, List<String> notes, StageCallback stage) async {
    stage('A IA está planejando do seu jeito…');
    try {
      return await stylist.plan(style, script);
    } on Object catch (problem) {
      if (_gone || _front.canceled) throw const CanceledWork();
      notes.add('${problem is GeminiProblem ? problem.message : 'Não consegui seguir o seu estilo.'} Montei do jeito de sempre.');
      return null;
    }
  }

  /// Sem os itens em que o estilo da pessoa não deixou nenhuma fala.
  StudioProject _withoutEmptied(StudioProject project, Map<String, Narration> plans) {
    var next = project;
    for (final item in project.speakers) {
      final plan = plans[item.media];
      if (plan == null || !(plan.retakes ?? const []).any((retake) => retake.style && retake.removed)) continue;
      if (keepInside(plan.timeline.keepRanges, spanOf(item.keep)).isNotEmpty) continue;
      if (item is SoundItem || next.clips.length > 1) next = next.replacing(item.id, const []);
    }
    return next;
  }

  Future<void> setModel(TranscriptionModel value) async {
    model = value;
    _tell();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('transcription_model', value.name);
  }

  // ---- Trabalhos demorados

  static final _digits = RegExp(r'\d+');

  /// Devolve nulo se deu certo, ou o que dizer à pessoa. Com [back], ela continua
  /// editando enquanto isso.
  Future<String?> _work(String title,
    Future<void> Function(StageCallback stage, ProgressCallback progress) body, {bool back = false}) async {
    if (job != null || back && search != null) return 'Espere terminar o que está em andamento.';
    final work = back ? _back : _front;
    if (!back) unawaited(player.pause());
    work
      ..canceled = false
      ..job = (title: title, stage: '', progress: null);
    _tell();
    unawaited(DeviceBridge.keepScreenOn(true));
    try {
      await body(
        (text) {
          // Enquanto só os números do texto mudam, a barra continua de onde está.
          if (work.job case final now? when !work.canceled) {
            final same = now.stage.replaceAll(_digits, '') == text.replaceAll(_digits, '');
            work.job = (title: title, stage: text, progress: same ? now.progress : null);
          }
          _tell();
        },
        (value) {
          if (work.job case final now? when !work.canceled) {
            work.job = (title: title, stage: now.stage, progress: value);
          }
          _tell();
        });
      return null;
    } on CanceledWork {
      return 'Cancelado.';
    } on StateError catch (error) {
      return work.canceled ? 'Cancelado.' : error.message;
    } on Object catch (error) {
      return work.canceled ? 'Cancelado.' : 'Não deu certo: $error';
    } finally {
      work.job = null;
      if (job == null && search == null) unawaited(DeviceBridge.keepScreenOn(false));
      _tell();
    }
  }

  void cancelJob() {
    // Se há uma busca em andamento, quem escuta está com ela.
    if (search == null || _assembling) ears.cancel();
    eyes.cancel();
    stylist.cancel();
    _seeking?.cancel();
    files.tools.cancel();
    _stop(_front);
    if (_assembling) _stop(_back);
  }

  void cancelSearch() {
    ears.cancel();
    _stop(_back);
  }

  void _stop(_Work work) {
    work.canceled = true;
    if (work.job case final now?) work.job = (title: now.title, stage: 'Cancelando…', progress: null);
    _tell();
  }

  /// Monta o vídeo pronto e salva direto na Galeria do celular. Devolve o arquivo,
  /// onde ele foi salvo no aparelho, ou o aviso.
  Future<({File? file, SavedVideo? saved, String? problem})> export(String name) async {
    File? result;
    SavedVideo? saved;
    final problem = await _work('Montando o vídeo', (stage, progress) async {
      stage('Deixe o app aberto até terminar.');
      final folder = Directory('${files.folder.path}/pronto');
      // Só o mais novo fica guardado, para não encher o celular.
      if (await folder.exists()) await folder.delete(recursive: true);
      final rendered = await StudioRender(_project, files).render(File('${folder.path}/$name.mp4'),
        onProgress: (value) {
          if (_front.canceled) throw const CanceledWork();
          progress((value * 0.95).clamp(0.0, 0.95));
        });
      result = rendered;
      if (_front.canceled) throw const CanceledWork();
      stage('Salvando na galeria do celular…');
      saved = await saveToDevice(rendered, name);
      progress(1);
    });
    return (file: problem == null ? result : null, saved: problem == null ? saved : null, problem: problem);
  }

  // ---- Desenhos da linha do tempo

  Uint8List? waveOf(StudioMedia media) {
    if (media.hasSound && _asked.add('w${media.id}')) {
      unawaited(files.waveOf(media).then((wave) {
        _waves[media.id] = wave;
        _tell();
      }, onError: (_) {}));
    }
    return _waves[media.id];
  }

  List<ui.Image>? thumbsOf(StudioMedia media) {
    if (media.hasPicture && _asked.add('t${media.id}')) unawaited(_loadThumbs(media));
    return _thumbs[media.id];
  }

  Future<void> _loadThumbs(StudioMedia media) async {
    try {
      final images = <ui.Image>[];
      for (final file in await files.thumbs(media)) {
        final codec = await ui.instantiateImageCodec(await file.readAsBytes());
        images.add((await codec.getNextFrame()).image);
        codec.dispose();
        if (_gone) return;
      }
      if (images.isEmpty) return;
      _thumbs[media.id] = images;
      _tell();
    } on Object {
      // Sem miniatura, a faixa fica lisa.
    }
  }

  @override
  void dispose() {
    _gone = true;
    if (job != null || search != null) {
      ears.cancel();
      eyes.cancel();
      stylist.cancel();
      _seeking?.cancel();
      files.tools.cancel();
      unawaited(DeviceBridge.keepScreenOn(false));
    }
    if (_saveTimer != null) unawaited(_saveNow());
    player.dispose();
    super.dispose();
  }
}

class _Work {
  StudioJob? job;
  bool canceled = false;
}
