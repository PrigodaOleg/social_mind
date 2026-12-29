#!/usr/bin/env bash
# Двухфизический e2e MeshStorage (integration_test/mesh_e2e_body.dart,
# гейт мержа PR 2 #200): два РЕАЛЬНЫХ устройства фермы в одном Wi-Fi,
# MeshStorage инстанцируется напрямую (посадка в app не сделана).
#
# Зеркало tool/run_acquaintance_e2e.sh, но БЕЗ Firebase-эмуляторов и без
# камеры: mesh-слой самодостаточен, координация пары — UDP-канал офферов
# (порт 47395) на том же Wi-Fi, прод-RTDB не задействован (чистка не нужна).
#
# Роли: 'a' (AYYA T1 — offer-устройство) и 'b' (POCO gust) — по префиксу
# серийника (AYya — '*YY*'), либо INITIATOR_SERIAL/SCANNER_SERIAL.
# Требования: оба устройства 'device', разблокированы, ОДНА Wi-Fi-сеть
# без AP-изоляции (device-to-device TCP/UDP必须 доходимы).
#
# Параллельные Gradle-сборки запрещены (AGENTS.md): вторая роль стартует,
# когда первая дошла до 'Installing'.
#
# Usage:
#   tool/run_mesh_e2e.sh
#   INITIATOR_SERIAL=... SCANNER_SERIAL=... tool/run_mesh_e2e.sh
#   FLUTTER_TEST_TIMEOUT=1500s tool/run_mesh_e2e.sh
set -euo pipefail
cd "$(dirname "$0")/.."

find_adb() {
  local sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
  local candidates=(
    "${sdk:+$sdk/platform-tools/adb}"
    "$HOME/Library/Android/sdk/platform-tools/adb"
    "$HOME/Android/Sdk/platform-tools/adb"
    /opt/android-sdk/platform-tools/adb
    /usr/lib/android-sdk/platform-tools/adb
  )
  local c
  for c in "${candidates[@]}"; do
    [ -n "$c" ] && [ -x "$c" ] && { echo "$c"; return; }
  done
  command -v adb || true
}

if ! java -version >/dev/null 2>&1; then
  for jh in \
    "/Applications/Android Studio.app/Contents/jbr/Contents/Home" \
    "$HOME/Library/Java/JavaVirtualMachines"/*/Contents/Home \
    /Library/Java/JavaVirtualMachines/*/Contents/Home; do
    if [ -x "$jh/bin/java" ]; then
      export JAVA_HOME="$jh"
      export PATH="$JAVA_HOME/bin:$PATH"
      break
    fi
  done
fi

ADB="$(find_adb)"
if [ -z "$ADB" ]; then
  echo "ERROR: adb not found." >&2
  exit 1
fi

DEVICES=()
while IFS= read -r d; do
  DEVICES+=("$d")
done < <("$ADB" devices | awk 'NR>1 && $2=="device" {print $1}')

if [ "${#DEVICES[@]}" -lt 2 ]; then
  echo "ERROR: need exactly 2 connected Android devices, found ${#DEVICES[@]}:" >&2
  printf '  %s\n' "${DEVICES[@]}" >&2
  exit 1
fi

INITIATOR_SERIAL="${INITIATOR_SERIAL:-}"
SCANNER_SERIAL="${SCANNER_SERIAL:-}"
if [ -z "$INITIATOR_SERIAL" ] || [ -z "$SCANNER_SERIAL" ]; then
  for d in "${DEVICES[@]}"; do
    case "$d" in
      *YY*) [ -z "$INITIATOR_SERIAL" ] && INITIATOR_SERIAL="$d" ;;
      *)    [ -z "$SCANNER_SERIAL" ]   && SCANNER_SERIAL="$d" ;;
    esac
  done
fi
if [ -z "$INITIATOR_SERIAL" ] || [ -z "$SCANNER_SERIAL" ]; then
  echo "ERROR: could not assign roles. Set INITIATOR_SERIAL and SCANNER_SERIAL." >&2
  printf '  devices: %s\n' "${DEVICES[@]}" >&2
  exit 1
fi
echo "== Role a (offer device):  $INITIATOR_SERIAL =="
echo "== Role b (scanner device): $SCANNER_SERIAL =="

APPLICATION_ID=app.kinnee.mobile
RUN_ID="$(date +%s)"
TEST_TIMEOUT="${FLUTTER_TEST_TIMEOUT:-1800s}"

