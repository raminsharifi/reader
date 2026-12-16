#pragma once

#include <algorithm>
#include <array>
#include <atomic>
#include <cstdint>
#include <cstring>

// Exactly one producer (inference dispatcher) and one consumer (Oboe callback).
// Unsigned cursor subtraction deliberately wraps. Capacity is a power of two.
class PcmRing {
  static_assert(std::atomic<uint32_t>::is_always_lock_free);
  static constexpr uint32_t capacity = 4096;
  std::array<int16_t, capacity> samples{};
  alignas(64) std::atomic<uint32_t> read{0};
  alignas(64) std::atomic<uint32_t> written{0};

public:
  uint32_t push(const int16_t *src, uint32_t count) noexcept {
    const auto w = written.load(std::memory_order_relaxed);
    const auto free = capacity - (w - read.load(std::memory_order_acquire));
    const auto n = std::min(count, free);
    const auto offset = w % capacity;
    const auto first = std::min(n, capacity - offset);
    std::memcpy(samples.data() + offset, src, first * sizeof(int16_t));
    std::memcpy(samples.data(), src + first, (n - first) * sizeof(int16_t));
    written.store(w + n, std::memory_order_release);
    return n;
  }

  uint32_t pop(int16_t *dst, uint32_t count) noexcept {
    const auto r = read.load(std::memory_order_relaxed);
    const auto n = std::min(count, written.load(std::memory_order_acquire) - r);
    const auto offset = r % capacity;
    const auto first = std::min(n, capacity - offset);
    std::memcpy(dst, samples.data() + offset, first * sizeof(int16_t));
    std::memcpy(dst + first, samples.data(), (n - first) * sizeof(int16_t));
    read.store(r + n, std::memory_order_release);
    return n;
  }

  uint32_t consumed() const noexcept {
    return read.load(std::memory_order_acquire);
  }

  bool empty() const noexcept {
    return read.load(std::memory_order_acquire) ==
           written.load(std::memory_order_acquire);
  }

  // Only when the consumer is stopped and the producer is idle.
  void reset() noexcept {
    read.store(0);
    written.store(0);
  }
};
