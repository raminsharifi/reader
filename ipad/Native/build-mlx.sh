#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
base="$PWD/../.build/caramel"
src="$base/mlx"
build="$base/ios"
out="$PWD/Artifacts/iphoneos"
mkdir -p "$base" "$out"
if [[ ! -d "$src/.git" ]]; then
    git clone --depth 1 --branch v0.32.5 https://github.com/ml-explore/mlx.git "$src"
fi
[[ $(git -C "$src" rev-parse HEAD) == cfc675e9e59cb6ee29a647cf8fe87ef844eff879 ]] || exit 1
# The pinned release still hardcodes macOS in its offline kernel compiler.
sed -i '' -e 's/-sdk macosx/-sdk iphoneos/g' -e 's/-mmacosx-version-min/-mios-version-min/g' "$src/mlx/backend/metal/kernels/CMakeLists.txt"
cmake -S "$src" -B "$build" -G Ninja -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="$(xcrun --sdk iphoneos --show-sdk-path)" -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0 -DCMAKE_BUILD_TYPE=Release -DMLX_BUILD_GGUF=OFF \
    -DMLX_BUILD_TESTS=OFF -DMLX_BUILD_EXAMPLES=OFF -DMLX_BUILD_BENCHMARKS=OFF -DMLX_USE_CCACHE=OFF
cmake --build "$build" --target mlx mlx-metallib -j "${JOBS:-6}"
cp "$build/mlx/backend/metal/kernels/mlx.metallib" "$out/"
cp "$src/LICENSE" "$out/LICENSE-MLX"
xcrun --sdk iphoneos clang++ -std=c++20 -arch arm64 -miphoneos-version-min=18.0 \
    -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" -O3 -DNDEBUG \
    -I"$src" -I"$build/_deps/json-src/include" -I"$build/_deps/fmt-src/include" \
    -c Caramel/Caramel.cpp -o "$build/Caramel.o"
xcrun libtool -static -o "$out/libCaramel.a" "$build/Caramel.o" "$build/libmlx.a"
mkdir -p "$out/CaramelNotices"
cp "$src/LICENSE" "$out/CaramelNotices/MLX.txt"
cp "$build/_deps/json-src/LICENSE.MIT" "$out/CaramelNotices/json.txt"
cp "$build/_deps/fmt-src/LICENSE" "$out/CaramelNotices/fmt.txt"
cp "$build/_deps/metal_cpp-src/LICENSE.txt" "$out/CaramelNotices/metal-cpp.txt"
cp ../../backend/app/caramel2/{LICENSE,NOTICE} "$out/CaramelNotices/"
