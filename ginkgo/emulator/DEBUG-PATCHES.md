# Debug bypasses used for the full Android boot (not real hardware support)

The full-boot result in run `gpu55` uses the **real LineageOS 24 ginkgo
`system.img` and `vendor.img`** (private files kept outside the repo) with the
debug kernel (`Image-ginkgo-debug-pl011`) and two local qcow2 overlays:

- `/tmp/opencode/ginkgo-real/system-debug2.qcow2` — overlay on the untouched
  real `system.img`
- `/tmp/opencode/ginkgo-real/vendor-debug-gpu.qcow2` — overlay on
  `vendor-debug.img`, which is itself the `vendor.img` copy with only
  `/etc/fstab.qcom` patched by [`make-debug-vendor.sh`](make-debug-vendor.sh)

Neither private image nor the overlay binaries are redistributed in this repo.
The lists below are the complete file differences found by comparing the base
images with the mounted overlay views. Everything here is a **debug bypass or
software stub**, not emulation of the corresponding phone hardware.

## System overlay (`system-debug2.qcow2`)

| Path | Change / purpose |
|---|---|
| `/system/build.prop` | Drop `armeabi-v7a,armeabi` from `ro.system.product.cpu.abilist` (64-bit-only app model); add `ro.hw_timeout_multiplier=100`, `debug.sf.nobootanimation=1` |
| `/system/etc/init/hw/init.rc` | Skip `vdc keymaster earlyBootEnded`; skip `keystore.module_hash.sent` wait; disable `odsign` start/waits; on `zygote-start` run `/vendor/bin/ginkgo-bpfmaps` and bind-mount `/vendor/etc/ginkgo/libservice-connectivity.so` over `/apex/com.android.tethering/lib64/libservice-connectivity.so` |
| `/system/etc/init/hw/init.zygote64_32.rc` | Remove `onrestart restart zygote` so 32-bit zygote restarts do not take down the main zygote |
| `/system/etc/init/netbpfload.rc` | Skip `bpfloader` and `netd1shot`; force `bpf.progs_loaded=1`; start `netd` directly |
| `/system/etc/init/netd.rc` | Remove `netd` restart hooks for `zygote`/`zygote_secondary` |
| `/system/bin/gatekeeperd` | One-branch patch (`cbnz` → `b`) so gatekeeperd does not try to use the absent hardware GateKeeper service |
| `/system/bin/netd` | NOP `libnetd_updatable_init` call and three BPF/init checks |
| `/system/lib64/libandroid_runtime.so` | Two small native check functions stubbed to `return 0` |
| `/system/lib64/libhwui.so` | Patched EGL/ANGLE context-teardown path so SystemUI/Launcher3 do not crash when SW-rendered contexts are torn down |
| `/system/lib64/libkeymint_fake_latest.so` | Constant patch `4` → `400` in the prebuilt fake KeyMint library |
| `/system/lib64/libkm_compat.so` | `KeyMintDevice` initialization patches (early return + branch bypass) so keystore2/keymint starts without a TEE |
| `/system/lib64/libcom.android.tethering.connectivity_native.so` | New BPF-free connectivity JNI library (replaces APEX version that expects BPF programs/maps) |

## Vendor overlay (`vendor-debug-gpu.qcow2`)

