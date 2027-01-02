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
    ENGINE_NO_VISION = 4, // the message has images but no usable vision file is set
} engine_result;

typedef struct {
    const char * text;
    const char * const * images; // paths of JPEG or PNG files
    int n_images;
    bool keep; // holds an attachment: remember it when older turns are dropped
} engine_message;

// Receives complete UTF-8 text.
typedef void (*engine_text_fn)(const char * text, void * user_data);

// Whether this device has a GPU that llama.cpp can use well.
bool     engine_gpu_available(void);
// Optional. Does the one-off setup that engine_load would otherwise do. On a GPU this takes many
// seconds the first time after installing, because iOS has to compile the GPU code.
void     engine_prepare(void);
// Runs on the GPU if use_gpu is set and the device has a suitable one, otherwise on the CPU.
engine * engine_load(const char * model_path, int n_ctx, int n_threads, bool use_gpu);
void     engine_free(engine * e);

// Sets the file that lets the model see images, or NULL. It is only held in memory while an image is read.
void engine_set_vision(engine * e, const char * vision_path);

// Rewrites a 16-bit vision file with 8-bit weights: half the size, and much faster on the A12.
bool engine_shrink_vision(const char * from, const char * to);

// Replaces the conversation with n earlier turns. If state_path holds the memory saved
// for exactly these turns it is loaded, otherwise the turns are read again when needed.
// Pass n = 0 to start a new conversation. Returns true if the saved memory was used.
bool engine_restore(engine * e, const engine_message * messages, const char * const * replies, int n, const char * state_path);
// Saves the model's memory of the conversation. Returns false if there is nothing to save.
bool engine_save(engine * e, const char * state_path);
// Does slow work ahead of the next message: reads restored turns, or drops the oldest
// turns when the context is nearly full.
engine_result engine_warm(engine * e);
void engine_set_threads(engine * e, int n_threads);

// Runs one turn. Blocks until the reply ends. The conversation is kept.
engine_result engine_chat(engine * e, const engine_message * message, int max_tokens,
                          engine_text_fn on_text, void * user_data, engine_stats * stats);

// Length in bytes of the longest start of text that fits in max_tokens.
int engine_fit(engine * e, const char * text, int max_tokens);

// Safe to call from any thread. How much of the current input has been read, from 0 to 1.
float engine_progress(engine * e);
// iOS does not allow GPU work in the background. engine_pause returns once the step in progress
// is finished, which takes about a second at most. A reply then waits for engine_resume, and
// engine_warm gives up. Engines on the CPU carry on. Both are safe to call from any thread.
void engine_pause(void);
void engine_resume(void);
// Safe to call from any thread. Stops the engine_chat call in progress.
void engine_cancel(engine * e);
// Call before queueing engine_chat, so that a cancel sent early is not lost.
void engine_clear_cancel(engine * e);

#ifdef __cplusplus
}
#endif
