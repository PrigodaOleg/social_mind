#!/usr/bin/env bash
# Общая конфигурация эмуляторов Firebase для харнесс-скриптов (tool/run_*.sh).
# Подключается через `source` после `cd "$(dirname "$0")/.."` и задаёт
# умолчания (равные прежним зашитым значениям), печатает firebase.json и
# ждёт СВОЙ эмулятор.
#
# Переменные окружения (все необязательны):
#   EMULATOR_PROJECT        проект/namespace эмулятора (closers-test)
#   EMULATOR_AUTH_PORT      порт Auth (9099)
#   EMULATOR_DB_PORT        порт Database (9000)
#   EMULATOR_HUB_PORT       порт hub (4400)
#   EMULATOR_FUNCTIONS_PORT порт Functions (5001)
#   EMULATOR_LOGGING_PORT   порт logging-эмулятора CLI (4500); он НЕ сдвигается
#                           сам и захардкожен в умолчаниях firebase-tools — два
#                           одновременных CLI на 4500 играют в русскую рулетку
#                           за bind (падение «unexpected error» ~5-8 с после
#                           старта), поэтому порт назначаем явно в firebase.json
#   EMULATOR_HOST           хост эмуляторов из тестов (localhost)
#   EMULATOR_REST_HOST      хост для curl/REST харнесса (127.0.0.1)
#   EMULATOR_PORT_OFFSET    прибавляется ко ВСЕМ портам — параллельные сеансы
#                           на одной машине (например, EMULATOR_PORT_OFFSET=20)
#   EMULATOR_DIR            каталог харнесса (.dart_tool/firebase_emulator;
#                           при offset к имени добавляется суффикс -<OFFSET>
#                           ВСЕГДА, и для своего EMULATOR_DIR тоже, чтобы
#                           параллельные сеансы не переписывали firebase.json
#                           друг друга)
#
# Контракт wait_for_own_emulator: если свой эмулятор не поднялся (процесс
# умер или не ответил за таймаут), вызывающий скрипт выходит с кодом 1 и
# НЕ пушит правила, НЕ чистит базу, НЕ запускает тесты — иначе он «успешно»
# подхватит чужой эмулятор на этих портах, зальёт в него свои правила и
# сотрёт его базу.

EMULATOR_PROJECT="${EMULATOR_PROJECT:-closers-test}"
EMULATOR_AUTH_PORT="${EMULATOR_AUTH_PORT:-9099}"
EMULATOR_DB_PORT="${EMULATOR_DB_PORT:-9000}"
EMULATOR_HUB_PORT="${EMULATOR_HUB_PORT:-4400}"
EMULATOR_FUNCTIONS_PORT="${EMULATOR_FUNCTIONS_PORT:-5001}"
EMULATOR_LOGGING_PORT="${EMULATOR_LOGGING_PORT:-4500}"
EMULATOR_HOST="${EMULATOR_HOST:-localhost}"
EMULATOR_REST_HOST="${EMULATOR_REST_HOST:-127.0.0.1}"

# EMULATOR_PORT_OFFSET=N — прибавляется ко всем портам; им пользуются
# параллельные сеансы на одной машине.
EMULATOR_PORT_OFFSET="${EMULATOR_PORT_OFFSET:-0}"
case "$EMULATOR_PORT_OFFSET" in
  ''|*[!0-9]*)
    echo "ERROR: EMULATOR_PORT_OFFSET='$EMULATOR_PORT_OFFSET' — целое число >= 0" >&2
    exit 1 ;;
esac
EMULATOR_DIR="${EMULATOR_DIR:-.dart_tool/firebase_emulator}"
if [ "$EMULATOR_PORT_OFFSET" -gt 0 ]; then
  # Свой каталог на offset-сеанс: иначе параллельный сеанс перепишет
  # firebase.json/rules.json/firebase.log первого (общий EMULATOR_DIR).
  EMULATOR_DIR="$EMULATOR_DIR-$EMULATOR_PORT_OFFSET"
fi
if [ "$EMULATOR_PORT_OFFSET" -gt 0 ]; then
  EMULATOR_AUTH_PORT=$((EMULATOR_AUTH_PORT + EMULATOR_PORT_OFFSET))
  EMULATOR_DB_PORT=$((EMULATOR_DB_PORT + EMULATOR_PORT_OFFSET))
  EMULATOR_HUB_PORT=$((EMULATOR_HUB_PORT + EMULATOR_PORT_OFFSET))
  EMULATOR_FUNCTIONS_PORT=$((EMULATOR_FUNCTIONS_PORT + EMULATOR_PORT_OFFSET))
  EMULATOR_LOGGING_PORT=$((EMULATOR_LOGGING_PORT + EMULATOR_PORT_OFFSET))
fi

