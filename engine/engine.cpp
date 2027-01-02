#include "engine.h"
#include "ggml-backend.h"
#include "llama.h"
#include "mtmd.h"
#include "mtmd-helper.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iterator>
#include <mutex>
#include <string>
#include <vector>

using tokens = std::vector<llama_token>;

namespace {

constexpr int BATCH = 256;
// Room kept free for the reply when a message is added.
constexpr int REPLY_RESERVE = 512;
// Upper limit for one image. More detail costs time: every token is read like a word.
constexpr int IMAGE_TOKENS = 256;
// engine_warm trims the conversation when less than this is left.
constexpr int WARM_RESERVE = 1536;

// Qwen3.5 answers directly when the think block is already closed.
const char * USER_OPEN = "<|im_start|>user\n";
const char * REPLY_OPEN = "<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n";
const char * TURN_CLOSE = "<|im_end|>\n";

// Part of a turn: text, or an image file.
struct segment {
    tokens text;
    std::string image;
    int cells() const { return image.empty() ? (int) text.size() : IMAGE_TOKENS + 2; }
};
using segments = std::vector<segment>;

struct turn_t {
    segments parts;
    bool keep = false;
    int cells() const {
        int n = 0;
        for (const auto & p : parts) n += p.cells();
        return n;
    }
};

// Keeps GPU work out of the background. Shared by all engines, so a model that is still
// loading when the app leaves the screen is covered too.
struct {
    std::mutex mutex;
    std::condition_variable changed;
    bool paused = false;
    int busy = 0;
} gate;
constexpr auto PAUSE_LIMIT = std::chrono::seconds(4); // iOS ends apps that take 5 to leave the screen

void log_warnings(ggml_log_level level, const char * text, void *) {
    if (level >= GGML_LOG_LEVEL_WARN && level != GGML_LOG_LEVEL_CONT) fputs(text, stderr);
}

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
    llama_context_params ctx_params = {};
    bool gpu = false;
    // After a failed step the GPU side of the context refuses all further work.
    bool ctx_broken = false;
    llama_sampler * sampler = nullptr;
    const llama_vocab * vocab = nullptr;

    // The model has recurrent layers, so its memory cannot be rewound to an earlier
    // token. Tokens are only appended; anything else replays recent turns from here.
    std::vector<turn_t> turns;
    // What the model's memory holds, one entry per cell. Image cells are LLAMA_TOKEN_NULL.
    tokens fed;
    // The next position. An image takes up fewer positions than cells.
    llama_pos pos = 0;
    bool needs_replay = false;
    std::atomic<bool> cancel{false};
    std::atomic<int> read{0}, to_read{0};
    int64_t paused_us = 0; // time spent waiting in begin_step
    std::string vision_path;
    mtmd_context * vision = nullptr;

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

    // Call around all work that may use the GPU. Returns false if the work must not start.
    bool begin_step(bool wait) {
        if (!gpu) return !cancel;
        std::unique_lock<std::mutex> lock(gate.mutex);
        if (gate.paused && wait) {
            const int64_t start = llama_time_us();
            gate.changed.wait(lock, [this] { return !gate.paused || cancel; });
            paused_us += llama_time_us() - start;
        }
        if (gate.paused || cancel) return false;
        gate.busy++;
        return true;
    }

    void end_step() {
        if (!gpu) return;
        llama_synchronize(ctx); // decoding returns before the GPU is done
        {
            std::lock_guard<std::mutex> lock(gate.mutex);
            gate.busy--;
        }
        gate.changed.notify_all();
    }

    void clear_memory() {
        if (ctx_broken) {
            if (llama_context * fresh = llama_init_from_model(model, ctx_params)) {
                llama_free(ctx);
                ctx = fresh;
                ctx_broken = false;
            }
        }
        llama_memory_clear(llama_get_memory(ctx), true);
        fed.clear();
        pos = 0;
        needs_replay = false;
    }

    int n_past() const { return (int) fed.size(); }

