#include "PcmRing.h"
#include "audiocpp.h"
#include <android/log.h>
#include <asm/hwcap.h>
#include <sys/auxv.h>
#include <cmath>
#include <jni.h>
#include <memory>
#include <oboe/Oboe.h>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
void check(audiocpp_status status) {
  if (status != AUDIOCPP_OK) {
    const char *reason = audiocpp_last_error();
    throw std::runtime_error(
        reason && *reason ? reason : audiocpp_status_string(status));
  }
}

template <typename F> auto guarded(JNIEnv *env, F fn) -> decltype(fn()) {
  try {
    return fn();
  } catch (const std::exception &ex) {
    if (!env->ExceptionCheck())
      env->ThrowNew(env->FindClass("java/lang/IllegalStateException"),
                    ex.what());
  } catch (...) {
    if (!env->ExceptionCheck())
      env->ThrowNew(env->FindClass("java/lang/IllegalStateException"),
                    "Native audio failure");
  }
  return {};
}

// Standard UTF-8 bytes preserve supplementary characters unlike JNI modified
// UTF-8.
std::string utf8(JNIEnv *env, jbyteArray input) {
  const auto n = env->GetArrayLength(input);
  std::string value(n, 0);
  env->GetByteArrayRegion(input, 0, n, reinterpret_cast<jbyte *>(value.data()));
  if (env->ExceptionCheck() || value.find('\0') != std::string::npos)
    throw std::runtime_error("Invalid UTF-8 input");
  return value;
}

struct Session {
  audiocpp_registry *registry = nullptr;
  audiocpp_model *model = nullptr;
  audiocpp_session *session = nullptr;
  std::string voice;

  ~Session() {
    audiocpp_session_free(session);
    audiocpp_model_free(model);
    audiocpp_registry_free(registry);
  }

  void load(const std::string &path, bool studio) {
    // The supplied arm64 library targets Armv8.6-A with FP16/dotprod/i8mm.
    constexpr auto simd = HWCAP_ASIMDDP | HWCAP_ASIMDHP | HWCAP_FPHP;
    if ((getauxval(AT_HWCAP) & simd) != simd ||
        !(getauxval(AT_HWCAP2) & HWCAP2_I8MM))
      throw std::runtime_error("This CPU lacks the required Arm speech extensions.");
    const auto version = audiocpp_abi_version();
    if ((version >> 16) != AUDIOCPP_ABI_VERSION_MAJOR ||
        ((version >> 8) & 255) < AUDIOCPP_ABI_VERSION_MINOR)
      throw std::runtime_error("Incompatible audio.cpp ABI");
    const char *family = studio ? "pocket_tts" : "gradium_phonon";
    const audiocpp_model_config config{family, nullptr, nullptr, nullptr};
    const audiocpp_backend_config cpu{"cpu", 0, studio ? 4 : 3};
    check(audiocpp_registry_create(nullptr, &registry));
    check(
        audiocpp_model_load(registry, path.c_str(), &config, nullptr, &model));
    std::unique_ptr<audiocpp_options, decltype(&audiocpp_options_free)> options(
        audiocpp_options_create(), audiocpp_options_free);
    if (!options)
      throw std::bad_alloc();
    check(audiocpp_options_set(
        options.get(),
        (std::string(family) + ".voice_state_cache_slots").c_str(), "1"));
    // Some stock builds advertise optimized_v1 but omit its ARM64 kernels.
    // Retry only a rejected CPU implementation, before any network fallback.
    const char *impl = "optimized_v1";
    auto status = audiocpp_session_create_with_impl(
        model, "tts", "streaming", &cpu, impl, options.get(), &session);
    if (status != AUDIOCPP_OK) {
      const char *error = audiocpp_last_error();
      if (!error || !std::strstr(error, "Failed to initialize CPU backend") ||
          !std::strstr(error, "optimized_v1"))
        check(status);
      impl = nullptr;
      check(audiocpp_session_create_with_impl(
          model, "tts", "streaming", &cpu, impl, options.get(), &session));
    }
    __android_log_print(ANDROID_LOG_INFO, "PhononAudio", "%s CPU %s, %d threads",
                        family, impl ? impl : "default", cpu.threads);
  }

