#!/usr/bin/env bash
# Run ALL Firebase emulator integration tests (web platform), including
# the collaboration scenario (test/integration/collaboration_emulator_test.dart)
# and the access rules at SDK level (test/integration/rules_access_emulator_test.dart).
#
# Reuses the setup from run_firebase_emulator_tests.sh: sanitizes the
# production RTDB rules, starts Auth + Database emulators, pushes the rules,
# then runs the integration test directory.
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
# trap реально гасит эмуляторы (раньше `... &` внутри под-оболочки оставлял
# их висеть на портах после прогона).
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
# Второй namespace (карта «домен → хранилище», шаг 11 ред. 2) живёт в ТОЙ ЖЕ
# базе эмулятора: те же правила и чистка, что и для домашнего.
MAP2_NS="$EMULATOR_PROJECT-map2"
for ns in "$EMULATOR_PROJECT" "$MAP2_NS"; do
  for i in $(seq 1 10); do
    if curl -s -X PUT -H "Authorization: Bearer owner" \
      "http://$EMULATOR_REST_HOST:$EMULATOR_DB_PORT/.settings/rules.json?ns=$ns" \
      -d @"$EMULATOR_DIR/rules.json"; then
      echo
      break
    fi
    sleep 2
  done
done

# Доступ по путям (корневые .read/.write закрыты): клиентские тесты не могут
# чистить базу записью в корень - между сьютами её чистит харнесс через REST
# эмулятора с токеном владельца. Каждый файл гоняется отдельно.
clean_database() {
  for ns in "$EMULATOR_PROJECT" "$MAP2_NS"; do
    curl -s -o /dev/null -X DELETE -H "Authorization: Bearer owner" \
      "http://$EMULATOR_REST_HOST:$EMULATOR_DB_PORT/.json?ns=$ns"
  done
}

rc=0
# Порядок файлов - прежний (firebase, collaboration, rules_access), новый
# сьют карты - последним: на CI «проглот сьюта молча» (rc=0 без маркера,
# native_assets) дважды попал в новую ТРЕТЬЮ позицию цикла; на прежних
# позициях существующих файлов гонка не воспроизводилась. Замок схемы -
# последним (полный цикл с own-маркером: ставит и сбрасывает schema сам).
for test_file in \
  test/integration/firebase_emulator_test.dart \
  test/integration/collaboration_emulator_test.dart \
  test/integration/rules_access_emulator_test.dart \
  test/integration/domain_storage_map_emulator_test.dart \
  test/integration/schema_lock_emulator_test.dart \
  test/integration/capture_emulator_test.dart; do
  clean_database
  log="$EMULATOR_DIR/$(basename "$test_file").log"
  # ОДИН НАБОР defines для всех файлов: второй namespace карты «домен →
  # хранилище» (шаг 11 ред. 2) - суффикс домашнего; остальные сьюты define
  # не читают. Смена набора defines между файлами заставляет flutter
  # перестраивать web-сборку в середине последовательности - известная
  # гонка «сьют проглочен молча» на CI (rc=0 без маркера, native_assets).
  if flutter test --platform chrome "$test_file" \
    --dart-define=RUN_EMULATOR_TESTS=true \
    --dart-define=EMULATOR_PROJECT2="$MAP2_NS" \
    $(emulator_dart_defines) --timeout 120s 2>&1 | tee "$log"; then
    # rc=0 бывает и у НЕ прогнавшегося сьюта: параллельный flutter test в том
    # же чекауте гонится за общей build/native_assets и молча «глотает» сьют.
    # Успех = маркер «…tests passed» в выводе (на VM это «All tests passed!»,
    # на chrome — «🎉 N tests passed.»; для сьюта из ОДНОГО теста flutter
    # печатает «1 test passed» - единственное число, см. карту шага 11).
    # Нет маркера — сьют не прогнался, падаем, иначе параллельный сеанс
    # «зелёный» при фактическом пропуске. Один ретрай: гонка однократная
    # (CI, load-зависимая), второй прогон того же файла запускает сьют
    # по-честному.
    if ! grep -qE "tests? passed" "$log"; then
      echo "WARN: rc=0 без 'tests passed' — сьют не прогнался, ретрай файла" >&2
      sleep 5
      if flutter test --platform chrome "$test_file" \
        --dart-define=RUN_EMULATOR_TESTS=true \
        --dart-define=EMULATOR_PROJECT2="$MAP2_NS" \
        $(emulator_dart_defines) --timeout 120s 2>&1 | tee "$log"; then
        grep -qE "tests? passed" "$log" || {
          echo "ERROR: ретрай отдал rc=0 без маркера 'test(s) passed' — сьют не прогнался (лог: $log)" >&2
          rc=1
        }
      else
        rc=1
      fi
    fi
  else
    rc=1
  fi
done
exit "$rc"
