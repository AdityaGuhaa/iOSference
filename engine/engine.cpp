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
// engine_warm trims the conversation when less than this is left.
constexpr int WARM_RESERVE = 1536;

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
    tokens fed; // everything the model's memory holds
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
        fed.clear();
        needs_replay = false;
    }

    int n_past() const { return (int) fed.size(); }

    tokens open_turn(const char * message) const {
        // The message is tokenized without special tokens, so typed markers stay plain text.
        tokens turn = tokenize(USER_OPEN, true);
        const tokens body = tokenize(message, false);
        const tokens open = tokenize(REPLY_OPEN, true);
        turn.insert(turn.end(), body.begin(), body.end());
        turn.insert(turn.end(), open.begin(), open.end());
        return turn;
    }

    // Clears the memory and returns the newest turns that fit in a quarter of the
    // context, ready to be read again. Older turns are forgotten.
    tokens begin_replay() {
        const int limit = (int) llama_n_ctx(ctx) / 4;
        size_t first = turns.size();
        int kept = 0;
        while (first > 0 && kept + (int) turns[first - 1].size() <= limit) kept += (int) turns[--first].size();
        turns.erase(turns.begin(), turns.begin() + first);
        clear_memory();
        tokens out;
        for (const auto & t : turns) out.insert(out.end(), t.begin(), t.end());
        return out;
    }

    engine_result feed(tokens & t) {
        for (size_t i = 0; i < t.size(); i += BATCH) {
            if (cancel) return ENGINE_CANCELLED;
            const int n = (int) std::min<size_t>(BATCH, t.size() - i);
            if (llama_decode(ctx, llama_batch_get_one(t.data() + i, n)) != 0) return ENGINE_FAILED;
            fed.insert(fed.end(), t.begin() + i, t.begin() + i + n);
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

bool engine_restore(engine * e, const char * const * messages, const char * const * replies, int n, const char * path) {
    e->turns.clear();
    e->clear_memory();
    const tokens close = e->tokenize(TURN_CLOSE, true);
    for (int i = 0; i < n; ++i) {
        tokens turn = e->open_turn(messages[i]);
        const tokens reply = e->tokenize(replies[i], false);
        turn.insert(turn.end(), reply.begin(), reply.end());
        turn.insert(turn.end(), close.begin(), close.end());
        e->turns.push_back(std::move(turn));
    }
    if (n == 0) return false;

    if (path) {
        tokens saved(llama_n_ctx(e->ctx));
        size_t count = 0;
        if (llama_state_seq_load_file(e->ctx, path, 0, saved.data(), saved.size(), &count) > 0 && count > 0) {
            saved.resize(count);
            e->fed = std::move(saved);
            return true;
        }
        e->clear_memory();
    }
    e->needs_replay = true;
    return false;
}

bool engine_save(engine * e, const char * path) {
    if (e->needs_replay || e->fed.empty()) return false;
    const std::string part = std::string(path) + ".part";
    if (llama_state_seq_save_file(e->ctx, part.c_str(), 0, e->fed.data(), e->fed.size()) == 0) {
        remove(part.c_str());
        return false;
    }
    return rename(part.c_str(), path) == 0;
}

engine_result engine_warm(engine * e) {
    if (!e->needs_replay && e->n_past() + WARM_RESERVE <= (int) llama_n_ctx(e->ctx)) return ENGINE_OK;
    tokens input = e->begin_replay();
    const engine_result r = e->feed(input);
    e->needs_replay = r != ENGINE_OK;
    return r;
}

void engine_set_threads(engine * e, int n) { llama_set_n_threads(e->ctx, n, n); }
void engine_cancel(engine * e) { e->cancel = true; }
void engine_clear_cancel(engine * e) { e->cancel = false; }

engine_result engine_chat(engine * e, const char * message, int max_tokens,
                          engine_text_fn on_text, void * user_data, engine_stats * stats) {
    const int n_ctx = (int) llama_n_ctx(e->ctx);
    *stats = {};
    stats->context_size = n_ctx;

    tokens turn = e->open_turn(message);
    const int turn_size = (int) turn.size();
    if (turn_size + REPLY_RESERVE > n_ctx) return ENGINE_TOO_LONG;

    tokens input;
    const tokens close = e->tokenize(TURN_CLOSE, true);
    if (e->needs_replay || e->n_past() + (int) close.size() + turn_size + REPLY_RESERVE > n_ctx) {
        input = e->begin_replay();
        if ((int) input.size() + turn_size + REPLY_RESERVE > n_ctx) {
            e->turns.clear();
            input.clear();
        }
    } else if (!e->fed.empty() && !(e->fed.size() >= close.size() && std::equal(close.begin(), close.end(), e->fed.end() - close.size()))) {
        // The end marker of the last reply is only fed once the next message arrives.
        input = close;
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
    while (stats->gen_tokens < max_tokens && e->n_past() < n_ctx) {
        if (e->cancel) { result = ENGINE_CANCELLED; break; }
        llama_token t = llama_sampler_sample(e->sampler, e->ctx, -1);
        if (llama_vocab_is_eog(e->vocab, t)) break;

        if (llama_decode(e->ctx, llama_batch_get_one(&t, 1)) != 0) {
            e->needs_replay = true;
            result = ENGINE_FAILED;
            break;
        }
        e->fed.push_back(t);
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
    stats->context_used = e->n_past();

    if (stats->gen_tokens == 0) {
        // Nothing was said, so the message does not become part of the conversation.
        e->needs_replay = true;
        return result;
    }
    turn.insert(turn.end(), close.begin(), close.end());
    e->turns.push_back(std::move(turn));
    return result;
}
