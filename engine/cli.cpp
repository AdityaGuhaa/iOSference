// Mac test harness.
//   engine-cli model.gguf N_CTX "message" ["message" ...]
//   engine-cli shrink vision-f16.gguf vision-q8.gguf
//   Set ENGINE_CPU to keep it off the GPU.
//   Arguments that start with @ are images for the next message; =file sets the vision file.
#include "engine.h"
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

int main(int argc, char ** argv) {
    if (argc == 4 && std::string(argv[1]) == "shrink") return engine_shrink_vision(argv[2], argv[3]) ? 0 : 1;
    if (argc < 4) { fprintf(stderr, "usage: %s model.gguf n_ctx message...\n", argv[0]); return 2; }
    engine * e = engine_load(argv[1], atoi(argv[2]), 4, !getenv("ENGINE_CPU"));
    if (!e) { fprintf(stderr, "load failed\n"); return 1; }
    int status = 0;
    std::vector<const char *> images;
    for (int i = 3; i < argc; ++i) {
        if (argv[i][0] == '=') { engine_set_vision(e, argv[i] + 1); continue; }
        if (argv[i][0] == '@') { images.push_back(argv[i] + 1); continue; }
        engine_stats s;
        const engine_message m{argv[i], images.data(), (int) images.size(), !images.empty()};
        printf("\n> %.200s\n", argv[i]);
        const engine_result r = engine_chat(e, &m, 160,
            [](const char * t, void *) { fputs(t, stdout); fflush(stdout); }, nullptr, &s);
        printf("\n[result %d | prompt %d tok, %.1f s | reply %d tok, %.1f tok/s | context %d/%d]\n", r,
               s.prompt_tokens, s.prompt_ms / 1000,
               s.gen_tokens, s.gen_ms > 0 ? s.gen_tokens * 1000 / s.gen_ms : 0, s.context_used, s.context_size);
        images.clear();
        if (r != ENGINE_OK) status = 1;
    }
    engine_free(e);
    return status;
}
