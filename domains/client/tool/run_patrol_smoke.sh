#!/usr/bin/env bash
# Patrol smoke-сценарий (patrol_test/smoke_test.dart) на android-эмуляторе
# или подключенном устройстве. Против ПРОД-бэкенда со свежими аккаунтами
# (решение шага 38 №3): dart-define'ы CLOSERS_* обязательны.
#
# Usage:
#   tool/run_patrol_smoke.sh                         # загрузить эмулятор и гнать
#   tool/run_patrol_smoke.sh -s <serial>             # на устройстве по serial (ферма)
#   tool/run_patrol_smoke.sh --debug                 # verbose
#   PATROL_TARGET=patrol_test/domain_timeline_visibility_test.dart \
#     tool/run_patrol_smoke.sh -s <serial>          # иной patrol-сценарий
#   (сценарии видимости #195: PATROL_TARGET=patrol_test/visibility_test.dart,
#   см. make patrol-visibility)
#
# Конфигурация прод-Firebase (по образцу джобы e2e-android):
#   CLOSERS_PROJECT_ID / CLOSERS_PROJECT_NUMBER / CLOSERS_ANDROID_API_KEY /
#   CLOSERS_ANDROID_APP_ID / CLOSERS_DATABASE_URL — из окружения.
#
# patrol_cli ставится заранее: flutter pub global activate patrol_cli 4.10.0
# (пин пары с package:patrol 4.12.0 — pubspec.yaml).
#
# Право POST_NOTIFICATIONS выдается внутри прогона: MainActivityTest делает
# grant через UiAutomation до старта Dart-теста (гонка пересоздания
# MainActivity, диагностика 16.12) — adb-подготовка не нужна.
set -euo pipefail
cd "$(dirname "$0")/.."

DEBUG=0
SERIAL=""          # пусто = загрузить свой эмулятор (как run_auth_e2e_tests.sh)

