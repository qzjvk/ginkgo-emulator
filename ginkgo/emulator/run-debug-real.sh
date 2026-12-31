#!/usr/bin/env bash
# run-debug-real.sh — boot the debug kernel with the REAL ginkgo system.img and
# patched vendor-debug.img (whole-ext4 virtio-blk disks) alongside the debug GPT
# support disk that carries vbmeta/metadata/misc/userdata/cache/bluetooth/dsp/
# modem/persist. Uses androidboot.partition_map to map /dev/vdb -> system and
# /dev/vda -> vendor (virtio-mmio transports are enumerated newest-first).
#
# Build the support disk with make-debug-disk-real.sh and the patched vendor
# copy with make-debug-vendor.sh; then run this script.
#
# Usage: run-debug-real.sh [seconds=90]
# Env: QEMU, KERNEL_IMAGE, DEBUG_DISK, SYSTEM_IMG, VENDOR_IMG, INITRD, OUT_DIR,
#      SMP, MEM
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SECS=${1:-90}
QEMU=${QEMU:-"$HERE/build/qemu-system-aarch64"}
KERNEL_IMAGE=${KERNEL_IMAGE:-"$HERE/build/debug/Image-ginkgo-debug-pl011"}
DEBUG_DISK=${DEBUG_DISK:-"$HERE/build/debug/disk-real.img"}
SYSTEM_IMG=${SYSTEM_IMG:-/tmp/opencode/ginkgo-real/system.img}
VENDOR_IMG=${VENDOR_IMG:-/tmp/opencode/ginkgo-real/vendor-debug.img}
img_fmt() { case "$1" in *.qcow2) echo qcow2 ;; *) echo raw ;; esac; }
SYSTEM_FMT=${SYSTEM_FMT:-$(img_fmt "$SYSTEM_IMG")}
VENDOR_FMT=${VENDOR_FMT:-$(img_fmt "$VENDOR_IMG")}
INITRD=${INITRD:-"$HERE/build/debug/ramdisk-debug.cpio"}
OUT_DIR=${OUT_DIR:-"$HERE/build/debug"}
SMP=${SMP:-2}
MEM=${MEM:-2G}
LOG="$OUT_DIR/real-system-boot.log"
mkdir -p "$OUT_DIR"
for f in "$QEMU" "$KERNEL_IMAGE" "$DEBUG_DISK" "$SYSTEM_IMG" "$VENDOR_IMG" "$INITRD"; do
    [[ -f "$f" ]] || { echo "missing: $f" >&2; exit 1; }
done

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
    -kernel "$KERNEL_IMAGE" -initrd "$INITRD" \
    -append 'console=ttyAMA0,115200 loglevel=7 ignore_loglevel nokaslr panic=-1 androidboot.hardware=qcom androidboot.console=ttyAMA0 androidboot.selinux=permissive androidboot.bootdevice=a007000.virtio_mmio androidboot.boot_devices=soc/a007000.virtio_mmio,soc/a006000.virtio_mmio,soc/a005000.virtio_mmio androidboot.partition_map=vdb,system;vda,vendor' \
    >/dev/null 2>&1
set -e

echo "log: $LOG"
grep -aE 'init first stage started|init second stage started|EXT4-fs \(vda\)|EXT4-fs \(vdb\)|EXT4-fs \(vdc[0-9]*\)|apexd:|linkerconfig|SELinux: Loaded|bootanim|hwcomposer|vold|Kernel panic|reboot:|Failed' "$LOG" | tail -35 || true
grep -aq 'init first stage started' "$LOG" && grep -aq 'EXT4-fs (vdb)' "$LOG" && grep -aq 'init second stage started' "$LOG"
