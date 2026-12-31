#!/usr/bin/env bash
# make-mini-system.sh — build a minimal 96 MiB ext4 /system containing a custom
# static /system/bin/init (mini-init.c) and write it into partition p3 of the
# debug GPT disk (offset 19922944), replacing the empty placeholder.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
DISK=${DISK:-"$HERE/build/debug/disk.img"}
OUT=${OUT:-"$HERE/build/debug/mini-system.ext4"}
CC=${CROSS_CC:-aarch64-linux-gnu-gcc}
WORK=$(mktemp -d /tmp/opencode/ginkgo-mini.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/root/system/bin" "$(dirname "$OUT")"

"$CC" -static -O2 -o "$WORK/root/system/bin/init" "$HERE/mini-init.c"
truncate -s 96M "$OUT"
mkfs.ext4 -q -F -d "$WORK/root" "$OUT"
python3 - "$DISK" "$OUT" <<'PY'
import sys
from pathlib import Path
disk, img = sys.argv[1:3]
data = Path(img).read_bytes()
with open(disk, 'r+b') as f:
    f.seek(19922944)  # p3 system start (sector 38912 * 512)
    f.write(data)
PY
echo "wrote mini system with custom /system/bin/init into $DISK p3; image=$OUT"
