#include "llama.h"
#include <algorithm>
#include <cstdint>
#include <array>
#include <cstdio>
#include <iostream>
#include <memory>
#include <string>
#include <vector>

// One request per process; no server, networking, GPU, or transcript files.
int main(int argc, char **argv) {
    if (argc != 2) return 2;
    std::string prompt;
    char ch;
    while (std::cin.get(ch)) {
        if (prompt.size() == 4096) return 2;
        prompt += ch;
    }
    if (prompt.empty()) return 2;
    llama_backend_init();
    ggml_backend_load_all();
    auto model_params = llama_model_default_params();
    model_params.n_gpu_layers = 0;
    std::unique_ptr<llama_model, decltype(&llama_model_free)> model(
        llama_model_load_from_file(argv[1], model_params), llama_model_free);
    if (!model) return 3;
    const auto *vocab = llama_model_get_vocab(model.get());
    std::array<llama_token, 1024> tokens{};
    const int n = llama_tokenize(vocab, prompt.data(), int(prompt.size()),
                                 tokens.data(), int(tokens.size()), false, true);
    constexpr int max_output = 96;
    if (n <= 0 || n + max_output > int(tokens.size())) return 2;

    auto context_params = llama_context_default_params();
    context_params.n_ctx = tokens.size();
    context_params.n_batch = tokens.size();
    context_params.n_threads = 2;
    context_params.n_threads_batch = 2;
    context_params.no_perf = true;
    std::unique_ptr<llama_context, decltype(&llama_free)> context(
        llama_init_from_model(model.get(), context_params), llama_free);
    if (!context) return 3;

    auto sampler_params = llama_sampler_chain_default_params();
    sampler_params.no_perf = true;
    std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)> sampler(
        llama_sampler_chain_init(sampler_params), llama_sampler_free);
    if (!sampler) return 3;
    llama_sampler_chain_add(sampler.get(), llama_sampler_init_top_k(40));
    llama_sampler_chain_add(sampler.get(), llama_sampler_init_top_p(0.9f, 1));
    llama_sampler_chain_add(sampler.get(), llama_sampler_init_temp(0.7f));
    llama_sampler_chain_add(sampler.get(), llama_sampler_init_dist(LLAMA_DEFAULT_SEED));

    auto batch = llama_batch_get_one(tokens.data(), n);
    std::string result;
    for (int i = 0; i < max_output; ++i) {
        if (llama_decode(context.get(), batch) != 0) return 4;
        tokens[0] = llama_sampler_sample(sampler.get(), context.get(), -1);
        if (llama_vocab_is_eog(vocab, tokens[0])) break;
        std::array<char, 256> piece{};
        const int count = llama_token_to_piece(vocab, tokens[0], piece.data(), piece.size(), 0, false);
        if (count < 0 || result.size() + size_t(count) > 2048) return 4;
        result.append(piece.data(), count);
        batch = llama_batch_get_one(tokens.data(), 1);
    }
    std::cout << result;
    return result.empty() ? 4 : 0;
}
