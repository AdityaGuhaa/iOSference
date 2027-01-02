// Behaviour checks: engine-test model.gguf state-file [vision.gguf picture]
// Set ENGINE_CPU to keep it off the GPU.
#include "engine.h"
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <thread>
#include <vector>

static int failures = 0;
static void check(bool ok, const char * what) { printf("%s  %s\n", ok ? "PASS" : "FAIL", what); if (!ok) failures++; }

struct reply { engine_result result; engine_stats stats; std::string text; };
static reply ask(engine * e, const std::string & m, int max = 60, int stop_after = 0, const char * image = nullptr, bool keep = false) {
    struct ctx { engine * e; int left; std::string text; } c{e, stop_after, ""};
    reply r; engine_clear_cancel(e);
    const engine_message message{m.c_str(), &image, image ? 1 : 0, keep || image};
    r.result = engine_chat(e, &message, max, [](const char * t, void * u) {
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
    const bool gpu = engine_gpu_available() && !getenv("ENGINE_CPU");
    printf("      running on the %s\n", gpu ? "GPU" : "CPU");
    engine * e = engine_load(argv[1], 8192, 4, gpu);
    if (!e) { puts("load failed"); return 1; }
    const std::string q1 = "The locker code is 7342. Reply with OK.", ask_code = "What is the locker code? Reply with the number only.";

    const reply first = ask(e, q1);
    check(first.stats.context_size == 8192, "context is 8192 tokens");
    check(engine_save(e, state), "saves memory");
    const engine_message qs[] = {{q1.c_str(), nullptr, 0, false}};
    const char * as[] = {first.text.c_str()};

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

    r = ask(e, "Count from 1 to 60, separated by commas.", 200, 5);
    check(r.result == ENGINE_CANCELLED, "stops mid reply");
    std::string filler;
    for (int i = 0; i < 90; ++i) filler += "The river bends past the old mill where the miller counts sacks of grain. ";
    filler += "Summarise that in one sentence.";
    std::thread t([&] { std::this_thread::sleep_for(std::chrono::milliseconds(300)); engine_cancel(e); });
    r = ask(e, filler, 20); t.join();
    check(r.result == ENGINE_CANCELLED && r.stats.gen_tokens == 0, "stops while reading");
    check(has(ask(e, ask_code), "7342"), "remembers after a stopped message");

    // Leaving the app: the GPU must go quiet, and the reply must carry on afterwards.
    {
        struct watch { std::atomic<int> pieces{0}; } w;
        engine_restore(e, nullptr, nullptr, 0, nullptr); // a fresh chat reliably gets a long reply
        engine_clear_cancel(e);
        const engine_message count{"Count from 1 to 40, separated by commas.", nullptr, 0, false};
        engine_stats stats; engine_result result = ENGINE_FAILED;
        std::thread reply_thread([&] { result = engine_chat(e, &count, 200, [](const char *, void * u) { ((watch *) u)->pieces++; }, &w, &stats); });
        while (w.pieces < 5) std::this_thread::sleep_for(std::chrono::milliseconds(1));
        engine_pause();
        std::this_thread::sleep_for(std::chrono::milliseconds(50)); // the finished step may still be reported
        const int at_pause = w.pieces;
        std::this_thread::sleep_for(std::chrono::milliseconds(600));
        const int later = w.pieces;
        check(gpu ? later <= at_pause + 1 : later > at_pause, gpu ? "pauses while the app is away" : "carries on while the app is away");
        engine_resume();
        reply_thread.join();
        check(result == ENGINE_OK && w.pieces > later, "finishes the reply after the app is back");

        engine_restore(e, qs, as, 1, nullptr);
        engine_pause();
        check(engine_warm(e) == (gpu ? ENGINE_CANCELLED : ENGINE_OK), "never waits to warm up while the app is away");
        std::thread stopper([&] { std::this_thread::sleep_for(std::chrono::milliseconds(200)); engine_cancel(e); });
        r = ask(e, "Count from 1 to 60, separated by commas.", 200);
        stopper.join();
        check(r.result == ENGINE_CANCELLED, "stops while paused");
        engine_resume();
        check(has(ask(e, ask_code), "7342"), "remembers after a pause");
    }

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

    // A document must survive when a long chat drops its oldest turns.
    engine_restore(e, nullptr, nullptr, 0, nullptr);
    std::string doc = "[Document: plan.txt]\n";
    for (int i = 0; i < 110; ++i) doc += "The river bends past the old mill where the miller counts sacks of grain. ";
    doc += "The project name is Bluebird.\n[End of document]\n\nReply with OK.";
    ask(e, doc, 10, 0, nullptr, true);
    bool fits = true;
    for (int i = 0; i < 8; ++i) {
        fits &= ask(e, filler.substr(filler.size() / 3) + " Reply with OK.", 10).result == ENGINE_OK;
        engine_clear_cancel(e); engine_warm(e);
    }
    check(fits && has(ask(e, "What is the project name in the document? One word."), "Bluebird"), "keeps the document when old turns are dropped");

    const std::string mixed = "naïve café 日本語 🌧️ end";
    for (int n = 1; n < 12; ++n) {
        const std::string cut = mixed.substr(0, engine_fit(e, mixed.c_str(), n));
        if ((cut.size() < mixed.size() && ((unsigned char) mixed[cut.size()] & 0xC0) == 0x80)) { check(false, "cuts text between characters"); break; }
        if (n == 11) check(engine_fit(e, mixed.c_str(), 1000) == (int) mixed.size(), "cuts text between characters");
    }

    if (argc >= 5) { // vision file, picture of a red circle with the word TIGER
        const char * picture = argv[4];
        engine_restore(e, nullptr, nullptr, 0, nullptr);
        check(ask(e, "Describe this.", 20, 0, picture).result == ENGINE_NO_VISION, "says when images are not available");
        engine_set_vision(e, argv[3]);
        const std::string look = "What shape is in this picture, and what colour is it?";
        reply seen = ask(e, look, 40, 0, picture);
        check(has(seen, "ircle") && (has(seen, "red") || has(seen, "Red")), "sees a picture");
        check(engine_save(e, state), "saves a chat with a picture");
        reply word = ask(e, "What word is written in it?", 30);
        check(has(word, "TIGER") || has(word, "Tiger"), "answers more questions about it");

        const engine_message pq[] = {{look.c_str(), &picture, 1, true}};
        const char * pa[] = {seen.text.c_str()};
        check(engine_restore(e, pq, pa, 1, state), "reopens a chat with a picture");
        word = ask(e, "What word is written in it?", 30);
        check((has(word, "TIGER") || has(word, "Tiger")) && word.stats.prompt_tokens < 30, "still knows the picture");
        engine_restore(e, pq, pa, 1, nullptr);
        word = ask(e, "What word is written in it?", 30);
        check((has(word, "TIGER") || has(word, "Tiger")) && word.stats.prompt_tokens > 100, "looks at the picture again when needed");
        check(ask(e, "Describe this.", 20, 0, "/nonexistent.jpg").result == ENGINE_FAILED, "reports an unreadable picture");
        check(has(ask(e, "What word is written in the picture?", 30), "IGER") , "still works after an unreadable picture");
    }
    engine_free(e); remove(state);
    printf("%d failures\n", failures);
    return failures != 0;
}