# Порты — числа в диапазоне 1024-65535.
_emulator_env_check_port() {
  local name="$1" value="$2"
  case "$value" in
    ''|*[!0-9]*)
      echo "ERROR: $name='$value' — порт должен быть числом" >&2
      exit 1 ;;
  esac
  if [ "$value" -lt 1024 ] || [ "$value" -gt 65535 ]; then
    echo "ERROR: $name=$value — порт вне диапазона 1024-65535" >&2
    exit 1
  fi
}
_emulator_env_check_port EMULATOR_AUTH_PORT "$EMULATOR_AUTH_PORT"
_emulator_env_check_port EMULATOR_DB_PORT "$EMULATOR_DB_PORT"
_emulator_env_check_port EMULATOR_HUB_PORT "$EMULATOR_HUB_PORT"
_emulator_env_check_port EMULATOR_FUNCTIONS_PORT "$EMULATOR_FUNCTIONS_PORT"
_emulator_env_check_port EMULATOR_LOGGING_PORT "$EMULATOR_LOGGING_PORT"

# ... и попарно различные (совпадающие порты — конфиг E2E-сеансов друг на друге).
if [ "$EMULATOR_AUTH_PORT" = "$EMULATOR_DB_PORT" ] \
   || [ "$EMULATOR_AUTH_PORT" = "$EMULATOR_HUB_PORT" ] \
   || [ "$EMULATOR_AUTH_PORT" = "$EMULATOR_FUNCTIONS_PORT" ] \
   || [ "$EMULATOR_AUTH_PORT" = "$EMULATOR_LOGGING_PORT" ] \
   || [ "$EMULATOR_DB_PORT" = "$EMULATOR_HUB_PORT" ] \
   || [ "$EMULATOR_DB_PORT" = "$EMULATOR_FUNCTIONS_PORT" ] \
   || [ "$EMULATOR_DB_PORT" = "$EMULATOR_LOGGING_PORT" ] \
   || [ "$EMULATOR_HUB_PORT" = "$EMULATOR_FUNCTIONS_PORT" ] \
   || [ "$EMULATOR_HUB_PORT" = "$EMULATOR_LOGGING_PORT" ] \
   || [ "$EMULATOR_FUNCTIONS_PORT" = "$EMULATOR_LOGGING_PORT" ]; then
  echo "ERROR: порты эмуляторов должны различаться (auth=$EMULATOR_AUTH_PORT db=$EMULATOR_DB_PORT hub=$EMULATOR_HUB_PORT functions=$EMULATOR_FUNCTIONS_PORT logging=$EMULATOR_LOGGING_PORT)" >&2
  exit 1
fi

# Проверяет, что порты СВОБОДНЫ, ДО старта своего firebase. Занятый порт =
# чужой эмулятор или другой сеанс без EMULATOR_PORT_OFFSET: наш firebase умрёт
# на bind, а curl-проверка «готовности» ответит чужим эмулятором, пока процесс
# ещё жив, - и правила уехали бы в чужой, а его база стёрлась. Поэтому не
# «ждём и подхватываем», а падаем сразу с подсказкой про EMULATOR_PORT_OFFSET.
# Аргумент "functions" - доп. проверка functions-порта (run_auth_e2e_tests.sh
# с релеем стартует и functions-эмулятор).
assert_emulator_ports_free() {
  local port with_functions="${1:-}"
  # logging тоже: его bind — последний в старте CLI (~5-8 с, после java-БД) и
  # без фолбэка; занятый logging-порт убивает CLI, когда hub/db уже «зелёные».
  for port in "$EMULATOR_AUTH_PORT" "$EMULATOR_DB_PORT" "$EMULATOR_HUB_PORT" \
    "$EMULATOR_LOGGING_PORT" ${with_functions:+"$EMULATOR_FUNCTIONS_PORT"}; do
    if curl -s -o /dev/null --connect-timeout 1 "http://$EMULATOR_REST_HOST:$port/" 2>/dev/null; then
      echo "ERROR: порт $port уже занят (чужой эмулятор или другой сеанс без EMULATOR_PORT_OFFSET)." >&2
      echo "Свой эмулятор НЕ запускаем: правила уехали бы в чужой, его база стёрлась. Задайте EMULATOR_PORT_OFFSET=N или погасите чужой процесс." >&2
      return 1
    fi
  done
  return 0
}

