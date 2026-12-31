# Ginkgo emulator — QEMU bring-up machine for Redmi Note 8 / 8T (`ginkgo`)

Experimental QEMU 10.2.1 machine named `ginkgo` for the real-hardware target
**Redmi Note 8 / 8T (`ginkgo`, SM6125 / Snapdragon 665)** plus a boot harness
for the real LineageOS 24 ginkgo system/vendor images (private, outside repo).

**Current status (run `gpu55`): the real LineageOS 24 ginkgo system + vendor
boot through Android to `sys.boot_completed=1`, user 0 is
`RUNNING_UNLOCKED`, and the Launcher3 home screen renders and is top-resumed
(`reportedDrawn=true`, `nowVisible=true`).** This is still a bring-up machine:
the result relies on a debug kernel and many explicit **debug bypasses/stubs**
for absent hardware (Keymaster/KeyMint, netd/BPF, Bluetooth, time daemon,
display/HWC, software ANGLE/SwiftShader rendering, gralloc/ion) documented in
[`DEBUG-PATCHES.md`](DEBUG-PATCHES.md). Under TCG boot takes ~52 minutes to
`sys.boot_completed=1`, and software rendering is slow.

## Verified state (run `gpu55`)

| Component | State |
|---|---|
| QEMU machine `ginkgo` (`qemu/ginkgo.c`, `qemu/meson.build.patch`) | Built; listed in `qemu-system-aarch64 -M help` |
| CPU cluster | **8× Cortex-A53** (`cortex-a53-arm-cpu`), affinities 0..7 — simplification; real SoC is 4× Cortex-A73 + 4× Cortex-A53 |
| RAM | 0x80000000, 4 GiB with `-m 4G` (default 4 GiB) |
| GICv3 | `arm-gic-v3`, revision 3, 512 SPIs, GICD `0x0f200000`, GICR `0x0f300000` |
| Generic timer + PSCI | arch timer PPIs wired; PSCI via HVC; CPU0 EL1 |
| Boot loading | QEMU `-kernel` / `-dtb` / `-initrd`; DTB `/memory`, `/psci`, bootargs injected |
| Bare-metal smoke test | `tests/hello.S` runs, prints via AArch64 semihosting, exits 0 |
| Real ginkgo kernel (unmodified) | Real LineageOS 24 `kernel.Image` + boot ramdisk execute (PSCI HVC + kernel VA PC samples) |
| Debug PL011 console | PL011 at `0x09000000` (SPI 1), **debug kernel only** |
| Debug virtio-blk storage | 8 virtio-mmio transports at `0x0a000000+i*0x1000` (SPI 16..23), newest first; `vda/vdb/vdc` mapping matches `androidboot.partition_map` |
| Debug GPT disk (`make-debug-disk.sh`) | 256 MiB: `vbmeta`, `metadata`, `system`/`vendor` placeholder, `misc`, `userdata` |
| Real-system support disk (`make-debug-disk-real.sh`) | GPT disk with `vbmeta`, `metadata`, `misc`, `userdata` (1 GiB default), `cache`, `bluetooth`, `dsp`, `modem`, `persist`; no system/vendor partitions |
| Real system/vendor boot | Real 4.83 GB `system.img` + 1.61 GB `vendor.img` attached as raw/sparse virtio-blk disks; debug kernel reaches second-stage init, apexd, linkerconfig, vold, `/data`, SurfaceFlinger/hwcomposer, zygote and system_server |
| Full Android boot (`gpu55`) | `sys.boot_completed=1` (~3093 s guest uptime), `State: RUNNING_UNLOCKED`, `ce_available=true`; `com.android.launcher3/.uioverrides.QuickstepLauncher` `RESUMED`, `reportedDrawn=true`, `nowVisible=true`; valid 540×960 PNG screenshots of the Launcher home screen (`evidence/real-android-home-1.png`, `-2.png`); no system_server/Launcher crash over the 2-hour run after raising ART finalizer timeout |
| Real device hardware support | **No** — display/touch, UFS/eMMC, GENI UART, USB, audio, modem/Hexagon, Wi-Fi, Bluetooth, camera, sensors, TEE/Keymaster are absent or stubbed; see limitations |

## Platform facts used (from real ginkgo dump + upstream DTS)

Source: `LineageOS/android_kernel_xiaomi_sm6125`, branch `lineage-24.0`,
commit `e51dd574901c25905eb8a489ec3aead9e0819af8`
(`arch/arm64/boot/dts/qcom/trinket.dtsi`, `trinket-qupv3.dtsi`, and
`arch/arm64/boot/dts/xiaomi/ginkgo/*`).

