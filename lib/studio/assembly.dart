import 'dart:ui';

import '../services/caption_words.dart';
import '../services/edit_timeline.dart';
import '../services/gemini.dart' show Focus;
import 'effect_list.dart';
import 'motion.dart';
import 'studio_project.dart';

/// O que “Montar tudo” pode fazer, na ordem da lista de marcar.
enum AssemblyStep {
  style('Seguir o meu estilo', 'A IA corta do jeito que você escreveu'),
  pauses('Cortar as pausas', 'Tira o silêncio e as respirações'),
  retakes('Tirar frases repetidas', 'Demora mais, o app escuta tudo'),
  captions('Legenda', 'Sai da sua fala, na hora certa'),
  moves('Zoom e giro', 'Nunca o mesmo duas vezes seguidas'),
  joins('Transições', 'Na troca de um vídeo para o outro'),
  effects('Efeitos sonoros', 'Pelo que passa na tela, nas trocas e na fala'),
  eyes('Enxergar o vídeo', 'O Gemini vê o vídeo para o zoom e os efeitos');

  const AssemblyStep(this.title, this.text);
  final String title;
  final String text;

  /// O que o estilo da pessoa muda.
  static const styled = {pauses, moves, joins, effects};

  static const usual = {style, pauses, captions, moves, joins, effects, eyes};

  /// Marca ou desmarca [step] e o que só funciona junto com ele.
  static Set<AssemblyStep> toggle(Set<AssemblyStep> chosen, AssemblyStep step) {
    final on = !chosen.contains(step);
    return switch (step) {
      // Tirar uma frase é cortar, então um não vai sem o outro.
      retakes when on => {...chosen, retakes, pauses},
      pauses when !on => {...chosen}..removeAll([pauses, retakes]),
      // Enxergar o vídeo ajuda tanto o zoom quanto os efeitos sonoros.
      eyes when on => chosen.contains(moves) || chosen.contains(effects)
          ? {...chosen, eyes}
          : {...chosen, eyes, moves, effects},
      moves when !on => ({...chosen}..remove(moves))..removeAll([if (!chosen.contains(effects)) eyes]),
      effects when !on => ({...chosen}..remove(effects))..removeAll([if (!chosen.contains(moves)) eyes]),
      _ => on ? {...chosen, step} : ({...chosen}..remove(step)),
    };
  }
}

// ---- Onde dar o zoom

/// Uma foto que vale a pena mostrar ao Gemini: a do meio de um movimento.
typedef Glimpse = ({String clip, int move, StudioMedia media, Duration at});

/// As fotos que faltam ver, no máximo [most], espalhadas pelo vídeo inteiro.
List<Glimpse> glimpsesOf(StudioProject project, {int most = 400}) {
  final all = <Glimpse>[
    for (final clip in project.clips)
      for (final (index, move) in clip.moves.indexed)
        if (move.kind != MoveKind.slide)
          (clip: clip.id, move: index, media: project.mediaOf(clip), at: _middleOf(clip, move)),
  ];
  if (all.length <= most) return all;
  return [for (var i = 0; i < most; i++) all[i * all.length ~/ most]];
}

Duration _middleOf(MainClip clip, ClipMove move) {
  final from = clip.placeOf(move.span.start), to = clip.placeOf(move.span.end);
  return clip.sourceOf(from + (to - from) * 0.5);
}

/// Leva o zoom de cada movimento para onde o Gemini viu o assunto.
StudioProject withFocus(StudioProject project, List<Glimpse> glimpses, List<Focus?> found) {
  final canvas = project.canvas;
  final seen = <String, Map<int, Focus>>{};
  for (final (index, glimpse) in glimpses.indexed) {
    if (found[index] case final focus?) (seen[glimpse.clip] ??= {})[glimpse.move] = focus;
  }
  return project.withClips([
    for (final clip in project.clips)
      clip.copyWith(moves: [
        for (final (index, move) in clip.moves.indexed)
          switch (seen[clip.id]?[index]) {
            null => move,
            final focus => move.copyWith(focus: onScreen(focus,
              media: project.mediaOf(clip).aspect, screen: canvas.width / canvas.height, fill: clip.fill)),
          },
      ]),
  ]);
}

