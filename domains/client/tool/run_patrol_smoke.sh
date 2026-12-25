#!/usr/bin/env bash
# Patrol smoke (шаг 38, тег `smoke`): локальное уведомление → тап по
# системному уведомлению → список задач с подсвеченной задачей
# (patrol_test/notification_tap_test.dart). Одна команда для CI-эмулятора
# (джоба patrol-android) и для устройства фермы.
#
# Конфигурация приложения (прод, свежие аккаунты - решение шага 38):
#  - если CLOSERS_* уже в окружении (CI передаёт их из секретов) - берутся как есть;
#  - иначе читаются из канонического google-services.json
#    (GOOGLE_SERVICES_JSON, по умолчанию ~/google-services.json), файл
#    патчится package_name=app.kinnee.mobile и временно кладётся в
#    android/app/. Значения ключей не печатаются.
#
# Устройство:
#  - DEVICE=<serial|name> - конкретное устройство (эмулятор или ферма);
#  - иначе первое подключённое; если устройств нет - создаётся и стартуется
#    AVD (AVD_NAME, по умолчанию closers-e2e, образ system-images;android-34;
#    google_apis;x86_64 - как в джобе e2e-android).
#
# POST_NOTIFICATIONS выдаётся фоновым циклом `pm grant`: без granted-права
# первый запрос приложения показывает системный диалог, Android пересоздаёт
# MainActivity и изолят теста гибнет (диагностика 16.12, AGENTS.md).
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

find_android_sdk() {
  local sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
  [ -n "$sdk" ] && [ -d "$sdk" ] && { echo "$sdk"; return; }
  for d in "$HOME/Library/Android/sdk" "$HOME/Android/Sdk" /opt/android-sdk /usr/lib/android-sdk; do
    [ -d "$d" ] && { echo "$d"; return; }
  done
  echo ""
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
[ -n "$ADB" ] || { echo "ERROR: adb not found." >&2; exit 1; }
# patrol_cli зовёт adb из PATH (finalizer/установка): platform-tools должны
# быть на PATH, иначе CI-раннер падает AdbExecutableNotFound (джоба
# patrol-android, 25.12). Добавление идемпотентно для локального PATH.
PATH="$(dirname "$ADB"):$PATH"

PATH="$HOME/.pub-cache/bin:$PATH"
command -v patrol >/dev/null 2>&1 || {
  echo "ERROR: patrol (patrol_cli) не найден: flutter pub global activate patrol_cli 4.10.0" >&2
  exit 1
}

# ------------------------------------------------------- прод-конфигурация --
PROD_DEFINES=()
# Восстановление android/app/google-services.json (переопределяется в ветке патча).
gs_restore() { :; }
if [ -n "${CLOSERS_ANDROID_API_KEY:-}" ]; then
  # CI: секреты уже в окружении (джоба patrol-android), конфиг не трогаем -
  # google-services.json джоба сгенерировала сама.
  PROD_DEFINES+=(
    --dart-define=CLOSERS_ANDROID_API_KEY="$CLOSERS_ANDROID_API_KEY"
    --dart-define=CLOSERS_ANDROID_APP_ID="$CLOSERS_ANDROID_APP_ID"
    --dart-define=CLOSERS_PROJECT_ID="$CLOSERS_PROJECT_ID"
    --dart-define=CLOSERS_PROJECT_NUMBER="$CLOSERS_PROJECT_NUMBER"
    --dart-define=CLOSERS_DATABASE_URL="$CLOSERS_DATABASE_URL"
  )
else
  GS_SRC="${GOOGLE_SERVICES_JSON:-$HOME/google-services.json}"
  [ -f "$GS_SRC" ] || {
    echo "ERROR: нет ни CLOSERS_* в окружении, ни google-services.json: $GS_SRC" >&2
    exit 1
  }
  GS_MAP="$(python3 - "$GS_SRC" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
pi = d["project_info"]
c = d["client"][0]
url = pi.get("firebase_url") or pi.get("database_url") or \
    "https://closers-cd24f-default-rtdb.europe-west1.firebasedatabase.app"
print(c["api_key"][0]["current_key"])
print(c["client_info"]["mobilesdk_app_id"])
print(pi["project_id"])
print(pi["project_number"])
print(url)
PY
)"
  GS=()
while IFS= read -r _line; do
  GS+=("$_line")
done <<< "$GS_MAP"
  unset GS_MAP
  PROD_DEFINES+=(
    --dart-define=CLOSERS_ANDROID_API_KEY="${GS[0]}"
    --dart-define=CLOSERS_ANDROID_APP_ID="${GS[1]}"
    --dart-define=CLOSERS_PROJECT_ID="${GS[2]}"
    --dart-define=CLOSERS_PROJECT_NUMBER="${GS[3]}"
    --dart-define=CLOSERS_DATABASE_URL="${GS[4]}"
  )

  GS_TARGET="android/app/google-services.json"
  GS_BACKUP=""
  if [ -f "$GS_TARGET" ]; then
    GS_BACKUP="$GS_TARGET.bak-patrol"
    cp "$GS_TARGET" "$GS_BACKUP"
  fi
  python3 - "$GS_SRC" "$GS_TARGET" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["client"][0]["client_info"]["android_client_info"]["package_name"] = "app.kinnee.mobile"
json.dump(d, open(sys.argv[2], "w"), indent=2)
PY
  gs_restore() {
    if [ -n "$GS_BACKUP" ] && [ -f "$GS_BACKUP" ]; then
      mv "$GS_BACKUP" "$GS_TARGET"
    elif [ -f "$GS_TARGET" ]; then
      rm -f "$GS_TARGET"
    fi
  }