  void start(const std::string &text) {
    std::unique_ptr<audiocpp_request, decltype(&audiocpp_request_free)> request(
        audiocpp_request_create(), audiocpp_request_free);
    if (!request)
      throw std::bad_alloc();
    check(audiocpp_request_set_text(request.get(), text.c_str(), nullptr));
    check(audiocpp_request_set_voice_id(request.get(), voice.c_str()));
    check(audiocpp_stream_start(session, request.get()));
  }

  jbyteArray next(JNIEnv *env) {
    audiocpp_event *raw = nullptr;
    check(audiocpp_stream_next_event(session, &raw));
    if (!raw) {
      audiocpp_result *result = nullptr;
      const auto status = audiocpp_stream_finish(session, &result);
      audiocpp_result_free(result);
      check(status);
      return nullptr;
    }
    std::unique_ptr<audiocpp_event, decltype(&audiocpp_event_free)> event(
        raw, audiocpp_event_free);
    const auto *frame = audiocpp_event_as_result(event.get());
    int rate = 0, channels = 0;
    size_t count = 0;
    const float *pcm = nullptr;
    check(audiocpp_result_named_audio(frame, 0, nullptr, &pcm, &count, &rate,
                                      &channels));
    if (!pcm || !count || count > 240000 || channels != 1 || rate != 24000)
      throw std::runtime_error("Expected 24 kHz mono narration");
    std::vector<int16_t> copy(count);
    for (size_t i = 0; i < count; i++) {
      if (!std::isfinite(pcm[i]))
        throw std::runtime_error("Invalid speech samples");
      copy[i] = static_cast<int16_t>(
          std::lrint(std::clamp(pcm[i], -1.f, 1.f) * 32767.f));
    }
    auto bytes = env->NewByteArray(static_cast<jsize>(count * 2));
    if (bytes)
      env->SetByteArrayRegion(bytes, 0, static_cast<jsize>(count * 2),
                              reinterpret_cast<const jbyte *>(copy.data()));
    return bytes;
  }
};

Session &get(jlong handle) {
  if (!handle)
    throw std::runtime_error("Speech session is closed");
  return *reinterpret_cast<Session *>(handle);
}

// One process-wide output for the application's single playback controller.
// Only gate() is called outside the playback worker. Export never uses this
// object.
class Output final : public oboe::AudioStreamDataCallback {
public:
  PcmRing ring;
  std::atomic<bool> enabled{false};
  std::atomic<uint32_t> callbacks{0};
  std::shared_ptr<oboe::AudioStream> stream;
  static_assert(std::atomic<bool>::is_always_lock_free);

  oboe::DataCallbackResult onAudioReady(oboe::AudioStream *, void *data,
                                        int32_t frames) override {
    auto *pcm = static_cast<int16_t *>(data);
    const auto n =
        enabled.load(std::memory_order_acquire) ? ring.pop(pcm, frames) : 0u;
    std::fill(pcm + n, pcm + frames, int16_t{0});
    callbacks.fetch_add(1, std::memory_order_release);
    return oboe::DataCallbackResult::Continue;
  }

  void close() {
    enabled.store(false);
    if (stream) {
      stream->close();
      stream.reset();
    }
    ring.reset();
  }

  // Allocate the route while the voice warms. Do not start the device or
  // consume samples until Media3 grants focus and the first PCM is available.
  void prepare() {
    if (stream) {
      const auto state = stream->getState();
      if (state == oboe::StreamState::Open ||
          state == oboe::StreamState::Flushed ||
          state == oboe::StreamState::Started)
        return;
    }
    close();
    oboe::AudioStreamBuilder builder;
    builder.setDirection(oboe::Direction::Output)
        ->setUsage(oboe::Usage::Media)
        ->setContentType(oboe::ContentType::Speech)
        ->setPerformanceMode(oboe::PerformanceMode::LowLatency)
        ->setSharingMode(oboe::SharingMode::Shared)
        ->setChannelCount(1)
        ->setFormat(oboe::AudioFormat::I16)
        ->setFormatConversionAllowed(true)
        ->setChannelConversionAllowed(true)
        ->setSampleRate(24000)
        ->setSampleRateConversionQuality(
            oboe::SampleRateConversionQuality::Medium)
        ->setDataCallback(this);
    const auto status = builder.openStream(stream);
    if (status != oboe::Result::OK) {
      close();
      throw std::runtime_error(oboe::convertToText(status));
    }
  }

  void discard() {
    if (!stream)
      return;
    // Only reset the cursors after the consumer has stopped. Devices without
    // synchronous pause/flush use a fresh stream on the next request.
    if (stream->pause() == oboe::Result::OK &&
        stream->flush() == oboe::Result::OK) {
      ring.reset();
    } else {
      close();
    }
  }