cleanup() {
  for serial in "$INITIATOR_SERIAL" "$SCANNER_SERIAL"; do
    "$ADB" -s "$serial" shell settings put global stay_on_while_plugged_in 0 >/dev/null 2>&1 || true
    "$ADB" -s "$serial" shell input keyevent KEYCODE_SLEEP >/dev/null 2>&1 || true
  done
}
trap cleanup EXIT

# Подготовка устройств: force-stop, будим, stay awake (долгий тест — экран
# не должен гаснуть, иначе android суспендит приложение под тестом).
for serial in "$INITIATOR_SERIAL" "$SCANNER_SERIAL"; do
  "$ADB" -s "$serial" shell am force-stop "$APPLICATION_ID" >/dev/null 2>&1 || true
  "$ADB" -s "$serial" shell settings put global stay_on_while_plugged_in 7 || true
  "$ADB" -s "$serial" shell input keyevent KEYCODE_WAKEUP || true
  "$ADB" -s "$serial" shell input keyevent 82 || true
done

# Логкат обоих устройств на время прогона: зависание без логкада
# неотличимо от тишины (диагностика 16.12 / 25.12).
mkdir -p .dart_tool
"$ADB" -s "$INITIATOR_SERIAL" logcat -c >/dev/null 2>&1 || true
"$ADB" -s "$SCANNER_SERIAL" logcat -c >/dev/null 2>&1 || true
"$ADB" -s "$INITIATOR_SERIAL" logcat -v time > ".dart_tool/mesh_e2e_logcat_a.log" 2>&1 &
LOGCAT_A=$!
"$ADB" -s "$SCANNER_SERIAL" logcat -v time > ".dart_tool/mesh_e2e_logcat_b.log" 2>&1 &
LOGCAT_B=$!
trap 'kill $LOGCAT_A $LOGCAT_B 2>/dev/null; cleanup' EXIT

echo "== Running role a on $INITIATOR_SERIAL and role b on $SCANNER_SERIAL (run $RUN_ID) =="

# IP устройств (wlan0): peer IP уходит в dart-define каждой роли —
# координация и маяк дублируются unicast'ом (broadcast между клиентами
# часть роутеров фильтрует; ферма 29.12: UDP-офферы не доезжали).
wlan_ip() {
  "$ADB" -s "$1" shell ip -f inet addr show wlan0 2>/dev/null \
    | awk '/inet /{gsub(/\/.*/,"",$2); print $2; exit}' | tr -d '\r'
}
A_IP="$(wlan_ip "$INITIATOR_SERIAL")"
B_IP="$(wlan_ip "$SCANNER_SERIAL")"
if [ -z "$A_IP" ] || [ -z "$B_IP" ]; then
  echo "ERROR: could not resolve wlan0 IPs (a='$A_IP' b='$B_IP')" >&2
  exit 3
fi
echo "== IPs: a=$A_IP b=$B_IP =="

run_role() {
  local entrypoint="$1" serial="$2" log="$3" peer_ip="$4"
  flutter test "$entrypoint" \
    -d "$serial" \
    --dart-define=MESH_PEER_IP="$peer_ip" \
    --timeout "$TEST_TIMEOUT" >"$log" 2>&1
}

A_LOG=.dart_tool/mesh_e2e_a.log
B_LOG=.dart_tool/mesh_e2e_b.log
rm -f "$A_LOG" "$B_LOG"

run_role integration_test/mesh_e2e_a_test.dart "$INITIATOR_SERIAL" "$A_LOG" "$B_IP" &
A_PID=$!

# Сдвиг: вторая роль — после 'Installing' первой (параллельные Gradle
# запрещены; оба процесса делят build/ и adb-server).
for i in $(seq 1 180); do
  grep -q 'Installing' "$A_LOG" 2>/dev/null && break
  if ! kill -0 "$A_PID" 2>/dev/null; then break; fi
  sleep 1
done

run_role integration_test/mesh_e2e_b_test.dart "$SCANNER_SERIAL" "$B_LOG" "$A_IP" &
B_PID=$!

A_RC=0
B_RC=0
wait "$A_PID" || A_RC=$?
wait "$B_PID" || B_RC=$?

echo
echo "== role a (tail) =="; tail -n 25 "$A_LOG" || true
echo
echo "== role b (tail) =="; tail -n 25 "$B_LOG" || true

if [ "$A_RC" -ne 0 ] || [ "$B_RC" -ne 0 ]; then
  echo "ERROR: mesh e2e FAILED (a rc=$A_RC, b rc=$B_RC)" >&2
  echo "Logs: $A_LOG, $B_LOG; logcat: .dart_tool/mesh_e2e_logcat_{a,b}.log" >&2
  exit 2
fi
echo "Mesh e2e PASSED (run $RUN_ID)."
