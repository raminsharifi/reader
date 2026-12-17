#!/bin/bash
# Install a PHONON_PROFILE build and download the shared Caramel-2 files first.
set -euo pipefail
device=${1:?Pass a physical iPad UDID}
pkg=com.phonon.reader.ipad
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
domain=(--device "$device" --domain-type appDataContainer --domain-identifier "$pkg")
path="Library/Application Support/Smoke/caramel.txt"
echo "Pending" > "$tmp/pending"
xcrun devicectl device copy to "${domain[@]}" --source "$tmp/pending" --destination "$path" >/dev/null
xcrun devicectl device process launch --device "$device" --terminate-existing "$pkg" -- --integration-smoke --check-caramel >/dev/null
for ((i=0; i<90; i++)); do
    sleep 2
    file="$tmp/result-$i"
    xcrun devicectl device copy from "${domain[@]}" --timeout 15 --source "$path" --destination "$file" >/dev/null
    if grep -q '^Complete' "$file"; then
        cat "$file"
        echo
        if grep -q '^FAIL' "$file"; then exit 1; fi
        [[ $(grep -c '^PASS caramel-2-' "$file") == 6 ]]
        [[ $(grep -c '^PASS Caramel-2 .* streamed' "$file") == 3 ]]
        exit 0
    fi
done
cat "$file"
echo "Incomplete. Check the device and PHONON_PROFILE build." >&2
exit 1