- GICD `0x0f200000` +0x10000; GICR `0x0f300000` +0x100000; PPI 9 maintenance
- Arch timer 19.2 MHz; MPM timer `0x0f120000`
- GENI console UART `0x4a90000` +0x4000, **SPI 331** (`qupv3_se4_2uart`)
- UFS `0x4804000` +0x3000 (+ UFS ICE `0x4810000`), **SPI 356**; eMMC/SDCC also exists
- SPMI PMIC arbiter `0x1c40000` +0x1100, SPI 183
- CPU0–3 little (capacity 1024), CPU4–7 big (1638), PSCI
- Real kernel: Linux/arm64 4.14.357-openela, 4 KiB pages, 39-bit VA, 8 CPUs,
  HZ=100, GICv3/PSCI/arch timer, Android 17, `console=null` by default and
  `CONFIG_SERIAL_MSM_GENI_CONSOLE` is **not set** in the LineageOS kernel.

The v0 emulator deliberately uses QEMU's own GIC/timer addresses *as specified
in `ginkgo-v0.dtb`*; the DTB is a QEMU-bring-up DTB, not the full ginkgo board
DTB. `arm_load_dtb()` replaces `/memory` with QEMU RAM base/size and injects
`/psci` and `/chosen/bootargs`.

## Build

`build/qemu-system-aarch64` (37 MB, ignored) is built from QEMU 10.2.1 with
`qemu/ginkgo.c` + `qemu/meson.build.patch`. To reproduce:

```sh
# build deps: gcc ninja-build python3 libglib2.0-dev libpixman-1-dev curl tar patch
./ginkgo/emulator/build-qemu.sh
# -> ginkgo/emulator/build/qemu-system-aarch64
```

Requires `gcc-aarch64-linux-gnu` for the bare-metal test.

## Run

```sh
cd /path/to/phone-emu
# 1. bare-metal smoke (8 CPUs, GICv3, PSCI, semihosting)
./ginkgo/emulator/run-baremetal.sh
# GINKGO-QEMU: bare-metal boot OK

# 2. untouched real ginkgo kernel + boot.img ramdisk, 12-second monitor sample
./ginkgo/emulator/run-kernel.sh 12
# seconds=12 smp=2 mem=2G pc=ffffff80128287fc psci_calls=198

# 3. debug kernel with PL011 console + placeholder virtio-blk disk
./ginkgo/emulator/build-debug-kernel.sh
./ginkgo/emulator/make-debug-disk.sh
./ginkgo/emulator/make-debug-ramdisk.sh
./ginkgo/emulator/run-debug-kernel.sh 12

# 4. real system + vendor bring-up test (private images kept outside repo)
#    dump system/vendor via ginkgo/tools/dump-big-partitions.sh; they land in
#    /tmp/opencode/ginkgo-real/{system.img,vendor.img}.
./ginkgo/emulator/make-debug-disk-real.sh       # -> build/debug/disk-real.img
./ginkgo/emulator/make-debug-ramdisk.sh         # ext4 /data in debug ramdisk fstab
./ginkgo/emulator/make-debug-vendor.sh \
    /tmp/opencode/ginkgo-real/vendor.img \
    /tmp/opencode/ginkgo-real/vendor-debug.img  # fstab-only copy; source untouched
SMP=8 MEM=4G ./ginkgo/emulator/run-debug-real.sh 150

# 5. full Android boot with the local debug overlays (not in repo; see
#    DEBUG-PATCHES.md). run-debug-real.sh accepts qcow2 overlays directly:
SMP=8 MEM=4G \
  SYSTEM_IMG=/tmp/opencode/ginkgo-real/system-debug2.qcow2 \
  VENDOR_IMG=/tmp/opencode/ginkgo-real/vendor-debug-gpu.qcow2 \
  OUT_DIR=/tmp/opencode/ginkgo-real/run-gpu55 \
  ./ginkgo/emulator/run-debug-real.sh 7200
# Boot reaches sys.boot_completed=1 after ~52 min guest uptime (~3100 s serial);
# the diagnostic script installed in the overlay then provisions the guest,
# starts Launcher3, and saves screenshots/state under /data/ginkgo-debug.

# 6. emulator tests
python3 ginkgo/emulator/tests/test_emulator.py
# 8 tests, 0 failures when the private images are present

# 7. VNC-enabled run (phone-friendly view + touch forwarding)
./ginkgo/emulator/run-debug-vnc.sh 7200
# Starts the standalone VNC server on 0.0.0.0:5900 (no password; trusted LAN
# only) and prints e.g.  VNC: vnc://<host-lan-ip>:5900
# Connect from any VNC client, including phone apps.
```

