#!/usr/bin/env bash
# make-debug-disk.sh — create the small GPT debug disk for virtio-blk.
# Partitions: vbmeta (2M, debug flags=3 empty vbmeta), metadata (16M ext4),
# system (96M ext4), vendor (32M ext4), misc (2M), userdata (32M). Total 256M.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
OUT=${OUT:-"$HERE/build/debug/disk.img"}
VBMETA=${VBMETA:-"$HERE/vbmeta-debug.img"}
WORK=$(mktemp -d /tmp/opencode/ginkgo-disk.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$(dirname "$OUT")"

truncate -s 256M "$OUT"
sgdisk -o \
    -n 1:2048:+2M  -t 1:8300 -c 1:vbmeta \
    -n 2:0:+16M    -t 2:8300 -c 2:metadata \
    -n 3:0:+96M    -t 3:8300 -c 3:system \
    -n 4:0:+32M    -t 4:8300 -c 4:vendor \
    -n 5:0:+2M     -t 5:8300 -c 5:misc \
    -n 6:0:+32M    -t 6:8300 -c 6:userdata "$OUT" >/dev/null
for p in metadata:16M system:96M vendor:32M; do
    name=${p%%:*}; size=${p##*:}
    truncate -s "$size" "$WORK/$name.ext4"
    mkfs.ext4 -q -F "$WORK/$name.ext4"
done

python3 - "$OUT" "$WORK" "$VBMETA" <<'PY'
import sys
from pathlib import Path
disk, work, vbmeta = sys.argv[1:4]
def put(src, off):
    data = Path(src).read_bytes()
    with open(disk, 'r+b') as f:
        f.seek(off); f.write(data)
put(vbmeta, 1048576)                 # p1 vbmeta (sector 2048 * 512)
put(Path(work) / "metadata.ext4", 3145728)   # p2 metadata (sector 6144)
put(Path(work) / "system.ext4", 19922944)    # p3 system   (sector 38912)
put(Path(work) / "vendor.ext4", 120586240)   # p4 vendor   (sector 235520)
PY
echo "built: $OUT"
