#include "engine.h"
#include "llama.h"

#include <algorithm>
#include <atomic>
#include <cstdio>
#include <mutex>
#include <string>
#include <vector>

using tokens = std::vector<llama_token>;

namespace {

constexpr int BATCH = 256;
// Room kept free for the reply when a message is added.
constexpr int REPLY_RESERVE = 512;

// Qwen3.5 answers directly when the think block is already closed.
const char * USER_OPEN = "<|im_start|>user\n";
const char * REPLY_OPEN = "<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n";
const char * TURN_CLOSE = "<|im_end|>\n";

// Length of the prefix of s that ends on a complete UTF-8 character.
size_t complete_utf8(const std::string & s) {
    size_t i = s.size();
    for (int back = 0; i > 0 && back < 4; ++back) {
        const unsigned char c = s[--i];
        if ((c & 0xC0) == 0x80) continue; // continuation byte
        const size_t need = c < 0x80 ? 1 : (c >> 5) == 0x6 ? 2 : (c >> 4) == 0xE ? 3 : (c >> 3) == 0x1E ? 4 : 1;
        return i + need <= s.size() ? s.size() : i;
    }
    return s.size();
}

} // namespace

struct engine {
    llama_model * model = nullptr;
    llama_context * ctx = nullptr;
    llama_sampler * sampler = nullptr;
    const llama_vocab * vocab = nullptr;

    // The model has recurrent layers, so its memory cannot be rewound to an earlier
    // token. Tokens are only appended; anything else replays recent turns from here.
    std::vector<tokens> turns;
    int n_past = 0;
    bool needs_replay = false;
    std::atomic<bool> cancel{false};

    tokens tokenize(const std::string & text, bool special) const {
        tokens out(text.size() + 8);
        const int n = llama_tokenize(vocab, text.data(), (int) text.size(), out.data(), (int) out.size(), false, special);
        out.resize(std::max(n, 0));
        return out;
    }

    std::string piece(llama_token t) const {
        std::string out(64, '\0');
        int n = llama_token_to_piece(vocab, t, out.data(), (int) out.size(), 0, false);
        if (n < 0) {
            out.resize(-n);
            n = llama_token_to_piece(vocab, t, out.data(), (int) out.size(), 0, false);
        }
        out.resize(std::max(n, 0));
        return out;
    }

    void clear_memory() {
        llama_memory_clear(llama_get_memory(ctx), true);
        n_past = 0;
        needs_replay = false;
    }

    engine_result feed(tokens & t) {
        for (size_t i = 0; i < t.size(); i += BATCH) {
            if (cancel) return ENGINE_CANCELLED;
            const int n = (int) std::min<size_t>(BATCH, t.size() - i);
            if (llama_decode(ctx, llama_batch_get_one(t.data() + i, n)) != 0) return ENGINE_FAILED;
            n_past += n;
        }
        return ENGINE_OK;
    }
};

engine * engine_load(const char * path, int n_ctx, int n_threads) {
    static std::once_flag once;
    std::call_once(once, [] {
        llama_log_set([](ggml_log_level level, const char * text, void *) {
            if (level >= GGML_LOG_LEVEL_WARN && level != GGML_LOG_LEVEL_CONT) fputs(text, stderr);
        }, nullptr);
        llama_backend_init();
    });

    auto * e = new engine;

    auto mp = llama_model_default_params();
    mp.n_gpu_layers = 0;
    mp.load_mode = LLAMA_LOAD_MODE_MMAP; // weights stay file-backed, which iOS can evict
    e->model = llama_model_load_from_file(path, mp);
    if (!e->model) { engine_free(e); return nullptr; }
    e->vocab = llama_model_get_vocab(e->model);

    auto cp = llama_context_default_params();
    cp.n_ctx = n_ctx;
    cp.n_batch = BATCH;
    cp.n_ubatch = BATCH;
    cp.n_seq_max = 1;
    cp.n_threads = n_threads;
    cp.n_threads_batch = n_threads;
    e->ctx = llama_init_from_model(e->model, cp);
    if (!e->ctx) { engine_free(e); return nullptr; }

    e->sampler = llama_sampler_chain_init(llama_sampler_chain_default_params());
    llama_sampler_chain_add(e->sampler, llama_sampler_init_penalties(llama_vocab_n_tokens(e->vocab), 256, 1.0f, 0.0f, 1.5f));
    llama_sampler_chain_add(e->sampler, llama_sampler_init_top_k(20));
    llama_sampler_chain_add(e->sampler, llama_sampler_init_top_p(0.8f, 1));
    llama_sampler_chain_add(e->sampler, llama_sampler_init_temp(0.7f));
    llama_sampler_chain_add(e->sampler, llama_sampler_init_dist(LLAMA_DEFAULT_SEED));
    return e;
}

