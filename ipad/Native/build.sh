#!/bin/bash
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
revision=1148eff2c677c14e81aa8d9e9130ea4cab85c8a1
source_dir="$here/../.build/audiocpp"
sdk="${1:-iphonesimulator}"
case "$sdk" in
  iphoneos|iphonesimulator) ;;
  *) exit 2 ;;
esac
build="$here/../.build/audio-$sdk"
output="$here/Artifacts/$sdk"
mkdir -p "$here/../.build" "$output"

if [[ ! -d "$source_dir/.git" ]]; then
  git clone --filter=blob:none --no-checkout https://github.com/0xShug0/audio.cpp.git "$source_dir"
fi
if [[ "$(git -C "$source_dir" rev-parse HEAD)" != "$revision" ]]; then
  git -C "$source_dir" checkout --detach "$revision"
fi

# Both pinned voices use PocketTTSSession. Our private library only consumes
# pull events. Avoid retaining a second complete copy for stream_finish().
patch="$here/pull-only.patch"
if ! git -C "$source_dir" apply --reverse --check "$patch" 2>/dev/null; then
  git -C "$source_dir" apply "$patch"
fi

cmake -S "$source_dir" -B "$build" -G Ninja \
  -DCMAKE_PROJECT_INCLUDE="$here/ninja-ios.cmake" -DGGML_BLAS=OFF -DGGML_ACCELERATE=ON -DGGML_CPU_REPACK=ON \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$(xcrun --sdk "$sdk" --show-sdk-path)" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0 \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
  -DAUDIOCPP_BUILD_C_API=ON -DAUDIOCPP_BUILD_C_API_STATIC=ON -DAUDIOCPP_DEPLOYMENT_BUILD=ON \
  -DAUDIOCPP_MODEL_SET=custom -DAUDIOCPP_MODELS=pocket_tts -DAUDIOCPP_BUILD_NATIVE_MODEL_MANAGER=OFF \
  -DENGINE_ENABLE_NATIVE_CPU=OFF -DENGINE_ENABLE_OPENMP=OFF -DGGML_OPENMP=OFF \
  -DENGINE_ENABLE_VULKAN=OFF -DENGINE_ENABLE_CUDA=OFF -DENGINE_ENABLE_METAL=OFF
cmake --build "$build" --target audiocpp_static -j "${JOBS:-8}"

# Collect the transitive static archives CMake would link into the shared C ABI.
# Absolute paths also occur for separately configured dependencies.
mapfile_compat() {
  while IFS= read -r path; do archives+=("$path"); done
}
archives=()
(
  cd "$build"
  ninja -t commands audiocpp | awk '/-dynamiclib .* -o bin\/libaudiocpp/{ print }' | python3 -c '
import os, shlex, sys
for token in dict.fromkeys(shlex.split(sys.stdin.read())):
    if token.endswith(".a") and os.path.isfile(token):
        print(os.path.abspath(token))
'
) > "$build/archive-list"
mapfile_compat < "$build/archive-list"
if [[ ${#archives[@]} -eq 0 ]]; then
  echo "Could not identify audio.cpp dependencies" >&2
  exit 1
fi
xcrun libtool -static -o "$output/libPhononAudio.a.tmp" "$build/bin/libaudiocpp.a" "${archives[@]}"
mv "$output/libPhononAudio.a.tmp" "$output/libPhononAudio.a"
cp "$source_dir/include/audiocpp.h" "$output/"
if [[ "$sdk" == iphoneos ]]; then "$here/build-mlx.sh"; fi
