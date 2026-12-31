# Ginkgo — Redmi Note 8 / 8T (SM6125) reference and emulator track

Target: **Xiaomi Redmi Note 8 / 8T**, codename **`ginkgo`** (written `ginkgo`,
not "gingko"). SoC is Qualcomm SM6125 "trinket" (Snapdragon 665), eMMC, A-only,
no dynamic partitions.

## Connected unit (reference capture, 2026-12-29)

| Property | Value |
|---|---|
| Device / model | `ginkgo` / `Redmi Note 8` |
| OS | **LineageOS 24.0-20261216-NIGHTLY-ginkgo** (Android 17, SDK 37, build `CP2A.260605.016`) |
| Kernel | Linux/arm64 **4.14.357-openela** (from boot IKCONFIG) |
| SoC | Qualcomm `trinket` (SM6125 / Snapdragon 665) |
| Bootloader | unlocked (`ro.boot.verifiedbootstate=orange`) |
| Root | available via LineageOS Rooted debugging + `adb root` (`uid=0`), no Magisk/su |
| Transport | wireless ADB, phone `<phone-ip>`; port changes when adbd restarts |
| Partition inventory | **89** `/dev/block/by-name` entries (incl. `mmcblk0`, `mmcblk0rpmb`) |

To re-enable root after a reboot: Settings → System → Developer options →
**Rooted debugging** ON, then on the host:

```sh
adb connect <phone-ip>:<current-port>
adb root
adb -s <phone-ip>:<current-port> shell id    # uid=0(root)
```

`adb root` restarts adbd and the wireless debugging port changes; re-scan or
read the new port from the phone's Wireless debugging screen, then reconnect.
LineageOS keeps the toggle in `/data/adbroot/enabled`.

## Private device archive (not in this repo)

The raw partition dump is kept **outside this repo** (it contains IMEI and
calibration material and is not redistributed). The first pass selected 81 of
89 partitions (excluding `mmcblk0`, `mmcblk0rpmb`, `userdata`, `system`,
`vendor`, `cust`, `cache`, `exaid`), dumped 1,660,923,904 bytes with integrity
PASS (`errors=0`). Only the partition-name reference
[`reference/by-name.txt`](reference/by-name.txt) is committed.

Large `system`/`vendor` images are streamed compressed with
[`tools/dump-big-partitions.sh`](tools/dump-big-partitions.sh) (`gzip -1` over
`adb exec-out`) into `/tmp/opencode/ginkgo-real/` on the build host; raw images
and hashes stay local. See
[`evidence/real-system-vendor-sha256.txt`](evidence/real-system-vendor-sha256.txt)
for the size/SHA-256 record.

Skipped in the selective pass (8 of 89):

| Partition | Bytes | Reason |
|---|---:|---|
| `mmcblk0` | 62,537,072,640 | whole eMMC (>12 GiB guard) |
| `userdata` | 52,554,612,224 | user data excluded |
| `system` | 4,831,838,208 | excluded for host disk space |
| `vendor` | 1,610,612,736 | excluded for host disk space |
| `cust` | 1,073,741,824 | excluded for host disk space |
| `cache` | 402,653,184 | excluded for host disk space |
| `exaid` | 402,653,184 | excluded for host disk space |
| `mmcblk0rpmb` | 16,777,216 | excluded (RPMB) |

## S1 static analysis of the boot chain

Evidence: [`evidence/s1-boot2/`](evidence/s1-boot2/) (manifest + logs, paths
sanitized). Analysis of the extracted `boot`, `recovery`, `dtbo` and `vbmeta`
images:

- **`boot.img`**: Android boot **v2**, page 4096, Android **17.0.0 (2026-12)**,
  `kernel_addr=0x8000`, `ramdisk_addr=0x01000000`, `dtb_size=0`.
  Cmdline includes `console=null androidboot.hardware=qcom
  androidboot.console=ttyMSM0 ...` (no serial console by default in LineageOS).
