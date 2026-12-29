import 'dart:convert';
import 'dart:ui';

import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/narration_service.dart';
import 'package:editor_automatico/studio/keep_ranges.dart';
import 'package:editor_automatico/studio/studio_project.dart';
import 'package:flutter_test/flutter_test.dart';

Duration ms(int value) => Duration(milliseconds: value);
TimeRange range(int start, int end) => TimeRange(ms(start), ms(end));
String show(List<TimeRange> keep) => keep.map((r) => '${r.start.inMilliseconds}-${r.end.inMilliseconds}').join(' ');

StudioMedia media(String id, MediaKind kind, int length, {int width = 1080, int height = 1920}) => StudioMedia(
  id: id, kind: kind, file: id, name: id, duration: ms(length), width: width, height: height, rate: '30/1',
  hasSound: kind != MediaKind.photo);

void main() {
  group('trechos que ficam', () {
    final keep = [range(1000, 2000), range(3000, 4000)];
    test('vai e volta entre o arquivo e a linha do tempo', () {
      expect(sourceAt(keep, ms(1500)), ms(3500));
      expect(keptAt(keep, ms(3500)), ms(1500));
      expect(keptAt(keep, ms(2500)), ms(1000));
      expect(sourceAt(keep, ms(9000)), ms(4000));
    });
    test('encurta e traz de volta', () {
      expect(show(trimStart(keep, ms(1200))), '3200-4000');
      expect(show(trimStart(keep, ms(-1500))), '0-2000 3000-4000');
      expect(show(trimEnd(keep, ms(1200), ms(5000))), '1000-1800');
      expect(show(trimEnd(keep, ms(-1500), ms(5000))), '1000-2000 3000-5000');
      expect(keptDuration(trimEnd(keep, ms(9000), ms(5000))), shortestPiece);
      expect(keptDuration(trimStart(keep, ms(9000))), shortestPiece);
    });
    test('divide', () {
      final (left, right) = splitKeep(keep, ms(1300))!;
      expect(show(left), '1000-2000 3000-3300');
      expect(show(right), '3300-4000');
      expect(show(splitKeep(keep, ms(1000))!.$2), '3000-4000');
      expect(splitKeep(keep, ms(50)), isNull);
    });
    test('só o que cabe no pedaço', () =>
      expect(show(keepInside(keep, range(1500, 3010))), '1500-2000'));
  });

  final heard = Narration(
    speech: [range(0, 1000), range(2000, 3000)],
    timeline: EditTimeline(sourceDuration: ms(4000), keepRanges: [range(0, 1000), range(2000, 3000)]),
    pace: CutPace.normal,
    cues: [
      SubtitleCueData.fromWords([
        CaptionWord(start: ms(0), end: ms(500), text: 'Oi'), CaptionWord(start: ms(500), end: ms(1000), text: 'gente')]),
      SubtitleCueData.fromWords([CaptionWord(start: ms(2000), end: ms(3000), text: 'Tchau')]),
    ]);
  final project = StudioProject(
    media: {'v': media('v', MediaKind.video, 4000), 'f': media('f', MediaKind.photo, 600000),
      'n': media('n', MediaKind.sound, 4000)},
    clips: [MainClip(id: 'a', media: 'f', keep: [range(0, 3000)]),
      MainClip(id: 'b', media: 'v', keep: [range(0, 4000)])],
    layers: [LayerItem(id: 'l', media: 'f', keep: [range(0, 500)], start: ms(5500))],
    heard: {'v': heard, 'n': heard});

  test('a legenda vem do vídeo e acompanha o corte', () {
    expect([for (final cue in project.placedCues) (cue.cue.start.inMilliseconds, cue.cue.text)],
      [(3000, 'Oi gente'), (5000, 'Tchau')]);
    final cut = project.replacing('b', [project.clips[1].withKeep(heard.timeline.keepRanges)]);
    expect([for (final cue in cut.placedCues) cue.cue.start.inMilliseconds], [3000, 4000]);
    // A camada continua em cima do mesmo pedaço da fala.
    expect(cut.layers.single.start, ms(4500));
  });

  test('com uma narração, a legenda sai dela', () {
    final told = project.copyWith(sounds: [
      SoundItem(id: 's', media: 'n', keep: [range(500, 3000)], start: ms(100), voice: true)]);
    expect([for (final cue in told.placedCues) (cue.cue.start.inMilliseconds, cue.cue.text)],
      [(100, 'gente'), (1600, 'Tchau')]);
  });

  test('a música não estica o vídeo, a narração sim', () {
    SoundItem sound({required bool voice}) =>
        SoundItem(id: 's', media: 'n', keep: [range(0, 4000)], start: ms(6000), voice: voice);
    expect(project.duration, ms(7000));
    expect(project.copyWith(sounds: [sound(voice: false)]).duration, ms(7000));
    expect(project.copyWith(sounds: [sound(voice: true)]).duration, ms(10000));
  });

  test('o efeito sonoro não estica o vídeo e acompanha a cena quando ela é cortada', () {
    SoundItem at(String id, int start, {required bool effect}) =>
        SoundItem(id: id, media: 'n', keep: [range(0, 4000)], start: ms(start), voice: false, effect: effect);
    final loud = project.copyWith(sounds: [at('m', 5500, effect: false), at('e', 5500, effect: true)]);
    expect(loud.duration, ms(7000));
    final cut = loud.replacing('b', [loud.clips[1].withKeep(heard.timeline.keepRanges)]);
    expect([for (final sound in cut.sounds) sound.start], [ms(5500), ms(4500)]);
  });

  test('guarda e lê igual', () {
    final full = project.copyWith(format: CanvasFormat.quadrado, captions: true, sounds: [
      SoundItem(id: 's', media: 'n', keep: [range(0, 4000)], start: ms(6000), voice: true, volume: 0.4),
      SoundItem(id: 'e', media: 'n', keep: [range(0, 400)], start: ms(900), voice: false, effect: true)]);
    final text = jsonEncode(full.toJson());
    expect(jsonEncode(StudioProject.fromJson(jsonDecode(text) as Map<String, dynamic>).toJson()), text);
  });

  test('tamanho do vídeo pronto', () {
    expect(project.canvas, const Size(1080, 1920));
    expect(project.copyWith(format: CanvasFormat.deitado).canvas, const Size(1920, 1080));
    expect(StudioProject(media: {'v': media('v', MediaKind.video, 1000, width: 640, height: 360)},
      clips: [MainClip(id: 'a', media: 'v', keep: [range(0, 1000)])]).canvas, const Size(1280, 720));
  });
}
