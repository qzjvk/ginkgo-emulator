#!/usr/bin/env bash
# run-baremetal.sh — compile and run the AArch64 bare-metal smoke payload on
# the experimental QEMU "ginkgo" machine (8x Cortex-A53, GICv3, PSCI HVC).
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
QEMU=${QEMU:-"$HERE/build/qemu-system-aarch64"}
CC=${CROSS_CC:-aarch64-linux-gnu-gcc}
OUT=${OUT:-"$HERE/build"}
mkdir -p "$OUT"

"$CC" -nostdlib -static -Wl,-Ttext=0x80000000 -o "$OUT/hello.elf" "$HERE/tests/hello.S"
timeout 10 "$QEMU" \
    -M ginkgo -cpu cortex-a53 -smp 8 -m 4G \
    -display none -serial none -monitor none \
    -semihosting-config enable=on,target=native \
    -kernel "$OUT/hello.elf"
