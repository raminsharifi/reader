// Native streaming adaptation of Cloudy's Caramel-2 (Apache 2.0).
// Copyright 2026 Cloudy Softwares Inc. See the accompanying LICENSE and NOTICE.
// Adapted for Phonon: incremental MLX Metal execution, per-load weight precision,
// dynamic KV lengths, stateful causal decoding, and a bounded C interface.
#include "../Bridge/PhononAudio.h"
#include <TargetConditionals.h>
#include <atomic>
#include <cmath>
#include <condition_variable>
#include <cstdio>
#include <deque>
#include <fstream>
#include <future>
#include <mlx/mlx.h>
#include <mutex>
#include <nlohmann/json.hpp>
#include <os/proc.h>
#include <sstream>
#include <stdexcept>
#include <thread>
#include <unordered_map>

namespace {
using namespace mlx::core;
using std::string;
using std::vector;
using Tensors = std::unordered_map<string, array>;
using JSON = nlohmann::json;

// iPadOS can reject new GPU commands once the app is backgrounded. A model
// load can outlast cancellation of its Swift task, so check between layers too.
std::atomic<bool> foreground{true};
void checkForeground() {
    if (!foreground.load())
        throw std::runtime_error("Reopen Phonon to continue GPU narration.");
}

JSON readJSON(const string &path) {
    std::ifstream file(path);
    return JSON::parse(file);
}

// This snapshot uses SentencePiece-style whitespace followed by byte-fallback BPE.
// Text arrives as normalized UTF-8 from Swift, with runs of whitespace collapsed.
struct Tokenizer {
    std::unordered_map<string, int> vocab, ranks;
    explicit Tokenizer(const string &root) {
        auto json = readJSON(root + "/tokenizer.json");
        auto &model = json.at("model");
        vocab = model.at("vocab").get<decltype(vocab)>();
        int i = 0;
        for (auto &pair : model.at("merges"))
            ranks.emplace(pair.get<string>(), i++);
    }
    void append(vector<int> &ids, const string &text) const {
        vector<string> parts;
        bool space = true;
        for (size_t i = 0; i < text.size();) {
            unsigned char c = text[i];
            if (c <= 32) {
                space = true;
                ++i;
                continue;
            }
            if (space) {
                parts.emplace_back("▁");
                space = false;
            }
            size_t end = i + 1;
            while (end < text.size() && (text[end] & 0xc0) == 0x80)
                ++end;
            auto token = text.substr(i, end - i);
            if (vocab.count(token))
                parts.push_back(token);
            else
                for (unsigned char byte : token) {
                    char escaped[8];
                    snprintf(escaped, sizeof(escaped), "<0x%02X>", byte);
                    parts.emplace_back(escaped);
                }
            i = end;
        }
        // Resolve ties left to right. Inputs are bounded to one short passage.
        while (parts.size() > 1) {
            int rank = INT_MAX;
            size_t best = 0;
            for (size_t i = 1; i < parts.size(); i++) {
                auto it = ranks.find(parts[i - 1] + " " + parts[i]);
                if (it != ranks.end() && it->second < rank) {
                    best = i;
                    rank = it->second;
                }
            }
            if (!best)
                break;
            parts[best - 1] += parts[best];
            parts.erase(parts.begin() + best);
        }
        for (auto &token : parts)
            ids.push_back(vocab.at(token));
    }
    vector<int> encode(const string &text) const {
        vector<int> ids{1};
        size_t from = 0;
        for (size_t i = 0; i < text.size(); ++i) {
            if (text[i] != '<')
                continue;
            int id = text.compare(i, 7, "<p:200>") == 0   ? 73442
                     : text.compare(i, 7, "<p:500>") == 0 ? 73443
                     : text.compare(i, 7, "<p:900>") == 0 ? 73444
                                                          : 0;
            if (!id)
                continue;
            append(ids, text.substr(from, i - from));
            ids.push_back(id);
            from = i + 7;
            i += 6;
        }
        append(ids, text.substr(from));
        if (ids.size() == 1)
            throw std::runtime_error("Empty Caramel passage.");
        ids.push_back(101);
        return ids;
    }
};

array span(const array &x, int axis, int from, int length) {
    Shape start(x.ndim(), 0), stop = x.shape();
    start[axis] = from;
    stop[axis] = from + length;
    return slice(x, start, stop);
}
array silu(const array &x) {
    return x * sigmoid(x);
}
array rope(const array &x, const array &c, const array &s) {
    auto f = astype(x, float32);
    auto rotated = concatenate({-span(f, 3, 64, 64), span(f, 3, 0, 64)}, 3);
    return astype(f * c + rotated * s, bfloat16);
}
struct KV {
    array k, v;
};
struct Weights {
    const Tokenizer tokenizer;
    int bits;
    Tensors w, voice, voc;
    vector<array> times;
    array angles = array(0);
    explicit Weights(const string &root, int precision) : tokenizer(root), bits(precision) {
        const auto cfg = readJSON(root + "/config.json");
        auto factors = cfg.at("backbone").at("rope_short_factor").get<vector<float>>();
        if (factors.size() != 64 || (bits != 16 && bits != 8 && bits != 4))
            throw std::runtime_error("Invalid Caramel configuration.");
        for (int i = 0; i < 64; i++)
            factors[i] = std::pow(10000.f, -float(i) / 64) / factors[i];
        auto freq = array(factors.data(), {1, 64}, float32);
        angles = reshape(arange(8192, float32), {8192, 1}) * concatenate({freq, freq}, 1);
        // The checkpoint reader is lazy. Evaluate each fused projection before
        // releasing its source slices so lower tiers never need a full BF16 copy.
        auto raw = load_safetensors(root + "/model.safetensors").first;
        auto store = [&](const string &key, array a) {
            if (bits < 16 && a.ndim() == 2 && a.shape(0) >= 256 && a.shape(1) >= 256 &&
                a.shape(1) % 64 == 0) {
                auto q = quantize(a, 64, bits);
                eval(q);
                w.emplace(key, q[0]);
                w.emplace(key + ".scale", q[1]);
                w.emplace(key + ".bias", q[2]);
            } else {
                eval(a);
                w.emplace(key, a);
            }
        };
        while (!raw.empty()) {
            checkForeground();
            auto key = raw.begin()->first;
            auto prefix = key.substr(0, key.rfind('.', key.rfind('.') - 1) + 1);
            auto pull = [&](const string &name) {
                auto item = raw.extract(name);
                if (!item)
                    throw std::runtime_error("Missing Caramel projection.");
                return astype(item.mapped(), bfloat16);
            };
            if (prefix.ends_with("self_attn.") && !key.ends_with(".o_proj.weight")) {
                store(prefix + "qkv.weight",
                      concatenate({pull(prefix + "q_proj.weight"), pull(prefix + "k_proj.weight"),
                                   pull(prefix + "v_proj.weight")},
                                  0));
            } else if (prefix.ends_with(".mlp.") && !key.ends_with(".down_proj.weight")) {
                store(prefix + "gate_up.weight",
                      concatenate({pull(prefix + "gate_proj.weight"), pull(prefix + "up_proj.weight")}, 0));
            } else
                store(key, pull(key));
        }
        voice = load_safetensors(root + "/voices.safetensors").first;
        for (auto &[_, v] : voice) {
            v = astype(v, bfloat16);
            eval(v);
        }
        voc = load_safetensors(root + "/vocoder.safetensors").first;
        for (auto &[_, v] : voc) {
            v = astype(v, float32);
            eval(v);
        }
        checkForeground();
        auto delta = timeEmbedding(0, "delta_time_mlp");
        for (int j = 1; j < 7; j++) {
            times.push_back(reshape(timeEmbedding(timestep(j), "time_mlp") + delta, {1, 1, 1024}));
        }
        eval(times);
    }
    array linear(const array &x, const string &name) const {
        auto k = name + ".weight";
        auto &weight = w.at(k);
        auto y = weight.dtype() == uint32
                     ? quantized_matmul(x, weight, w.at(k + ".scale"), w.at(k + ".bias"), true, 64, bits)
                     : matmul(x, transpose(weight));
        auto b = w.find(name + ".bias");
        return b == w.end() ? y : y + b->second;
    }
    array embed(const vector<int> &ids) const {
        auto ix = array(ids.data(), {1, int(ids.size())}, int32);
        string k = "base_lm.embed_tokens.weight";
        auto rows = [&](const string &suffix) { return take(w.at(k + suffix), ix, 0); };
        return bits == 16 ? rows("") : dequantize(rows(""), rows(".scale"), rows(".bias"), 64, bits);
    }
    static float timestep(int j) {
        float t = 1.f - j / 7.f;
        return t + (std::cos(float(M_PI_2) * t) - 1.f + t);
    }
    array timeEmbedding(float t, const string &name) const {
        vector<float> h(1024);
        for (int i = 0; i < 512; i++) {
            float a = 1000 * t * std::exp(-std::log(10000.f) * i / 511);
            h[i] = std::sin(a);
            h[512 + i] = std::cos(a);
        }
        auto x = astype(array(h.data(), {1, 1024}, float32), bfloat16);
        string p = "feat_decoder.estimator." + name + ".linear_";
        return linear(silu(linear(x, p + "1")), p + "2");
    }

