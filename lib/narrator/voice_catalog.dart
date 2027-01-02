import 'dart:ffi';

/// Um arquivo que o app baixa uma vez e confere antes de abrir.
class VoiceFile {
  const VoiceFile(this.name, this.size, this.sha256);
  final String name;
  final int size;
  final String sha256;

  /// Cada versão do arquivo tem a sua pasta, para uma troca nunca misturar peças.
  String get folder => '${name.split('.').first}-${sha256.substring(0, 8)}';

  /// O nome no endereço também muda com o conteúdo: quem tem um app antigo
  /// continua achando a voz antiga.
  String get asset => '$folder.gz';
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
  NarratorVoice(
    id: 'faber',
    name: 'Faber',
    about: 'Homem • Clara',
    file: VoiceFile('voz-faber.gz', 29219035, '1dbaf002c94d346317041b3b6712554b2f707aa42fb252a00b297f557dc4b40a'),
    credit: 'Voz Faber, do projeto Piper: gravações doadas em domínio público (CC0). O modelo partiu de um treinado com o Hi-Fi TTS, de Evelina Bakhturina e outros, da NVIDIA (CC BY 4.0, creativecommons.org/licenses/by/4.0), e foi reduzido para caber no celular.',
  ),
  NarratorVoice(
    id: 'cadu',
    name: 'Cadu',
    about: 'Homem • Natural',
    file: VoiceFile('voz-cadu.gz', 29182962, 'ece898e25834d4b6357134f24f0f54008bec9e8f5d948d4b4265190fa359b9c6'),
    credit: 'Voz Cadu (pt-BR), do projeto Piper (rhasspy/piper-voices), reduzida para caber no celular.',
  ),
  NarratorVoice(
    id: 'jeff',
    name: 'Jeff',
    about: 'Homem • Grave',
    file: VoiceFile('voz-jeff.gz', 29178418, '3cc95bfae0e33632ec82ceb62c678c4688337a8f0f31d0656efa65a0a6861080'),
    credit: 'Voz Jeff (pt-BR), do projeto Piper (rhasspy/piper-voices), reduzida para caber no celular.',
  ),
  NarratorVoice(
    id: 'edresson',
    name: 'Edresson',
    about: 'Homem • Suave',
    file: VoiceFile('voz-edresson.gz', 29201152, '6d25347a909cce41a68a8278ae1ea8b1e5f1145b43e4ed3fa8c6c54340f76071'),
    credit: 'Voz Edresson (pt-BR), do projeto Piper (rhasspy/piper-voices), reduzida para caber no celular.',
  ),
];

/// A parte que faz qualquer voz falar, uma para cada tipo de processador.
const voiceEngines = {
  'arm64-v8a': VoiceFile('motor-arm64-v8a.gz', 13500587, 'd56d93a100363dcad6cddae31ac433d1aeeab1324f673b47c03fdea51c48b503'),
  'x86_64': VoiceFile('motor-x86_64.gz', 15572051, '226516305b8a19bf3b04567c6355014d5247358d3dbfd9f1a82fa99abcf1ff2a'),
};

VoiceFile? get voiceEngine => voiceEngines[switch (Abi.current()) {
  Abi.androidArm64 => 'arm64-v8a', Abi.androidX64 => 'x86_64', _ => ''}];

const voiceCredits = [
  'Pronúncia: eSpeak NG, de licença GPL-3.0. O código dele e o deste app são abertos: github.com/espeak-ng/espeak-ng e github.com/HROSONE/EDITOR-AUTOMATICO.',
  'Acentos que faltam no texto: wordfreq, de Robyn Speer, de licença CC BY-SA 4.0 (creativecommons.org/licenses/by-sa/4.0).',
  'A voz roda com o ONNX Runtime, da Microsoft, de licença MIT.',
];