  void open() {
    prepare();
    if (stream->getState() == oboe::StreamState::Started)
      return;
    auto status = stream->requestStart();
    if (status != oboe::Result::OK) {
      // The selected audio device can change between book open and Play.
      close();
      prepare();
      status = stream->requestStart();
    }
    if (status != oboe::Result::OK) {
      close();
      throw std::runtime_error(oboe::convertToText(status));
    }
  }
};
Output output;
} // namespace

#define JNI(name) Java_com_phonon_reader_playback_NativeSpeech_##name

extern "C" JNIEXPORT jlong JNICALL JNI(create)(JNIEnv *env, jobject,
                                               jbyteArray path, jboolean studio,
                                               jbyteArray voice) {
  return guarded(env, [&] {
    auto s = std::make_unique<Session>();
    s->voice = utf8(env, voice);
    s->load(utf8(env, path), studio);
    return reinterpret_cast<jlong>(s.release());
  });
}
extern "C" JNIEXPORT void JNICALL JNI(destroy)(JNIEnv *, jobject,
                                               jlong handle) {
  delete reinterpret_cast<Session *>(handle);
}
extern "C" JNIEXPORT void JNICALL JNI(start)(JNIEnv *env, jobject, jlong handle,
                                             jbyteArray text) {
  guarded(env, [&] {
    get(handle).start(utf8(env, text));
    return 0;
  });
}
extern "C" JNIEXPORT jbyteArray JNICALL JNI(next)(JNIEnv *env, jobject,
                                                  jlong handle) {
  return guarded(env, [&] { return get(handle).next(env); });
}
extern "C" JNIEXPORT void JNICALL JNI(reset)(JNIEnv *env, jobject,
                                             jlong handle) {
  guarded(env, [&] {
    check(audiocpp_stream_reset(get(handle).session));
    return 0;
  });
}
extern "C" JNIEXPORT void JNICALL JNI(prepareOutput)(JNIEnv *env, jobject) {
  guarded(env, [] {
    output.prepare();
    return 0;
  });
}
extern "C" JNIEXPORT void JNICALL JNI(discardOutput)(JNIEnv *, jobject) {
  output.discard();
}
extern "C" JNIEXPORT void JNICALL JNI(openOutput)(JNIEnv *env, jobject) {
  guarded(env, [] {
    output.open();
    return 0;
  });
}
// Called on the inference worker only. The gate already silenced the callback.
// Preserve queued speech across a pause, and stop waking the device to play zeros.
extern "C" JNIEXPORT void JNICALL JNI(pauseOutput)(JNIEnv *, jobject,
                                                   jboolean paused) {
  if (!output.stream)
    return;
  if (paused)
    output.stream->pause();
  else
    output.stream->start();
}
extern "C" JNIEXPORT void JNICALL JNI(closeOutput)(JNIEnv *, jobject) {
  output.close();
}
extern "C" JNIEXPORT void JNICALL JNI(gate)(JNIEnv *, jobject, jboolean play) {
  output.enabled.store(play, std::memory_order_release);
}
extern "C" JNIEXPORT jint JNICALL JNI(write)(JNIEnv *env, jobject,
                                             jbyteArray pcm, jint offset) {
  return guarded(env, [&]() -> jint {
    const auto size = env->GetArrayLength(pcm);
    if (offset < 0 || offset > size || ((size | offset) & 1))
      throw std::runtime_error("Invalid PCM buffer");
    int16_t tmp[2048];
    const int bytes = std::min(size - offset, static_cast<int>(sizeof(tmp)));
    env->GetByteArrayRegion(pcm, offset, bytes, reinterpret_cast<jbyte *>(tmp));
    if (env->ExceptionCheck())
      return 0;
    return output.ring.push(tmp, bytes / 2) * 2;
  });
}
// Observed by the device latency test without timestamping on the audio thread.
extern "C" JNIEXPORT jint JNICALL JNI(consumedFrames)(JNIEnv *, jobject) {
  return static_cast<jint>(output.ring.consumed());
}
extern "C" JNIEXPORT jint JNICALL JNI(drainCounter)(JNIEnv *, jobject) {
  return output.ring.empty() ? static_cast<jint>(output.callbacks.load(
                                   std::memory_order_acquire))
                             : -1;
}
