#!/bin/bash
# Run against an already installed, development-signed PHONON_PROFILE build.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
device=${1:?Pass the physical iPad UDID}
assets=${2:?Pass the directory containing the verified voice packages}
shift 2
for flag in "$@"; do
    case "$flag" in
        --check-assistant|--two-workers) ;;
        *) echo "Unknown test option: $flag" >&2; exit 2 ;;
    esac
done
echo "Profile options: $*"
bundle=com.phonon.reader.ipad
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
xcrun devicectl device info details --device "$device" --timeout 15 --json-output "$temp/details.json" >/dev/null
python3 - "$temp/details.json" <<'PY'
import json, sys
with open(sys.argv[1]) as src:
    device = json.load(src)["result"]
hardware = device["hardwareProperties"]
if hardware.get("deviceType") != "iPad" or hardware.get("reality") != "physical":
    sys.exit("This check requires a physical iPad.")
if device["deviceProperties"].get("developerModeStatus") != "enabled":
    sys.exit("Enable Developer Mode on the iPad.")
print("Checking", hardware.get("marketingName"), "iPadOS", device["deviceProperties"].get("osVersionNumber"))
PY
python3 "$here/make-fixture.py" "$temp/fixture.epub"
files=(
    gradium_phonon/phonon-31m-en-q8_0.gguf
    gradium_phonon/default-voice.safetensors
    pocket_tts/pocket-tts-english-q8_0.gguf
    pocket_tts/embeddings/alba.safetensors
)
if [[ -f "$assets/pocket_tts/embeddings/anna.safetensors" ]]; then
    files+=(pocket_tts/embeddings/anna.safetensors)
fi
"$here/check-assets.sh" "$assets"
domain=(--device "$device" --domain-type appDataContainer --domain-identifier "$bundle")
root="Library/Application Support/Smoke"
send() {
    xcrun devicectl device copy to "${domain[@]}" --timeout 120 --source "$1" --destination "$root/$2" >/dev/null
}
send "$temp/fixture.epub" fixture.epub
for file in "${files[@]}"; do
    send "$assets/$file" "Models/$file"
done
# Clear the previous report before launch so a crash cannot pass a later run.
echo 'PENDING' > "$temp/pending"
send "$temp/pending" results.txt
xcrun devicectl device process launch --device "$device" --terminate-existing "$bundle" -- --integration-smoke "$@" >/dev/null
for ((attempt=0; attempt<90; attempt++)); do
    sleep 2
    report="$temp/report-$attempt"
    xcrun devicectl device copy from "${domain[@]}" --timeout 15 --source "$root/results.txt" --destination "$report" >/dev/null
    if grep -q '^PENDING' "$report"; then continue; fi
    cat "$report"
    if grep -q '^FAIL' "$report"; then exit 1; fi
    grep -q '^PASS Local Battery Saver: two non-silent' "$report"
    grep -q '^PASS Local Studio: two non-silent' "$report"
    exit 0
done
echo 'No result. Check the device is unlocked and the installed build uses PHONON_PROFILE.' >&2
exit 1
