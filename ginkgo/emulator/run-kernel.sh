#!/usr/bin/env bash
# run-kernel.sh — boot the real LineageOS 24 ginkgo kernel Image + boot.img
# ramdisk on the experimental QEMU "ginkgo" machine for N seconds, then sample
# the CPU state from the monitor and quit.
#
# The LineageOS kernel has CONFIG_SERIAL_MSM_GENI_CONSOLE=n and no earlycon,
# so this stage is intentionally console-less: evidence = PSCI HVC handling,
# no QEMU faults, monitor PC sample, and exception log.
#
# Usage: run-kernel.sh [seconds=10]
# Env:   QEMU, KERNEL_IMAGE, INITRD, OUT_DIR
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SECS=${1:-10}
QEMU=${QEMU:-"$HERE/build/qemu-system-aarch64"}
EVIDENCE_DIR=${GINKGO_EVIDENCE:-$HOME/ginkgo-evidence}
KERNEL_IMAGE=${KERNEL_IMAGE:-$EVIDENCE_DIR/s1-boot2/extracted/boot/kernel.Image}
INITRD=${INITRD:-$EVIDENCE_DIR/s1-boot2/extracted/boot/ramdisk.cpio}
OUT_DIR=${OUT_DIR:-"$HERE/build"}
SMP=${SMP:-2}
MEM=${MEM:-2G}
mkdir -p "$OUT_DIR"

[[ -f "$KERNEL_IMAGE" ]] || { echo "missing kernel Image: $KERNEL_IMAGE" >&2; exit 1; }
[[ -f "$INITRD" ]] || { echo "missing initrd: $INITRD" >&2; exit 1; }

MON="$OUT_DIR/kernel-monitor.log"
INTLOG="$OUT_DIR/kernel-int.log"
rm -f "$MON" "$INTLOG"

# Sample the monitor just before quitting; QEMU exits via the monitor's quit.
(
    sleep "$SECS"
    printf 'info registers\nquit\n'
) | timeout $((SECS + 15)) "$QEMU" \
    -M ginkgo -cpu cortex-a53 -smp "$SMP" -m "$MEM" \
    -display none -serial none -monitor stdio \
    -dtb "$HERE/ginkgo-v0.dtb" \
    -kernel "$KERNEL_IMAGE" -initrd "$INITRD" \
    -append 'console=null nokaslr androidboot.hardware=qcom androidboot.console=ttyMSM0 androidboot.selinux=permissive' \
    -d int,guest_errors -D "$INTLOG" > "$MON" 2>&1 || true

PC=$(grep -aoE 'PC=[0-9a-f]+' "$MON" | tail -1 | cut -d= -f2 || true)
PSCI=$(grep -c 'handled as PSCI call' "$INTLOG" 2>/dev/null || true)
echo "seconds=$SECS smp=$SMP mem=$MEM pc=${PC:-<none>} psci_calls=${PSCI:-0}"
echo "monitor: $MON"
echo "intlog:  $INTLOG"
[[ -n "$PC" ]]
