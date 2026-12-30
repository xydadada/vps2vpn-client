#!/usr/bin/env bash
# vps2vpn's APK on a CI emulator: install, import a subscription whose only
# proxy is a CI-local upstream, connect the VPN and check traffic goes through it.
# usage: android-e2e.sh <apk> [out dir] [package]
set -uo pipefail
[ -n "${GITHUB_ACTIONS:-}" ] || { echo 'CI only: this drives an emulator' >&2; exit 2; }
# shellcheck disable=SC2034  # read inside the eval of check()
APK=$1
OUT=${2:-android-e2e}
PKG=${3:-com.vps2vpn.client}
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
fails=0
check() {
  if eval "$1"; then echo "PASS  $2"; else echo "FAIL  $2"; fails=$((fails + 1)); fi
}

work=$(mktemp -d)
log="$OUT/upstream.log"
: > "$log"
mkdir -p "$work/sub"
cat > "$work/sub/sub.yaml" <<'EOF'
mixed-port: 7890
mode: rule
proxies:
  - {name: ci-upstream, type: http, server: 10.0.2.2, port: 18080}
proxy-groups:
  - {name: Proxy, type: select, proxies: [ci-upstream]}
rules:
  - MATCH,Proxy
EOF
python3 -I "$HERE/coexist_upstream.py" "$log" 18080 --android-check &
up=$!
python3 -I -m http.server --bind 127.0.0.1 --directory "$work/sub" 18000 > "$OUT/sub-server.log" 2>&1 &
sub=$!
sleep 2

shot() { timeout -k 3 10 adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; }
dump() {
  timeout 12 adb shell uiautomator dump /sdcard/ui.xml > /dev/null 2>&1 || return 1
  timeout 5 adb shell cat /sdcard/ui.xml 2>/dev/null
}
screen() {
  dump | python3 -I -c 'import re, sys
print(" | ".join(t for t in re.findall(r" (?:text|content-desc)=\"([^\"]+)\"", sys.stdin.read())))'
}
tap() {
  local at
  at=$(dump | python3 -I "$HERE/android_tap.py" "$1" "${2:-}") || return 1
  [ -n "$at" ] || return 1
  timeout -k 3 8 adb shell input tap $at
}
wait_tap() {
  for _ in $(seq 1 "${2:-15}"); do
    tap "$1" "${3:-}" && return 0
    sleep 2
  done
  dump > "$OUT/missed-$(date +%s).xml"
  return 1
}
through_vpn() {
  local before reply
  # shellcheck disable=SC2034  # read inside the eval of check()
  before=$(wc -l < "$log")
  # Keep stdin open until toybox nc has read the reply. Only our CI upstream answers this documentation address.
  reply=$(timeout 20 adb shell "{ printf 'GET /android-check HTTP/1.1\r\nHost: 192.0.2.1:18081\r\nConnection: close\r\n\r\n'; sleep 4; } | nc -w 15 192.0.2.1 18081" 2>&1 | tr -d '\r')
  if grep -Fxq 'HTTP/1.1 204 No Content' <<< "$reply" && grep -Fxq 'X-Check: android-upstream' <<< "$reply"; then
    echo "PASS  $1: the phone received the upstream 204 and marker"
  else
    echo "FAIL  $1: missing upstream 204 or marker"
    fails=$((fails + 1))
  fi
  check 'tail -n "+$((before + 1))" "$log" | grep -Fx "GET /android-check" > /dev/null' "$1: the upstream received the full request through the VPN"
}
# tun0 and the like; the emulator always has an unrelated tunl0.
vpn_up() { timeout 8 adb shell ip -o link 2>/dev/null | grep -qE '^[0-9]+: tun[0-9]+[:@]'; }
vpn_down() {
  local links
  links=$(timeout 8 adb shell ip -o link 2>/dev/null) || return 1
  [[ -n "$links" ]] && ! grep -qE '^[0-9]+: tun[0-9]+[:@]' <<< "$links"
}
front() { timeout -k 3 12 adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 > /dev/null 2>&1; }