- **Kernel**: gzip → ARM64 Image **50,749,464 B** (raw 19,559,877 B);
  `ARMd`, `text_offset=0x80000`, `image_size=0x3401000`, `flags=0xa`; embedded
  IKCONFIG **Linux/arm64 4.14.357-openela**, 157,985 B: 4 KiB pages,
  39-bit VA, `NR_CPUS=8`, `HZ=100`, `ARCH_QCOM`, `SERIAL_MSM_GENI` (+console),
  GICv3, PSCI, arch timer, SELinux.
- **Ramdisk**: gzip → 3,585,792 B cpio (12 entries).
- **`dtbo.img`**: 24 MiB DTBO table with **1 overlay**, model `IDP` (generic
  LineageOS ginkgo overlay).
- **`vbmeta.img`**: AVB `SHA256_RSA4096`, flags **0x3** (`HASHTREE_DISABLED`,
  `VERIFICATION_DISABLED` — expected for an unlocked LineageOS build), 14
  descriptors, `avbtool 1.4.0`. `vbmetabak` is an older `SHA256_RSA2048` flags 0
  image.
- **`recovery.img`**: boot v2, same kernel; its 344,064-byte `dtb` section is
  itself a DTBO table, **not** the base FDT. No base DTB is present in the
  boot/recovery/dump `dtbo` image; the base DTB is supplied by the bootloader.

## Emulator (QEMU ginkgo machine, v0)

[`emulator/README.md`](emulator/README.md): patched QEMU 10.2.1 with a minimal
`ginkgo` machine (8× Cortex-A53 v0, 0x80000000 RAM, GICv3 at
0x0f200000/0x0f300000, arch timer, PSCI HVC, debug PL011 at 0x09000000, 8
virtio-mmio transports at 0x0a000000). Verified:

- bare-metal semihosting smoke exits 0; untouched LineageOS 24 `kernel.Image` +
  ramdisk execute (PSCI HVC + kernel-VA PC samples)
- debug kernel (`PL011 console` + virtio-blk, `debug-kernel-qemu.patch`) mounts
  metadata/system and reaches Android second-stage init (`apexd`,
  `linkerconfig`, service managers, `vold`, `/data` mount)
- with real `system`/`vendor` images and the documented debug overlays, Android
  reaches `sys.boot_completed=1`, user 0 `RUNNING_UNLOCKED`, and a visible,
  resumed Launcher3 home screen; `gpu55` produced valid 540×960 screenshots
- standalone VNC server + guest frame/input bridge streams live 360×640 frames
  and forwards taps/swipes/basic keys (see
  [`emulator/README.md`](emulator/README.md) and
  [`emulator/DEBUG-PATCHES.md`](emulator/DEBUG-PATCHES.md))

Not modelled: real GENI UART, UFS/eMMC, display/touch, USB, audio, modem,
Wi-Fi/Bluetooth, camera, sensors, TEE/Keymaster. Debug overlays and real images
are local private artifacts and are not redistributed.

## Files

| Path | Purpose |
|---|---|
| [`emulator/`](emulator/) | QEMU ginkgo machine source/patch, DTB, bare-metal test, debug kernel/disk/run scripts, tests, VNC bridge, evidence |
| [`reference/by-name.txt`](reference/by-name.txt) | 89-entry ginkgo by-name reference captured from the unit |
| [`evidence/s1-boot2/`](evidence/s1-boot2/) | S1 manifest for ginkgo boot/dtbo/vbmeta + boot/recovery logs |
| [`tools/dump-big-partitions.sh`](tools/dump-big-partitions.sh) | Compressed on-device `gzip -1` streaming dump for large `system`/`vendor` partitions |
| [`evidence/real-system-vendor-sha256.txt`](evidence/real-system-vendor-sha256.txt) | SHA-256/size record of the private real `system`/`vendor` images (kept in `/tmp`) |