/// Um lugar da imagem visto na tela, onde ela pode sobrar ou ficar com tarjas.
Offset onScreen(Focus focus, {required double media, required double screen, required bool fill}) {
  final wide = media / screen, tall = screen / media;
  final across = fill ? (wide > 1 ? wide : 1.0) : (wide < 1 ? wide : 1.0);
  final down = fill ? (tall > 1 ? tall : 1.0) : (tall < 1 ? tall : 1.0);
  return Offset((0.5 + (focus.x - 0.5) * across).clamp(0.0, 1.0), (0.5 + (focus.y - 0.5) * down).clamp(0.0, 1.0));
}

// ---- Efeitos sonoros

/// Um efeito que a montagem quer pôr: qual, quando começa, quanto dura e o volume.
typedef PlannedSound = ({SoundEffect effect, Duration start, Duration length, double volume});

/// O começo do nome de cada som que a montagem pôs, para trocar tudo ao montar
/// de novo sem mexer no que a pessoa colocou.
const assemblyMark = 'montagem-';

const _swishes = [
  'whoosh-rapido', 'whoosh-suave', 'whoosh-duplo', 'whoosh-curto-e-leve', 'whoosh-passando-perto',
  'whoosh-tres-seguidos', 'whoosh-grave', 'whoosh-fininho', 'whoosh-futurista', 'whoosh-picotado',
];

/// Do que a pessoa fala para o som que combina. Só entram palavras que quase nunca
/// querem dizer outra coisa.
const _spoken = <(String, List<String>)>[
  ('caiu cairam caindo despencou despencaram desabou tombo tombou queda',
    ['queda-apito-e-tombo', 'queda-corpo-no-chao', 'queda-apito-caindo', 'queda-tropeco-e-tombo', 'queda-corpo-no-chao-pesado']),
  ('soco socos socou murro murros porrada pancada', ['soco-forte', 'soco-no-rosto', 'soco-de-filme', 'soco-seco', 'soco-com-vento-antes']),
  ('tapa tapas', ['soco-tapa', 'soco-tapa-molhado']),
  ('correu correndo correram corria corriam fugiu fugiram fugindo', ['corrida-bem-rapida', 'corrida-no-asfalto', 'corrida-na-madeira', 'corrida-na-pedra']),
  ('carro carros', ['carro-passando', 'carro-acelerando', 'carro-ligando', 'carro-carro-na-estrada']),
  ('acelerou acelerando', ['carro-acelerando-forte', 'carro-de-corrida-arrancando']),
  ('freou freada', ['carro-freada', 'carro-freada-longa']),
  ('vento ventos ventania', ['vento-rajada-curta', 'vento-sopro', 'vento-assobiando', 'vento-forte']),
  ('tempestade tempestades trovao trovoes raio raios', ['vento-trovao', 'vento-trovao-enorme']),
  ('riu riram rindo risada risadas gargalhada gargalhadas', ['risada-gostosa', 'risada-risadinha', 'risada-de-homem', 'risada-fininha']),
  ('gritou gritaram gritando grito gritos', ['gente-grito-agudo', 'gente-grito-de-medo']),
  ('explodiu explosao explosoes explodiram bomba', ['impacto-explosao-curta', 'impacto-explosao-com-metal', 'impacto-explosao-longe']),
  ('mergulhou mergulharam mergulho', ['agua-mergulho', 'agua-splash']),
  ('cachorro cachorros cao caes', ['bichos-latido', 'bichos-cachorro-bravo', 'bichos-cachorro']),
  ('gato gatos gata', ['bichos-gato', 'bichos-gato-pedindo']),
  ('leao leoes tigre tigres onca oncas', ['bichos-rugido', 'bichos-rugido-longo', 'bichos-fera-rosnando']),
  ('gorila gorilas', ['bichos-gorila']),
  ('urso ursos', ['bichos-urso']),
  ('coracao coracoes', ['gente-coracao-batendo', 'gente-coracao-acelerado']),
];

const _gap = Duration(milliseconds: 1200);
const _rest = Duration(seconds: 8);
const _mostSpoken = Duration(milliseconds: 2400);

