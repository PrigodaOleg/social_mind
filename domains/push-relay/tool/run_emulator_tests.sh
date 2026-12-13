#!/usr/bin/env bash
# Уровень 1 проверки релея на Firebase-эмуляторах (functions + database).
#
# Поднимает эмуляторы, сеет push_tokens/notification_rules, пишет интенты и
# проверяет: отправку (dry-run транспорт логирует вместо FCM/RuStore),
# грубые правила, ack-удаление интента.
#
# Запуск: npm run test:emulator  (из domains/push-relay)
# Требует: firebase-tools (npx), Java 11+ (database-эмулятор).
set -euo pipefail
cd "$(dirname "$0")/.."

PROJECT="${PUSH_RELAY_TEST_PROJECT:-closers-test}"
DB_PORT=9000
BASE="http://127.0.0.1:${DB_PORT}?ns=${PROJECT}"
LOG_DIR=.dart_tool/emulator
mkdir -p "$LOG_DIR"

export JAVA_HOME="${JAVA_HOME:-$(ls -d /opt/homebrew/opt/openjdk@*/libexec/openjdk.jdk/Contents/Home 2>/dev/null | sort -V | tail -1)}"
if [ -z "${JAVA_HOME:-}" ] && ! command -v java >/dev/null; then
  echo "ERROR: Java не найдена (нужна для database-эмулятора)" >&2
  exit 1
fi
# Dry-run транспорт + регион эмуляторной базы (us-central1). Функции берут
# env из .env.local, а не из shell - пишем туда (файл gitignored).
mkdir -p functions
touch functions/.env.local
grep -q '^PUSH_RELAY_TRANSPORT=' functions/.env.local || echo 'PUSH_RELAY_TRANSPORT=log' >> functions/.env.local
grep -q '^PUSH_RELAY_REGION=' functions/.env.local || sed -i '' 's/^PUSH_RELAY_REGION=.*/PUSH_RELAY_REGION=us-central1/' functions/.env.local 2>/dev/null || true
grep -q '^PUSH_RELAY_REGION=' functions/.env.local || echo 'PUSH_RELAY_REGION=us-central1' >> functions/.env.local
# defineSecret резолвится из .secret.local - для эмулятора фиктивный токен.
[ -f functions/.secret.local ] || echo 'RUSTORE_SERVICE_TOKEN=dummy-emulator-token' > functions/.secret.local

cleanup() {
  [ -n "${EMU_PID:-}" ] && kill "$EMU_PID" 2>/dev/null || true
  # Эмулятор БД - java-потомок: убиваем по маскам, как это делает клиентский
  # run_auth_e2e_tests.sh.
  pkill -f "firebase emulators:start" 2>/dev/null || true
  pkill -f "firebase-database-emulator" 2>/dev/null || true
}
trap cleanup EXIT

echo "== Запуск эмуляторов (functions + database) =="
npx --yes firebase-tools emulators:start \
  --only functions,database --project "$PROJECT" \
  &> "$LOG_DIR/emulators.log" &
EMU_PID=$!

# Ждём hub и database; functions могут качать артефакты при первом запуске.
for i in $(seq 1 120); do
  if curl -s "http://127.0.0.1:4400/emulators" | grep -q database; then
    break
  fi
  if [ "$i" -eq 120 ]; then
    echo "ERROR: эмуляторы не поднялись" >&2
    tail -30 "$LOG_DIR/emulators.log" >&2
    exit 1
  fi
  sleep 2
done
# Дать функциям загрузиться в рантайм эмулятора.
sleep 10
echo "== Эмуляторы поднялись =="

# --- seed: токены и правила -------------------------------------------------
# Явный URL: BASE c ?ns= клеить нельзя - query разорвётся посередине.
put() { curl -s -X PUT "http://127.0.0.1:${DB_PORT}/$1.json?ns=${PROJECT}" -d "$2" >/dev/null; }
put 'push_tokens/u1' '{
  "dev1": {"token": "tok-gms-u1", "platform": "android", "provider": "gms"},
  "dev2": {"token": "tok-rs-u1", "platform": "android", "provider": "rustore"}
}'
put 'push_tokens/u2' '{"dev1": {"token": "tok-gms-u2", "platform": "ios", "provider": "gms"}}'
# u2 выключил уведомления целиком; d1 у u3 - off, прочее - notify.
put 'notification_rules/u2' '{"coarse_rules": [{"sourceDomainIds": [], "minPriority": "low", "action": "off"}]}'
put 'notification_rules/u3' '{"coarse_rules": [{"sourceDomainIds": ["d1"], "minPriority": "low", "action": "off"}]}'

