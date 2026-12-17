#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
device="${1:-booted}"
models="${2:?Pass a directory containing the pinned gradium_phonon and pocket_tts assets}"
app="${3:-$here/.build/xcode/Build/Products/Debug-iphonesimulator/Phonon.app}"
simctl="${SIMCTL:-/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl}"
bundle=com.phonon.reader.ipad
"$(dirname "$0")/check-assets.sh" "$models"
"$simctl" terminate "$device" "$bundle" 2>/dev/null || true
"$simctl" install "$device" "$app"
container="$("$simctl" get_app_container "$device" "$bundle" data)"
support="$container/Library/Application Support/Smoke"
mkdir -p "$support/Models"
cp -R "$models/gradium_phonon" "$models/pocket_tts" "$support/Models/"
rm -f "$support/results.txt"
python3 "$here/Tests/make-fixture.py" "$support/fixture.epub"
port_file="$(mktemp)"
python3 "$here/Tests/speech-fixture.py" "$port_file" > "$support/server.log" 2>&1 &
server=$!
# shellcheck disable=SC2329 # Invoked by the EXIT trap.
cleanup() {
    kill "$server" 2>/dev/null || true
    wait "$server" 2>/dev/null || true
    rm -f "$port_file"
}
trap 'cleanup' EXIT
for _ in $(seq 1 40); do
    [[ -s "$port_file" ]] && break
    kill -0 "$server" 2>/dev/null || break
    sleep 0.25
done
if [[ ! -s "$port_file" ]]; then
    cat "$support/server.log" >&2
    echo "The loopback speech fixture did not start." >&2
    exit 1
fi
launch="$("$simctl" launch "$device" "$bundle" --integration-smoke "http://127.0.0.1:$(cat "$port_file")")"
echo "$launch"
pid="${launch##* }"
for _ in $(seq 1 120); do
    if [[ -f "$support/results.txt" ]]; then
        cat "$support/results.txt"
        if grep -q '^FAIL' "$support/results.txt"; then exit 1; fi
        grep -q '^PASS Homelab loopback' "$support/results.txt"
        exit 0
    fi
    if [[ "$pid" =~ ^[0-9]+$ ]] && ! kill -0 "$pid" 2>/dev/null; then
        echo "Simulator process $pid exited before reporting results." >&2
        exit 1
    fi
    sleep 2
done
echo "Smoke result did not appear at $support/results.txt" >&2
exit 1
