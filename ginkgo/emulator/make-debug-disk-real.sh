#!/usr/bin/env bash
# make-debug-disk-real.sh — GPT support disk for real-system boot.
# Partitions: vbmeta (2M, debug flags=3), metadata (16M ext4), misc (2M),
# userdata (1024M ext4 by default, debug placeholder), cache (32M ext4),
# bluetooth (4M vfat), dsp (16M ext4), modem (16M vfat), persist (8M ext4).
# Deliberately has NO system/vendor partitions: those are separate whole-ext4
# virtio disks mapped via androidboot.partition_map=vdb,system;vda,vendor.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
OUT=${OUT:-"$HERE/build/debug/disk-real.img"}
USERDATA_MB=${USERDATA_MB:-1024}
VBMETA=${VBMETA:-"$HERE/vbmeta-debug.img"}
WORK=$(mktemp -d /tmp/opencode/ginkgo-disk-real.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$(dirname "$OUT")"

truncate -s "$((USERDATA_MB + 256))M" "$OUT"
sgdisk -o \
    -n 1:2048:+2M  -t 1:8300 -c 1:vbmeta \
    -n 2:0:+16M    -t 2:8300 -c 2:metadata \
    -n 3:0:+2M     -t 3:8300 -c 3:misc \
    -n 4:0:+${USERDATA_MB}M -t 4:8300 -c 4:userdata \
    -n 5:0:+32M    -t 5:8300 -c 5:cache \
    -n 6:0:+4M     -t 6:8300 -c 6:bluetooth \
    -n 7:0:+16M    -t 7:8300 -c 7:dsp \
    -n 8:0:+16M    -t 8:8300 -c 8:modem \
    -n 9:0:+8M     -t 9:8300 -c 9:persist "$OUT" >/dev/null
for p in metadata:16M userdata:${USERDATA_MB}M cache:32M dsp:16M persist:8M; do
    name=${p%%:*}; size=${p##*:}
    truncate -s "$size" "$WORK/$name.ext4"
    mkfs.ext4 -q -F "$WORK/$name.ext4"
done
for p in bluetooth:4M modem:16M; do
    name=${p%%:*}; size=${p##*:}
    truncate -s "$size" "$WORK/$name.vfat"
    mkfs.vfat "$WORK/$name.vfat" >/dev/null
done

python3 - "$OUT" "$WORK" "$VBMETA" <<'PY'
import subprocess, re, sys
from pathlib import Path
disk, work, vbmeta = sys.argv[1:4]
def start(part):
    out = subprocess.check_output(['sgdisk', '-i', str(part), disk], text=True)
    return int(re.search(r'(?i)first sector: (\d+)', out).group(1)) * 512
def put(src, off):
    data = Path(src).read_bytes()
    with open(disk, 'r+b') as f:
        f.seek(off); f.write(data)
put(vbmeta, start(1))
for part, name in [(2, 'metadata.ext4'), (4, 'userdata.ext4'), (5, 'cache.ext4'),
                   (6, 'bluetooth.vfat'), (7, 'dsp.ext4'), (8, 'modem.vfat'),
                   (9, 'persist.ext4')]:
    put(Path(work) / name, start(part))
PY
echo "built: $OUT"
