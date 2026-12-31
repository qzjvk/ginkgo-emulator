#!/usr/bin/env bash
# Build the static aarch64 guest helper used by the VNC frame/input bridge.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CC=${CC:-aarch64-linux-gnu-gcc}
OUT=${OUT:-"$HERE/ginkgo-fbstream"}
"$CC" -O2 -static -Wall -Wextra -o "$OUT" "$HERE/ginkgo-fbstream.c"
echo "built: $OUT"
file "$OUT"
