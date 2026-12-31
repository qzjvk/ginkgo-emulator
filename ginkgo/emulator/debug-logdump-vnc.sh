#!/system/bin/sh
# Lean post-boot setup script for the VNC-enabled run: provisions the guest,
# resizes the UI to 360x640, starts Launcher3, and leaves frame streaming to
# /vendor/bin/ginkgo-fbstream. No background logcat streams (keeps TCG UI fast).
while ! grep -q ' /data ' /proc/mounts; do sleep 2; done
D=/data/ginkgo-debug
mkdir -p "$D"
rm -rf "$D"/*

{
  echo "=== getprop $(date)"
  getprop
  echo "=== mounts"
  cat /proc/mounts
} > "$D/props.txt" 2>&1

(
  logcat -b crash -v threadtime > "$D/crash.txt" 2>&1
) &
(
  while true; do
    if service list 2>/dev/null | grep -q 'activity:'; then
      /system/bin/cmd activity set-app-zygote-preload-timeout 600000 >/dev/null 2>&1
      break
    fi
    sleep 5
  done
) &

retry() {
  label="$1"
  shift
  n=0
  while [ "$n" -lt 5 ]; do
    n=$((n + 1))
    timeout 180 "$@" >> "$D/retry-$label.out" 2>&1
    rc=$?
    echo "try=$n rc=$rc cmd=$*" >> "$D/retry-$label.out"
    [ "$rc" -eq 0 ] && return 0
    sleep 15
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

setup_after_boot() {
  sleep 30
  wait_services
  echo "wait_services rc=$? $(date)" >> "$D/wait-services.out"

  retry wake settings put system screen_off_timeout 2147483647
  retry wake2 input keyevent KEYCODE_WAKEUP
  retry wake3 wm dismiss-keyguard

  retry prov1 settings put global device_provisioned 1
  retry prov2 settings put secure user_setup_complete 1
  retry prov3 settings put secure tv_user_setup_complete 1
  retry anim1 settings put global window_animation_scale 0
  retry anim2 settings put global transition_animation_scale 0
  retry anim3 settings put global animator_duration_scale 0
  retry dens wm density 147
  retry size wm size 360x640
  retry dismiss2 wm dismiss-keyguard
  { echo "wm size now: $(wm size 2>&1)"; echo "wm density now: $(wm density 2>&1)"; } > "$D/home-provision.out" 2>&1

  # Tell ginkgo-fbstream it can start capturing at the final 360x640 size.
  date > "$D/vnc-mode"

  retry fs am force-stop org.lineageos.setupwizard
  retry start am start -W -n com.android.launcher3/.uioverrides.QuickstepLauncher
  echo "launcher start done rc=$? $(date)" > "$D/vnc-launcher.txt"
}

i=0
while [ "$i" -lt 10000 ]; do
  i=$((i + 1))
  boot=$(getprop sys.boot_completed)
  echo "boot=$boot uptime=$(cut -d' ' -f1 /proc/uptime 2>/dev/null) $(date)" > "$D/state.txt" 2>&1
  if [ "$boot" = "1" ] && [ ! -f "$D/boot-capture.started" ]; then
    touch "$D/boot-capture.started"
    setup_after_boot &
  fi
  sleep 15
done