    array stack(array x, const string &name, int depth, vector<KV> *cache = nullptr) const {
        int b = x.shape(0), n = x.shape(1);
        int offset = cache ? cache->front().k.shape(2) : 0;
        auto a = span(angles, 0, offset, n);
        auto c = cos(a), s = sin(a);
        for (int i = 0; i < depth; i++) {
            string p = name + ".layers." + std::to_string(i) + ".";
            auto norm = [&](const string &key) {
                return fast::rms_norm(x, w.at(p + key + ".weight"), 1e-5f);
            };
            auto qkv = linear(norm("input_layernorm"), p + "self_attn.qkv");
            auto heads = [&](int start, int count) {
                return transpose(reshape(span(qkv, 2, start, count * 128), {b, n, count, 128}), {0, 2, 1, 3});
            };
            auto q = heads(0, 16), k = heads(2048, 2), v = heads(2304, 2);
            if (name != "residual_lm") {
                q = rope(q, c, s);
                k = rope(k, c, s);
            }
            if (cache) {
                auto &kv = cache->at(i);
                k = concatenate({kv.k, k}, 2);
                v = concatenate({kv.v, v}, 2);
                kv = {k, v};
            }
            auto att = fast::scaled_dot_product_attention(q, k, v, 1.f / std::sqrt(128.f), -1,
                                                          cache && n > 1 ? "causal" : "");
            x = x + linear(reshape(transpose(att, {0, 2, 1, 3}), {b, n, 2048}), p + "self_attn.o_proj");
            auto gu = split(linear(norm("post_attention_layernorm"), p + "mlp.gate_up"), 2, -1);
            x = x + linear(silu(gu[0]) * gu[1], p + "mlp.down_proj");
        }
        return fast::rms_norm(x, w.at(name + ".norm.weight"), 1e-5f);
    }
};

// One state per utterance. Save only the convolution history needed by the next
// patch, including the overlap before bias in each transposed convolution.
struct Utterance {
    const Weights &model;
    vector<KV> base, residual;
    Tensors history;
    array lm = array(0), res = array(0), last = zeros({1, 4, 64}, bfloat16), noise = array(0);
    int index = 0, limit = 0;
    bool done = false;

