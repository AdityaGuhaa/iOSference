// Behaviour checks: engine-test model.gguf state-file
#include "engine.h"
#include <chrono>
#include <cstdio>
#include <string>
#include <thread>
#include <vector>

static int failures = 0;
static void check(bool ok, const char * what) { printf("%s  %s\n", ok ? "PASS" : "FAIL", what); if (!ok) failures++; }

struct reply { engine_result result; engine_stats stats; std::string text; };
static reply ask(engine * e, const std::string & m, int max = 60, int stop_after = 0) {
    struct ctx { engine * e; int left; std::string text; } c{e, stop_after, ""};
    reply r; engine_clear_cancel(e);
    r.result = engine_chat(e, m.c_str(), max, [](const char * t, void * u) {
        auto * c = (ctx *) u; c->text += t; if (--c->left == 0) engine_cancel(c->e); }, &c, &r.stats);
    r.text = c.text;
    printf("      [%d] prompt %d, reply %d, context %d: %.110s\n", r.result, r.stats.prompt_tokens, r.stats.gen_tokens, r.stats.context_used, r.text.c_str());
    return r;
}
static bool has(const reply & r, const char * s) { return r.text.find(s) != std::string::npos; }

int main(int argc, char ** argv) {
    if (argc < 3) return 2;
    const char * state = argv[2];
    remove(state);
    engine * e = engine_load(argv[1], 8192, 4);
    if (!e) { puts("load failed"); return 1; }
    const std::string q1 = "The locker code is 7342. Reply with OK.", ask_code = "What is the locker code? Reply with the number only.";

    const reply first = ask(e, q1);
    check(first.stats.context_size == 8192, "context is 8192 tokens");
    check(engine_save(e, state), "saves memory");
    const char * qs[] = {q1.c_str()}, * as[] = {first.text.c_str()};

    engine_restore(e, nullptr, nullptr, 0, nullptr);
    check(!engine_save(e, state), "does not save an empty chat over a saved one");
    check(!has(ask(e, ask_code), "7342"), "a new chat knows nothing about the old one");

    check(engine_restore(e, qs, as, 1, state), "reopens from saved memory");
    reply r = ask(e, ask_code);
    check(has(r, "7342") && r.stats.prompt_tokens < 30, "remembers, without reading the chat again");

    check(!engine_restore(e, qs, as, 1, "/nonexistent"), "missing saved memory falls back");
    engine_clear_cancel(e);
    check(engine_warm(e) == ENGINE_OK, "reads the chat again");
    r = ask(e, ask_code);
    check(has(r, "7342") && r.stats.prompt_tokens < 30, "remembers after reading again");

    FILE * f = fopen(state, "wb"); fputs("damaged", f); fclose(f);
    check(!engine_restore(e, qs, as, 1, state), "damaged saved memory falls back");
    check(has(ask(e, ask_code), "7342"), "remembers after a damaged file");
    int right = 0;
    for (int i = 0; i < 5; ++i) { engine_restore(e, qs, as, 1, state); right += has(ask(e, ask_code), "7342"); }
    check(right == 5, "remembers after a damaged file, 5 times of 5");

    r = ask(e, "Count from 1 to 60, separated by commas.", 200, 12);
    check(r.result == ENGINE_CANCELLED, "stops mid reply");
    std::string filler;
    for (int i = 0; i < 90; ++i) filler += "The river bends past the old mill where the miller counts sacks of grain. ";
    filler += "Summarise that in one sentence.";
    std::thread t([&] { std::this_thread::sleep_for(std::chrono::milliseconds(300)); engine_cancel(e); });
    r = ask(e, filler, 20); t.join();
    check(r.result == ENGINE_CANCELLED && r.stats.gen_tokens == 0, "stops while reading");
    check(has(ask(e, ask_code), "7342"), "remembers after a stopped message");

    int peak = 0; bool ok = true;
    for (int i = 0; i < 6; ++i) { r = ask(e, filler, 30); ok &= r.result == ENGINE_OK; peak = std::max(peak, r.stats.context_used); }
    check(ok && peak > 6000 && peak <= 8192, "fills the context, then drops the oldest turns");
    engine_clear_cancel(e);
    engine_warm(e);
    r = ask(e, "What does the miller count? Two words.");
    check(r.result == ENGINE_OK && r.stats.prompt_tokens < 40, "trimming ahead of time keeps the next message quick");

    std::string huge; for (int i = 0; i < 9000; ++i) huge += "word ";
    check(ask(e, huge).result == ENGINE_TOO_LONG, "refuses a message larger than the context");
    check(ask(e, "Reply with the word yes.").result == ENGINE_OK, "still works afterwards");
    engine_free(e); remove(state);
    printf("%d failures\n", failures);
    return failures != 0;
}
