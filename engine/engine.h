// Small C interface over llama.cpp for a single ChatML conversation.
#pragma once
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct engine engine;

typedef struct {
    int    prompt_tokens;
    double prompt_ms;
    int    gen_tokens;
    double gen_ms;
    int    context_used;
    int    context_size;
} engine_stats;

typedef enum {
    ENGINE_OK = 0,
    ENGINE_CANCELLED = 1,
    ENGINE_TOO_LONG = 2, // the message does not fit in the context
    ENGINE_FAILED = 3,
} engine_result;

// Receives complete UTF-8 text.
typedef void (*engine_text_fn)(const char * text, void * user_data);

engine * engine_load(const char * model_path, int n_ctx, int n_threads);
void     engine_free(engine * e);

// Forget the conversation.
void engine_reset(engine * e);
void engine_set_threads(engine * e, int n_threads);

// Runs one turn. Blocks until the reply ends. The conversation is kept.
engine_result engine_chat(engine * e, const char * message, int max_tokens,
                          engine_text_fn on_text, void * user_data, engine_stats * stats);

// Safe to call from any thread. Stops the engine_chat call in progress.
void engine_cancel(engine * e);
// Call before queueing engine_chat, so that a cancel sent early is not lost.
void engine_clear_cancel(engine * e);

#ifdef __cplusplus
}
#endif