    turn_t open_turn(const engine_message & m) const {
        turn_t turn;
        turn.keep = m.keep;
        turn.parts.push_back({tokenize(USER_OPEN, true), ""});
        for (int i = 0; i < m.n_images; ++i) turn.parts.push_back({{}, m.images[i]});
        // The message is tokenized without special tokens, so typed markers stay plain text.
        tokens text = tokenize(m.text, false);
        const tokens open = tokenize(REPLY_OPEN, true);
        text.insert(text.end(), open.begin(), open.end());
        turn.parts.push_back({std::move(text), ""});
        return turn;
    }

    // Clears the memory and returns the turns to read again: the newest ones, up to a quarter
    // of the context, and the last attachment if it is older than those. The rest is forgotten.
    segments begin_replay(int room) {
        const int limit = std::min((int) llama_n_ctx(ctx) / 4, room);
        size_t first = turns.size();
        int kept = 0;
        while (first > 0 && kept + turns[first - 1].cells() <= limit) kept += turns[--first].cells();
        size_t pinned = first;
        while (pinned > 0 && !turns[pinned - 1].keep) --pinned;
        std::vector<turn_t> remaining;
        if (pinned > 0 && kept + turns[pinned - 1].cells() <= std::min((int) llama_n_ctx(ctx) * 3 / 4, room)) {
            remaining.push_back(std::move(turns[pinned - 1]));
        }
        remaining.insert(remaining.end(), std::make_move_iterator(turns.begin() + first), std::make_move_iterator(turns.end()));
        turns = std::move(remaining);
        clear_memory();
        segments out;
        for (const auto & t : turns) {
            for (const auto & p : t.parts) {
                if (p.image.empty() || !vision_path.empty()) out.push_back(p);
            }
        }
        return out;
    }

    bool decode(llama_token * t, int n) {
        std::vector<llama_pos> at(n);
        for (int i = 0; i < n; ++i) at[i] = pos + i;
        llama_batch batch = llama_batch_get_one(t, n);
        batch.pos = at.data();
        if (llama_decode(ctx, batch) != 0) {
            ctx_broken = gpu;
            return false;
        }
        fed.insert(fed.end(), t, t + n);
        pos += n;
        return true;
    }

    bool open_vision() {
        if (vision) return true;
        auto p = mtmd_context_params_default();
        p.use_gpu = gpu;
        p.print_timings = false;
        p.warmup = false;
        p.n_threads = llama_n_threads(ctx);
        p.image_max_tokens = IMAGE_TOKENS;
        vision = mtmd_init_from_file(vision_path.c_str(), model, p);
        return vision != nullptr;
    }

    void close_vision() {
        if (vision) mtmd_free(vision);
        vision = nullptr;
    }

    bool decode_image(const std::string & path) {
        if (!open_vision()) return false;
        const auto loaded = mtmd_helper_bitmap_init_from_file(vision, path.c_str(), false, mtmd_helper_init_opt_default());
        if (!loaded.bitmap) return false;
        const char * marker = mtmd_get_marker(vision);
        const mtmd_input_text text{marker, strlen(marker), false, true};
        mtmd_input_chunks * chunks = mtmd_input_chunks_init();
        const mtmd_bitmap * bitmap = loaded.bitmap;
        bool ok = mtmd_tokenize(vision, chunks, &text, &bitmap, 1) == 0;
        if (ok) {
            llama_pos next = pos;
            ok = mtmd_helper_eval_chunks(vision, ctx, chunks, pos, 0, BATCH, true, &next) == 0;
            if (ok) {
                fed.insert(fed.end(), mtmd_helper_get_n_tokens(chunks), LLAMA_TOKEN_NULL);
                pos = next;
            } else {
                ctx_broken = gpu;
            }
        }
        mtmd_input_chunks_free(chunks);
        mtmd_bitmap_free(loaded.bitmap);
        return ok;
    }

