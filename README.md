# Editor Automático

Aplicativo Flutter Android-first para editar vídeos e narrações com processamento local.

## Estado atual — versão 0.17.0

- Tela inicial com “Criar vídeo” e “Só áudio”, e os projetos em quadradinhos com capa e duração (`pages/home_page.dart`, `project_covers.dart`). Projetos de versões anteriores abrem nas telas antigas, sem mudança.
- Editor com linha do tempo (`lib/studio/`): vários vídeos e fotos em fila, narração e música embaixo, vídeos e imagens por cima, dividir, aparar pela borda, trocar de lugar, volume, formato da tela, desfazer e refazer. Tudo fica em `studio.json`, e nada mexe nos arquivos originais.
- Um toque corta as pausas da narração ou da fala dos vídeos. A legenda sai da narração, se houver; se não, da fala dos vídeos (`studio_controller.dart`, `studio_ears.dart`).
- Escrever narração: a pessoa escreve e o app fala, sem internet (`voice_page.dart` e `lib/narrator/`). A voz fica fora do instalador e é baixada uma vez, na primeira fala (cerca de 43 MB; cada voz a mais, cerca de 30 MB). O áudio entra pelo mesmo caminho da narração gravada. Sete jeitos de falar e três tons; “triste:” no começo de uma linha muda só ela.
- Efeitos sonoros: 194 sons em 14 tipos, para escutar e pôr no ponto do vídeo (`effects_panel.dart`). Ficam em `efeitos/`, fora do instalador, e o app baixa o pacote (4,7 MB) uma vez, na primeira vez que a pessoa abre os efeitos (`effect_pack.dart`). Origem e licença de cada um em `efeitos/CREDITOS.md`; todos são CC0.
- O som é somado num arquivo só, usado na prévia e no vídeo pronto (`sound_mix.dart`). Cada pedaço vira um vídeo com o número exato de quadros, e depois eles são emendados (`studio_render.dart`).
- Importação de vídeo e cópia para armazenamento privado.
- Narração em áudio: corte automático das pausas ao abrir, com o áudio pronto para ouvir, salvar ou compartilhar em M4A (`narration_service.dart`).
- Transcrição da narração para copiar, por frase ou por palavra, com os tempos do áudio já cortado.
- Frases faladas de novo: o app compara o texto de cada frase com o que vem depois dela, mesmo com palavras trocadas ou sem pausa no meio, e deixa só a última vez (`retakes.dart`). O som ajuda a separar uma vez da outra (`sound_print.dart`). Cada uma aparece na lista, com o que saiu e o que ficou, e volta com um toque. Na dúvida também sai, e a lista avisa em quais foi assim.
- Cada momento da fala é escutado uma vez só: as pausas compridas encolhem, e as frases vão juntas em pedaços de até 28,5 s, porque o Whisper cobra 30 s inteiros por qualquer pedaço. Duas frases vizinhas nunca vão no mesmo pedaço, porque ele engole uma quando elas são parecidas (`listening.dart`).
- Lista de projetos persistida localmente.
- Reprodução, pausa e navegação pela duração do vídeo.
- Extração de áudio para WAV mono 16 kHz usando FFmpeg.
- Transcrição automática em português com Whisper.cpp no próprio aparelho.
- Detecção Silero VAD de regiões de fala e geração de um plano de cortes não destrutivo com margens de segurança.
- Revisão do plano de cortes: pausas detectadas podem ser restauradas antes da renderização.
- Três ritmos de corte (suave, normal e rápido), com emendas sem estalo no som. Respirações e pausas curtas que o detector de voz deixa passar saem pelo volume (`speech_refiner.dart`).
- Geração de legendas SRT sincronizadas pelos timestamps do Whisper, com texto corrigível antes do vídeo final.
- Seis fontes de legenda, na prévia e no vídeo (licença SIL OFL, textos em `assets/licencas`).
- Cinco estilos de legenda: frase, animada, duas palavras, palavra única e karaokê. A hora de cada palavra vem do alinhamento do Whisper. Prévia e vídeo usam as mesmas contas (`caption_look.dart`).
- Lugar da legenda: em cima, no meio, embaixo ou arrastada com o dedo.
- Tela cheia no vídeo original e no vídeo final.
- Atualização pelo próprio app, baixando só o código (ver abaixo).
- “Compartilhar app”, na tela inicial, manda o link do instalador ou o próprio arquivo, sempre da versão mais nova.
- Download sob demanda do modelo Whisper Grande (large-v3-turbo, 574 MB) ou Leve (small, 190 MB); depois do download, a inferência funciona offline.
- As frases faladas de novo são procuradas sempre pelo modelo Leve, que acha as mesmas e escuta bem mais rápido. O texto da legenda continua sendo do modelo escolhido. No editor, a escuta anda em segundo plano, e dá para continuar editando.
- “Montar ou cortar”, na tesoura do editor: “Apenas cortes” tira as pausas, e “Montar tudo” faz o que estiver marcado numa lista (cortes, frases repetidas, legenda, zoom e giro, transições, efeitos sonoros). Tudo entra como uma edição só, que um toque em desfazer tira.
- Zoom, giro e deslize que mudam na hora da fala, sem repetir o mesmo em seguida; transições entre os vídeos; e keyframe, que aparece ao tocar num vídeo.
- Em Ajustes, cada pessoa pode pôr a própria chave do Gemini, do Google. Com ela, o Gemini escuta a fala no lugar do Whisper e olha fotos do vídeo para dizer onde dar o zoom. Sem ela, o resto funciona igual, e se o Gemini falhar o celular faz o trabalho.
- Também em Ajustes, cada pessoa escreve como são os vídeos dela. No “Montar tudo”, o Gemini lê esse texto e a fala por escrito, com as palavras numeradas, e devolve um plano: o que tirar, o ritmo dos cortes, os movimentos e as transições. O app confere o plano, só corta entre palavras, e cada trecho tirado pode voltar.
- Cada vídeo tem a sua velocidade, de 0,25 a 4 vezes, com a voz no tom normal.
- “Seguir”, ao tocar num vídeo: a pessoa põe um círculo em quem quer seguir, e o enquadramento acompanha, com a aproximação que ela escolher e sem mostrar beirada preta. Tudo no celular (`tracker.dart`, `follow.dart`). Quando perde de vista ou a cena muda, ele para ali e diz até onde foi. Vai melhor com alguém de perto; gente pequena, longe ou que cruza com outra parecida pode se perder.
- “Só áudio” e “Música ou voz” gravam a narração no próprio app (`pages/record_page.dart`, `android_config/VoiceRecorder.kt`): dá para pausar, continuar, ouvir e gravar de novo. A voz vai direto para o arquivo, então o que já foi falado não se perde se o app fechar.
- Em Ajustes, “Guardar os projetos” põe tudo num arquivo só em Downloads (um .tar comum), que fica no celular mesmo se o app for removido, e “Trazer de volta” recupera os projetos que não estão no app. A chave do Gemini não vai junto.
- Exportação e compartilhamento do SRT.
- Aplicação dos cortes planejados, concatenação de vídeo/áudio e queima das legendas no MP4.
- Recalculo dos timestamps SRT para a timeline resultante.
- Salvamento local do estado da edição e recuperação do último resultado concluído.
- Cancelamento de inferência Whisper e de operações FFmpeg.
- Revisão/adição manual de legendas como recurso opcional.

