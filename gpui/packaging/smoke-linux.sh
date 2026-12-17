#!/usr/bin/env bash
set -euo pipefail

app_dir=$(realpath "${1:?Pass the extracted PhononReader.AppDir path}")
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
ldd "$app_dir/usr/bin/phonon-reader" > "$scratch/loader.txt"
if grep -F 'not found' "$scratch/loader.txt"; then
    exit 1
fi

# Xvfb plus the Mesa software Vulkan driver exercises actual window startup.
# Native GPU performance and Wayland compositor behavior need a real session.
XDG_RUNTIME_DIR="$scratch/runtime"
mkdir -m 700 "$XDG_RUNTIME_DIR"
export XDG_RUNTIME_DIR
unset WAYLAND_DISPLAY
export PHONON_SKIP_INTRO=1
export PHONON_LIBRARY_PATH="$scratch/library.json"
if ! timeout 30 xvfb-run -a -s '-screen 0 1280x900x24' bash -euc '
    "$1/AppRun" > "$2/app.log" 2>&1 &
    app_pid=$!
    trap "kill $app_pid 2>/dev/null || true; wait $app_pid 2>/dev/null || true" EXIT
    xdotool search --sync --onlyvisible --pid "$app_pid" >/dev/null
    kill -0 "$app_pid"
' bash "$app_dir" "$scratch"; then
    cat "$scratch/app.log"
    exit 1
fi
echo "Reader window opened from the portable archive."
