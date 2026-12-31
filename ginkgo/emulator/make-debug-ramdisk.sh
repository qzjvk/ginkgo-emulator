#!/usr/bin/env bash
# make-debug-ramdisk.sh — repack the real boot.img ramdisk for QEMU debug boot:
#  * drop AVB flags from the system/vendor fstab lines (debug has no vbmeta chain)
#  * make /data a plain ext4 placeholder so the real system can mount it without
#    f2fs/keymaster metadata encryption (debug only; preformatted by
#    make-debug-disk-real.sh)
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SRC=${SRC:-${GINKGO_EVIDENCE:-$HOME/ginkgo-evidence}/s1-boot2/extracted/boot/ramdisk.cpio}
OUT=${OUT:-"$HERE/build/debug/ramdisk-debug.cpio"}
WORK=$(mktemp -d /tmp/opencode/ginkgo-rd.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/root" "$(dirname "$OUT")"
(cd "$WORK/root" && cpio -idm --quiet < "$SRC" 2>/dev/null)
sed -i -E '/by-name\/(system|vendor)/ s/,avb//g' "$WORK/root/system/etc/fstab.qcom"
python3 - "$WORK/root/system/etc/fstab.qcom" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
out = []
for line in p.read_text().splitlines():
    if line.startswith('#') or not line.strip():
        out.append(line)
        continue
    f = line.split()
    if len(f) >= 5 and f[1] == '/data':
        # /dev/block/... /data f2fs <mount opts> <fs_mgr flags>
        f[2] = 'ext4'
        f[3] = 'noatime,nosuid,nodev,discard'
        f[4] = 'latemount,wait,check'
        line = ' '.join(f)
    out.append(line)
p.write_text('\n'.join(out) + '\n')
PY
grep -n -E 'by-name/(system|vendor|userdata)' "$WORK/root/system/etc/fstab.qcom"
(cd "$WORK/root" && find . -print0 | cpio --null -o -H newc --quiet > "$OUT")
echo "built: $OUT"
