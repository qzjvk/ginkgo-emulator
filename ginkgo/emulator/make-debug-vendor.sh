#!/usr/bin/env bash
# make-debug-vendor.sh — copy the real vendor.img and patch ONLY its copy's
# /etc/fstab.qcom so QEMU debug boot can mount the placeholder ext4 userdata
# without f2fs/keymaster metadata encryption. The source image is untouched.
#
# Usage: make-debug-vendor.sh [SRC_VENDOR_IMG] [OUT_DEBUG_VENDOR_IMG]
# Defaults target /tmp/opencode/ginkgo-real (the real dump stays out of the repo).
set -euo pipefail

SRC=${1:-/tmp/opencode/ginkgo-real/vendor.img}
OUT=${2:-/tmp/opencode/ginkgo-real/vendor-debug.img}
WORK=$(mktemp -d /tmp/opencode/ginkgo-vendor.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

[[ -f "$SRC" ]] || { echo "missing vendor image: $SRC" >&2; exit 1; }
mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
cp "$SRC" "$OUT"

debugfs -R 'cat /etc/fstab.qcom' "$OUT" 2>/dev/null > "$WORK/fstab.orig"
[[ -s "$WORK/fstab.orig" ]] || { echo "error: /etc/fstab.qcom not found in $SRC" >&2; exit 1; }
python3 - "$WORK/fstab.orig" "$WORK/fstab.mod" <<'PY'
import sys
from pathlib import Path
src, dst = map(Path, sys.argv[1:3])
out = []
for line in src.read_text().splitlines():
    if line.startswith('#') or not line.strip():
        out.append(line)
        continue
    f = line.split()
    if len(f) >= 5 and f[1] == '/data':
        f[2] = 'ext4'
        f[3] = 'noatime,nosuid,nodev,discard'
        f[4] = 'latemount,wait,check'
        line = ' '.join(f)
    elif len(f) >= 5 and ('/by-name/system' in f[0] or '/by-name/vendor' in f[0]):
        line = line.replace(',avb', '')
    out.append(line)
dst.write_text('\n'.join(out) + '\n')
PY

debugfs -w -R 'rm /etc/fstab.qcom' "$OUT" >/dev/null
debugfs -w -R "write $WORK/fstab.mod /etc/fstab.qcom" "$OUT" >/dev/null
debugfs -R 'cat /etc/fstab.qcom' "$OUT" 2>/dev/null | grep -E 'by-name/(system|vendor|userdata)'
echo "built: $OUT (source untouched: $SRC)"