    Utterance(const Weights &m, const vector<int> &ids, const string &voice) : model(m) {
        auto seedCache = [&](vector<KV> &dst, const string &name) {
            auto k = m.voice.at(voice + "." + name + "k"), v = m.voice.at(voice + "." + name + "v");
            for (int i = 0; i < k.shape(0); i++)
                dst.push_back({take(k, i, 0), take(v, i, 0)});
        };
        seedCache(base, "b");
        seedCache(residual, "r");
        auto encoded = m.stack(m.embed(ids), "base_lm", 14, &base);
        auto joined = m.linear(concatenate({encoded, zeros_like(encoded)}, 2), "fusion_concat_proj");
        lm = take(encoded, -1, 1);
        res = take(m.stack(joined, "residual_lm", 4, &residual), -1, 1);
        limit = std::min(768, 6 * (int(ids.size()) - 1) + 10);
        random::seed(697);
        noise = random::normal({limit, 1, 4, 64}, bfloat16);
        eval(lm, res, noise);
    }

    array patch() {
        checkForeground();
        const auto &m = model;
        const string p = "feat_decoder.estimator.";
        auto mu = stack({m.linear(lm, "lm_to_dit_proj"), m.linear(res, "res_to_dit_proj")}, 1);
        mu = concatenate({mu, zeros_like(mu)}, 0);
        auto cond = m.linear(last, p + "cond_proj");
        cond = concatenate({cond, cond}, 0);
        auto x = take(noise, index, 0);
        for (int j = 1; j < 7; j++) {
            auto h = m.linear(x, p + "in_proj");
            auto seq = concatenate(
                {mu, broadcast_to(m.times[j - 1], {2, 1, 1024}), cond, concatenate({h, h}, 0)}, 1);
            auto output = m.linear(span(m.stack(seq, p + "decoder", 12), 1, 7, 4), p + "out_proj");
            auto pos = span(output, 0, 0, 1), neg = span(output, 0, 1, 1);
            auto f = astype(pos, float32), g = astype(neg, float32);
            auto st = sum(f * g) / (sum(g * g) + array(1e-8f));
            auto projected = neg * astype(st, bfloat16);
            float guidance = 1.25f + 0.55f * (1 - std::cos(float(M_PI) * (j - 1) / 5)) / 2;
            auto velocity = projected + astype(array(guidance) * astype(pos - projected, float32), bfloat16);
            x = x - array(Weights::timestep(j) - Weights::timestep(j + 1), bfloat16) * velocity;
        }
        auto stop = argmax(m.linear(silu(m.linear(lm, "stop_proj")), "stop_head"), -1);
        auto cls = reshape(m.w.at("feat_encoder.special_token"), {1, 1, 1024});
        auto features = concatenate({cls, m.linear(x, "feat_encoder.in_proj")}, 1);
        auto emb = m.linear(span(m.stack(features, "feat_encoder.encoder", 12), 1, 0, 1), "enc_to_lm_proj");
        auto hidden = m.stack(emb, "base_lm", 14, &base);
        auto scale = array(9.f, bfloat16);
        auto q = m.linear(round(tanh(m.linear(hidden, "fsq_layer.in_proj")) * scale) / scale,
                          "fsq_layer.out_proj");
        lm = take(q, 0, 1);
        auto joined = m.linear(concatenate({q, emb}, 2), "fusion_concat_proj");
        res = take(m.stack(joined, "residual_lm", 4, &residual), 0, 1);
        last = x;
        vector<array> outputs{stop, lm, res, x};
        for (auto *cache : {&base, &residual})
            for (auto &kv : *cache) {
                outputs.push_back(kv.k);
                outputs.push_back(kv.v);
            }
        eval(outputs);
        ++index;
        done = index >= limit || (index >= 4 && stop.item<uint32_t>() == 1);
        return x;
    }

