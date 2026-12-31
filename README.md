# Ginkgo emulator — real LineageOS 24 on QEMU (Redmi Note 8 / 8T)

This repository contains the **ginkgo** (`Redmi Note 8 / 8T`, Qualcomm SM6125
"trinket") emulator bring-up: a patched QEMU 10.2.1 machine named `ginkgo`, the
debug kernel/disk harness, real-device reference material, boot evidence, and a
standalone VNC server for viewing/controlling the emulated phone from a VNC
client (including phone VNC apps).

## Status

Using the real LineageOS 24 ginkgo `system` and `vendor` images (private files,
kept outside this repo) together with a debug kernel and documented local debug
overlays, Android boots to:

- `sys.boot_completed=1`
- user 0 `RUNNING_UNLOCKED`
- Launcher3 (`com.android.launcher3/.uioverrides.QuickstepLauncher`) resumed,
  drawn and visible
- validated 540×960 boot screenshots + live 360×640 VNC stream with touch and
  basic key forwarding

The result relies on **debug bypasses/stubs** for absent hardware (Keymaster/
TEE, BPF/netd, Bluetooth, time daemon, display/HWC, software ANGLE/SwiftShader
rendering, gralloc/ion); see
[`ginkgo/emulator/DEBUG-PATCHES.md`](ginkgo/emulator/DEBUG-PATCHES.md). This is
still a bring-up emulator, not a phone with real peripheral emulation, and
software rendering under TCG is slow (boot takes roughly 45–50 minutes).

## Quick start

```sh
# build the patched QEMU machine
./ginkgo/emulator/build-qemu.sh

# run emulator tests
python3 ginkgo/emulator/tests/test_emulator.py

# VNC-enabled run with the local debug system/vendor overlays
cd ginkgo/emulator
OUT_DIR=/tmp/opencode/ginkgo-real/run-vnc ./run-debug-vnc.sh 7200
# -> prints VNC: vnc://<host-lan-ip>:5900 (no password; trusted LAN only)
```

Full build/run instructions, environment variables, evidence and limitations:
[`ginkgo/emulator/README.md`](ginkgo/emulator/README.md).

## Repository layout

| Path | Contents |
|---|---|
| [`ginkgo/emulator/`](ginkgo/emulator/) | QEMU `ginkgo` machine patch, DTB, debug kernel/disk/ramdisk scripts, tests, VNC server + guest frame/input bridge, evidence, debug-patch inventory |
| [`ginkgo/README.md`](ginkgo/README.md) | ginkgo device reference: LineageOS 24 dump notes, partition map, S1 boot/AVB analysis |
| [`ginkgo/reference/`](ginkgo/reference/) | ginkgo `by-name` partition reference |
| [`ginkgo/tools/`](ginkgo/tools/) | ginkgo helper scripts (compressed big-partition dumper) |
| [`ginkgo/evidence/`](ginkgo/evidence/) | S1 boot/AVB evidence text and private-image SHA-256 record |

## Private / non-redistributed data

The real device images (`system.img`, `vendor.img`, the raw device dump, and the
debug qcow2 overlays) are **not** in this repository. Device-unique raw images,
IMEI/calibration material, local debug overlays and generated build artifacts
stay outside the repo. See [`ginkgo/README.md`](ginkgo/README.md) for what is
needed to reproduce the full boot locally.
