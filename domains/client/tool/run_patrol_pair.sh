#!/usr/bin/env bash
# Patrol-сценарий «пара» (шаг 38): знакомство вводом payload руками, общий
# домен, список задач, задача, «назначить», живые пуши через прод-релей и FCM
# с тапом по системному уведомлению и подсветкой задачи
# (patrol_test/pair_initiator_test.dart + pair_partner_test.dart).
#
# Бэкенд - ПРОД со свежими аккаунтами (решение шага 38): dart-define CLOSERS_*
# читаются из канонического google-services.json (GOOGLE_SERVICES_JSON, по
# умолчанию ~/google-services.json). package_name в нём патчится на
# app.kinnee.mobile, файл временно кладётся в android/app/ (после прогона
# возвращается прежний, см. google-services.json.bak-patrol в .gitignore).
# Значения ключей не печатаются.
#
# ВАЖНО:
#  - РОВНО ДВА Android-устройства с GMS (пуши идут через FCM):
#    INITIATOR_SERIAL / PARTNER_SERIAL, иначе первые два 'device' из adb.
#    Данные на устройствах стираются: patrol делает uninstall до и после
#    прогона, оркестратор чистит данные между тестами (clearPackageData).
#  - Сборки СТРОГО последовательно: сначала инициатор; как только в его логе
#    появилась строка PATROL_PAYLOAD=..., стартует сборка партнёра с
#    --dart-define=PAIR_PAYLOAD=<payload>. Параллельные Gradle-сборки в одном
#    дереве запрещены (AGENTS.md).
#  - POST_NOTIFICATIONS выдаётся фоновым циклом `pm grant` с момента старта:
#    без granted-права первый запрос приложения показывает системный диалог,
#    Android пересоздаёт MainActivity и изолят теста гибнет (диагностика
#    16.12, AGENTS.md).
#  - Экран будится (KEYCODE_WAKEUP + свайп), на время прогона
#    stay_on_while_plugged_in=7, после прогона - 0. Устройство за PIN-кодом
#    нужно разблокировать вручную ДО запуска.
#
# Использование:
#   tool/run_patrol_pair.sh
#   INITIATOR_SERIAL=R58X6110Q7W PARTNER_SERIAL=6D4XTOTOOBY9A6VW tool/run_patrol_pair.sh
#   GOOGLE_SERVICES_JSON=/path/to/google-services.json tool/run_patrol_pair.sh
set -euo pipefail
cd "$(dirname "$0")/.."

# ------------------------------------------------------------- окружение ----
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
# patrol_cli зовёт adb из PATH (finalizer/установка): platform-tools должны
# быть на PATH, иначе CI-раннер падает AdbExecutableNotFound (джоба
# patrol-android, 25.12). Добавление идемпотентно для локального PATH.
PATH="$(dirname "$ADB"):$PATH"

# patrol_cli - глобально через `flutter pub global activate patrol_cli 4.10.0`
# (пара версий patrol/patrol_cli сверяется CLI по pubspec.lock).
PATH="$HOME/.pub-cache/bin:$PATH"
command -v patrol >/dev/null 2>&1 || {
  echo "ERROR: patrol (patrol_cli) не найден: flutter pub global activate patrol_cli 4.10.0" >&2
  exit 1
}

# ------------------------------------------------------- прод-конфигурация --
GS_SRC="${GOOGLE_SERVICES_JSON:-$HOME/google-services.json}"
if [ ! -f "$GS_SRC" ]; then
  echo "ERROR: прод google-services.json не найден: $GS_SRC (задайте GOOGLE_SERVICES_JSON)." >&2
  exit 1
fi

# Значения из файла не печатаются: читаем в переменные, не в stdout.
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

PROD_DEFINES=(
  --dart-define=CLOSERS_ANDROID_API_KEY="${GS[0]}"
  --dart-define=CLOSERS_ANDROID_APP_ID="${GS[1]}"
  --dart-define=CLOSERS_PROJECT_ID="${GS[2]}"
  --dart-define=CLOSERS_PROJECT_NUMBER="${GS[3]}"
  --dart-define=CLOSERS_DATABASE_URL="${GS[4]}"
)
# RUSTORE_PROJECT_ID добавляется ниже - только когда в паре устройство без GMS.

# Канонический файл - package com.example.closers: патчим на текущий
# applicationId, иначе gms-плагин роняет сборку ('No matching client found').
GS_TARGET="android/app/google-services.json"
GS_BACKUP=""
gs_patch() {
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
}
gs_restore() {
  if [ -n "$GS_BACKUP" ] && [ -f "$GS_BACKUP" ]; then
    mv "$GS_BACKUP" "$GS_TARGET"
  elif [ -f "$GS_TARGET" ]; then
    rm -f "$GS_TARGET"
  fi
}