timeout -k 3 60 adb wait-for-device || { echo 'FAIL  emulator unavailable'; exit 1; }
# Run 7 lost the emulator a minute after the VPN came up with nothing in the
# log: keep the phone's log and, every few seconds, whether adb still sees it,
# the emulator's memory and CPU, and the runner's free memory.
adb logcat -v time > "$OUT/logcat.txt" 2>&1 &
logcat=$!
(
  while sleep 3; do
    qemu=$(pgrep -f 'qemu-system' | head -1)
    guest=$(timeout 4 adb shell echo ok 2>/dev/null | tr -dc a-z)
    echo "$(date +%T) guest=${guest:-silent} qemu=${qemu:-gone} $( [ -n "$qemu" ] && ps -o rss=,pcpu= -p "$qemu") free_mb=$(free -m | awk '/Mem:/{print $7}')"
  done
) > "$OUT/host-watch.log" 2>&1 &
watch=$!
host_report() {
  {
    echo '== free'; free -m
    echo '== dmesg'; sudo dmesg -T 2>/dev/null | tail -60
    echo '== emulator crash data'; find /tmp/android-runner -ls 2>/dev/null; cp -r /tmp/android-runner "$OUT/runner" 2>/dev/null
  } > "$OUT/host-report.txt" 2>&1
}
trap 'host_report; kill $up $sub $logcat $watch ${device:-} 2>/dev/null' EXIT
check 'timeout -k 3 90 adb install -r -g "$APK" > "$OUT/install.log" 2>&1' 'APK installs'
check 'timeout -k 3 15 adb shell pm list packages | grep -q "package:$PKG\$"' "installed as $PKG"
timeout -k 3 10 adb shell appops set "$PKG" ACTIVATE_VPN allow
front
sleep 15
shot first-start
echo "screen: $(screen)"
# A successful adb input does not mean Flutter handled it. Read the actual
# checkbox and button again, and do not send the deep link into the disclaimer.
for _ in $(seq 1 10); do
  action='wait'
  if snapshot=$(dump); then
    read -r action x y < <(python3 -I "$HERE/android_tap.py" --first-run "$PKG" <<< "$snapshot")
    case "$action" in
      home) break ;;
      tick|agree) timeout -k 3 8 adb shell input tap "$x" "$y" ;;
    esac
  fi
  sleep 2
done
if [ "$action" != home ]; then
  shot first-run-stalled
  dump > "$OUT/first-run-stalled.xml"
  echo "FAIL  first start did not reach the import form (last action: $action)"
  exit 1
fi
check 'timeout -k 3 10 adb shell pidof "$PKG" > /dev/null' 'the app is running after the first start'
shot after-disclaimer
echo "screen: $(screen)"

timeout -k 3 15 adb shell am start -a android.intent.action.VIEW \
  -d "'vps2vpn://install-config?url=http%3A%2F%2F10.0.2.2%3A18000%2Fsub.yaml'" "$PKG" > /dev/null
sleep 4
echo "screen: $(screen)"
wait_tap '^(import|导入)$' 8 '^(import subscription|导入订阅)$' || { echo 'FAIL  missing subscription import confirmation'; exit 1; }
downloaded() { grep -qE 'GET /sub\.yaml[^ ]* HTTP/[^ ]+" 200 ' "$OUT/sub-server.log"; }
for _ in $(seq 1 20); do downloaded && break; sleep 1; done
check downloaded 'the app downloaded the subscription'
if [ "$fails" -gt 0 ]; then shot import-failed; echo "screen: $(screen)"; exit 1; fi
sleep 5
front
sleep 3
shot imported
echo "screen: $(screen)"

