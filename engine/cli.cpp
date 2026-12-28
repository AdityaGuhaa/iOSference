// Mac test harness.
//   engine-cli model.gguf N_CTX "message" ["message" ...]
#include "engine.h"
#include <cstdio>
#include <cstdlib>

int main(int argc, char ** argv) {
    if (argc < 4) { fprintf(stderr, "usage: %s model.gguf n_ctx message...\n", argv[0]); return 2; }
    engine * e = engine_load(argv[1], atoi(argv[2]), 4);
    if (!e) { fprintf(stderr, "load failed\n"); return 1; }
    int status = 0;
    for (int i = 3; i < argc; ++i) {
        engine_stats s;
        printf("\n> %.200s\n", argv[i]);
        const engine_result r = engine_chat(e, argv[i], 160,
            [](const char * t, void *) { fputs(t, stdout); fflush(stdout); }, nullptr, &s);
        printf("\n[result %d | prompt %d tok, %.1f tok/s | reply %d tok, %.1f tok/s | context %d/%d]\n", r,
               s.prompt_tokens, s.prompt_ms > 0 ? s.prompt_tokens * 1000 / s.prompt_ms : 0,
               s.gen_tokens, s.gen_ms > 0 ? s.gen_tokens * 1000 / s.gen_ms : 0, s.context_used, s.context_size);
        if (r == ENGINE_FAILED) status = 1;
    }
    engine_free(e);
    return status;
}
