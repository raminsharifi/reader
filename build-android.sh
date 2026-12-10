#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
android_dir="$root/android"

# Prefer OpenJDK 21 (compatible with Gradle 8.11 + AGP 8.9 / Android 16 SDK 36)
if [[ -z "${JAVA_HOME:-}" ]]; then
  for candidate in \
    "/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home" \
    "/usr/local/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home" \
    "$(/usr/libexec/java_home -v 21 2>/dev/null || true)" \
    "$(/usr/libexec/java_home -v 17 2>/dev/null || true)"; do
    if [[ -n "$candidate" && -x "$candidate/bin/java" ]]; then
      export JAVA_HOME="$candidate"
      break
    fi
  done
fi

if [[ -z "${ANDROID_HOME:-}" && -d "$HOME/Library/Android/sdk" ]]; then
  export ANDROID_HOME="$HOME/Library/Android/sdk"
fi

if [[ ! -f "$android_dir/local.properties" && -n "${ANDROID_HOME:-}" ]]; then
  printf 'sdk.dir=%s\n' "$ANDROID_HOME" > "$android_dir/local.properties"
fi

mode="${1:-debug}"
cd "$android_dir"

case "$mode" in
  debug)
    ./gradlew testDebugUnitTest assembleDebug
    apk="$android_dir/app/build/outputs/apk/debug/app-debug.apk"
    printf '\nBuilt debug APK: %s\n' "$apk"
    ;;
  install)
    ./gradlew assembleDebug
    apk="$android_dir/app/build/outputs/apk/debug/app-debug.apk"
    adb_bin="${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb"
    "$adb_bin" install -r "$apk"
    "$adb_bin" shell am start -n com.phonon.reader/.MainActivity
    ;;
  test)
    ./gradlew testDebugUnitTest
    ;;
  release)
    ./gradlew assembleRelease
    apk="$android_dir/app/build/outputs/apk/release/app-release-unsigned.apk"
    printf '\nBuilt release APK: %s\n' "$apk"
    ;;
  *)
    printf 'Usage: %s [debug|install|test|release]\n' "$0" >&2
    exit 2
    ;;
esac
