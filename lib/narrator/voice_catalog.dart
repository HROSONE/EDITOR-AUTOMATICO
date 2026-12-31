import 'dart:ffi';

/// Um arquivo que o app baixa uma vez e confere antes de abrir.
class VoiceFile {
  const VoiceFile(this.name, this.size, this.sha256);
  final String name;
  final int size;
  final String sha256;

  /// Cada versão do arquivo tem a sua pasta, para uma troca nunca misturar peças.
  String get folder => '${name.split('.').first}-${sha256.substring(0, 8)}';
}

/// Uma voz do app.
class NarratorVoice {
  const NarratorVoice({required this.id, required this.name, required this.about, required this.file, required this.credit});
  final String id, name, about, credit;
  final VoiceFile file;
}

/// Para pôr uma voz nova: a receita dela em `tool/voz/vozes.json` e uma linha aqui,
/// com o tamanho e a impressão digital que o `vozes.yml` mostra no fim.
const narratorVoices = [
  NarratorVoice(id: 'faber', name: 'Faber', about: 'Homem', file: VoiceFile('voz-faber.gz', 0, '00000000'),
    credit: 'Voz Faber, do projeto Piper: gravações doadas em domínio público (CC0), a partir de um modelo treinado com o Hi-Fi TTS (CC BY 4.0).'),
];

/// A parte que faz qualquer voz falar, uma para cada tipo de processador.
const voiceEngines = {
  'arm64-v8a': VoiceFile('motor-arm64-v8a.gz', 0, '00000000'),
  'x86_64': VoiceFile('motor-x86_64.gz', 0, '00000000'),
};

VoiceFile? get voiceEngine => voiceEngines[switch (Abi.current()) {
  Abi.androidArm64 => 'arm64-v8a', Abi.androidX64 => 'x86_64', _ => ''}];

const voiceCredits = [
  'Pronúncia: eSpeak NG, de licença GPL-3.0.',
  'Acentos que faltam no texto: wordfreq, de licença CC BY-SA 4.0.',
  'A voz roda com o ONNX Runtime, da Microsoft, de licença MIT.',
];