    array causal(const string &key, array x, const string &weight, const string &bias, int dilation,
                 int groups) {
        int pad = 6 * dilation;
        auto old = history.find(key);
        auto previous = old == history.end() ? zeros({1, pad, x.shape(2)}, float32) : old->second;
        x = concatenate({previous, x}, 1);
        history.insert_or_assign(key, span(x, 1, x.shape(1) - pad, pad));
        return conv1d(x, model.voc.at(weight), 1, 0, dilation, groups) + model.voc.at(bias);
    }
    static array snake(const array &x, const array &a) {
        auto s = sin(a * x);
        return x + (array(1.f) / (a + array(1e-9f))) * (s * s);
    }
    array decode() {
        auto latent = patch();
        if (!done)
            latent = concatenate({latent, patch()}, 1);
        checkForeground();
        auto &v = model.voc;
        auto x = causal("in", astype(latent, float32), "in0.w", "in0.b", 1, 64);
        x = conv1d(x, v.at("in1.w")) + v.at("in1.b");
        int i = 0;
        for (int stride : {8, 6, 5, 2, 2, 2}) {
            auto p = "b" + std::to_string(i++) + ".";
            x = snake(x * v.at(p + "sr_scale") + v.at(p + "sr_bias"), v.at(p + "up_a"));
            x = conv_transpose1d(x, v.at(p + "up_w"), stride);
            int n = x.shape(1) - stride;
            auto tail = span(x, 1, n, stride);
            auto old = history.find(p);
            if (old != history.end())
                x = concatenate({span(x, 1, 0, stride) + old->second, span(x, 1, stride, n - stride)}, 1);
            else
                x = span(x, 1, 0, n);
            history.insert_or_assign(p, tail);
            x = x + v.at(p + "up_b");
            int j = 0;
            for (int dilation : {1, 3, 9}) {
                auto r = p + "r" + std::to_string(j++) + ".";
                auto y = causal(r, snake(x, v.at(r + "a0")), r + "w1", r + "b1", dilation, x.shape(2));
                x = x + (conv1d(snake(y, v.at(r + "a2")), v.at(r + "w3")) + v.at(r + "b3"));
            }
        }
        x = tanh(causal("out", snake(x, v.at("out.a")), "out.w", "out.b", 1, 1));
        vector<array> outputs{x};
        for (auto &[_, h] : history)
            outputs.push_back(h);
        eval(outputs);
        return contiguous(x);
    }
};

// MLX streams are thread local. Serialize native work for narration and export
// on one dedicated thread even if the Swift actors resume on different threads.
class Worker {
    std::mutex lock;
    std::condition_variable ready;
    std::deque<std::function<void()>> jobs;
    bool stopping = false;
    std::thread thread;

