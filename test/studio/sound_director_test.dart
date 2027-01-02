import 'package:editor_automatico/services/caption_words.dart';
import 'package:editor_automatico/services/edit_timeline.dart';
import 'package:editor_automatico/services/gemini.dart' show GeminiProblem;
import 'package:editor_automatico/services/narration_service.dart';
import 'package:editor_automatico/studio/effect_list.dart';
import 'package:editor_automatico/studio/motion.dart';
import 'package:editor_automatico/studio/sound_director.dart';
import 'package:editor_automatico/studio/studio_project.dart';
import 'package:flutter_test/flutter_test.dart';

Duration ms(int value) => Duration(milliseconds: value);
TimeRange range(int from, int to) => TimeRange(ms(from), ms(to));

void main() {
  test('o catálogo leva todos os efeitos do pacote com duração e pico', () {
    final catalog = soundEffectsCatalog();
    for (final effect in soundEffects) {
      expect(catalog, contains('- ${effect.id} |'));
    }
    expect(catalog, contains('## Whoosh'));
    expect(catalog, contains('## Soco'));
    expect(catalog, contains('## Suspense'));
  });

  test('o prompt inclui quadros por segundo, cortes, movimentos, falas, estilo e regras de volume/camadas', () {
    final project = StudioProject(
      media: {
        'a': StudioMedia(id: 'a', kind: MediaKind.video, file: 'a.mp4', name: 'a', duration: ms(6000), width: 720, height: 1280, hasSound: true),
        'b': StudioMedia(id: 'b', kind: MediaKind.video, file: 'b.mp4', name: 'b', duration: ms(5000), width: 720, height: 1280, hasSound: true),
      },
      clips: [
        MainClip(id: '1', media: 'a', keep: [range(0, 6000)], moves: [ClipMove(kind: MoveKind.punch, span: range(1000, 3000))]).withJoin(JoinKind.zoom),
        MainClip(id: '2', media: 'b', keep: [range(0, 5000)]),
      ],
      heard: {
        'a': Narration(
          speech: [range(500, 2500)],
          pace: CutPace.normal,
          timeline: EditTimeline.fromSpeech(sourceDuration: ms(6000), speechRanges: [range(500, 2500)]),
          cues: [
            SubtitleCueData.fromWords([
              CaptionWord(start: ms(500), end: ms(1200), text: 'Olha'),
              CaptionWord(start: ms(1200), end: ms(2500), text: 'isso!'),
            ]),
          ],
        ),
      },
    );
    final prompt = soundDirectionPrompt(
      project,
      from: Duration.zero,
      to: project.duration,
      window: 1,
      totalWindows: 1,
      fps: 12,
      style: 'Vídeos dinâmicos de ação com impacto de cinema.',
    );
    expect(prompt, contains('12.0 quadros por segundo'));
    expect(prompt, contains('6.00s: troca de cena (zoom)'));
    expect(prompt, contains('zoom rápido [brusco]'));
    expect(prompt, contains('"Olha isso!"'));
    expect(prompt, contains('Vídeos dinâmicos de ação'));
    expect(prompt, contains('3 a 6 efeitos sonoros'));
    expect(prompt, contains('volume'));
  });

  test('mantém de 3 a 6 camadas simultâneas ou rápidas no mesmo ponto, respeita volumes e equilibra headroom', () {
    final sounds = plannedSoundsFromAi([
      {
        'efeitos': [
          {'id': 'whoosh-rapido', 'inicio_s': 2.0, 'volume': 0.32, 'alinhar_pico': true},
          {'id': 'soco-forte', 'inicio_s': 2.05, 'volume': 0.85, 'alinhar_pico': false},
          {'id': 'impacto-boom', 'inicio_s': 2.05, 'volume': 0.45, 'alinhar_pico': false},
          {'id': 'queda-corpo-no-chao', 'inicio_s': 2.35, 'volume': 0.65, 'alinhar_pico': false},
          {'id': 'gente-susto', 'inicio_s': 2.45, 'volume': 0.35, 'alinhar_pico': false},
        ],
      },
    ], const Duration(seconds: 10));

    // Nenhum efeito diferente foi bloqueado por intervalo artificial.
    expect(sounds, hasLength(5));
    expect(sounds.map((s) => s.effect.id), containsAll([
      'whoosh-rapido', 'soco-forte', 'impacto-boom', 'queda-corpo-no-chao', 'gente-susto',
    ]));
    // O soco continua mais alto que o boom de apoio e que o whoosh.
    final punch = sounds.singleWhere((s) => s.effect.id == 'soco-forte');
    final boom = sounds.singleWhere((s) => s.effect.id == 'impacto-boom');
    final whoosh = sounds.singleWhere((s) => s.effect.id == 'whoosh-rapido');
    expect(punch.volume, greaterThan(boom.volume));
    expect(boom.volume, greaterThan(whoosh.volume));
    // O pico do whoosh cai exatamente em 2.0s.
    final whooshPeak = whoosh.start + ms(whoosh.effect.milliseconds) * peakFractionOf(whoosh.effect.wave);
    expect((whooshPeak - ms(2000)).abs(), lessThanOrEqualTo(ms(2)));
  });

  test('corta duração pedida, ignora IDs inventados e evita duplicata colada do mesmo som', () {
    final sounds = plannedSoundsFromAi([
      {
        'efeitos': [
          {'id': 'vento-chuva', 'inicio_s': 1.0, 'duracao_s': 1.5, 'volume': 0.18, 'alinhar_pico': false},
          // Duplicata acidental do mesmo efeito 100ms depois: sai.
          {'id': 'vento-chuva', 'inicio_s': 1.1, 'duracao_s': 1.5, 'volume': 0.18, 'alinhar_pico': false},
          // ID que não existe e tempos inválidos: saem sem quebrar.
          {'id': 'efeito-inventado', 'inicio_s': 2.0, 'volume': 0.5, 'alinhar_pico': false},
          {'id': 'soco-seco', 'inicio_s': -1.0, 'volume': 0.5, 'alinhar_pico': false},
          {'id': 'soco-seco', 'inicio_s': 99.0, 'volume': 0.5, 'alinhar_pico': false},
          // Volume acima de 1 e abaixo do mínimo são limitados.
          {'id': 'divertido-pop', 'inicio_s': 3.0, 'volume': 3.0, 'alinhar_pico': false},
          {'id': 'objetos-moeda', 'inicio_s': 4.0, 'volume': 0.01, 'alinhar_pico': false},
        ],
      },
    ], const Duration(seconds: 6));

    expect(sounds.map((s) => s.effect.id), ['vento-chuva', 'divertido-pop', 'objetos-moeda']);
    expect(sounds[0].length, ms(1500));
    expect(sounds[0].volume, closeTo(0.18, 1e-6));
    expect(sounds[1].volume, 1.0);
    expect(sounds[2].volume, 0.08);
    expect(() => plannedSoundsFromAi(['texto-invalido'], const Duration(seconds: 5)), throwsA(isA<GeminiProblem>()));
  });

  test('soma deslocamento da janela quando tempos vêm relativos e preserva tempos absolutos', () {
    final windows = [
      (from: Duration.zero, to: const Duration(seconds: 150)),
      (from: const Duration(seconds: 150), to: const Duration(seconds: 240)),
    ];

    final relative = plannedSoundsFromAi([
      {
        'efeitos': [
          {'id': 'divertido-pop', 'inicio_s': 10.0, 'volume': 0.5, 'alinhar_pico': false},
        ],
      },
      {
        'efeitos': [
          {'id': 'soco-seco', 'inicio_s': 5.0, 'volume': 0.6, 'alinhar_pico': false},
          {'id': 'objetos-moeda', 'inicio_s': 20.0, 'volume': 0.4, 'alinhar_pico': false},
        ],
      },
    ], const Duration(seconds: 240), windows: windows);

    expect(relative.map((s) => (s.effect.id, s.start)), [
      ('divertido-pop', const Duration(seconds: 10)),
      ('soco-seco', const Duration(seconds: 155)),
      ('objetos-moeda', const Duration(seconds: 170)),
    ]);

    final absolute = plannedSoundsFromAi([
      {
        'efeitos': [
          {'id': 'divertido-pop', 'inicio_s': 10.0, 'volume': 0.5, 'alinhar_pico': false},
        ],
      },
      {
        'efeitos': [
          {'id': 'soco-seco', 'inicio_s': 155.0, 'volume': 0.6, 'alinhar_pico': false},
        ],
      },
    ], const Duration(seconds: 240), windows: windows);

    expect(absolute.map((s) => (s.effect.id, s.start)), [
      ('divertido-pop', const Duration(seconds: 10)),
      ('soco-seco', const Duration(seconds: 155)),
    ]);
  });

  test('equilibra headroom usando o pico real quando efeito longo foi encurtado', () {
    // Escolhe um efeito longo com pico após os primeiros 500ms.
    final longEffect = soundEffects.firstWhere(
      (e) => e.milliseconds >= 2000 && e.milliseconds * peakFractionOf(e.wave) > 600,
    );
    final sounds = plannedSoundsFromAi([
      {
        'efeitos': [
          {'id': longEffect.id, 'inicio_s': 1.0, 'duracao_s': 0.5, 'volume': 1.0, 'alinhar_pico': false},
          {'id': 'soco-forte', 'inicio_s': 1.4, 'volume': 1.0, 'alinhar_pico': false},
        ],
      },
    ], const Duration(seconds: 5));

    final trimmed = sounds.singleWhere((s) => s.effect.id == longEffect.id);
    // Sem o clamp no pico local, peakAt ficaria depois de 1.5s e não enxergaria o soco em 1.4s.
    expect(trimmed.length, ms(500));
    expect(trimmed.volume, lessThan(1.0));
  });
}
