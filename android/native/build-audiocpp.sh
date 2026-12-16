#!/usr/bin/env bash
# Build a matching Android TTS library from the pinned upstream source.
# No modifications are made to the supplied checkout.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="${1:?Pass the path to a 0xShug0/audio.cpp clone}"
vendor="${2:-$here/../app/src/main/cpp/vendor}"
revision=1148eff2c677c14e81aa8d9e9130ea4cab85c8a1
ndk="${ANDROID_NDK_HOME:-${ANDROID_HOME:-$HOME/Library/Android/sdk}/ndk/27.1.12297006}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
git -C "$repo" archive "$revision" | tar -x -C "$work"
(cd "$work" && patch -p1 < "$here/android-arm64.patch")
arch=armv8.6-a+dotprod+i8mm+fp16
cmake -S "$work" -B "$work/build" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$ndk/build/cmake/android.toolchain.cmake" \
  -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-29 \
  -DCMAKE_BUILD_TYPE=Release -DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON \
  -DAUDIOCPP_BUILD_C_API=ON -DAUDIOCPP_DEPLOYMENT_BUILD=ON \
  -DAUDIOCPP_MODEL_SET=custom -DAUDIOCPP_MODELS=pocket_tts \
  -DAUDIOCPP_BUILD_NATIVE_MODEL_MANAGER=OFF -DENGINE_ENABLE_NEON=ON \
  -DENGINE_ENABLE_NATIVE_CPU=OFF -DENGINE_ENABLE_OPENMP=OFF -DGGML_OPENMP=OFF \
  -DENGINE_ENABLE_VULKAN=OFF -DENGINE_ENABLE_CUDA=OFF -DENGINE_ENABLE_METAL=OFF \
  -DGGML_CPU_ARM_ARCH="$arch" -DCMAKE_CXX_FLAGS="-march=$arch" -DCMAKE_C_FLAGS="-march=$arch" \
  -DCMAKE_SHARED_LINKER_FLAGS="-Wl,--no-as-needed -llog"
cmake --build "$work/build" --target audiocpp -j "${JOBS:-6}"
mkdir -p "$vendor/arm64-v8a"
"$ndk"/toolchains/llvm/prebuilt/*/bin/llvm-strip --strip-unneeded \
  -o "$vendor/arm64-v8a/libaudiocpp.so" "$work/build/bin/libaudiocpp.so"
cp "$work/include/audiocpp.h" "$vendor/audiocpp.h"
