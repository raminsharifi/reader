#include "PhononAudio.h"
#include "audiocpp.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <memory>
#include <stdexcept>
#include <string>

namespace {
void check(audiocpp_status status) {
    if (status != AUDIOCPP_OK) {
        const char *reason = audiocpp_last_error();
        throw std::runtime_error(reason && *reason ? reason : audiocpp_status_string(status));
    }
}

template <typename Action>
bool guarded(Action action, char *error, size_t capacity) {
    try {
        action();
        return true;
    } catch (const std::exception &failure) {
        if (error && capacity) std::snprintf(error, capacity, "%s", failure.what());
    } catch (...) {
        if (error && capacity) std::snprintf(error, capacity, "%s", "Unknown audio.cpp failure.");
    }
    return false;
}
}

struct PhononSession {
    audiocpp_registry *registry = nullptr;
    audiocpp_model *model = nullptr;
    audiocpp_session *session = nullptr;
    std::unique_ptr<audiocpp_event, decltype(&audiocpp_event_free)> current{nullptr, audiocpp_event_free};

    ~PhononSession() {
        current.reset();
        if (session) audiocpp_session_free(session);
        if (model) audiocpp_model_free(model);
        if (registry) audiocpp_registry_free(registry);
    }
};

PhononSession *phonon_open(const char *path, bool studio, int workers, char *error, size_t capacity) {
    std::unique_ptr<PhononSession> engine;
    if (!guarded([&] {
        engine = std::make_unique<PhononSession>();
        const char *family = studio ? "pocket_tts" : "gradium_phonon";
        const audiocpp_model_config config{family, nullptr, nullptr, nullptr};
        const audiocpp_backend_config cpu{"cpu", 0, workers};
        check(audiocpp_registry_create(nullptr, &engine->registry));
        check(audiocpp_model_load(engine->registry, path, &config, nullptr, &engine->model));
        std::unique_ptr<audiocpp_options, decltype(&audiocpp_options_free)>
            options(audiocpp_options_create(), audiocpp_options_free);
        if (!options) throw std::bad_alloc();
        check(audiocpp_options_set(options.get(), (std::string(family) + ".voice_state_cache_slots").c_str(), "1"));
        auto status = audiocpp_session_create_with_impl(
            engine->model, "tts", "streaming", &cpu, "optimized_v1", options.get(), &engine->session);
        if (status != AUDIOCPP_OK) {
            check(audiocpp_session_create_with_impl(
                engine->model, "tts", "streaming", &cpu, nullptr, options.get(), &engine->session));
        }
    }, error, capacity)) return nullptr;
    return engine.release();
}

void phonon_close(PhononSession *session) { delete session; }

bool phonon_start(PhononSession *engine, const char *text, const char *voice, char *error, size_t capacity) {
    return guarded([&] {
        std::unique_ptr<audiocpp_request, decltype(&audiocpp_request_free)>
            request(audiocpp_request_create(), audiocpp_request_free);
        if (!request) throw std::bad_alloc();
        check(audiocpp_request_set_text(request.get(), text, nullptr));
        check(audiocpp_request_set_voice_id(request.get(), voice));
        check(audiocpp_stream_start(engine->session, request.get()));
    }, error, capacity);
}

int phonon_next(PhononSession *engine, const float **samples, size_t *count, char *error, size_t capacity) {
    int result = 0;
    if (!guarded([&] {
        engine->current.reset();
        audiocpp_event *raw = nullptr;
        check(audiocpp_stream_next_event(engine->session, &raw));
        if (!raw) {
            audiocpp_result *completed = nullptr;
            const auto status = audiocpp_stream_finish(engine->session, &completed);
            audiocpp_result_free(completed);
            check(status);
            return;
        }
        engine->current.reset(raw);
        const auto *frame = audiocpp_event_as_result(raw);
        const float *pcm = nullptr;
        int rate = 0, channels = 0;
        check(audiocpp_result_named_audio(frame, 0, nullptr, &pcm, count, &rate, &channels));
        if (!pcm || !*count || *count > 4800 || rate != 24000 || channels != 1) {
            throw std::runtime_error("Expected 24 kHz mono speech.");
        }
        if (!std::all_of(pcm, pcm + *count, [](float value) { return std::isfinite(value); })) {
            throw std::runtime_error("Invalid speech samples.");
        }
        *samples = pcm;
        result = 1;
    }, error, capacity)) return -1;
    return result;
}

void phonon_reset(PhononSession *engine) {
    engine->current.reset();
    audiocpp_stream_reset(engine->session);
}
