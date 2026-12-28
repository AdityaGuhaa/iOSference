#include "engine.h"
#include "ggml.h"
#include "gguf.h"

#include <cstdio>
#include <memory>
#include <vector>

// Works through the file one tensor at a time, because the whole file would not fit
// comfortably in the memory of an old phone.
bool engine_shrink_vision(const char * from, const char * to) {
    ggml_context * raw = nullptr;
    std::unique_ptr<gguf_context, decltype(&gguf_free)> in(gguf_init_from_file(from, {/*no_alloc*/ true, &raw}), gguf_free);
    std::unique_ptr<ggml_context, decltype(&ggml_free)> tensors(raw, ggml_free);
    if (!in || !tensors) return false;

    const auto shrinks = [](const ggml_tensor * t) {
        return t->type == GGML_TYPE_F16 && ggml_n_dims(t) == 2 && t->ne[0] % ggml_blck_size(GGML_TYPE_Q8_0) == 0;
    };
    std::unique_ptr<gguf_context, decltype(&gguf_free)> out(gguf_init_empty(), gguf_free);
    gguf_set_kv(out.get(), in.get());
    const int64_t count = gguf_get_n_tensors(in.get());
    for (int64_t i = 0; i < count; ++i) {
        const ggml_tensor * t = ggml_get_tensor(raw, gguf_get_tensor_name(in.get(), i));
        gguf_add_tensor(out.get(), t);
        if (shrinks(t)) gguf_set_tensor_type(out.get(), t->name, GGML_TYPE_Q8_0);
    }
    if (!gguf_write_to_file(out.get(), to, /*only_meta*/ true)) return false;

    std::unique_ptr<FILE, decltype(&fclose)> source(fopen(from, "rb"), fclose), target(fopen(to, "ab"), fclose);
    if (!source || !target) return false;
    const size_t alignment = gguf_get_alignment(out.get());
    for (int64_t i = 0; i < count; ++i) {
        const ggml_tensor * t = ggml_get_tensor(raw, gguf_get_tensor_name(in.get(), i));
        std::vector<char> data(ggml_nbytes(t));
        if (fseeko(source.get(), (off_t) (gguf_get_data_offset(in.get()) + gguf_get_tensor_offset(in.get(), i)), SEEK_SET) != 0 ||
            fread(data.data(), 1, data.size(), source.get()) != data.size()) return false;
        if (shrinks(t)) {
            const int64_t n = ggml_nelements(t);
            std::vector<float> wide(n);
            ggml_fp16_to_fp32_row((const ggml_fp16_t *) data.data(), wide.data(), n);
            data.assign(ggml_row_size(GGML_TYPE_Q8_0, t->ne[0]) * t->ne[1], 0);
            ggml_quantize_chunk(GGML_TYPE_Q8_0, wide.data(), data.data(), 0, t->ne[1], t->ne[0], nullptr);
        }
        data.resize(GGML_PAD(data.size(), alignment), 0);
        if (fwrite(data.data(), 1, data.size(), target.get()) != data.size()) return false;
    }
    return fflush(target.get()) == 0;
}
