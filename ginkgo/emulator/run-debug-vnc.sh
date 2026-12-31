#!/usr/bin/env bash
# run-debug-vnc.sh — boot the ginkgo debug kernel with the real LineageOS
# system/vendor debug overlays plus two raw virtio-blk disks used as the
# guest<->host VNC frame/input bridge, and serve the screen with the bundled
# standalone VNC server.
#
# With five virtio-blk drives Linux names them in reverse attach order:
#   hd0 GPT support disk -> vde   (by-name metadata/cache/userdata/...)
#   hd1 system           -> vdd   (partition_map -> system)
#   hd2 vendor           -> vdc   (partition_map -> vendor)
#   hd3 frame disk       -> vdb   (guest ginkgo-fbstream -> host VNC server)
#   hd4 input disk       -> vda   (host VNC server -> guest ginkgo-fbstream)
#
# Env: SYSTEM_IMG, VENDOR_IMG, FB_DISK, INPUT_DISK, OUT_DIR, SMP, MEM,
#      VNC_BIND (0.0.0.0), VNC_PORT (5900), START_VNC (1)
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SECS=${1:-7200}
QEMU=${QEMU:-"$HERE/build/qemu-system-aarch64"}
KERNEL_IMAGE=${KERNEL_IMAGE:-"$HERE/build/debug/Image-ginkgo-debug-pl011"}
DEBUG_DISK=${DEBUG_DISK:-"$HERE/build/debug/disk-real.img"}
SYSTEM_IMG=${SYSTEM_IMG:-/tmp/opencode/ginkgo-real/system-debug2.qcow2}
VENDOR_IMG=${VENDOR_IMG:-/tmp/opencode/ginkgo-real/vendor-debug-gpu.qcow2}
INITRD=${INITRD:-"$HERE/build/debug/ramdisk-debug.cpio"}
OUT_DIR=${OUT_DIR:-/tmp/opencode/ginkgo-real/run-vnc}
FB_DISK=${FB_DISK:-/tmp/opencode/ginkgo-real/fb.raw}
INPUT_DISK=${INPUT_DISK:-/tmp/opencode/ginkgo-real/input.raw}
SMP=${SMP:-8}
MEM=${MEM:-4G}
VNC_BIND=${VNC_BIND:-0.0.0.0}
VNC_PORT=${VNC_PORT:-5900}
VNC_WIDTH=${VNC_WIDTH:-360}
VNC_HEIGHT=${VNC_HEIGHT:-640}
START_VNC=${START_VNC:-1}
img_fmt() { case "$1" in *.qcow2) echo qcow2 ;; *) echo raw ;; esac; }
SYSTEM_FMT=${SYSTEM_FMT:-$(img_fmt "$SYSTEM_IMG")}
VENDOR_FMT=${VENDOR_FMT:-$(img_fmt "$VENDOR_IMG")}

for f in "$QEMU" "$KERNEL_IMAGE" "$DEBUG_DISK" "$SYSTEM_IMG" "$VENDOR_IMG" "$INITRD"; do
    [[ -f "$f" ]] || { echo "missing: $f" >&2; exit 1; }
done
mkdir -p "$OUT_DIR" "$(dirname "$FB_DISK")"

# Raw frame disk: 4096-byte header + two 2 MiB payload slots.
if [[ ! -f "$FB_DISK" || $(stat -c '%s' "$FB_DISK") -lt 8388608 ]]; then
    truncate -s 8388608 "$FB_DISK"
fi
if [[ ! -f "$INPUT_DISK" || $(stat -c '%s' "$INPUT_DISK") -lt 4096 ]]; then
    truncate -s 4096 "$INPUT_DISK"
fi

if [[ "$START_VNC" == "1" ]] && ! pgrep -f "$HERE/vnc/ginkgo-vnc.py" >/dev/null 2>&1; then
    nohup python3 "$HERE/vnc/ginkgo-vnc.py" \
        --bind "$VNC_BIND" --port "$VNC_PORT" \
        --fb "$FB_DISK" --input "$INPUT_DISK" \
        --width "$VNC_WIDTH" --height "$VNC_HEIGHT" \
        --initial "$HERE/evidence/real-android-home-2.png" \
        > "$OUT_DIR/vnc.log" 2>&1 &
    disown || true
    sleep 0.5
fi
HOSTIP=$(hostname -I 2>/dev/null | awk '{print $1}')
echo "VNC: vnc://${HOSTIP:-127.0.0.1}:${VNC_PORT}  (display :$((VNC_PORT - 5900)), no password; trusted LAN only)"

LOG="$OUT_DIR/real-system-boot.log"
set +e
timeout "$SECS" "$QEMU" \
    -M ginkgo -cpu cortex-a53 -smp "$SMP" -m "$MEM" \
    -display none -serial "file:$LOG" -monitor none \
    -dtb "$HERE/ginkgo-v0.dtb" \
    -drive "if=none,format=raw,id=hd0,file=$DEBUG_DISK" \
    -device virtio-blk-device,drive=hd0 \
    -drive "if=none,format=$SYSTEM_FMT,readonly=on,id=hd1,file=$SYSTEM_IMG" \
    -device virtio-blk-device,drive=hd1 \
    -drive "if=none,format=$VENDOR_FMT,readonly=on,id=hd2,file=$VENDOR_IMG" \
    -device virtio-blk-device,drive=hd2 \
    -drive "if=none,format=raw,id=hd3,file=$FB_DISK" \
    -device virtio-blk-device,drive=hd3 \
    -drive "if=none,format=raw,id=hd4,file=$INPUT_DISK" \
    -device virtio-blk-device,drive=hd4 \
    -kernel "$KERNEL_IMAGE" -initrd "$INITRD" \
    -append 'console=ttyAMA0,115200 loglevel=7 ignore_loglevel nokaslr panic=-1 androidboot.hardware=qcom androidboot.console=ttyAMA0 androidboot.selinux=permissive androidboot.bootdevice=a007000.virtio_mmio androidboot.boot_devices=soc/a007000.virtio_mmio,soc/a006000.virtio_mmio,soc/a005000.virtio_mmio androidboot.partition_map=vdd,system;vdc,vendor audit=0' \
    >/dev/null 2>&1
qrc=$?
set -e
echo "qemu rc=$qrc log: $LOG"
grep -aE 'init first stage started|init second stage started|EXT4-fs \(vdd\)|EXT4-fs \(vdc\)|apexd:|linkerconfig|sys\.boot_completed=1' "$LOG" | tail -12 || true
exit 0