void engine_free(engine * e) {
    if (!e) return;
    if (e->sampler) llama_sampler_free(e->sampler);
    if (e->ctx) llama_free(e->ctx);
    if (e->model) llama_model_free(e->model);
    delete e;
}

void engine_reset(engine * e) {
    e->turns.clear();
    e->clear_memory();
}

void engine_set_threads(engine * e, int n) { llama_set_n_threads(e->ctx, n, n); }
void engine_cancel(engine * e) { e->cancel = true; }
void engine_clear_cancel(engine * e) { e->cancel = false; }

engine_result engine_chat(engine * e, const char * message, int max_tokens,
                          engine_text_fn on_text, void * user_data, engine_stats * stats) {
    const int n_ctx = (int) llama_n_ctx(e->ctx);
    *stats = {};
    stats->context_size = n_ctx;

    // The message is tokenized without special tokens, so typed markers stay plain text.
    tokens turn = e->tokenize(USER_OPEN, true);
    const tokens body = e->tokenize(message, false);
    const tokens open = e->tokenize(REPLY_OPEN, true);
    turn.insert(turn.end(), body.begin(), body.end());
    turn.insert(turn.end(), open.begin(), open.end());
    const int turn_size = (int) turn.size();
    if (turn_size + REPLY_RESERVE > n_ctx) return ENGINE_TOO_LONG;

    tokens input;
    if (e->needs_replay || e->n_past + turn_size + REPLY_RESERVE > n_ctx) {
        // Keep the newest turns that fit in half of the context.
        size_t first = e->turns.size();
        int kept = turn_size;
        while (first > 0 && kept + (int) e->turns[first - 1].size() <= n_ctx / 2) {
            kept += (int) e->turns[--first].size();
        }
        e->turns.erase(e->turns.begin(), e->turns.begin() + first);
        e->clear_memory();
        for (const auto & t : e->turns) input.insert(input.end(), t.begin(), t.end());
    } else if (!e->turns.empty()) {
        // The end marker of the last reply was never fed to the model.
        input = e->tokenize(TURN_CLOSE, true);
    }
    input.insert(input.end(), turn.begin(), turn.end());

    const int64_t t0 = llama_time_us();
    const engine_result fed = e->feed(input);
    if (fed != ENGINE_OK) {
        e->needs_replay = true;
        return fed;
    }
    llama_synchronize(e->ctx);
    const int64_t t1 = llama_time_us();
    stats->prompt_tokens = (int) input.size();
    stats->prompt_ms = (t1 - t0) / 1000.0;

    llama_sampler_reset(e->sampler);
    engine_result result = ENGINE_OK;
    std::string pending;
    while (stats->gen_tokens < max_tokens && e->n_past < n_ctx) {
        if (e->cancel) { result = ENGINE_CANCELLED; break; }
        llama_token t = llama_sampler_sample(e->sampler, e->ctx, -1);
        if (llama_vocab_is_eog(e->vocab, t)) break;

        if (llama_decode(e->ctx, llama_batch_get_one(&t, 1)) != 0) {
            e->needs_replay = true;
            result = ENGINE_FAILED;
            break;
        }
        e->n_past++;
        stats->gen_tokens++;
        turn.push_back(t);

        pending += e->piece(t);
        const size_t n = complete_utf8(pending);
        if (n > 0) {
            on_text(pending.substr(0, n).c_str(), user_data);
            pending.erase(0, n);
        }
    }
    stats->gen_ms = (llama_time_us() - t1) / 1000.0;
    stats->context_used = e->n_past;

    const tokens close = e->tokenize(TURN_CLOSE, true);
    turn.insert(turn.end(), close.begin(), close.end());
    e->turns.push_back(std::move(turn));
    return result;
}