Os arquivos de vídeo e áudio são processados no próprio celular. A internet serve para baixar o modelo de transcrição, os efeitos sonoros e as atualizações.

A exceção é o Gemini, só para quem põe a própria chave e aceita o aviso que aparece antes do primeiro envio. Aí o som da fala, fotos pequenas tiradas do vídeo, e o texto do estilo com a fala por escrito vão para o Google; o vídeo inteiro não vai. Na chave grátis, o Google pode usar o que recebe para melhorar os produtos dele. Cada um dos três envios pode ser desligado em Ajustes. A chave e o texto do estilo ficam só no celular; a chave fica fora da cópia de segurança do Android, e nunca neste repositório.

## Ainda precisa ser validado / evoluído

- Tempo e memória do modelo grande em aparelho físico.
- O Gemini com uma chave de verdade: até aqui ele foi testado com respostas simuladas, no formato da documentação do Google.
- Retomada de uma inferência interrompida no meio; o app recupera o último estado completo salvo.
- Ajustes finos dos cortes com base em vídeos reais em português.

## Atualizações

Cada push em `main` que passa em todos os testes vira uma [release](https://github.com/HROSONE/EDITOR-AUTOMATICO/releases/latest) com o instalador e com o código do app separado, de poucos MB. Ao abrir, o app procura a release mais nova e oferece a atualização. O texto que aparece no aviso vem de `NOVIDADES.txt`.

Só o código é trocado. Quando muda o Flutter, um plugin, uma fonte ou a parte Android (`android_config/`), a base calculada por `tool/base.sh` muda e o app avisa que é preciso o instalador completo. Uma atualização que não abre três vezes seguidas é descartada, e o app volta para a versão instalada.

Os instaladores publicados são assinados sempre com a mesma chave, que fica só no segredo `CHAVE_DO_APP` do GitHub (`senha:arquivo .p12 em base64`); `tool/assinatura.txt` guarda a impressão digital dela, e sem a chave certa nada é publicado. Assim um instalador novo entra por cima do anterior. Quem tem a versão 0.14 ou mais antiga precisa remover o app uma vez: antes, guarde os projetos em Ajustes.

## Motores

- [whisper_cpp_flutter_plus](https://pub.dev/packages/whisper_cpp_flutter_plus): Whisper.cpp offline, timestamps e suporte VAD. O modelo não vem embutido no APK.
- [ffmpeg_kit_flutter_new_video](https://pub.dev/packages/ffmpeg_kit_flutter_new_video): extração e processamento de mídia; variante com suporte a bibliotecas de legendas.

O plugin Whisper exige Android API 24 ou superior. `tool/preparar_android.py` configura esse mínimo após gerar o projeto Android.

## Voz que narra

`tool/voz/monta.sh` monta os pacotes: `motor-<processador>.gz` (ONNX Runtime e a ponte `voz.c` com o eSpeak NG) e `voz-<nome>.gz`. O app confere tamanho e impressão digital de cada um antes de abrir, e o workflow `Vozes` monta, confere e publica na página de versões `vozes` o que ainda não estiver lá, antes de a atualização sair. O nome de cada pacote leva a impressão digital dele: nada publicado é trocado, e quem tem um app antigo continua achando a sua voz. Não apague essa página.

Para pôr uma voz nova do Piper: uma linha em `tool/voz/vozes.json` e outra em `lib/narrator/voice_catalog.dart`, com o que o workflow mostrar. Só o código muda, então ela chega pela atualização pequena.

De quem é cada peça:

- eSpeak NG e os dados dele: GPL-3.0. Por isso o código deste app precisa continuar aberto.
- ONNX Runtime: MIT.
- Voz Faber, do Piper: gravações CC0, a partir de um modelo treinado com o Hi-Fi TTS, da NVIDIA (CC BY 4.0).
- Lista de acentos, feita com o wordfreq: CC BY-SA 4.0.

## Testes automatizados

`test/` cobre o plano de cortes, as legendas e o atualizador. No GitHub, um Android emulado também atualiza da última versão publicada para a nova, descarta uma estragada e gera vídeos com cada fonte e estilo e uma narração cortada (`tool/testar_atualizacao.sh` e `integration_test/render_test.dart`). Quando os modelos de transcrição mudam, `tool/teste_do_motor` transcreve uma fala com o mesmo motor e as mesmas opções do app.

## Desenvolvimento

Requer Flutter stable e Android SDK:

```bash
flutter create . --platforms=android --project-name editor_automatico
python3 tool/preparar_android.py "$(tool/base.sh 3.47.9)"
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

O GitHub Actions executa análise, testes e montagem em cada push para `main` e em pull requests.

## Armazenamento

Os vídeos e áudios importados e os arquivos temporários ficam no armazenamento privado do aplicativo. Apagar os dados ou desinstalar o aplicativo remove os arquivos locais. Mantenha os originais em outro local.
