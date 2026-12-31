#!/usr/bin/env bash
# dump-big-partitions.sh — stream large ginkgo partitions over adb using on-device
# gzip -1 compression (faster over Wi-Fi than raw `cat`).
#
# Usage: dump-big-partitions.sh OUT_DIR PARTITION [PARTITION...]
# Env:   SERIAL, ADB
# Example:
#   SERIAL=<phone-ip>:<port> ./ginkgo/tools/dump-big-partitions.sh /tmp/ginkgo-real system vendor
set -euo pipefail

ADB=${ADB:-adb}
SERIAL=${SERIAL:-${ANDROID_SERIAL:-}}
OUT=${1:?usage: dump-big-partitions.sh OUT_DIR PARTITION...}
shift
[[ $# -ge 1 ]] || { echo "no partitions given" >&2; exit 1; }
mkdir -p "$OUT"
ADB_CMD=("$ADB")
[[ -n "$SERIAL" ]] && ADB_CMD+=(-s "$SERIAL")

# Require root over adb (LineageOS Rooted debugging + `adb root`).
if [[ "$("${ADB_CMD[@]}" shell id 2>/dev/null | tr -d '\r')" != *"uid=0"* ]]; then
    echo "error: adb shell is not root (run 'adb root' + reconnect first)" >&2
    exit 1
fi

for part in "$@"; do
    [[ "$part" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "bad partition name: $part" >&2; exit 1; }
    dest="$OUT/$part.img"
    tmp="$dest.part"
    rm -f "$tmp"
    echo "[$(date -u +%H:%M:%SZ)] dumping $part (gzip -1 stream)..."
    set +e
    "${ADB_CMD[@]}" exec-out "gzip -1 -c /dev/block/by-name/$part" 2>"$tmp.err" | gzip -dc > "$tmp"
    rc=${PIPESTATUS[0]}
    set -e
    if [[ $rc -ne 0 ]]; then
        echo "error: adb read failed for $part (rc=$rc)" >&2
        cat "$tmp.err" >&2 || true
        rm -f "$tmp" "$tmp.err"
        exit 1
    fi
    mv "$tmp" "$dest"
    rm -f "$tmp.err"
    ls -l "$dest"
    sha256sum "$dest"
done
echo "[$(date -u +%H:%M:%SZ)] done"
