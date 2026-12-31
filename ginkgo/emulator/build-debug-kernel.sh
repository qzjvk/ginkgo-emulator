#!/usr/bin/env bash
# build-debug-kernel.sh — build a console-enabled debug kernel from LineageOS
# android_kernel_xiaomi_sm6125 (lineage-24.0) for the QEMU ginkgo machine.
#
# Changes vs the real device kernel (see debug-kernel-qemu.patch + debug-config):
#   * CONFIG_SERIAL_AMBA_PL011=y / CONFIG_SERIAL_AMBA_PL011_CONSOLE=y (debug UART)
#   * CONFIG_VIRTIO / VIRTIO_MMIO / VIRTIO_BLK=y (debug virtio-blk storage)
#   * CONFIG_RANDOMIZE_BASE=n, CONFIG_DEBUG_INFO=n (stable addresses, faster build)
#   * QCOM SCM calls stubbed to -ENODEV (no TrustZone/SCM firmware in QEMU)
#   * GCC 15 fallthrough preprocessor guard
#
# These changes make boot observability possible; the untouched production
# kernel Image from the device dump is still tested by run-kernel.sh.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
KERNEL_SRC=${KERNEL_SRC:-/tmp/opencode/ginkgo-kernel}
KOUT=${KOUT:-/tmp/opencode/ginkgo-kbuild}
OUT=${OUT:-"$HERE/build/debug"}
REPO_URL=${KERNEL_REPO:-https://github.com/LineageOS/android_kernel_xiaomi_sm6125.git}
BRANCH=${KERNEL_BRANCH:-lineage-24.0}
BASE_COMMIT=e51dd574901c25905eb8a489ec3aead9e0819af8
CC=${CROSS_COMPILE:-aarch64-linux-gnu-}
JOBS=${JOBS:-$(nproc)}

if [[ ! -d "$KERNEL_SRC/.git" ]]; then
    echo "cloning kernel source (shallow) into $KERNEL_SRC..."
    git clone --depth 1 --single-branch --branch "$BRANCH" "$REPO_URL" "$KERNEL_SRC"
fi
if ! git -C "$KERNEL_SRC" apply --reverse --check "$HERE/debug-kernel-qemu.patch" 2>/dev/null; then
    git -C "$KERNEL_SRC" apply "$HERE/debug-kernel-qemu.patch"
fi

mkdir -p "$KOUT" "$OUT"
cp "$HERE/debug-config" "$KOUT/.config"
make -C "$KERNEL_SRC" ARCH=arm64 CROSS_COMPILE="$CC" O="$KOUT" olddefconfig >/dev/null
make -C "$KERNEL_SRC" ARCH=arm64 CROSS_COMPILE="$CC" O="$KOUT" KCFLAGS=-Wno-error -j"$JOBS" Image
cp "$KOUT/arch/arm64/boot/Image" "$OUT/Image-ginkgo-debug-pl011"
cp "$KOUT/System.map" "$OUT/System.map-debug"
echo "built: $OUT/Image-ginkgo-debug-pl011"