### VNC / phone access

`run-debug-vnc.sh` adds two raw virtio-blk disks to the QEMU command
(`/tmp/opencode/ginkgo-real/fb.raw` and `input.raw`). With five virtio-blk
drives Linux names them in reverse attach order, so the command line maps
`system=vdd`, `vendor=vdc`, and the GPT support disk is `vde`; the frame disk is
`vdb` and input disk is `vda`.

- Guest `ginkgo-fbstream` (static helper built by
  `vnc/build-fbstream.sh`; installed in the debug vendor overlay) waits for the
  post-boot setup script to resize the UI to 360×640 (density 147, same ~393dp
  layout), then captures raw `screencap` frames in a loop, converts them to
  RGB565, and publishes them in a double-buffered header on `/dev/block/vdb`.
  Input commands are dispatched asynchronously (`/system/bin/cmd input ...`)
  so taps never block frame capture, and `screencap` is killed as soon as its
  raw pixel payload is read instead of waiting for its slow teardown.
- The helper also polls `/dev/block/vda` with `O_DIRECT` for tap/swipe/key
  commands and injects them with `/system/bin/input`.
- Host `vnc/ginkgo-vnc.py` is a dependency-free RFB 3.8 server serving the
  latest frame on port 5900 (raw encoding, true-colour clients, no VNC
  password), scaled to a fixed 360×640 stream. It also accepts pointer
  tap/swipe and basic key events. Before the first live frame arrives it serves
  the committed Launcher screenshot (scaled to 360×640) as a placeholder.
- Rendering is still software SwiftShader under TCG, so live frame updates are
  slow (minutes per frame, not video); input commands are queued/forwarded with
  the same TCG latency. This is intended for phone-side viewing/light control on
  the LAN, not interactive gaming.
