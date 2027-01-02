#include "kinnee_stt_shim.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "whisper.h"

/* whisper.cpp v1.7.6 (пин в CMakeLists.txt), MIT license.
 * Copyright (c) 2023-2024 The ggml authors (github.com/ggml-org/whisper.cpp).
 *
 * API v1.7.6: abort-колбэк живёт в whisper_full_params (не отдельной
 * функцией); вероятности сегмента - среднее по токенам
 * (whisper_full_get_token_p); таблица языков - whisper_lang_max_id()+1.
 */

struct kinnee_stt_ctx {
  struct whisper_context* whisper;
};

static volatile int g_abort = 0;

static bool shim_abort_callback(void* user_data) {
  (void)user_data;
  return g_abort != 0;
}

kinnee_stt_ctx* kinnee_stt_init(const char* model_path) {
  if (model_path == NULL) return NULL;
  struct whisper_context_params params = whisper_context_default_params();
  params.use_gpu = false; /* v1 — CPU-only (дизайн D3) */
  struct whisper_context* w =
      whisper_init_from_file_with_params(model_path, params);
  if (w == NULL) return NULL;
  kinnee_stt_ctx* ctx = (kinnee_stt_ctx*)malloc(sizeof(kinnee_stt_ctx));
  if (ctx == NULL) {
    whisper_free(w);
    return NULL;
  }
  ctx->whisper = w;
  return ctx;
}

void kinnee_stt_free(kinnee_stt_ctx* ctx) {
  if (ctx == NULL) return;
  whisper_free(ctx->whisper);
  free(ctx);
}

void kinnee_stt_abort_set(int flag) { g_abort = flag ? 1 : 0; }

static int64_t now_ms(void) {
  struct timespec ts;
#if defined(CLOCK_MONOTONIC)
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
#else
  return 0;
#endif
}

int kinnee_stt_lang_detect(kinnee_stt_ctx* ctx, const float* pcm, int n,
                           int threads, float* p_ru, float* p_en) {
  if (ctx == NULL || ctx->whisper == NULL || pcm == NULL || n <= 0) return -1;
  const int max_id = whisper_lang_max_id();
  float* probs = (float*)malloc((max_id + 1) * sizeof(float));
  if (probs == NULL) return -1;
  const int id = whisper_lang_auto_detect(ctx->whisper, 0, threads, probs);
  const int ru = whisper_lang_id("ru");
  const int en = whisper_lang_id("en");
  int rc = -1;
  if (id >= 0 && ru >= 0 && ru <= max_id && en >= 0 && en <= max_id) {
    if (p_ru != NULL) *p_ru = probs[ru];
    if (p_en != NULL) *p_en = probs[en];
    rc = 0;
  }
  free(probs);
  return rc;
}

int kinnee_stt_full(kinnee_stt_ctx* ctx, const float* pcm, int n, int lang_id,
                    int threads, float no_speech_thold, int64_t* out_ms) {
  if (ctx == NULL || ctx->whisper == NULL || pcm == NULL || n <= 0) return -1;
  g_abort = 0;
  struct whisper_full_params params =
      whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
  params.n_threads = threads > 0 ? threads : 1;
  params.no_context = true;
  params.single_segment = false;
  params.translate = false;
  params.no_speech_thold = no_speech_thold;
  params.greedy.best_of = 1;
  params.language = lang_id >= 0 ? whisper_lang_str(lang_id) : "auto";
  /* Отмена (D9): процесс-глобальный флаг шима через колбэк whisper_full. */
  params.abort_callback = shim_abort_callback;
  params.abort_callback_user_data = NULL;
  const int64_t t0 = now_ms();
  const int rc = whisper_full(ctx->whisper, params, pcm, n);
  const int64_t t1 = now_ms();
  if (out_ms != NULL) *out_ms = t1 - t0;
  if (g_abort != 0) return -2;
  return rc == 0 ? 0 : -1;
}

int kinnee_stt_n_segments(kinnee_stt_ctx* ctx) {
  if (ctx == NULL || ctx->whisper == NULL) return 0;
  return whisper_full_n_segments(ctx->whisper);
}

const char* kinnee_stt_seg_text(kinnee_stt_ctx* ctx, int i) {
  if (ctx == NULL || ctx->whisper == NULL) return "";
  return whisper_full_get_segment_text(ctx->whisper, i);
}

int64_t kinnee_stt_seg_t0(kinnee_stt_ctx* ctx, int i) {
  if (ctx == NULL || ctx->whisper == NULL) return 0;
  return (int64_t)whisper_full_get_segment_t0(ctx->whisper, i) * 10;
}

int64_t kinnee_stt_seg_t1(kinnee_stt_ctx* ctx, int i) {
  if (ctx == NULL || ctx->whisper == NULL) return 0;
  return (int64_t)whisper_full_get_segment_t1(ctx->whisper, i) * 10;
}

/* Уверенность сегмента: среднее p по токенам (v1.7.6 не отдаёт
 * avg_logprob сегмента публично; exp(avg_logprob) ≈ среднее exp(logprob)). */
float kinnee_stt_seg_p(kinnee_stt_ctx* ctx, int i) {
  if (ctx == NULL || ctx->whisper == NULL) return 0.0f;
  const int n_tokens = whisper_full_n_tokens(ctx->whisper, i);
  if (n_tokens <= 0) return 0.0f;
  double sum = 0.0;
  for (int t = 0; t < n_tokens; t++) {
    sum += exp((double)whisper_full_get_token_p(ctx->whisper, i, t));
  }
  return (float)(sum / n_tokens);
}

int kinnee_stt_lang_id(const char* code) {
  if (code == NULL) return -1;
  return whisper_lang_id(code);
}
