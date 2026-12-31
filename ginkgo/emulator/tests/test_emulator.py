#!/usr/bin/env python3
"""Tests for the experimental QEMU ginkgo machine.

1. The patched qemu-system-aarch64 advertises the "ginkgo" machine.
2. The committed ginkgo-v0.dtb is a valid FDT.
3. tests/hello.S boots on ginkgo and prints the semihosting banner (exit 0).
4. The real LineageOS 24 ginkgo kernel Image + ramdisk execute on the machine:
   QEMU handles PSCI HVC calls and a monitor PC sample is in kernel VA space.
   (The LineageOS kernel has no serial console; full boot assertions need a
   debug kernel/DTB or a modelled GENI UART, so this test only proves execution.)
5. The debug kernel + debug GPT disk boot first-stage init and mount metadata
   and the placeholder system.
6. If the private real ginkgo system.img and patched vendor-debug.img are present
   under /tmp/opencode/ginkgo-real, the debug kernel boots Android second-stage
   init through apexd and linkerconfig (50 s run, 8 CPUs / 4 GiB).
7. Committed full-boot evidence (run gpu55): valid 540x960 Launcher screenshots
   plus guest state/serial excerpts showing sys.boot_completed=1, user 0
   RUNNING_UNLOCKED, and Launcher3 RESUMED/reportedDrawn/nowVisible.
"""
from __future__ import annotations

import os
import struct
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
EMU = HERE.parent
ROOT = EMU.parent
QEMU = Path(os.environ.get("QEMU", EMU / "build" / "qemu-system-aarch64"))
EVIDENCE_DIR = Path(os.environ.get("GINKGO_EVIDENCE", str(Path.home() / "ginkgo-evidence")))
KERNEL = Path(os.environ.get("KERNEL_IMAGE", str(EVIDENCE_DIR / "s1-boot2/extracted/boot/kernel.Image")))
INITRD = Path(os.environ.get("INITRD", str(EVIDENCE_DIR / "s1-boot2/extracted/boot/ramdisk.cpio")))
RESULTS: list[tuple[str, bool, str]] = []


def record(name: str, ok: bool, detail: str = "") -> None:
    RESULTS.append((name, bool(ok), detail))
    print(("PASS" if ok else "FAIL") + ": " + name + (f" — {detail}" if detail else ""))


def run(args: list[str], env: dict | None = None, timeout: int = 60) -> subprocess.CompletedProcess:
    return subprocess.run(args, env=env, text=True, capture_output=True, timeout=timeout)