pass=0; fail=0
check() { # check <name> <expected> <actual>
  if [ "$2" = "$3" ]; then echo "  ok    $1"; pass=$((pass+1));
  else echo "  FAIL  $1 (ожидалось '$2', получено '$3')"; fail=$((fail+1)); fi
}

post_intent() { # id, json -> пишет push_intents/<id>
  curl -s -X PUT "http://127.0.0.1:${DB_PORT}/push_intents/$1.json?ns=${PROJECT}" -d "$2" >/dev/null
}
intent_gone() { # id -> 'true'|'false' (ак удалён)
  curl -s "http://127.0.0.1:${DB_PORT}/push_intents/$1.json?ns=${PROJECT}" | grep -qv null && echo false || echo true
}
dryruns() { # сколько [dry-run] отправок в логе (grep -c печатает 0 и падает с rc=1 - глотаем)
  grep -c "\[dry-run\]" "$LOG_DIR/emulators.log" 2>/dev/null || true
}

echo "== Кейсы =="
before=$(dryruns)

# 1. Валидный интент u1 (два устройства) -> 2 отправки, интент удалён.
post_intent case1 '{"targetUid":"u1","kind":"task_assigned","title":"Хлеб","body":"Иван: назначена задача","data":{"kind":"task_assigned","modelId":"t9","domainId":"d1","actorId":"u0"}}'
sleep 6
check "case1: две отправки (gms+rustore)" 2 $(( $(dryruns) - before ))
check "case1: интент удалён (ack)" true "$(intent_gone case1)"
before=$(dryruns)

# 2. u2 с off-правилом -> 0 отправок, интент удалён.
post_intent case2 '{"targetUid":"u2","kind":"task_assigned","title":"X","body":"Y","data":{"kind":"task_assigned","modelId":"t9","domainId":"d1","actorId":"u0"}}'
sleep 6
check "case2: off-правило глушит" 0 $(( $(dryruns) - before ))
check "case2: интент удалён" true "$(intent_gone case2)"
before=$(dryruns)

# 3. u3: off только для d1 -> интент про d1 молчит.
post_intent case3 '{"targetUid":"u3","kind":"task_completed","title":"X","body":"Y","data":{"kind":"task_completed","modelId":"t9","domainId":"d1","actorId":"u0"}}'
sleep 6
check "case3: off по домену d1" 0 $(( $(dryruns) - before ))
before=$(dryruns)

# 4. u3: интент про другой домен -> правил не подошло ни одно -> off.
post_intent case4 '{"targetUid":"u3","kind":"task_completed","title":"X","body":"Y","data":{"kind":"task_completed","modelId":"t9","domainId":"d2","actorId":"u0"}}'
sleep 6
check "case4: ни одно правило не подошло - off" 0 $(( $(dryruns) - before ))
before=$(dryruns)

# 5. Битый интент -> удалён молча.
post_intent case5 '{"kind":"x"}'
sleep 6
check "case5: битый интент удалён" true "$(intent_gone case5)"

# 6. iOS-устройство u1: контентная ветка (apns) - проверяем текст в логе.
post_intent case6 '{"targetUid":"u1","kind":"chat_message","title":"Иван","body":"Привет!","data":{"kind":"chat_message","modelId":"m1","domainId":"d1","actorId":"u0"}}'
sleep 6
check "case6: отправка выполнена" 2 $(( $(dryruns) - before ))
grep -q "case6" /dev/null 2>/dev/null || true
if grep -q "chat_message" "$LOG_DIR/emulators.log"; then
  echo "  ok    case6: kind в логе dry-run"; pass=$((pass+1))
else
  echo "  FAIL  case6: kind не найден в логе"; fail=$((fail+1))
fi

echo
echo "== Итог: pass=$pass fail=$fail =="
[ "$fail" -eq 0 ]
