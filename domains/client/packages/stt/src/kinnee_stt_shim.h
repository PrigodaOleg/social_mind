#ifndef KINNEE_STT_SHIM_H
#define KINNEE_STT_SHIM_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Тонкий C-шим над whisper.cpp (MIT, https://github.com/ggml-org/whisper.cpp).
 *
 * Зачем шим: полная структура whisper_full_params зависит от версии
 * whisper.cpp (раскладка полей меняется между релизами) — байндинг из Dart
 * напрямую по структуре хрупок. Шим прячет структуру: Dart передаёт только
 * скаляры. Отмена — процесс-глобальный флаг: whisper_full возвращает ошибку,
 * воркер-изолят сам освобождает контекст (isolate.kill утечки не даёт).
 */

typedef struct kinnee_stt_ctx kinnee_stt_ctx;

/* Открыть модель ggml по пути. NULL — ошибка (файл бит/не читается). */
kinnee_stt_ctx* kinnee_stt_init(const char* model_path);

/* Освободить контекст (и контекст модели ~190-560 МБ RSS). */
void kinnee_stt_free(kinnee_stt_ctx* ctx);

/* Процесс-глобальный флаг отмены: 1 — текущий whisper_full прерывается. */
void kinnee_stt_abort_set(int flag);

/* Ограниченный детект языка: whisper_lang_auto_detect по первым 30 с,
 * наружу только p_ru и p_en (whisper_lang_id("ru"/"en")).
 * Возвращает 0 — успех, -1 — ошибка (мало аудио/внутренняя). */
int kinnee_stt_lang_detect(kinnee_stt_ctx* ctx, const float* pcm, int n,
                           int threads, float* p_ru, float* p_en);

/* Расшифровка с ПРИНУДИТЕЛЬНЫМ языком (lang_id из kinnee_stt_lang_id).
 * Полный автодетект whisper_full не используется (дизайн 2.8).
 * out_ms — время whisper_full, мс. 0 — успех, -1 — ошибка,
 * -2 — прервано (abort флаг). */
int kinnee_stt_full(kinnee_stt_ctx* ctx, const float* pcm, int n, int lang_id,
                    int threads, float no_speech_thold, int64_t* out_ms);

int kinnee_stt_n_segments(kinnee_stt_ctx* ctx);

/* Текст сегмента (UTF-8, указатель живёт до следующего вызова над ctx). */
const char* kinnee_stt_seg_text(kinnee_stt_ctx* ctx, int i);

/* Границы сегмента в мс (whisper хранит десятки мс — шим умножает на 10). */
int64_t kinnee_stt_seg_t0(kinnee_stt_ctx* ctx, int i);
int64_t kinnee_stt_seg_t1(kinnee_stt_ctx* ctx, int i);

/* Уверенность сегмента exp(avg_logprob). */
float kinnee_stt_seg_p(kinnee_stt_ctx* ctx, int i);

/* id языка whisper по коду ('ru', 'en'); -1 — неизвестен. */
int kinnee_stt_lang_id(const char* code);

#ifdef __cplusplus
}
#endif

#endif /* KINNEE_STT_SHIM_H */
