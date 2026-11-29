#!/bin/sh
# Flash IMG to the recovery partition (via Android root), boot it once, classify the outcome.
# usage: sh try-recovery.sh IMG [observe_seconds]
# Outcomes: LOADER (U-Boot rejected it -> rockusb), NOUSB (stock-like recovery running / hung),
#           GADGET (Linux usb0 up), ADB (fell back to Android)
IMG=$1; OBS=${2:-60}
P=/dev/block/platform/ff0f0000.rksdmmc/by-name/recovery
say() { echo "[$(date +%T)] $*"; }

# 1. get to Android
if sudo -n rkdeveloptool ld 2>/dev/null | grep -q Loader; then say "in loader mode -> rd"; sudo -n rkdeveloptool rd >/dev/null; fi
for i in $(seq 1 90); do [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && break; sleep 2; done
[ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] || { say "ERROR: Android did not come up"; exit 9; }
say "android up"

# 2. write + verify
want=$(md5sum < "$IMG" | cut -d' ' -f1)
adb push "$IMG" /data/local/tmp/rec.img >/dev/null 2>&1 || { say "ERROR: push"; exit 9; }
timeout 120 adb shell "su -c 'dd if=/data/local/tmp/rec.img of=$P bs=1048576 2>/dev/null && sync && rm /data/local/tmp/rec.img'" </dev/null >/dev/null 2>&1
got=$(timeout 60 adb exec-out "su -c 'dd if=$P bs=1048576 2>/dev/null'" </dev/null | md5sum | cut -d' ' -f1)
[ "$got" = "$want" ] || { say "ERROR: verify mismatch $got != $want"; exit 9; }
say "written+verified $(basename "$IMG") md5=$want"

# 3. boot it
timeout 20 adb reboot recovery </dev/null; say "reboot recovery sent"
sleep 4
t0=$(date +%s); seen=""
while [ $(( $(date +%s) - t0 )) -lt "$OBS" ]; do
  t=$(( $(date +%s) - t0 ))
  if ip -o link | grep -q 02:ad:10:c0:00:01; then say "RESULT GADGET (t=${t}s)"; exit 0; fi
  if sudo -n rkdeveloptool ld 2>/dev/null | grep -q Loader; then say "RESULT LOADER (t=${t}s): U-Boot rejected image"; exit 1; fi
  if adb get-state 2>/dev/null | grep -q device; then say "RESULT ADB (t=${t}s): back in Android"; exit 2; fi
  u=$(lsusb | grep -E "2207:" | cut -d' ' -f6-)
  [ "$u" != "$seen" ] && { say "usb: ${u:-<none>}"; seen=$u; }
  sleep 2
done
say "RESULT NOUSB for ${OBS}s (image accepted; stock recovery or hung kernel)"
exit 3
