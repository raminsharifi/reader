#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="${PHONON_BUILD_DIR:-$ROOT_DIR/desktop/build}"

if ! command -v cmake >/dev/null 2>&1; then
  echo "Error: CMake and Qt 6 Widgets/Multimedia are required. On macOS, run: brew install cmake qtbase qtmultimedia" >&2
  exit 1
fi

QT_PREFIX="${PHONON_QT_PREFIX:-}"
if [ -z "$QT_PREFIX" ] && command -v brew >/dev/null 2>&1; then
  QT_PREFIX="$(brew --prefix)"
fi

cmake -S "$ROOT_DIR/desktop" -B "$BUILD_DIR" -DQT_ADDITIONAL_PACKAGES_PREFIX_PATH="$QT_PREFIX" >/dev/null
if ! BUILD_OUTPUT=$(cmake --build "$BUILD_DIR" --target phonon-reader 2>&1); then
  printf '%s\n' "$BUILD_OUTPUT" >&2
  exit 1
fi

if [ "${1-}" = "--build-only" ]; then
  exit 0
fi

if [ "$(uname -s)" = Darwin ]; then
  exec "$BUILD_DIR/phonon-reader.app/Contents/MacOS/phonon-reader" "$@"
fi
exec "$BUILD_DIR/phonon-reader" "$@"
