

#!/usr/bin/env bash
# Run the Firebase emulator integration tests (web platform).
#
# 1. Sanitizes the production RTDB rules (see prepare_firebase_rules.py).
# 2. Starts the Auth + Database emulators with the sanitized rules.
# 3. Pushes the rules to the running Database emulator (the CLI cannot parse
#    the original rules file, so the rules are applied via the emulator's
#    settings REST endpoint).
# 4. Runs flutter test on chrome with RUN_EMULATOR_TESTS=true.
set -euo pipefail
cd "$(dirname "$0")/.."

RULES_SRC=database/database.rules.json
EMULATOR_DIR=.dart_tool/firebase_emulator
PROJECT=closers-test

mkdir -p "$EMULATOR_DIR"
python3 tool/prepare_firebase_rules.py "$RULES_SRC" "$EMULATOR_DIR/rules.json"

cat > "$EMULATOR_DIR/firebase.json" <<EOF
{
  "database": {
    "rules": "rules.json"
  },
  "emulators": {
    "auth": { "port": 9099 },
    "database": { "port": 9000 },
    "hub": { "port": 4400 },
    "ui": { "enabled": false }
  }
}
EOF

# exec: под-оболочка превращается в процесс firebase - его PID известен, и
# trap реально гасит эмуляторы после прогона.
(cd "$EMULATOR_DIR" && exec firebase emulators:start --only auth,database --project "$PROJECT" &> firebase.log) &
EMULATOR_PID=$!
# Только свой эмулятор (PID): pkill по строке запуска убивал бы эмуляторы
# других сеансов на этой машине.
trap 'kill "$EMULATOR_PID" 2>/dev/null || true' EXIT

# Wait for the emulator hub and the database emulator (.info/* недоступен по
# REST эмулятора - ждём ответа самой базы).
for i in $(seq 1 90); do
  if curl -s -o /dev/null "http://127.0.0.1:4400/emulators" 2>/dev/null &&
     curl -s -o /dev/null "http://127.0.0.1:9000/.json?ns=$PROJECT" 2>/dev/null; then
    break
  fi
  sleep 1
done

# Push the production (sanitized) rules into the running emulator.
for i in $(seq 1 10); do
  if curl -s -X PUT -H "Authorization: Bearer owner" \
    "http://127.0.0.1:9000/.settings/rules.json?ns=$PROJECT" \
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
    "http://127.0.0.1:9000/.json?ns=$PROJECT"
}

rc=0
for test_file in \
  test/integration/firebase_emulator_test.dart \
  test/integration/rules_access_emulator_test.dart; do
  clean_database
  flutter test --platform chrome "$test_file" \
    --dart-define=RUN_EMULATOR_TESTS=true --timeout 120s || rc=1
done
exit "$rc"