```

### Debug kernel changes (observability only, not the real device kernel)

[`debug-kernel-qemu.patch`](debug-kernel-qemu.patch) + [`debug-config`](debug-config)
built from `LineageOS/android_kernel_xiaomi_sm6125` `lineage-24.0`
(`e51dd574...`): enable `SERIAL_AMBA_PL011(_CONSOLE)`, `VIRTIO(_MMIO)(_BLK)`,
disable KASLR/DEBUG_INFO, stub QCOM SCM SMC calls to `-ENODEV`, and add a GCC 15
fallthrough preprocessor guard. The original device kernel Image is untouched
and still tested by `run-kernel.sh`.

### Storage / bring-up findings

- DTB `firmware/android/vbmeta/parts = "vbmeta"` supplies the vbmeta partition
  name; without it first-stage reports `Missing vbmeta partitions`.
- `androidboot.boot_devices=soc/a007000.virtio_mmio,...` matches sysfs; ueventd
  creates `/dev/block/by-name/*`.
- `androidboot.bootdevice=a007000.virtio_mmio` is required so
  `/dev/block/bootdevice` exists for vendor fstab entries (`cache`, `bluetooth`,
  `dsp`, `modem`, `persist`, `userdata`).
- The debug ramdisk fstab strips `avb` from system/vendor and makes `/data`
  plain ext4; `make-debug-vendor.sh` patches the vendor copy's `/etc/fstab.qcom`
  so `/data` mounts without f2fs/fileencryption/TEE metadata keys.
- Whole-ext4 `system.img`/`vendor.img` attach as raw/sparse virtio disks;
  virtio-mmio enumerates newest-first, so `hd0=disk-real.img, hd1=system,
  hd2=vendor` appears as `vdc` (GPT), `vdb` (system), `vda` (vendor).

### Reaching full Android boot (debug overlays)

Earlier bring-up stopped in `post-fs-data` at `vdc keymaster earlyBootEnded`
and at hwcomposer/zygote failures. The debug overlays replace those absent
subsystems with explicit stubs and software graphics:

- `init.rc` skips unrelated Keymaster/keystore/odsign waits; `netd`/`bpfloader`
  BPF initialization is stubbed; fake KeyMint/Keymaster compatibility libraries
  allow keystore2 to start; `gatekeeperd` is patched to avoid hardware
  GateKeeper.
- `vendor.hwcomposer-2-4`/QCOM HWC is reduced to a null-display path
  (`vendor.display.enable_null_display=1`, `HandlePluggableDisplays` stub);
  SurfaceFlinger and HWUI render through **ANGLE on SwiftShader Vulkan** with
  the custom memfd `libion`/`libgralloccore` patches (padding + size validation
  and memfd-safe `CleanBuffer`).
- A patched `libhwui.so` tolerates ANGLE context teardown, fixing SystemUI and
  Launcher3 crash loops seen in earlier runs.
- `dalvik.vm.finalizer-timeout-ms=900000` (and thread-suspend timeout) raises
  ART's 10 s finalizer watchdog, which otherwise kills system_server/Launcher
  under slow TCG.
- Exact changed files and binary patch details are in
  [`DEBUG-PATCHES.md`](DEBUG-PATCHES.md). These artifacts are local debug
  overlays and are not redistributed.

## Evidence (`evidence/`)

- [`real-android-home-1.png`](evidence/real-android-home-1.png),
  [`real-android-home-2.png`](evidence/real-android-home-2.png) — 540×960 guest
  `screencap` PNGs from run `gpu55`: Launcher3 home screen with status bar,
  search/clock widget, dock icons and gesture pill
- [`real-android-boot-state.txt`](evidence/real-android-boot-state.txt) —
  curated live-guest state: `boot_completed=1`, user `RUNNING_UNLOCKED`,
  Launcher3 `RESUMED`/`reportedDrawn=true`/`nowVisible=true`, window stack,
  provisioning/display resize, `screencap` return codes, timeout properties
- [`real-android-boot-serial.log`](evidence/real-android-boot-serial.log) —
  PL011 serial excerpts from run `gpu55`: first/second-stage init, ext4
  mounts, apexd 39 packages, linkerconfig, zygote, `sys.boot_completed=1`
- [`qemu-version.txt`](evidence/qemu-version.txt) — QEMU 10.2.1 on Ubuntu 26.04
- [`machine.txt`](evidence/machine.txt) — `ginkgo` machine listed
- [`baremetal.log`](evidence/baremetal.log) — semihosting output, exit 0
- [`kernel-run.log`](evidence/kernel-run.log) — 12 s real-kernel sample
- [`kernel-monitor.log`](evidence/kernel-monitor.log) — `info registers` sample
- [`kernel-int.log`](evidence/kernel-int.log) — QEMU exception log (PSCI HVC)
- [`debug-boot-mounts.log`](evidence/debug-boot-mounts.log) — PL011 serial log:
  by-name enumeration, `/metadata` + `/system` (vda2/vda3) mounted
- [`real-system-data-post-fs.log`](evidence/real-system-data-post-fs.log) — 8-CPU
  170 s real system+vendor boot: second-stage init, apexd, linkerconfig, vold,
  `/data` mount, SF/hwcomposer start, pre-overlay Keymaster stall
- [`debug-boot-mini-system.log`](evidence/debug-boot-mini-system.log),
  [`debug-boot-init-stage.log`](evidence/debug-boot-init-stage.log),
  [`debug-boot-with-virtio.log`](evidence/debug-boot-with-virtio.log) —
  earlier bring-up steps (superseded)
- [`../evidence/real-system-vendor-sha256.txt`](../evidence/real-system-vendor-sha256.txt)
  — SHA-256/size of the private real `system`/`vendor` images

## Honest limitations / next steps

1. **Debug bypasses, not hardware models.** Keymaster/TEE, BPF/netd,
   gatekeeper, Bluetooth, time daemon, odsign and HWC/display are stubbed or
   patched; the overlays are local debug artifacts (inventory in
   [`DEBUG-PATCHES.md`](DEBUG-PATCHES.md)) and are not reproducible from this
   repo alone.
2. **Software rendering only.** ANGLE/SwiftShader on QEMU TCG is extremely
   slow: ~52 min to `sys.boot_completed=1` at 8 vCPUs and ~10 min for the first
   Launcher frame; the screenshots use a runtime `wm size 540x960` override.
   Real Adreno/MDSS acceleration is not modelled.
3. **Peripherals absent.** No real GENI UART (debug kernel uses PL011), no
   UFS/eMMC (virtio-blk + GPT support disk), no USB/audio/modem/Hexagon/Wi-Fi/
   Bluetooth/camera/sensors/touch. The real device kernel is console-less and
   only executed under PC/PSCI sampling (`run-kernel.sh`).
4. **CPU topology approximated** by 8× Cortex-A53 instead of 4×A73 + 4×A53;
   `ginkgo-v0.dtb` is a minimal bring-up DTB, not the production trinket/ginkgo
   DTB + overlay.
5. **Interaction not fully validated.** Launcher3 is drawn/resumed and
   screenshots work, but touch/input latency and launching third-party apps
   were not systematically tested under TCG; SetupWizard is bypassed by
   provisioning settings and explicitly starting Launcher3.
6. **Private partition images.** The full dump holds 81 partitions; only
   `system` and `vendor` are used raw from `/tmp/opencode/ginkgo-real` (hash in
   `ginkgo/evidence/`), with the rest represented by the debug GPT support disk.