    // If the GPU is paused, this waits or else gives up.
    engine_result feed(segments & parts, bool wait) {
        int total = 0;
        for (const auto & p : parts) total += p.cells();
        read = 0;
        to_read = total;
        engine_result result = ENGINE_OK;
        for (auto & p : parts) {
            if (!p.image.empty()) {
                if (!begin_step(wait)) {
                    result = ENGINE_CANCELLED;
                } else {
                    if (!decode_image(p.image)) result = ENGINE_FAILED;
                    end_step();
                }
                read += p.cells();
            }
            for (size_t i = 0; i < p.text.size() && result == ENGINE_OK; i += BATCH) {
                const int n = (int) std::min<size_t>(BATCH, p.text.size() - i);
                if (!begin_step(wait)) {
                    result = ENGINE_CANCELLED;
                } else {
                    if (!decode(p.text.data() + i, n)) result = ENGINE_FAILED;
                    end_step();
                }
                read += n;
            }
            if (result != ENGINE_OK) break;
        }
        close_vision();
        return result;
    }
};

void engine_prepare(void) {
    static std::once_flag once;
    std::call_once(once, [] {
        llama_log_set(log_warnings, nullptr);
        mtmd_helper_log_set(log_warnings, nullptr);
        // Without this llama.cpp prepares any GPU it finds, even one that will not be used.
        if (!engine_gpu_available()) setenv("GGML_METAL_DEVICES", "0", 1);
        // Otherwise the weights are pinned in memory, which iOS could not evict.
        setenv("GGML_METAL_NO_RESIDENCY", "1", 1);
        llama_backend_init();
        ggml_backend_dev_count(); // finds the devices, which is the slow part
    });
}

engine * engine_load(const char * path, int n_ctx, int n_threads, bool use_gpu) {
    engine_prepare();

    auto * e = new engine;
    e->gpu = use_gpu && engine_gpu_available();

    auto mp = llama_model_default_params();
    ggml_backend_dev_t no_devices[] = {nullptr};
    if (!e->gpu) mp.devices = no_devices;
    mp.n_gpu_layers = e->gpu ? -1 : 0; // -1 is all of them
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
    e->ctx_params = cp;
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
    e->close_vision();
    if (e->sampler) llama_sampler_free(e->sampler);
    if (e->ctx) llama_free(e->ctx);
    if (e->model) llama_model_free(e->model);
    delete e;
}

void engine_set_vision(engine * e, const char * path) { e->vision_path = path ? path : ""; }

float engine_progress(engine * e) {
    const int total = e->to_read;
    return total > 0 ? std::min(1.0f, (float) e->read / total) : 0;
}

int engine_fit(engine * e, const char * text, int max_tokens) {
    const std::string all = text;
    const tokens t = e->tokenize(all, false);
    if ((int) t.size() <= max_tokens) return (int) all.size();
    size_t bytes = 0;
    for (int i = 0; i < max_tokens; ++i) bytes += e->piece(t[i]).size();
    return (int) complete_utf8(all.substr(0, bytes));
}

