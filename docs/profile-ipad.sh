#!/bin/bash
# Attach Instruments to a running Phonon build on an explicitly selected real iPad.
set -euo pipefail
umask 077
if [[ $# -lt 2 || $# -gt 4 || ! "$1" =~ ^[[:xdigit:]-]+$ || ! "$2" =~ ^[1-9][0-9]*$ ]]; then
    echo "usage: $0 IPAD_UDID PID [TEMPLATE] [DURATION]" >&2
    exit 2
fi
udid=$1
pid=$2
template=${3:-Time Profiler}
duration=${4:-90s}
if [[ ! "$duration" =~ ^[1-9][0-9]*[sm]$ ]]; then
    echo "Specify a positive duration in seconds or minutes, e.g. 90s or 5m." >&2
    exit 2
fi
devices=$(mktemp "${TMPDIR:-/tmp}/phonon-devices.XXXXXXXX")
trap 'rm -f "$devices"' EXIT
# An explicit path also permits testing the guard with a local CoreDevice installation.
device_command=(xcrun devicectl)
if [[ -n "${DEVICECTL:-}" ]]; then
    device_command=("$DEVICECTL")
fi
"${device_command[@]}" list devices --timeout 15 --json-output "$devices" >/dev/null
python3 - "$devices" "$udid" <<'PY'
import json, sys
with open(sys.argv[1]) as inventory:
    for device in json.load(inventory)['result']['devices']:
        hw = device.get('hardwareProperties', {})
        if (hw.get('udid', '').lower() == sys.argv[2].lower()
                and hw.get('deviceType') == 'iPad' and hw.get('reality') == 'physical'):
            print("Target:", hw.get('marketingName', 'iPad'))
            break
    else:
        sys.exit("No matching physical iPad. Copy the hardware UDID, not a simulator or CoreDevice identifier.")
PY
root=${PHONON_TRACE_DIR:-"$HOME/Phonon-Traces"}
mkdir -p "$root"
out=$(mktemp -d "$root/run.XXXXXXXX")
echo "Output: $out"
printf 'UTC=%s\nTemplate=%s\nDuration=%s\nPID=%s\n' \
    "$(date -u +%FT%TZ)" "$template" "$duration" "$pid" > "$out/run.txt"
git -C "$(dirname "$0")" rev-parse HEAD >> "$out/run.txt"
xcrun xctrace record --device "$udid" --attach "$pid" --template "$template" \
    --time-limit "$duration" --output "$out/reader.trace"
xcrun xctrace export --input "$out/reader.trace" --toc --output "$out/contents.xml"
