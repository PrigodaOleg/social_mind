
#!/usr/bin/env bash
# Run the Firebase emulator integration tests (web platform).
#
# 1. Sanitizes the production RTDB rules (see prepare_firebase_rules.py).
# 2. Starts the Auth + Database emulators with the sanitized rules.
# 3. Pushes the rules to the running Database emulator (the CLI cannot parse
#    the original rules file, so the rules are applied via the emulator's
#    settings REST endpoint).
# 4. Runs flutter test on chrome with RUN_EMULATOR_TESTS=true.
#
# Порты и проект эмуляторов настраиваются окружением — tool/emulator_env.sh
# (EMULATOR_*, EMULATOR_PORT_OFFSET сдвигает все порты для параллельных сеансов).
set -euo pipefail
cd "$(dirname "$0")/.."

source "$(dirname "$0")/emulator_env.sh"

RULES_SRC=database/database.rules.json

mkdir -p "$EMULATOR_DIR"
python3 tool/prepare_firebase_rules.py "$RULES_SRC" "$EMULATOR_DIR/rules.json"

emulator_firebase_json > "$EMULATOR_DIR/firebase.json"

# Занятые порты = чужой эмулятор: падаем сразу, не подхватываем (см. функцию).
assert_emulator_ports_free || exit 1

# exec: под-оболочка превращается в процесс firebase - его PID известен, и
# trap реально гасит эмуляторы после прогона.
(cd "$EMULATOR_DIR" && exec firebase emulators:start --only auth,database --project "$EMULATOR_PROJECT" &> firebase.log) &
FIREBASE_PID=$!
# Только свой эмулятор (PID) и его дети: pkill по строке запуска убивал бы
# эмуляторы других сеансов на этой машине.
trap 'stop_own_emulator' EXIT

# Ждём СВОЙ эмулятор: процесс умер или не ответил за таймаут - выход без
# правил, чистки базы и тестов (иначе «успешно» подхватился бы чужой
# эмулятор на этих портах: правила уехали бы в него, его база стёрлась).
# .info/* недоступен по REST эмулятора - ждём ответа самой базы.
wait_for_own_emulator "$FIREBASE_PID" 90 auth || exit 1

# Push the production (sanitized) rules into the running emulator.
for i in $(seq 1 10); do
  if curl -s -X PUT -H "Authorization: Bearer owner" \
    "http://$EMULATOR_REST_HOST:$EMULATOR_DB_PORT/.settings/rules.json?ns=$EMULATOR_PROJECT" \
    -d @"$EMULATOR_DIR/rules.json"; then
    echo
    break
  fi
  sleep 2
done

# Доступ по путям: клиентские тесты не могут чистить базу записью в корень
# (правила её закрывают) - базу чистит харнесс через REST эмулятора с токеном
# владельца, каждый файл гоняется отдельно.
clean_database() {
  curl -s -o /dev/null -X DELETE -H "Authorization: Bearer owner" \
    "http://$EMULATOR_REST_HOST:$EMULATOR_DB_PORT/.json?ns=$EMULATOR_PROJECT"
}

rc=0
for test_file in \
  test/integration/firebase_emulator_test.dart \
  test/integration/rules_access_emulator_test.dart; do
  clean_database
  log="$EMULATOR_DIR/$(basename "$test_file").log"
  if flutter test --platform chrome "$test_file" \
    --dart-define=RUN_EMULATOR_TESTS=true $(emulator_dart_defines) --timeout 120s 2>&1 | tee "$log"; then
    # rc=0 бывает и у НЕ прогнавшегося сьюта (гонка общей build/native_assets
    # с параллельным flutter test «глотает» сьют молча). Успех = маркер
    # «…tests passed» («All tests passed!» на VM, «🎉 N tests passed.» на
    # chrome); нет маркера — сьют не прогнался, падаем.
    if ! grep -q "tests passed" "$log"; then
      echo "ERROR: flutter test отдал rc=0, но 'tests passed' в выводе нет — сьют не прогнался (лог: $log)" >&2
      rc=1
    fi
  else
    rc=1
  fi
done
exit "$rc"