fi

# ------------------------------------------------------------- устройство ---
DEVICE="${DEVICE:-}"
if [ -z "$DEVICE" ]; then
  DEVICE="$("$ADB" devices | awk 'NR>1 && $2=="device" {print $1}' | head -1 || true)"
fi

EMULATOR_PID=""
if [ -z "$DEVICE" ]; then
  # Нет устройств: создаём и стартуем AVD (как boot_android_emulator в
  # run_auth_e2e_tests.sh; там же грабли ANDROID_AVD_HOME).
  AVD_NAME="${AVD_NAME:-closers-e2e}"
  SYSTEM_IMAGE="${ANDROID_SYSTEM_IMAGE:-system-images;android-34;google_apis;x86_64}"
  DEVICE_PROFILE="${ANDROID_DEVICE_PROFILE:-pixel_5}"
  sdk="$(find_android_sdk)"
  [ -n "$sdk" ] || { echo "ERROR: Android SDK not found (set ANDROID_SDK_ROOT)" >&2; exit 1; }
  avdmanager="$sdk/cmdline-tools/latest/bin/avdmanager"
  emulator_bin="$sdk/emulator/emulator"
  [ -x "$avdmanager" ] || avdmanager="$(command -v avdmanager || true)"
  [ -x "$emulator_bin" ] || emulator_bin="$(command -v emulator || true)"
  export ANDROID_AVD_HOME="${ANDROID_AVD_HOME:-$HOME/.android/avd}"
  mkdir -p "$ANDROID_AVD_HOME"
  if ! "$avdmanager" list avd 2>/dev/null | grep -q "Name: $AVD_NAME"; then
    echo "== Creating AVD $AVD_NAME ($SYSTEM_IMAGE) =="
    echo no | "$avdmanager" create avd -n "$AVD_NAME" -k "$SYSTEM_IMAGE" -d "$DEVICE_PROFILE" --force
  fi
  window_args=()
  if [ -z "${DISPLAY:-}" ]; then window_args+=(-no-window); fi
  echo "== Booting AVD $AVD_NAME =="
  "$emulator_bin" -avd "$AVD_NAME" \
    ${window_args[@]+"${window_args[@]}"} \
    -no-audio -no-boot-anim -no-snapshot \
    -gpu swiftshader_indirect \
    &> .dart_tool/patrol_smoke_emulator.log &
  EMULATOR_PID=$!
  DEVICE="$("$ADB" devices | awk 'NR>1 && $2=="device" {print $1}' | head -1 || true)"
  for i in $(seq 1 120); do
    [ -n "$DEVICE" ] && break
    sleep 1
    DEVICE="$("$ADB" devices | awk 'NR>1 && $2=="device" {print $1}' | head -1 || true)"
  done
  [ -n "$DEVICE" ] || { echo "ERROR: эмулятор не поднялся за 120s" >&2; exit 1; }
  BOOT_TIMEOUT="${BOOT_TIMEOUT:-180}"
  timeout "$BOOT_TIMEOUT" "$ADB" -s "$DEVICE" wait-for-device || {
    echo "ERROR: adb wait-for-device timeout" >&2; exit 1;
  }
  for i in $(seq 1 "$BOOT_TIMEOUT"); do
    [ "$("$ADB" -s "$DEVICE" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
    sleep 1
  done
  echo "== Emulator device: $DEVICE =="
fi

echo "== Device: $DEVICE =="
APPLICATION_ID=app.kinnee.mobile

# Экран: будим и держим включённым на время прогона.
"$ADB" -s "$DEVICE" shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1 || true
"$ADB" -s "$DEVICE" shell input keyevent 82 >/dev/null 2>&1 || true
"$ADB" -s "$DEVICE" shell settings put global stay_on_while_plugged_in 7 >/dev/null 2>&1 || true

cleanup_screen() {
  "$ADB" -s "$DEVICE" shell settings put global stay_on_while_plugged_in 0 >/dev/null 2>&1 || true
  "$ADB" -s "$DEVICE" shell input keyevent KEYCODE_SLEEP >/dev/null 2>&1 || true
  if [ -n "$EMULATOR_PID" ]; then
    kill "$EMULATOR_PID" >/dev/null 2>&1 || true
  fi
}
cleanup_all() {
  cleanup_screen
  gs_restore
  # Грант-цикл: изолированная подоболочка, гасим по PID (pkill запрещён).
  jobs -p | xargs -r kill 2>/dev/null || true
}
trap cleanup_all EXIT

# POST_NOTIFICATIONS грант-цикл на всё время прогона (см. шапку).
(
  for i in $(seq 1 1800); do
    "$ADB" -s "$DEVICE" shell pm grant "$APPLICATION_ID" android.permission.POST_NOTIFICATIONS >/dev/null 2>&1 || true
    sleep 2
  done
) &

# ------------------------------------------------------------- запуск -------
flutter pub get >/dev/null

echo "== patrol test --tags smoke on $DEVICE =="
RC=0
patrol test \
  --target patrol_test/notification_tap_test.dart \
  --tags smoke \
  -d "$DEVICE" \
  "${PROD_DEFINES[@]}" 2>&1 | tee .dart_tool/patrol_smoke.log || RC=$?

echo
echo "== patrol smoke log (tail) =="; tail -n 20 .dart_tool/patrol_smoke.log || true
if [ "$RC" -ne 0 ]; then
  echo "ERROR: patrol smoke FAILED (rc=$RC)" >&2
  exit "$RC"
fi
echo "Patrol smoke PASSED."
