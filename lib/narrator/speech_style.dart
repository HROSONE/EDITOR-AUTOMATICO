/// Um jeito de falar. Muda velocidade, altura e pausa; não é atuação.
class SpeechStyle {
  const SpeechStyle(this.name, {required this.stretch, required this.pitch, required this.life, required this.loose, required this.pause});
  final String name;

  /// Quanto o tempo estica.
  final double stretch;

  /// 1 é a voz como ela é; mais que isso, mais fina.
  final double pitch;

  /// Quanto a voz sobe e desce.
  final double life;

  /// Quanto cada fala sai diferente da outra.
  final double loose;

  /// Silêncio depois de cada frase, em segundos.
  final double pause;
}

const speechStyles = {
  'normal': SpeechStyle('Normal', stretch: 1, pitch: 1, life: 1.9, loose: .5, pause: .28),
  'narrador': SpeechStyle('Narrador', stretch: 1.12, pitch: .96, life: 2.1, loose: .45, pause: .5),
  'alegre': SpeechStyle('Alegre', stretch: .9, pitch: 1.1, life: 2.2, loose: .75, pause: .18),
  'triste': SpeechStyle('Triste', stretch: 1.3, pitch: .94, life: 1.3, loose: .3, pause: .7),
  'misterio': SpeechStyle('Mistério', stretch: 1.28, pitch: .87, life: 1.7, loose: .45, pause: .75),
  'gigante': SpeechStyle('Gigante', stretch: 1.15, pitch: .72, life: 1.6, loose: .5, pause: .45),
  'duende': SpeechStyle('Duende', stretch: .95, pitch: 1.45, life: 1.7, loose: .7, pause: .2),
};

/// A altura da voz: desce a nota, em semitons, e engrossa o timbre só um pouco.
/// Abaixo de 0,9 as palavras embaçam.
class SpeechDepth {
  const SpeechDepth(this.name, this.down, this.thick);
  final String name;
  final double down, thick;
}

const speechDepths = {
  'normal': SpeechDepth('Normal', 0, 1),
  'grave': SpeechDepth('Grave', -6, .93),
  'muito': SpeechDepth('Muito grave', -7.5, .9),
};

/// O tom e o ritmo de uma frase. Todas iguais, a fala fica monótona.
const _sway = [(1.2, 1.0), (-.4, .96), (.6, 1.04), (-1.2, 1.02), (1.6, .95), (0.0, 1.05), (-.8, .98)];

/// Tudo o que a voz precisa saber para falar uma frase.
class SpeechTuning {
  const SpeechTuning({required this.stretch, required this.pitch, required this.loose, required this.life, required this.tone, required this.down});

  /// A frase [index] de [count]. A última fecha mais grave e mais devagar.
  factory SpeechTuning.of(SpeechStyle style, SpeechDepth depth, int index, int count) {
    final (tone, pace) = index == count - 1 && index > 1 ? (-1.4, 1.08) : _sway[index % _sway.length];
    // O gigante já é o mais grave de todos.
    final giant = style.pitch < .8;
    return SpeechTuning(stretch: style.stretch * pace, pitch: style.pitch * (giant ? 1 : depth.thick), loose: style.loose,
      life: style.life, tone: tone * (style.life / 1.9).clamp(0, 1), down: giant ? 0 : depth.down);
  }

  final double stretch, pitch, loose, life, tone, down;

  @override
  String toString() => '$stretch $pitch $loose $life $tone $down';
}
