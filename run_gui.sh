#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ "$(uname -s)" = "Darwin" ]; then
  if ! command -v swift >/dev/null 2>&1; then
    echo "Error: Apple Swift toolchain is required. Install Xcode Command Line Tools with: xcode-select --install" >&2
    exit 1
  fi

  if [ -n "${PHONON_BUILD_DIR:-}" ]; then
    mkdir -p "$PHONON_BUILD_DIR"
    BUILD_DIR="$(cd "$PHONON_BUILD_DIR" && pwd)"
    SWIFTPM_SCRATCH_DIR="$BUILD_DIR/swiftpm"
  else
    BUILD_DIR="$ROOT_DIR/macos/build"
    mkdir -p "$BUILD_DIR"
    SWIFTPM_SCRATCH_DIR="$ROOT_DIR/macos/.build"
  fi

  if ! BUILD_OUTPUT=$(swift build --package-path "$ROOT_DIR/macos" --scratch-path "$SWIFTPM_SCRATCH_DIR" -c release --product phonon-reader 2>&1); then
    printf '%s\n' "$BUILD_OUTPUT" >&2
    exit 1
  fi

  BIN_DIR="$(swift build --package-path "$ROOT_DIR/macos" --scratch-path "$SWIFTPM_SCRATCH_DIR" -c release --show-bin-path)"
  BIN_PATH="$BIN_DIR/phonon-reader"
  if [ ! -x "$BIN_PATH" ]; then
    echo "Error: Expected release binary was not produced at $BIN_PATH" >&2
    exit 1
  fi

  APP_DIR="$BUILD_DIR/phonon-reader.app"
  CONTENTS_DIR="$APP_DIR/Contents"
  MACOS_DIR="$CONTENTS_DIR/MacOS"
  INFO_PLIST_TEMPLATE="$ROOT_DIR/macos/Packaging/Info.plist"
  INFO_PLIST="$CONTENTS_DIR/Info.plist"

  rm -rf "$CONTENTS_DIR/_CodeSignature"
  mkdir -p "$MACOS_DIR"

  cp -f "$BIN_PATH" "$MACOS_DIR/phonon-reader"
  chmod 755 "$MACOS_DIR/phonon-reader"

  cp -f "$INFO_PLIST_TEMPLATE" "$INFO_PLIST"
  chmod 644 "$INFO_PLIST"

  if command -v plutil >/dev/null 2>&1; then
    plutil -replace PhononBackendDirectory -string "$ROOT_DIR/backend" "$INFO_PLIST"
    plutil -lint "$INFO_PLIST" >/dev/null
  else
    python3 - "$INFO_PLIST" "$ROOT_DIR/backend" <<'PY'
import plistlib
import sys

plist_path, backend_dir = sys.argv[1], sys.argv[2]
with open(plist_path, "rb") as handle:
    payload = plistlib.load(handle)
payload["PhononBackendDirectory"] = backend_dir
with open(plist_path, "wb") as handle:
    plistlib.dump(payload, handle)
PY
  fi

  printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"
  chmod 644 "$CONTENTS_DIR/PkgInfo"

  if command -v codesign >/dev/null 2>&1; then
    if ! CODESIGN_OUTPUT=$(codesign --force --sign - "$APP_DIR" 2>&1); then
      printf '%s\n' "$CODESIGN_OUTPUT" >&2
      exit 1
    fi
  fi

  if [ "${1-}" = "--build-only" ]; then
    exit 0
  fi

  exec "$MACOS_DIR/phonon-reader" "$@"
fi

BUILD_DIR="${PHONON_BUILD_DIR:-$ROOT_DIR/desktop/build}"

if ! command -v cmake >/dev/null 2>&1; then
  echo "Error: CMake and Qt 6 Widgets/Multimedia are required." >&2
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

exec "$BUILD_DIR/phonon-reader" "$@"