# Twice a second from the phone itself, until it stops answering: whether
# tun0 counters run away (a loop) and which threads hold the CPU.
adb shell 'while true; do echo "== $(date +%T.%N | cut -c1-12) $(cat /proc/loadavg)"; grep -E "tun0|wlan0|eth0" /proc/net/dev; grep -E "MemAvailable" /proc/meminfo; top -b -n 1 -H -m 10 | head -n 16; sleep 0.5; done' > "$OUT/device-watch.log" 2>&1 &
device=$!
for round in 1 2 3; do
  wait_tap '^(connect|连接|tap to connect|点击连接|启动|start)$' 8 || { echo 'FAIL  no connect button found'; exit 1; }
  for _ in $(seq 1 15); do vpn_up && break; sleep 2; done
  # A stopped guest cannot answer an interface query. Keep that failure
  # separate from a responsive device on which the VPN did not come up.
  if ! timeout -k 3 5 adb shell echo ok 2>/dev/null | tr -d '\r' | grep -Fxq ok; then
    echo "FAIL  round $round: emulator stopped responding while waiting for the VPN"
    if grep -F "Established by $PKG on tun" "$OUT/logcat.txt" >/dev/null; then
      echo 'Android recorded a tunnel during this test. This is not proof of traffic.'
    fi
    tail -n 4 "$OUT/host-watch.log"
    fails=$((fails + 1))
    break
  fi
  check vpn_up "round $round: the VPN is up"
  if [ "$fails" -gt 0 ]; then
    shot "vpn-missing-$round"
    dump > "$OUT/vpn-missing-$round.xml"
    break
  fi
  # Check the data path before collecting UI evidence on a slow emulator.
  through_vpn "round $round"
  if [[ ${4:-} == idle && $round == 1 && $fails == 0 ]]; then
    kill "$device" 2>/dev/null || true
    device=
    timeout 10 adb shell input keyevent KEYCODE_HOME || exit 1
    timeout 10 adb shell dumpsys battery unplug || exit 1
    timeout 10 adb shell input keyevent KEYCODE_SLEEP || exit 1
    sleep 3
    timeout 10 adb shell dumpsys deviceidle force-idle deep || exit 1
    deep_idle() { timeout 10 adb shell dumpsys deviceidle get deep | tr -d '\r' | grep -Fxq IDLE; }
    deep_idle || { echo 'FAIL  did not enter deep idle'; exit 1; }
    echo 'PASS  entered deep idle with the screen off'
    for minute in 5 10 15 20 25 30; do
      sleep 300
      vpn_up || { echo "FAIL  lost VPN after $minute minutes"; exit 1; }
      echo "PASS  VPN interface present after $minute minutes"
    done
    deep_idle || { echo 'FAIL  no longer in deep idle'; exit 1; }
    timeout 10 adb shell dumpsys deviceidle unforce || exit 1
    timeout 10 adb shell dumpsys battery reset || exit 1
    timeout 10 adb shell input keyevent KEYCODE_WAKEUP || exit 1
    timeout 10 adb shell wm dismiss-keyguard || exit 1
    sleep 3
    through_vpn 'after 30 minutes of screen-off idle, before reopening'
    front
    sleep 3
  fi
  shot "connected-$round"
  echo "screen: $(screen)"
  if [ "$fails" -gt 0 ]; then break; fi
  wait_tap '^(disconnect|断开|断开连接|stop|停止)$' 8 || { echo 'FAIL  no disconnect button found'; exit 1; }
  for _ in $(seq 1 10); do vpn_down && break; sleep 2; done
  check vpn_down "round $round: the VPN is down after disconnecting"
  if [ "$fails" -gt 0 ]; then break; fi
done

# A dropped emulator made an unbounded uninstall wait for the entire job.
if [ "$fails" -eq 0 ]; then
  check 'timeout -k 3 25 adb uninstall "$PKG" > /dev/null' 'APK uninstalls'
fi
if [ "$fails" -gt 0 ]; then echo; echo "$fails check(s) failed"; exit 1; fi
echo; echo 'all checks passed'
