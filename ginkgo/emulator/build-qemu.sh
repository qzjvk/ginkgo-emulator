#!/usr/bin/env bash
# build-qemu.sh — build qemu-system-aarch64 10.2.1 with the experimental
# "ginkgo" machine (SM6125 / Redmi Note 8 bring-up skeleton).
#
# Output: ginkgo/emulator/build/qemu-system-aarch64
# Needs:  gcc, ninja, python3, glib2.0-dev, libpixman-1-dev, curl, tar, patch
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
VERSION=${QEMU_VERSION:-10.2.1}
WORK=${WORK:-/tmp/opencode/qemu-ginkgo}
BUILD="$WORK/build"
SRC="$WORK/qemu-$VERSION"
OUT=${OUT:-"$HERE/build/qemu-system-aarch64"}
TARBALL="$WORK/qemu-$VERSION.tar.xz"
JOBS=${JOBS:-$(nproc)}

mkdir -p "$WORK" "$HERE/build"
if [[ ! -f "$TARBALL" ]]; then
    echo "downloading QEMU $VERSION..."
    curl -fL --retry 3 -o "$TARBALL" "https://download.qemu.org/qemu-$VERSION.tar.xz"
fi
if [[ ! -d "$SRC" ]]; then
    echo "extracting..."
    tar -xf "$TARBALL" -C "$WORK"
fi

cp "$HERE/qemu/ginkgo.c" "$SRC/hw/arm/ginkgo.c"
# Apply the meson.build patch only if not already applied.
if ! grep -q "ginkgo.c" "$SRC/hw/arm/meson.build"; then
    (cd "$SRC" && patch -p1 < "$HERE/qemu/meson.build.patch")
fi

mkdir -p "$BUILD"
cd "$BUILD"
if [[ ! -f build.ninja ]]; then
    "$SRC/configure" \
        --target-list=aarch64-softmmu \
        --disable-docs --disable-gtk --disable-sdl --disable-vnc --disable-spice \
        --disable-opengl --disable-werror --disable-tools --disable-guest-agent \
        --disable-libssh --disable-bzip2 --disable-lzo --disable-snappy \
        --disable-lzfse --disable-zstd --disable-nettle --disable-gnutls \
        --disable-brlapi --disable-curl --disable-vde --disable-usb-redir \
        --disable-smartcard --disable-libusb --disable-libpmem --disable-rbd \
        --disable-glusterfs --disable-linux-aio --disable-debug-info
fi
ninja -j"$JOBS" qemu-system-aarch64
cp -f qemu-system-aarch64 "$OUT"
echo "built: $OUT"
"$OUT" -M help | grep '^ginkgo ' || true