# Печатает firebase.json эмуляторов с текущими портами (одна копия вместо
# heredoc в каждом скрипте). Аргументы (необязательные):
#   $1 — host привязки auth/database (например, 0.0.0.0 для физических
#        устройств; пусто — умолчание эмуляторов 127.0.0.1);
#   $2 — фрагмент верхнего уровня перед "database" (секция "functions"
#        с кодовыми базами), уже с запятой и переводом строки в конце;
#   $3 — дополнительная запись внутри "emulators" (например, "functions"
#        с портом), уже с запятой, без перевода строки.
emulator_firebase_json() {
  local bind_host="${1:-}"
  local top_extra="${2:-}"
  local emu_extra="${3:-}"
  local host_cfg="" emu_line=""
  # Кавычки собираются в переменной: внутри ${var:+…} bash делает quote
  # removal, и литеральные кавычки из шаблона выпадают.
  if [ -n "$bind_host" ]; then
    host_cfg=", \"host\": \"$bind_host\""
  fi
  [ -n "$emu_extra" ] && emu_line=$'\n    '"$emu_extra"
  cat <<EOF
{
${top_extra}  "database": {
    "rules": "rules.json"
  },
  "emulators": {
    "auth": { "port": $EMULATOR_AUTH_PORT$host_cfg },
    "database": { "port": $EMULATOR_DB_PORT$host_cfg },
    "logging": { "port": $EMULATOR_LOGGING_PORT },$emu_line
    "hub": { "port": $EMULATOR_HUB_PORT },
    "ui": { "enabled": false }
  }
}
EOF
}

# Печатает dart-define'ы, указывающие тестам на ЭТИ эмуляторы (проект, хост,
# порты auth/database). Передавать непроцитированным: по одному флагу на строку.
emulator_dart_defines() {
  printf -- '--dart-define=EMULATOR_PROJECT=%s\n' "$EMULATOR_PROJECT"
  printf -- '--dart-define=EMULATOR_HOST=%s\n' "$EMULATOR_HOST"
  printf -- '--dart-define=EMULATOR_AUTH_PORT=%s\n' "$EMULATOR_AUTH_PORT"
  printf -- '--dart-define=EMULATOR_DB_PORT=%s\n' "$EMULATOR_DB_PORT"
  # Тяжёлый 65s idle-relogin e2e (auth_e2e) в общий CI-сьют выключен: на
  # CI-эмуляторе android транспорт после idle не оживает даже listen-пробой
  # (среда эмулятора; локальная ферма проходит), а его падение каскадит
  # хвост сьюта. Ферма/ручной прогон включают флагом: E2E_IDLE_RELOGIN=1
  # (reports/42-e2e-relogin-cascade.md).
  if [ "${E2E_IDLE_RELOGIN:-0}" = "1" ]; then
    printf -- '--dart-define=E2E_IDLE_RELOGIN=true\n'
  fi
}

# Гасит СВОЙ эмулятор и его детей (java-БД переживает kill одного node-CLI).
# pkill -P матчится по РОДИТЕЛЮ (PID нашего CLI), а не по строке запуска —
# чужие эмуляторы не задевает. pkill -f по-прежнему запрещён.
stop_own_emulator() {
  [ -n "${FIREBASE_PID:-}" ] || return 0
  pkill -TERM -P "$FIREBASE_PID" 2>/dev/null || true
  kill "$FIREBASE_PID" 2>/dev/null || true
}

# Ждёт СВОЙ эмулятор (процесс $1) готовности hub и database; с "$3" = "auth"
# ещё и auth — он поднимается последним, и без этой проверки device-тесты
# стартуют раньше и падают на первом соединении. Каждая итерация проверяет
# kill -0: процесс умер — печатает хвост firebase.log и возвращает 1;
# таймаут — возвращает 1. Вызывающий скрипт в обоих случаях выходит с
# кодом 1: НЕ пушит правила, НЕ чистит базу, НЕ запускает тесты.
wait_for_own_emulator() {
  local pid="$1" timeout_secs="$2" want_auth="${3:-}"
  local i
  for i in $(seq 1 "$timeout_secs"); do
    if ! kill -0 "$pid" 2>/dev/null; then
      echo "ERROR: процесс эмулятора (pid $pid) завершился до готовности; хвост $EMULATOR_DIR/firebase.log:" >&2
      tail -20 "$EMULATOR_DIR/firebase.log" >&2 || true
      return 1
    fi
    if curl -s --connect-timeout 1 -o /dev/null "http://$EMULATOR_REST_HOST:$EMULATOR_HUB_PORT/emulators" 2>/dev/null \
       && curl -s --connect-timeout 1 -o /dev/null "http://$EMULATOR_REST_HOST:$EMULATOR_DB_PORT/.json?ns=$EMULATOR_PROJECT" 2>/dev/null \
       && { [ -z "$want_auth" ] || curl -s --connect-timeout 1 -o /dev/null "http://$EMULATOR_REST_HOST:$EMULATOR_AUTH_PORT/" 2>/dev/null; }; then
      return 0
    fi
    sleep 1
  done
  echo "ERROR: эмулятор не поднялся за ${timeout_secs}s (pid $pid; hub :$EMULATOR_HUB_PORT, database :$EMULATOR_DB_PORT, auth :$EMULATOR_AUTH_PORT); хвост $EMULATOR_DIR/firebase.log:" >&2
  tail -20 "$EMULATOR_DIR/firebase.log" >&2 || true
  return 1
}
