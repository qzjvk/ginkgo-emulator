#!/usr/bin/env bash
# run-debug-kernel.sh — boot the debug (PL011 console + virtio-blk) kernel with
# the real boot.img ramdisk and the debug GPT disk; capture serial log and report
# how far Android init gets.
#
# Usage: run-debug-kernel.sh [seconds=12]
# Env: QEMU, KERNEL_IMAGE, DISK, INITRD, OUT_DIR
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SECS=${1:-12}
QEMU=${QEMU:-"$HERE/build/qemu-system-aarch64"}
KERNEL_IMAGE=${KERNEL_IMAGE:-"$HERE/build/debug/Image-ginkgo-debug-pl011"}
DISK=${DISK:-"$HERE/build/debug/disk.img"}
INITRD=${INITRD:-"$HERE/build/debug/ramdisk-debug.cpio"}
OUT_DIR=${OUT_DIR:-"$HERE/build/debug"}
SMP=${SMP:-2}
MEM=${MEM:-2G}
LOG="$OUT_DIR/debug-boot.log"
mkdir -p "$OUT_DIR"
for f in "$QEMU" "$KERNEL_IMAGE" "$DISK" "$INITRD"; do
    [[ -f "$f" ]] || { echo "missing: $f" >&2; exit 1; }
done

set +e
timeout "$SECS" "$QEMU" \
    -M ginkgo -cpu cortex-a53 -smp "$SMP" -m "$MEM" \
    -display none -serial "file:$LOG" -monitor none \
    -dtb "$HERE/ginkgo-v0.dtb" \
    -drive "if=none,format=raw,id=hd0,file=$DISK" \
    -device virtio-blk-device,drive=hd0 \
    -kernel "$KERNEL_IMAGE" -initrd "$INITRD" \
    -append 'console=ttyAMA0,115200 loglevel=7 ignore_loglevel nokaslr panic=-1 androidboot.hardware=qcom androidboot.console=ttyAMA0 androidboot.selinux=permissive androidboot.boot_devices=soc/a007000.virtio_mmio' \
    >/dev/null 2>&1
set -e

echo "log: $LOG"
grep -aE 'Linux version|Booting Linux|vda: vda|by-name|init first stage started|mounted filesystem|check_fs|Failed to read vbmeta|Missing vbmeta|Failed to create devices|Kernel panic|reboot:|Run /init|Freeing unused' "$LOG" | tail -25 || true
grep -aq 'init first stage started' "$LOG" && grep -aq 'vda: vda1' "$LOG" && grep -aq 'EXT4-fs (vda3)' "$LOG"