# ------------------------------------------------------------- устройства ---
DEVICES=()
while IFS= read -r d; do
  DEVICES+=("$d")
done < <("$ADB" devices | awk 'NR>1 && $2=="device" {print $1}')

if [ "${#DEVICES[@]}" -lt 2 ]; then
  echo "ERROR: need 2 connected Android devices (initiator + partner), found ${#DEVICES[@]}:" >&2
  printf '  %s\n' "${DEVICES[@]}" >&2
  exit 1
fi

INITIATOR_SERIAL="${INITIATOR_SERIAL:-}"
PARTNER_SERIAL="${PARTNER_SERIAL:-}"
if [ -z "$INITIATOR_SERIAL" ] || [ -z "$PARTNER_SERIAL" ]; then
  # Умолчания фермы: A15 (Samsung, GMS) - инициатор; партнёр - POCO (GMS),
  # иначе AYYA T1 (без Google-сервисов: пуши только RuStore, требует
  # RUSTORE_PROJECT_ID в окружении). POCO по умолчанию не инициатор:
  # MIUI требует ручного включения «Установка через USB» с Mi-аккаунтом
  # (спайк 25.12.2026: INSTALL_FAILED_USER_RESTRICTED, adb не лечится).
  for d in "${DEVICES[@]}"; do
    case "$d" in
      *R58X*) [ -z "$INITIATOR_SERIAL" ] && INITIATOR_SERIAL="$d" ;;
      *6D4X*) if [ -z "$PARTNER_SERIAL" ] && [ "$d" != "$INITIATOR_SERIAL" ]; then PARTNER_SERIAL="$d"; fi ;;
      *YY*)   if [ -z "$PARTNER_SERIAL" ] && [ "$d" != "$INITIATOR_SERIAL" ]; then PARTNER_SERIAL="$d"; fi ;;
      *)      [ -z "$INITIATOR_SERIAL" ] && INITIATOR_SERIAL="$d" ;;
    esac
  done
fi
if [ -z "$INITIATOR_SERIAL" ] || [ -z "$PARTNER_SERIAL" ]; then
  echo "ERROR: could not assign roles. Set INITIATOR_SERIAL and PARTNER_SERIAL." >&2
  printf '  devices: %s\n' "${DEVICES[@]}" >&2
  exit 1
fi
# AYYA T1 (без GMS): пуши доставляет только RuStore-канал - без dart-define
# RUSTORE_PROJECT_ID уведомления не приедут вовсе, пара не пройдёт.
case "$PARTNER_SERIAL$INITIATOR_SERIAL" in
  *YY*)
    if [ -z "${RUSTORE_PROJECT_ID:-}" ]; then
      echo "ERROR: в паре участвует AYYA (пуши только RuStore) - задай RUSTORE_PROJECT_ID в окружении." >&2
      exit 1
    fi
    PROD_DEFINES+=(--dart-define=RUSTORE_PROJECT_ID="${RUSTORE_PROJECT_ID}")
    ;;
esac
echo "== Initiator: $INITIATOR_SERIAL =="
echo "== Partner:  $PARTNER_SERIAL  =="

APPLICATION_ID=app.kinnee.mobile

# Подготовка устройства: будим экран и свайпаем вверх (устройства с PIN
# разблокировать вручную до запуска), stay awake на время прогона.
wake_device() {
  local serial="$1"
  "$ADB" -s "$serial" shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1 || true
  "$ADB" -s "$serial" shell input keyevent 82 >/dev/null 2>&1 || true
  "$ADB" -s "$serial" shell settings put global stay_on_while_plugged_in 7 >/dev/null 2>&1 || true
}

cleanup() {
  for serial in "$INITIATOR_SERIAL" "$PARTNER_SERIAL"; do
    "$ADB" -s "$serial" shell settings put global stay_on_while_plugged_in 0 >/dev/null 2>&1 || true
    "$ADB" -s "$serial" shell input keyevent KEYCODE_SLEEP >/dev/null 2>&1 || true
  done
  gs_restore
  # Грант-циклы: изолированные подоболочки, pkill запрещён (AGENTS.md).
  jobs -p | xargs -r kill 2>/dev/null || true
}
trap cleanup EXIT

gs_patch

for serial in "$INITIATOR_SERIAL" "$PARTNER_SERIAL"; do
  "$ADB" -s "$serial" shell am force-stop "$APPLICATION_ID" >/dev/null 2>&1 || true
  wake_device "$serial"
done