bool engine_restore(engine * e, const engine_message * messages, const char * const * replies, int n, const char * path) {
    e->turns.clear();
    e->clear_memory();
    const tokens close = e->tokenize(TURN_CLOSE, true);
    for (int i = 0; i < n; ++i) {
        turn_t turn = e->open_turn(messages[i]);
        tokens & text = turn.parts.back().text;
        const tokens reply = e->tokenize(replies[i], false);
        text.insert(text.end(), reply.begin(), reply.end());
        text.insert(text.end(), close.begin(), close.end());
        e->turns.push_back(std::move(turn));
    }
    if (n == 0) return false;

    if (path) {
        tokens saved(llama_n_ctx(e->ctx) + 1);
        size_t count = 0;
        if (llama_state_seq_load_file(e->ctx, path, 0, saved.data(), saved.size(), &count) > 0 && count > 1) {
            e->pos = saved[count - 1]; // see engine_save
            saved.resize(count - 1);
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
    tokens saved = e->fed;
    saved.push_back(e->pos);
    const std::string part = std::string(path) + ".part";
    if (llama_state_seq_save_file(e->ctx, part.c_str(), 0, saved.data(), saved.size()) == 0) {
        remove(part.c_str());
        return false;
    }
    return rename(part.c_str(), path) == 0;
}

engine_result engine_warm(engine * e) {
    if (!e->needs_replay && e->n_past() + WARM_RESERVE <= (int) llama_n_ctx(e->ctx)) return ENGINE_OK;
    segments input = e->begin_replay((int) llama_n_ctx(e->ctx) - WARM_RESERVE);
    const engine_result r = e->feed(input, false);
    e->needs_replay = r != ENGINE_OK;
    return r;
}

void engine_set_threads(engine * e, int n) { llama_set_n_threads(e->ctx, n, n); }
void engine_cancel(engine * e) {
    {
        std::lock_guard<std::mutex> lock(gate.mutex);
        e->cancel = true;
    }
    gate.changed.notify_all();
}
void engine_clear_cancel(engine * e) { e->cancel = false; }

void engine_pause(void) {
    std::unique_lock<std::mutex> lock(gate.mutex);
    gate.paused = true;
    gate.changed.wait_for(lock, PAUSE_LIMIT, [] { return gate.busy == 0; });
}

void engine_resume(void) {
    {
        std::lock_guard<std::mutex> lock(gate.mutex);
        gate.paused = false;
    }
    gate.changed.notify_all();
}

engine_result engine_chat(engine * e, const engine_message * message, int max_tokens,
                          engine_text_fn on_text, void * user_data, engine_stats * stats) {
    const int n_ctx = (int) llama_n_ctx(e->ctx);
    *stats = {};
    stats->context_size = n_ctx;

    if (message->n_images > 0 && e->vision_path.empty()) return ENGINE_NO_VISION;
    turn_t turn = e->open_turn(*message);
    const int turn_size = turn.cells();
    if (turn_size + REPLY_RESERVE > n_ctx) return ENGINE_TOO_LONG;

    segments input;
    const tokens close = e->tokenize(TURN_CLOSE, true);
    if (e->needs_replay || e->n_past() + (int) close.size() + turn_size + REPLY_RESERVE > n_ctx) {
        input = e->begin_replay(n_ctx - turn_size - REPLY_RESERVE);
    } else if (!e->fed.empty() && !(e->fed.size() >= close.size() && std::equal(close.begin(), close.end(), e->fed.end() - close.size()))) {
        // The end marker of the last reply is only fed once the next message arrives.
        input.push_back({close, ""});
    }
    input.insert(input.end(), turn.parts.begin(), turn.parts.end());

    const int before = e->n_past();
    const int64_t t0 = llama_time_us();
    e->paused_us = 0;
    const engine_result fed = e->feed(input, true);
    if (fed != ENGINE_OK) {
        e->needs_replay = true;
        return fed;
    }
    llama_synchronize(e->ctx);
    const int64_t t1 = llama_time_us();
    stats->prompt_tokens = e->n_past() - before;
    stats->prompt_ms = (t1 - t0 - e->paused_us) / 1000.0;
    e->paused_us = 0;

    llama_sampler_reset(e->sampler);
    engine_result result = ENGINE_OK;
    std::string pending;
    while (stats->gen_tokens < max_tokens && e->n_past() < n_ctx) {
        if (e->cancel) { result = ENGINE_CANCELLED; break; }
        // Only reads the results of the last step, so it needs no begin_step.
        llama_token t = llama_sampler_sample(e->sampler, e->ctx, -1);
        if (llama_vocab_is_eog(e->vocab, t)) break;

        if (!e->begin_step(true)) { result = ENGINE_CANCELLED; break; }
        const bool decoded = e->decode(&t, 1);
        e->end_step();
        if (!decoded) {
            e->needs_replay = true;
            result = ENGINE_FAILED;
            break;
        }
        stats->gen_tokens++;
        turn.parts.back().text.push_back(t);

        pending += e->piece(t);
        const size_t n = complete_utf8(pending);
        if (n > 0) {
            on_text(pending.substr(0, n).c_str(), user_data);
            pending.erase(0, n);
        }
    }
    stats->gen_ms = (llama_time_us() - t1 - e->paused_us) / 1000.0;
    stats->context_used = e->n_past();

    if (stats->gen_tokens == 0) {
        // Nothing was said, so the message does not become part of the conversation.
        e->needs_replay = true;
        return result;
    }
    tokens & text = turn.parts.back().text;
    text.insert(text.end(), close.begin(), close.end());
    e->turns.push_back(std::move(turn));
    return result;
}
