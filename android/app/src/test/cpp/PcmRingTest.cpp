#include "../../main/cpp/PcmRing.h"
#include <cassert>
#include <thread>

int main() {
  PcmRing ring;
  int16_t frame[5000]{};
  assert(ring.pop(frame, 10) == 0);
  assert(ring.push(frame, 5000) == 4096);
  assert(ring.push(frame, 1) == 0);
  assert(ring.pop(frame, 2500) == 2500);
  ring.reset();
  assert(ring.empty());

  constexpr unsigned total = 4000000;
  std::thread producer([&] {
    int16_t src[701];
    for (unsigned sent = 0; sent < total;) {
      auto count = std::min(total - sent, 701u);
      for (unsigned i = 0; i < count; ++i)
        src[i] = static_cast<int16_t>((sent + i) % 32767);
      sent += ring.push(src, count);
    }
  });
  for (unsigned received = 0; received < total;) {
    const auto count = ring.pop(frame, 192);
    for (unsigned i = 0; i < count; ++i)
      assert(frame[i] == static_cast<int16_t>((received + i) % 32767));
    received += count;
  }
  producer.join();
  assert(ring.empty());
}
