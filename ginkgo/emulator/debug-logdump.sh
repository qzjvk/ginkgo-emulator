#!/system/bin/sh
while ! grep -q ' /data ' /proc/mounts; do sleep 2; done
D=/data/ginkgo-debug
mkdir -p "$D"
rm -rf "$D"/*

{
  echo "=== getprop $(date)"
  getprop
  echo "=== mounts"
  cat /proc/mounts
  echo "=== meminfo"
  cat /proc/meminfo
} > "$D/props.txt" 2>&1

(
  logcat -b main,system,crash -v threadtime \
    SystemServerTiming:V ActivityManagerTiming:V UserController:V UserManager:V \
    UserDataPreparer:V LockSettingsService:V StorageManagerService:V \
    installd:V Installer:V vold:V SystemServiceManager:V BootReceiver:V \
    SurfaceFlinger:V libEGL:V ANGLE:V HWUI:V Gralloc4:V \
    Watchdog:V AndroidRuntime:V Zygote:V ZygoteProcess:V gatekeeperd:V KeyMint:V \
    ActivityManager:I ActivityTaskManager:W WindowManager:W PowerManagerService:V \
    '*:S' 2>&1 | cat > "$D/critical.txt"
) &
(
  logcat -b main,system,crash -v threadtime '*:E' > "$D/errors.txt" 2>&1
) &
(
  while true; do
    if service list 2>/dev/null | grep -q 'activity:'; then
      /system/bin/cmd activity set-app-zygote-preload-timeout 600000 > "$D/am-preload-timeout.txt" 2>&1
      sleep 30
      /system/bin/cmd activity set-app-zygote-preload-timeout 600000 >> "$D/am-preload-timeout.txt" 2>&1
      break
    fi
    sleep 5
  done
) &

service list > "$D/services-1.txt" 2>&1

snap_light() {
  tag="$1"
  {
    echo "=== time $(date)"
    echo "boot_completed=$(getprop sys.boot_completed)"
    echo "ce_available=$(getprop sys.user.0.ce_available)"
    echo "installd=$(getprop init.svc.installd)"
    echo "zygote=$(getprop init.svc.zygote)"
    echo "surfaceflinger=$(getprop init.svc.surfaceflinger)"
  } > "$D/state-$tag.txt" 2>&1
  timeout 90 dumpsys user > "$D/user-$tag.txt" 2>&1
  timeout 120 ps -A > "$D/ps-$tag.txt" 2>&1
}

run_screencap() {
  tag="$1"
  rm -f "$D/screen-$tag.png" "$D/screencap-$tag.out"
  timeout 300 screencap -p "$D/screen-$tag.png" > "$D/screencap-$tag.out" 2>&1
  rc=$?
  echo "rc=$rc end=$(date)" >> "$D/screencap-$tag.out"
  ls -l "$D/screen-$tag.png" >> "$D/screencap-$tag.out" 2>&1
}

# Run a command with retries; logs failure rc but keeps going.
retry() {
  label="$1"
  shift
  n=0
  while [ "$n" -lt 5 ]; do
    n=$((n + 1))
    "$@" >> "$D/retry-$label.out" 2>&1
    rc=$?
    echo "try=$n rc=$rc cmd=$*" >> "$D/retry-$label.out"
    [ "$rc" -eq 0 ] && return 0
    sleep 20
  done
  return 1
}

wait_services() {
  n=0
  while [ "$n" -lt 40 ]; do
    n=$((n + 1))
    act=$(service check activity 2>&1)
    set_=$(service check settings 2>&1)
    win=$(service check window 2>&1)
    echo "try=$n activity=[$act] settings=[$set_] window=[$win]" >> "$D/wait-services.out"
    case "$act$set_$win" in
      *"not found"*) ;;
      *) return 0 ;;
    esac
    sleep 15
  done
  return 1
}

capture_after_boot() {
  sleep 60
  wait_services
  echo "wait_services rc=$? $(date)" >> "$D/wait-services.out"

  {
    echo "=== wake $(date)"
    retry wake settings put system screen_off_timeout 2147483647
    retry wake2 input keyevent KEYCODE_WAKEUP
    retry wake3 wm dismiss-keyguard
  } > "$D/wake.out" 2>&1

  {
    echo "=== provision + display $(date)"
    retry prov1 settings put global device_provisioned 1
    retry prov2 settings put secure user_setup_complete 1
    retry prov3 settings put secure tv_user_setup_complete 1
    retry anim1 settings put global window_animation_scale 0
    retry anim2 settings put global transition_animation_scale 0
    retry anim3 settings put global animator_duration_scale 0
    retry dens wm density 220
    retry size wm size 540x960
    retry dismiss2 wm dismiss-keyguard
    { echo "wm size now: $(wm size 2>&1)"; echo "wm density now: $(wm density 2>&1)"; } >> "$D/home-provision.out"
  } > "$D/home-provision.out" 2>&1

  {
    echo "=== launcher start $(date)"
    retry fs am force-stop org.lineageos.setupwizard
    retry start am start -W -n com.android.launcher3/.uioverrides.QuickstepLauncher
    echo "launcher start done rc=$? $(date)"
  } > "$D/home-start.out" 2>&1

  snap_light after-start

  # Launcher first frame under TCG software rendering can take minutes
  # (was ~10 min at 1080x1920; UI resized to 540x960 should be faster).
  sleep 600
  run_screencap home1

  sleep 90
  timeout 180 dumpsys window windows > "$D/window-home.txt" 2>&1
  timeout 180 dumpsys activity activities > "$D/activity-home.txt" 2>&1
  timeout 120 dumpsys activity top > "$D/activity-top-home.txt" 2>&1
  timeout 90 dumpsys user > "$D/user-home.txt" 2>&1
  timeout 60 ps -A > "$D/ps-home.txt" 2>&1
  snap_light home

  sleep 30
  run_screencap home2

  echo "capture done $(date)" > "$D/capture-done.txt"
}

i=0
while [ "$i" -lt 600 ]; do
  i=$((i + 1))
  cat /proc/uptime > "$D/uptime-$i.txt" 2>&1
  boot=$(getprop sys.boot_completed)
  echo "boot=$boot bootanim=$(getprop init.svc.bootanim) zygote=$(getprop init.svc.zygote) sf=$(getprop init.svc.surfaceflinger) wd=$(getprop ro.hw_timeout_multiplier)" > "$D/boot-$i.txt" 2>&1
  if [ "$boot" = "1" ] && [ ! -f "$D/boot-capture.started" ]; then
    touch "$D/boot-capture.started"
    capture_after_boot &
  fi
  if [ $((i % 12)) -eq 1 ]; then
    ps -A > "$D/ps-$i.txt" 2>&1
  fi
  if [ $((i % 24)) -eq 1 ]; then
    service list > "$D/services-$i.txt" 2>&1
  fi
  sleep 10
done