| Path | Change / purpose |
|---|---|
| `/vendor/build.prop` | 64-bit-only `abilist`; `ro.hardware.egl=angle`; `ro.hardware.vulkan=swiftshader`; `ro.hardware.gralloc=default`; `ro.hw_timeout_multiplier=100`; `debug.sf.nobootanimation=1`; `dalvik.vm.finalizer-timeout-ms=900000`; `dalvik.vm.thread-suspend-timeout-ms=900000` |
| `/odm/etc/build.prop` | 64-bit-only `abilist`; `ro.hw_timeout_multiplier=100` |
| `/vendor/bin/ginkgo-bpfmaps` | Custom helper (built from local `ginkgo-bpfmaps.c` + table) that creates the BPF maps system_server/netd probe for; kernel BPF programs are not loaded |
| `/vendor/bin/ginkgo-logdump.sh` | Diagnostic/automation script installed into the guest (run `gpu55` used [`debug-logdump.sh`](debug-logdump.sh); the VNC-enabled overlay uses the lean [`debug-logdump-vnc.sh`](debug-logdump-vnc.sh), which writes the `vnc-mode` marker after resizing the UI) |
| `/vendor/bin/ginkgo-fbstream` | New static guest helper for VNC streaming: loops raw `screencap` into an RGB565 double-buffered frame disk and polls an input disk to inject `input tap/swipe/keyevent` (source in [`vnc/ginkgo-fbstream.c`](vnc/ginkgo-fbstream.c)) |
| `/vendor/bin/time_daemon` | Replaced with a static no-op stub binary (`for(;;) pause();`) that keeps init happy |
| `/vendor/bin/hw/android.hardware.bluetooth@1.0-service-qti` | Replaced with the same static no-op stub binary; Bluetooth is disabled |
| `/vendor/etc/init/zz-ginkgo-debug.rc` | Sets `apexd.config.boot_activation.threads 8`, `apexd.config.apex_file_open.threads 8`, `vendor.display.enable_null_display 1`, `service.sf.prime_shader_cache false`; creates a fake battery node in `/sys/class/power_supply`; starts `ginkgo-logdump` on `late-init` and `ginkgo-fbstream` on `sys.boot_completed=1` |
| `/vendor/etc/init/vendor.lineage.livedisplay-service.sdm.rc` | Adds `oneshot` |
| `/vendor/etc/permissions/handheld_core_hardware.xml` | Removes the `android.hardware.bluetooth` feature |
| `/vendor/etc/permissions/android.hardware.bluetooth*.xml` | Removed (Bluetooth feature declarations) |
| `/vendor/etc/vintf/manifest/vendor.lineage.livedisplay-service.sdm-pa.xml` | Removed |
| `/vendor/lib64/egl/libEGL_angle.so`, `libGLESv1_CM_angle.so`, `libGLESv2_angle.so` | ANGLE EGL/GLES libraries (software Vulkan backend) |
| `/vendor/lib64/hw/vulkan.swiftshader.so`, `/vendor/lib64/libvk_swiftshader.so` | SwiftShader software Vulkan driver |
| `/vendor/lib64/libc++_shared.so`, `/vendor/lib64/libandroid-shmem.so` | Runtime dependencies for ANGLE/SwiftShader |
| `/vendor/lib64/hw/hwcomposer.qcom.so` | Stubs `sdm::HWCSession::HandlePluggableDisplays(bool)` to `return 0` |
| `/vendor/lib64/libgralloccore.so` | `ValidateBufferSize`: `csel w0,wzr,w8,eq` → `csel w0,wzr,w8,ls` (accept fd size ≥ expected padded size); `IonAlloc::CleanBuffer` stubbed to `return 0` (memfd rejects `DMA_BUF_IOCTL_SYNC`) |
| `/vendor/lib64/libion.so` | Custom memfd-backed allocator; allocations are padded by `+0x10000` to tolerate SwiftShader edge writes |
| `/vendor/etc/ginkgo/libservice-connectivity.so` | Stubbed connectivity JNI library bind-mounted over the APEX copy by patched `init.rc` |

## Runtime / harness details

- Display is composed entirely in software (`ANGLE` + `SwiftShader` Vulkan)
  into the gralloc/memfd buffers exposed by the QEMU machine's debug
  environment; `vendor.display.enable_null_display=1` and the no-op HWC path
  stand in for the missing MDSS/Adreno display hardware.
- The guest UI is resized after boot with `wm size 360x640` and
  `wm density 147` from the diagnostic script to cut TCG software rendering
  cost; the host VNC server scales any incoming frame to 360×640 if needed.
- The diagnostic script waits for `sys.boot_completed=1`, provisioning
  settings, force-stops Lineage SetupWizard, starts
  `com.android.launcher3/.uioverrides.QuickstepLauncher`, waits 10 minutes and
  takes `screencap` screenshots. Earlier runs that crashed system_server were
  fixed by `dalvik.vm.finalizer-timeout-ms=900000` (ART's default 10 s
  finalizer watchdog otherwise kills system_server/launcher under TCG).
- Debug kernel bypasses (`SERIAL_AMBA_PL011`, `VIRTIO(_MMIO)(_BLK)`, QCOM SCM
  SMC stub to `-ENODEV`, KASLR off) are described in the main README.
