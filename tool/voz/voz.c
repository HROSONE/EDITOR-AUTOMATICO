// A ponte entre o app e as duas peças da voz: o eSpeak NG (texto -> sons da fala) e o
// ONNX Runtime (sons da fala -> áudio). O app abre esta biblioteca com dart:ffi.
// O eSpeak NG é GPL-3.0, então a biblioteca pronta também é.
#include <espeak-ng/speak_lib.h>
#include <onnxruntime_c_api.h>
#include <stdlib.h>
#include <string.h>

#define PUBLICO __attribute__((visibility("default")))
// Só o que existe desde o ONNX Runtime 1.17, para servir a versões novas também.
#define VERSAO_ORT 17

typedef struct {
  const OrtApi *api;
  OrtEnv *env;
  OrtSession *sessao;
  OrtMemoryInfo *memoria;
} Voz;

static void escreve(char *onde, int cabe, const char *texto) {
  if (cabe <= 0) return;
  strncpy(onde, texto, (size_t)cabe - 1);
  onde[cabe - 1] = 0;
}

static int falhou(const OrtApi *api, OrtStatus *status, char *erro, int cabe) {
  if (!status) return 0;
  escreve(erro, cabe, api->GetErrorMessage(status));
  api->ReleaseStatus(status);
  return 1;
}

PUBLICO int voz_versao(void) { return 1; }

// [dados] é a pasta que contém espeak-ng-data. Uma vez por processo.
PUBLICO int voz_prepara(const char *dados, const char *lingua) {
  static int pronta;
  if (!pronta) {
    if (espeak_Initialize(AUDIO_OUTPUT_SYNCHRONOUS, 0, dados, espeakINITIALIZE_DONT_EXIT) < 0) return 1;
    pronta = 1;
  }
  return espeak_SetVoiceByName(lingua) == EE_OK ? 0 : 2;
}

// Os sons de um trecho, em IPA. Devolve o tamanho, ou -1 se não coube.
PUBLICO int voz_sons(const char *texto, char *saida, int cabe) {
  const void *resto = texto;
  int tamanho = 0;
  if (cabe < 1) return -1;
  saida[0] = 0;
  while (resto) {
    const char *sons = espeak_TextToPhonemes(&resto, espeakCHARS_UTF8, espeakPHONEMES_IPA);
    int n = sons ? (int)strlen(sons) : 0;
    if (!n) continue;
    if (tamanho + n + 2 > cabe) return -1;
    if (tamanho) saida[tamanho++] = ' ';
    memcpy(saida + tamanho, sons, (size_t)n + 1);
    tamanho += n;
  }
  return tamanho;
}

PUBLICO void voz_fecha(Voz *v) {
  if (!v) return;
  if (v->memoria) v->api->ReleaseMemoryInfo(v->memoria);
  if (v->sessao) v->api->ReleaseSession(v->sessao);
  if (v->env) v->api->ReleaseEnv(v->env);
  free(v);
}

// [base] é o OrtGetApiBase da biblioteca do ONNX Runtime, achado pelo app.
PUBLICO Voz *voz_abre(const OrtApiBase *(*base)(void), const char *modelo, int nucleos, char *erro, int cabe) {
  const OrtApi *api = base()->GetApi(VERSAO_ORT);
  if (!api) { escreve(erro, cabe, "ONNX Runtime antigo demais"); return NULL; }
  Voz *v = calloc(1, sizeof *v);
  if (!v) { escreve(erro, cabe, "sem memória"); return NULL; }
  v->api = api;
  OrtSessionOptions *opcoes = NULL;
  int ruim = falhou(api, api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "voz", &v->env), erro, cabe) ||
             falhou(api, api->CreateSessionOptions(&opcoes), erro, cabe) ||
             falhou(api, api->SetIntraOpNumThreads(opcoes, nucleos), erro, cabe) ||
             falhou(api, api->SetSessionGraphOptimizationLevel(opcoes, ORT_ENABLE_ALL), erro, cabe) ||
             // Cada frase tem um tamanho: guardar a memória da maior só pesa no celular.
             falhou(api, api->DisableCpuMemArena(opcoes), erro, cabe) ||
             falhou(api, api->DisableMemPattern(opcoes), erro, cabe) ||
             falhou(api, api->CreateSession(v->env, modelo, opcoes, &v->sessao), erro, cabe) ||
             falhou(api, api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &v->memoria), erro, cabe);
  if (opcoes) api->ReleaseSessionOptions(opcoes);
  if (ruim) { voz_fecha(v); return NULL; }
  return v;
}

// Devolve quantas amostras saíram e põe em [saida] um pedaço que voz_solta devolve; -1 se falhou.
PUBLICO int voz_fala(Voz *v, int64_t *ids, int quantos, float solto, float dura, float largura,
                     float **saida, char *erro, int cabe) {
  const OrtApi *api = v->api;
  int64_t tamanho = quantos, forma[2] = {1, quantos}, um = 1, tres = 3;
  float escalas[3] = {solto, dura, largura};
  OrtValue *entra[3] = {0}, *sai = NULL;
  OrtTensorTypeAndShapeInfo *info = NULL;
  const char *nomes[3] = {"input", "input_lengths", "scales"}, *nome = "output";
  size_t n = 0;
  float *dados = NULL;
  int ruim =
      falhou(api, api->CreateTensorWithDataAsOrtValue(v->memoria, ids, sizeof(int64_t) * (size_t)quantos, forma, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &entra[0]), erro, cabe) ||
      falhou(api, api->CreateTensorWithDataAsOrtValue(v->memoria, &tamanho, sizeof tamanho, &um, 1, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &entra[1]), erro, cabe) ||
      falhou(api, api->CreateTensorWithDataAsOrtValue(v->memoria, escalas, sizeof escalas, &tres, 1, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &entra[2]), erro, cabe) ||
      falhou(api, api->Run(v->sessao, NULL, nomes, (const OrtValue *const *)entra, 3, &nome, 1, &sai), erro, cabe) ||
      falhou(api, api->GetTensorTypeAndShape(sai, &info), erro, cabe) ||
      falhou(api, api->GetTensorShapeElementCount(info, &n), erro, cabe) ||
      falhou(api, api->GetTensorMutableData(sai, (void **)&dados), erro, cabe);
  if (!ruim) {
    *saida = malloc(n ? n * sizeof(float) : 1);
    if (*saida) memcpy(*saida, dados, n * sizeof(float));
    else { escreve(erro, cabe, "sem memória"); ruim = 1; }
  }
  if (info) api->ReleaseTensorTypeAndShapeInfo(info);
  if (sai) api->ReleaseValue(sai);
  for (int i = 0; i < 3; i++) if (entra[i]) api->ReleaseValue(entra[i]);
  return ruim ? -1 : (int)n;
}

PUBLICO void voz_solta(float *saida) { free(saida); }