/// Um som em cada troca de vídeo, nos movimentos de repente e em palavras que têm
/// som. Nunca dois colados nem o mesmo duas vezes seguidas.
List<PlannedSound> planSounds(StudioProject project) {
  final byId = {for (final effect in soundEffects) effect.id: effect};
  final wanted = <({int rank, Duration at, List<String> choices, bool swish})>[];

  final placed = project.placedClips;
  for (final (index, item) in placed.indexed) {
    if (index + 1 < placed.length && item.clip.join != null) {
      wanted.add((rank: 0, at: placed[index + 1].start, choices: _swishes, swish: true));
    }
    for (final move in item.clip.moves) {
      if (!move.kind.sudden) continue;
      final at = item.start + item.clip.placeOf(move.span.start) + const Duration(milliseconds: 100);
      wanted.add((rank: 2, at: at, choices: _swishes, swish: true));
    }
  }
  final sounds = {for (final (words, choices) in _spoken) for (final word in words.split(' ')) word: choices};
  for (final cue in project.placedCues) {
    for (final word in cue.cue.words) {
      if (sounds[_bare(word.text)] case final choices?) {
        wanted.add((rank: 1, at: word.start, choices: choices, swish: false));
      }
    }
  }

  // As trocas valem mais que a fala, e a fala mais que os zooms.
  wanted.sort((a, b) => a.rank != b.rank ? a.rank.compareTo(b.rank) : a.at.compareTo(b.at));
  final chosen = <({int rank, Duration at, List<String> choices, bool swish})>[];
  for (final want in wanted) {
    final near = chosen.any((other) => (other.at - want.at).abs() < _gap ||
        !want.swish && identical(other.choices, want.choices) && (other.at - want.at).abs() < _rest);
    if (!near) chosen.add(want);
  }
  chosen.sort((a, b) => a.at.compareTo(b.at));

  final turns = <List<String>, int>{};
  final result = <PlannedSound>[];
  for (final (index, want) in chosen.indexed) {
    final turn = turns[want.choices] = (turns[want.choices] ?? -1) + 1;
    final effect = byId[want.choices[turn % want.choices.length]]!;
    final whole = Duration(milliseconds: effect.milliseconds);
    // O sopro tem que estar no auge bem na hora da troca.
    var start = want.swish ? want.at - whole * (_peakOf(effect.wave) / effect.wave.length) : want.at;
    if (start.isNegative) start = Duration.zero;
    var length = want.swish || whole < _mostSpoken ? whole : _mostSpoken;
    final next = index + 1 < chosen.length ? chosen[index + 1].at : project.duration;
    if (!want.swish && start + length > next && next - start >= _gap) length = next - start;
    if (start + length > project.duration) length = project.duration - start;
    if (length < const Duration(milliseconds: 150)) continue;
    result.add((effect: effect, start: start, length: length, volume: want.swish ? 0.45 : 0.5));
  }
  return result;
}

int _peakOf(String wave) {
  var best = 0;
  for (var i = 1; i < wave.length; i++) {
    if (wave.codeUnitAt(i) > wave.codeUnitAt(best)) best = i;
  }
  return best;
}

/// A palavra sem acento, como está na lista.
String _bare(String text) => plainWord(text).split('').map((letter) => _accents[letter] ?? letter).join();
const _accents = {
  'á': 'a', 'à': 'a', 'â': 'a', 'ã': 'a', 'é': 'e', 'ê': 'e', 'í': 'i', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ú': 'u', 'ü': 'u', 'ç': 'c',
};

/// Troca os sons da montagem passada pelos de agora. [media] diz o arquivo de cada
/// efeito; o que não veio fica de fora.
StudioProject withSounds(StudioProject project, List<PlannedSound> sounds, Map<String, StudioMedia> media) => project.copyWith(
  media: {...project.media, for (final item in media.values) item.id: item},
  sounds: [
    for (final sound in project.sounds) if (!sound.id.startsWith(assemblyMark)) sound,
    for (final (index, sound) in sounds.indexed)
      if (media[sound.effect.id] case final file?)
        SoundItem(id: '$assemblyMark$index', media: file.id, start: sound.start, volume: sound.volume, voice: false, effect: true,
          keep: [TimeRange(Duration.zero, sound.length < file.duration ? sound.length : file.duration)]),
  ]);