def main() -> int:
    env = os.environ.copy()
    env["QEMU"] = str(QEMU)

    if not QEMU.is_file():
        record("qemu-system-aarch64 present", False, str(QEMU))
        return 1
    r = run([str(QEMU), "-M", "help"])
    record("qemu advertises ginkgo machine", r.returncode == 0 and "ginkgo" in r.stdout,
           next((l for l in r.stdout.splitlines() if l.startswith("ginkgo")), "not listed"))

    dtb = (EMU / "ginkgo-v0.dtb").read_bytes()
    ok = len(dtb) > 40 and dtb[:4] == b"\xd0\x0d\xfe\xed"
    totalsize = struct.unpack_from(">I", dtb, 4)[0] if len(dtb) > 8 else 0
    record("ginkgo-v0.dtb is a valid FDT", ok and totalsize == len(dtb), f"{len(dtb)} bytes")

    r = run([str(EMU / "run-baremetal.sh")], env=env, timeout=30)
    out = r.stdout + r.stderr
    record("bare-metal hello.S on ginkgo", r.returncode == 0 and "GINKGO-QEMU: bare-metal boot OK" in out,
           out.strip().splitlines()[-1] if out.strip() else f"rc={r.returncode}")

    if KERNEL.is_file() and INITRD.is_file():
        r = run([str(EMU / "run-kernel.sh"), "14"], env=env, timeout=45)
        out = r.stdout + r.stderr
        pc = ""
        for tok in out.split():
            if tok.startswith("pc="):
                pc = tok[3:]
        psci_calls = 0
        for tok in out.split():
            if tok.startswith("psci_calls="):
                try:
                    psci_calls = int(tok.split("=", 1)[1])
                except ValueError:
                    pass
        record("real ginkgo kernel executes (PSCI + kernel VA PC)", r.returncode == 0 and pc.startswith("ffffff80") and psci_calls > 10,
               f"pc={pc or '?'} psci_calls={psci_calls}")
        intlog = EMU / "build" / "kernel-int.log"
        record("QEMU int log shows PSCI HVC handled", intlog.is_file() and "handled as PSCI call" in intlog.read_text(errors="replace"), str(intlog))
    else:
        print(f"SKIP: real kernel/ramdisk not present ({KERNEL}, {INITRD}); factory/dump run required")

    debug_kernel = EMU / "build" / "debug" / "Image-ginkgo-debug-pl011"
    debug_disk = EMU / "build" / "debug" / "disk.img"
    if debug_kernel.is_file() and debug_disk.is_file() and INITRD.is_file():
        r = run([str(EMU / "run-debug-kernel.sh"), "10"], env=env, timeout=30)
        out = r.stdout + r.stderr
        dbg = EMU / "build" / "debug" / "debug-boot.log"
        log = dbg.read_text(errors="ignore") if dbg.is_file() else ""
        ok = (r.returncode == 0 and "init first stage started!" in log
              and "vda: vda1 vda2 vda3 vda4 vda5 vda6" in log
              and "EXT4-fs (vda2)" in log and "EXT4-fs (vda3)" in log
              and "mount(/dev/block/by-name/metadata,/metadata,ext4)=0: Success" in log)
        record("debug kernel: PL011 console + virtio-blk -> init first stage mounts metadata+system", ok,
               "vda 6 partitions, metadata(vda2) + system(vda3) mounted" if ok else out.strip()[-160:])
    else:
        print("SKIP: debug kernel/disk missing; run build-debug-kernel.sh and make-debug-disk.sh")

    real_disk = EMU / "build" / "debug" / "disk-real.img"
    system_img = Path(os.environ.get("REAL_SYSTEM_IMG", "/tmp/opencode/ginkgo-real/system.img"))
    vendor_img = Path(os.environ.get("REAL_VENDOR_IMG", "/tmp/opencode/ginkgo-real/vendor-debug.img"))
    if (debug_kernel.is_file() and real_disk.is_file() and system_img.is_file()
            and vendor_img.is_file() and INITRD.is_file()):
        real_env = env.copy()
        real_env.update({"SMP": "8", "MEM": "4G"})
        r = run([str(EMU / "run-debug-real.sh"), "80"], env=real_env, timeout=120)
        out = r.stdout + r.stderr
        rlog_path = EMU / "build" / "debug" / "real-system-boot.log"
        rlog = rlog_path.read_text(errors="ignore") if rlog_path.is_file() else ""
        ok = (r.returncode == 0
              and "init first stage started!" in rlog
              and "EXT4-fs (vda)" in rlog and "EXT4-fs (vdb)" in rlog
              and "init second stage started!" in rlog
              and "apexd: Started. subcommand = --bootstrap" in rlog
              and "linkerconfig generated /linkerconfig" in rlog)
        record("debug kernel + real system/vendor -> Android second-stage init (apexd + linkerconfig)", ok,
               "vda(vendor)+vdb(system) mounted, init second stage, apexd bootstrap, linkerconfig" if ok else out.strip()[-160:])
    else:
        print(f"SKIP: real system/vendor/debug disk missing ({system_img}, {vendor_img}, {real_disk}); private dump required")

    ev = EMU / "evidence"
    state_path = ev / "real-android-boot-state.txt"
    serial_path = ev / "real-android-boot-serial.log"
    pngs = [ev / "real-android-home-1.png", ev / "real-android-home-2.png"]
    png_ok = True
    png_detail = []
    for png in pngs:
        if not png.is_file() or png.stat().st_size < 100_000:
            png_ok = False
            png_detail.append(f"{png.name}: missing/small")
            continue
        b = png.read_bytes()
        valid = (b[:8] == b"\x89PNG\r\n\x1a\n" and len(b) > 24
                 and b[12:16] == b"IHDR")
        w, h = struct.unpack(">II", b[16:24]) if valid else (0, 0)
        png_detail.append(f"{png.name}: {w}x{h} {len(b)}B")
        if not valid or (w, h) != (540, 960):
            png_ok = False
    state = state_path.read_text(errors="replace") if state_path.is_file() else ""
    serial = serial_path.read_text(errors="replace") if serial_path.is_file() else ""
    state_need = [
        "boot_completed=1",
        "ce_available=true",
        "State: RUNNING_UNLOCKED",
        "com.android.launcher3/.uioverrides.QuickstepLauncher",
        "state=RESUMED",
        "reportedDrawn=true",
        "allDrawn=true",
        "nowVisible=true",
        "rc=0",
        "Override size: 540x960",
        "[dalvik.vm.finalizer-timeout-ms]: [900000]",
    ]
    serial_need = [
        "init first stage started!",
        "init second stage started!",
        "apexd: Activated 39 packages",
        "sys.boot_completed=1",
    ]
    missing = [x for x in state_need if x not in state] + [x for x in serial_need if x not in serial]
    record("real Android boot evidence: boot_completed + unlocked user + Launcher3 drawn + 540x960 screenshots",
           png_ok and not missing,
           "; ".join(png_detail) if png_ok and not missing else f"missing={missing} png={png_detail}")

    failed = [x for x in RESULTS if not x[1]]
    print(f"\n{len(RESULTS)} tests, {len(failed)} failures")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