while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug) DEBUG=1; shift ;;
    -s) [ $# -ge 2 ] || { echo "ERROR: -s requires a serial" >&2; exit 1; }
        SERIAL="$2"; shift 2 ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

for var in CLOSERS_PROJECT_ID CLOSERS_PROJECT_NUMBER CLOSERS_ANDROID_API_KEY \
           CLOSERS_ANDROID_APP_ID CLOSERS_DATABASE_URL; do
  if [ -z "${!var:-}" ]; then
    echo "ERROR: $var is not set (prod dart-defines are required, см. шапку скрипта)" >&2
    exit 1
  fi
done

# patrol_cli: ~/.pub-cache/bin должен быть в PATH (README patrol_cli).
export PATH="$PATH:$HOME/.pub-cache/bin"
if ! command -v patrol >/dev/null 2>&1; then
  echo "ERROR: patrol_cli not found in PATH; run:" >&2
  echo "  flutter pub global activate patrol_cli 4.10.0" >&2
  exit 1
fi

AVD_NAME="${AVD_NAME:-closers-patrol}"
ANDROID_SYSTEM_IMAGE="${ANDROID_SYSTEM_IMAGE:-system-images;android-34;google_apis;x86_64}"
ANDROID_DEVICE_PROFILE="${ANDROID_DEVICE_PROFILE:-pixel_5}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-600}"

find_android_sdk() {
  local sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
  if [ -z "$sdk" ]; then
    for candidate in "$HOME/Android/Sdk" /opt/android-sdk /usr/lib/android-sdk \
      "$HOME/Library/Android/sdk"; do
      [ -d "$candidate" ] && sdk="$candidate" && break
    done
  fi
  echo "$sdk"
}

EMULATOR_PID=""
shutdown_emulator() {
  local sdk adb
  sdk="$(find_android_sdk)"
  adb="${sdk}/platform-tools/adb"
  [ -x "$adb" ] || adb="$(command -v adb || true)"
  if [ -z "$SERIAL" ] && [ -n "${ANDROID_SERIAL:-}" ] && [ -x "$adb" ]; then
    "$adb" -s "$ANDROID_SERIAL" emu kill 2>/dev/null || true
  fi
  if [ -n "$EMULATOR_PID" ]; then
    kill "$EMULATOR_PID" 2>/dev/null || true
  fi
}

# adb в PATH для patrol_cli: package:adb спавнит 'adb' из PATH, а на CI
# platform-tools живут только в $ANDROID_HOME/platform-tools (кейс прогона
# 25.12: сборка ок, фаза исполнения — AdbExecutableNotFound).
_SDK="$(find_android_sdk)"
if [ -n "$_SDK" ] && [ -x "$_SDK/platform-tools/adb" ]; then
  export PATH="$PATH:$_SDK/platform-tools"
fi

if [ -z "$SERIAL" ]; then
  # Эмулятор: создать при необходимости и загрузить (та же схема, что в
  # run_auth_e2e_tests.sh: общий ANDROID_AVD_HOME, headless без DISPLAY).
  sdk="$(find_android_sdk)"
  [ -n "$sdk" ] || { echo "ERROR: Android SDK not found (set ANDROID_SDK_ROOT)" >&2; exit 1; }
  avdmanager="$sdk/cmdline-tools/latest/bin/avdmanager"
  emulator="$sdk/emulator/emulator"
  adb="$sdk/platform-tools/adb"
  [ -x "$avdmanager" ] || avdmanager="$(command -v avdmanager || true)"
  [ -x "$emulator" ] || emulator="$(command -v emulator || true)"
  [ -x "$adb" ] || adb="$(command -v adb || true)"
  for tool in "$avdmanager" "$emulator" "$adb"; do
    [ -x "$tool" ] || { echo "ERROR: android sdk tools (avdmanager/emulator/adb) not found" >&2; exit 1; }
  done

  export ANDROID_AVD_HOME="${ANDROID_AVD_HOME:-$HOME/.android/avd}"
  mkdir -p "$ANDROID_AVD_HOME"
  if ! "$avdmanager" list avd 2>/dev/null | grep -q "Name: $AVD_NAME"; then
    echo "== Creating AVD $AVD_NAME ($ANDROID_SYSTEM_IMAGE, $ANDROID_DEVICE_PROFILE) =="
    echo no | "$avdmanager" create avd -n "$AVD_NAME" \
      -k "$ANDROID_SYSTEM_IMAGE" -d "$ANDROID_DEVICE_PROFILE" --force
  fi

  window_args=()
  if [ -z "${DISPLAY:-}" ]; then
    window_args+=(-no-window)
  fi

  # Чистый userdata на каждую загрузку: унаследованное состояние прошлой
  # попытки смещает тайминги и маскирует первый прогон (сегфолты и ANR
  # бута роняют ДРУГИЕ попытки той же джобы).
  #
  # Health-check бута: перегруженный раннер может загрузить эмулятор с
  # ANR SystemUI (KeyguardService) - окно приложения остаётся без input
  # focus, нативный pressBack теряется до Flutter (диагностика шага 22,
  # PR #214: goHome падал 3/3 при здоровом коде; ферма на том же коммите
  # зелёная). Такой эмулятор перезапускаем, а не тратим попытки теста.
  boot_emulator() {
    "$emulator" -avd "$AVD_NAME" \
      ${window_args[@]+"${window_args[@]}"} \
      -no-audio -no-boot-anim -no-snapshot -wipe-data \
      -gpu swiftshader_indirect \
      &> /tmp/closers_patrol_emulator.log &
    EMULATOR_PID=$!
  }

  emulator_boot_attempt=1
  while :; do
    echo "== Booting android emulator (AVD $AVD_NAME, attempt $emulator_boot_attempt) =="
    boot_emulator

    echo "== Waiting for device (up to ${BOOT_TIMEOUT}s) =="
    if ! timeout "${BOOT_TIMEOUT}" "$adb" wait-for-device; then
      echo "ERROR: android emulator did not come online within ${BOOT_TIMEOUT}s" >&2
      tail -40 /tmp/closers_patrol_emulator.log >&2
      exit 1
    fi
    for i in $(seq 1 "$BOOT_TIMEOUT"); do
      if [ "$("$adb" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ]; then
        break
      fi
      if ! kill -0 "$EMULATOR_PID" 2>/dev/null; then
        echo "ERROR: android emulator exited during boot" >&2
        tail -30 /tmp/closers_patrol_emulator.log >&2
        exit 1
      fi
      [ "$i" -eq "$BOOT_TIMEOUT" ] && {
        echo "ERROR: android emulator did not boot within ${BOOT_TIMEOUT}s" >&2
        exit 1
      }
      sleep 1
    done

    # Системные сервисы обживают свежий бут несколько секунд (IME и
    # keyguard в зелёных прогонах оживают за ~5с); без паузы health-check
    # читает лог до того, как SystemUI успел упасть в ANR.
    sleep 15
    if "$adb" -s "$("$adb" devices | grep -E '^emulator-' | awk '{print $1}' | head -n 1)" \
        logcat -d 2>/dev/null \
        | grep -qE 'ANR in com\.android\.systemui|Timeout executing service: .*systemui/\.keyguard\.KeyguardService'; then
      echo "ERROR: SystemUI boot ANR - app window gets no input focus (back key is lost). Rebooting emulator" >&2
      kill "$EMULATOR_PID" 2>/dev/null || true
      wait "$EMULATOR_PID" 2>/dev/null || true
      sleep 5 # adb-запись мёртвого эмулятора должна исчезнуть до следующего wait-for-device
      emulator_boot_attempt=$((emulator_boot_attempt + 1))
      if [ "$emulator_boot_attempt" -gt 3 ]; then
        echo "ERROR: emulator boot health-check failed 3 times" >&2
        exit 1
      fi
      continue
    fi
    break
  done
  SERIAL="$("$adb" devices | grep -E '^emulator-' | awk '{print $1}' | head -n 1)"
  echo "emulator booted: $SERIAL"
fi
export ANDROID_SERIAL="$SERIAL"
trap shutdown_emulator EXIT

# Экран будим и не гасим на время прогона (ферма, как в run_device_tests.sh).
adb_cmd="$(command -v adb || echo "$(find_android_sdk)/platform-tools/adb")"
"$adb_cmd" -s "$ANDROID_SERIAL" shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1 || true
"$adb_cmd" -s "$ANDROID_SERIAL" shell wm dismiss-keyguard >/dev/null 2>&1 || true
"$adb_cmd" -s "$ANDROID_SERIAL" shell svc power stayon true >/dev/null 2>&1 || true

echo "== Running patrol smoke on $ANDROID_SERIAL =="
extra=()
[ "$DEBUG" -eq 1 ] && extra+=(--verbose)

# Лог устройства на время прогона: зависший тест без логкада неотличим
# от тишины плагина (кейс 25.12: initLocalNotifications замолчал, буфер
# ротировался до диагностики).
adb_logcat() {
  "$(find_android_sdk)/platform-tools/adb" -s "$ANDROID_SERIAL" "$@"
}
adb_logcat logcat -c >/dev/null 2>&1 || true
# Файл лога - с отметкой времени: в CI тест ретраяется той же джобой на
# том же раннере, и общий путь сохранял бы лог только последней попытки
# (логи попыток 1-2 терялись вместе с их диагностикой).
LOGCAT_FILE="/tmp/closers_patrol_logcat_$(date +%Y%m%d_%H%M%S).log"
adb_logcat logcat -v time > "$LOGCAT_FILE" 2>&1 &
LOGCAT_PID=$!
trap 'kill $LOGCAT_PID 2>/dev/null; shutdown_emulator' EXIT
echo "device logcat: $LOGCAT_FILE"

# Параллельные Gradle-сборки запрещены (AGENTS.md): patrol test сам вызывает
# Gradle — других сборок в это время не запускаем.
patrol test \
  --target "${PATROL_TARGET:-patrol_test/smoke_test.dart}" \
  --device "$ANDROID_SERIAL" \
  --dart-define CLOSERS_PROJECT_ID="$CLOSERS_PROJECT_ID" \
  --dart-define CLOSERS_PROJECT_NUMBER="$CLOSERS_PROJECT_NUMBER" \
  --dart-define CLOSERS_ANDROID_API_KEY="$CLOSERS_ANDROID_API_KEY" \
  --dart-define CLOSERS_ANDROID_APP_ID="$CLOSERS_ANDROID_APP_ID" \
  --dart-define CLOSERS_DATABASE_URL="$CLOSERS_DATABASE_URL" \
  "${extra[@]+${extra[@]}}"
