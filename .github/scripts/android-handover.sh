#!/usr/bin/env bash
# Only for a fresh GitHub Actions AVD. No user subscription or cloud device.
set -euo pipefail
[[ ${GITHUB_ACTIONS:-} == true && ${ANDROID_SERIAL:-} == emulator-* ]]
[[ $(timeout 10 adb shell getprop ro.kernel.qemu | tr -d '\r') == 1 ]]
mkdir -p out
for apk in check.apk probe.apk driver-debug.apk driver-debug-androidTest.apk; do
  timeout -k 5 90 adb install -r -t "$apk"
done
(
  while sleep 3; do
    guest=$(timeout 4 adb shell echo ok 2>/dev/null | tr -dc a-z || true)
    host=$(pgrep -f 'qemu-system' | head -1 || true)
    tun=unknown
    if [[ $guest == ok ]]; then
      tun=$(timeout 3 adb shell ip -o link 2>/dev/null | grep -cE '^[0-9]+: tun[0-9]+[:@]' || true)
    fi
    echo "$(date +%T) guest=${guest:-silent} qemu=${host:-gone} tun=$tun"
  done
) > out/liveness.log &
watch=$!
trap 'kill "$watch" 2>/dev/null || true; tail -6 out/liveness.log' EXIT
timeout -k 10 480 adb shell am instrument -w -e localPreview true -e resumePreview true -e emulatorHandover true \
  -e class com.vps2vpn.testlab.ConnectTest \
  com.vps2vpn.testlab.test/androidx.test.runner.AndroidJUnitRunner | tr -d '\r' | tee out/result.txt
grep -Fx 'OK (1 test)' out/result.txt
grep -F 'PASS  handover, revocation and recovery completed' out/result.txt
[[ $(grep -c 'request and marked 204 confirmed' out/result.txt) -eq 14 ]]
timeout 5 adb shell echo ok | tr -d '\r' | grep -Fx ok