  public:
    Worker()
        : thread([this] {
              for (;;) {
                  std::unique_lock guard(lock);
                  ready.wait(guard, [&] { return stopping || !jobs.empty(); });
                  if (stopping && jobs.empty())
                      return;
                  auto job = std::move(jobs.front());
                  jobs.pop_front();
                  guard.unlock();
                  job();
              }
          }) {}
    ~Worker() {
        {
            std::lock_guard guard(lock);
            stopping = true;
        }
        ready.notify_one();
        thread.join();
    }
    template <typename F> auto run(F f) {
        auto task = std::make_shared<std::packaged_task<decltype(f())()>>(std::move(f));
        auto result = task->get_future();
        {
            std::lock_guard guard(lock);
            jobs.emplace_back([task] { (*task)(); });
        }
        ready.notify_one();
        return result.get();
    }
};
Worker &worker() {
    static Worker w;
    return w;
}
void report(char *error, size_t length, const std::exception &e) {
    if (error && length)
        snprintf(error, length, "Caramel 2: %s", e.what());
}
} // namespace

struct CaramelSession {
    std::shared_ptr<Weights> model;
    std::unique_ptr<Utterance> speech;
    std::deque<std::vector<int>> passages;
    std::string voice;
    std::vector<float> pcm;
};

void caramel_set_foreground(bool allowed) {
    foreground.store(allowed);
}

CaramelSession *caramel_open(const char *path, int bits, char *error, size_t length) {
    try {
        return worker().run([&] {
            checkForeground();
            if (!mlx::core::metal::is_available())
                throw std::runtime_error("Metal is unavailable.");
            mlx::core::set_cache_limit(128 * 1024 * 1024);
            static std::weak_ptr<Weights> cache;
            static std::string key;
            auto desired = std::string(path) + ":" + std::to_string(bits);
            auto session = std::make_unique<CaramelSession>();
            if (key == desired)
                session->model = cache.lock();
            if (!session->model) {
#if TARGET_OS_IOS
                const size_t budget = bits == 16 ? 3300 : bits == 8 ? 2850 : 1950;
                if (os_proc_available_memory() < budget * 1024 * 1024)
                    throw std::runtime_error(
                        "Low memory. Choose a lighter voice profile or close other apps.");
#endif
                session->model = std::make_shared<Weights>(path, bits);
                cache = session->model;
                key = desired;
            }
            return session.release();
        });
    } catch (const std::exception &e) {
        report(error, length, e);
        return nullptr;
    }
}
void caramel_close(CaramelSession *session) {
    if (session)
        worker().run([&] {
            delete session;
            mlx::core::clear_cache();
        });
}
void caramel_reset(CaramelSession *session) {
    if (session)
        worker().run([&] {
            session->speech.reset();
            session->passages.clear();
        });
}
bool caramel_start(CaramelSession *session, const char *text, const char *voice, char *error, size_t length) {
    try {
        worker().run([&] {
            session->speech.reset();
            session->passages.clear();
            session->voice = voice;
            std::istringstream words(text);
            std::string passage, word;
            auto flush = [&] {
                if (!passage.empty())
                    session->passages.push_back(session->model->tokenizer.encode(passage));
                passage.clear();
            };
            while (words >> word) {
                if (passage.size() + word.size() > 280)
                    flush();
                if (word.size() > 1024)
                    throw std::runtime_error("A word is too long for this voice.");
                if (!passage.empty())
                    passage += " ";
                passage += word;
            }
            flush();
            if (session->passages.empty())
                throw std::runtime_error("No readable text.");
        });
        return true;
    } catch (const std::exception &e) {
        report(error, length, e);
        return false;
    }
}
int caramel_next(CaramelSession *session, const float **samples, size_t *count, char *error, size_t length) {
    try {
        return worker().run([&] {
            checkForeground();
            if (!session->speech) {
                if (session->passages.empty())
                    return 0;
                session->speech =
                    std::make_unique<Utterance>(*session->model, session->passages.front(), session->voice);
                session->passages.pop_front();
            }
            auto x = session->speech->decode();
            mlx::core::eval(x);
            session->pcm.assign(x.data<float>(), x.data<float>() + x.size());
            if (session->speech->done)
                session->speech.reset();
            *samples = session->pcm.data();
            *count = session->pcm.size();
            return 1;
        });
    } catch (const std::exception &e) {
        report(error, length, e);
        return -1;
    }
}