# POST_NOTIFICATIONS: крутим грант фоном каждые 2 секунды всё время прогона -
# как только patrol поставил свежий пакет, право уже выдано (диалога нет,
# MainActivity не пересоздаётся).
for serial in "$INITIATOR_SERIAL" "$PARTNER_SERIAL"; do
  (
    for i in $(seq 1 1800); do
      "$ADB" -s "$serial" shell pm grant "$APPLICATION_ID" android.permission.POST_NOTIFICATIONS >/dev/null 2>&1 || true
      sleep 2
    done
  ) &
done

# ------------------------------------------------------------- запуск -------
# Инициатор: сборка + установка + тест. Строку PATROL_PAYLOAD=... из лога
# ждёт сам скрипт, после чего запускает партнёра (сборки последовательны).
INIT_LOG=.dart_tool/patrol_pair_initiator.log
PARTNER_LOG=.dart_tool/patrol_pair_partner.log
rm -f "$INIT_LOG" "$PARTNER_LOG"

# Инкрементальная ловушка (память «stale kernel», ферма 25.12): подряд
# идущие patrol-сборки ролей в одном дереве отдали партнёру СТАРОЕ ядро -
# dart-define PAIR_PAYLOAD пуст (зонд PATROL_FIELD_LEN=0), при этом
# CLOSERS_* работали (те же значения у обеих ролей). Чистим kernel-кэши
# flutter перед КАЖДОЙ сборкой роли; gradle-зависимости остаются тёплыми.
clear_flutter_kernel_cache() {
  rm -rf .dart_tool/flutter_build build/app/intermediates/flutter >/dev/null 2>&1 || true
}

echo "== Initiator build+test on $INITIATOR_SERIAL =="
# Буфер logcat держит PATROL_PAYLOAD прошлых прогонов (пользователь при
# каждой установке свежий) - чистим до старта, иначе обвязка схватит
# протухший payload.
"$ADB" -s "$INITIATOR_SERIAL" logcat -c >/dev/null 2>&1 || true
clear_flutter_kernel_cache
patrol test \
  --target patrol_test/pair_initiator_test.dart \
  -d "$INITIATOR_SERIAL" \
  "${PROD_DEFINES[@]}" >"$INIT_LOG" 2>&1 &
INIT_PID=$!

# PATROL_PAYLOAD инициатор печатает из тестового изолята. patrol test НЕ
# прокидывает Dart-print'ы в свой stdout (ферма 25.12: строка есть в logcat
# устройства, в логе CLI её нет) - опрашиваем ОБА источника: лог CLI и
# logcat инициатора.
PAYLOAD=""
for i in $(seq 1 1800); do
  PAYLOAD="$(grep -m1 -o 'PATROL_PAYLOAD=.*' "$INIT_LOG" 2>/dev/null | cut -d= -f2- | tr -d '\r' || true)"
  if [ -z "$PAYLOAD" ]; then
    PAYLOAD="$("$ADB" -s "$INITIATOR_SERIAL" logcat -d 2>/dev/null | grep -m1 -o 'PATROL_PAYLOAD=.*' | cut -d= -f2- | tr -d '\r' || true)"
  fi
  [ -n "$PAYLOAD" ] && break
  if ! kill -0 "$INIT_PID" 2>/dev/null; then break; fi
  sleep 1
done

if [ -z "$PAYLOAD" ]; then
  echo "ERROR: инициатор не напечатал PATROL_PAYLOAD за 30 минут или упал раньше." >&2
  tail -n 40 "$INIT_LOG" >&2 || true
  wait "$INIT_PID" || true
  exit 2
fi

echo "== Partner build+test on $PARTNER_SERIAL (payload received) =="
# Свежее ядро: см. clear_flutter_kernel_cache (stale kernel без PAIR_PAYLOAD).
clear_flutter_kernel_cache
PARTNER_RC=0
patrol test \
  --target patrol_test/pair_partner_test.dart \
  -d "$PARTNER_SERIAL" \
  --dart-define=PAIR_PAYLOAD="$PAYLOAD" \
  "${PROD_DEFINES[@]}" >"$PARTNER_LOG" 2>&1 || PARTNER_RC=$?

INIT_RC=0
wait "$INIT_PID" || INIT_RC=$?

echo
echo "== initiator log (tail) =="; tail -n 20 "$INIT_LOG" || true
echo
echo "== partner log (tail) =="; tail -n 20 "$PARTNER_LOG" || true

if [ "$INIT_RC" -ne 0 ] || [ "$PARTNER_RC" -ne 0 ]; then
  echo "ERROR: patrol pair FAILED (initiator rc=$INIT_RC, partner rc=$PARTNER_RC)" >&2
  echo "Full logs: $INIT_LOG, $PARTNER_LOG" >&2
  exit 2
fi
echo "Patrol pair PASSED."
