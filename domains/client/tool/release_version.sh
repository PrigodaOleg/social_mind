#!/usr/bin/env bash
# Единый источник release-версии Kinnee для трёх витрин (TestFlight, RuStore,
# Google Play) — шаг 50. Один скрипт вычисляет versionName и versionCode,
# сборки (CI и локальные) передают их во flutter build флагами
# --build-name/--build-number, чтобы витрины не разъехались.
#
# versionName:
#   HEAD на тэге vX.Y.Z -> X.Y.Z            (тэг = точка выката, docs/ai/05-build.md)
#   иначе               -> <база из pubspec>-dev.<короткий sha>  (текущая база: 1.0.0)
#   Флаг --numeric: только цифры и точки (требование App Store Connect к
#   CFBundleShortVersionString) — dev-вариант даёт голую базу без суффикса.
#
# versionCode — монотонный, одинаковый на всех витринах:
#   floor(unix-эпоха / 60) — минуты эпохи. ~30 млн на 12.2026, растёт на 1440
#   в сутки; потолок Google Play 2 100 000 000 достигается через ~3900 лет.
#   Строгая монотонность выполняется всегда (без счётчиков и состояния),
#   коллизия возможна только у двух сборок в одну и ту же минуту — повторить
#   сборку через минуту. Переопределение для воспроизводимой сборки:
#   RELEASE_BUILD_CODE=N.
#
# Использование (из domains/client или корня):
#   tool/release_version.sh                  # строки NAME=... и CODE=...
#   tool/release_version.sh --flutter        # "--build-name=X --build-number=Y"
#   tool/release_version.sh --flutter --numeric   # то же, versionName без суффикса
#   tool/release_version.sh --json           # {"name":"...","code":...}
set -euo pipefail

dir="$(cd "$(dirname "$0")/.." && pwd)" # domains/client

sha="$(git -C "$dir" rev-parse --short HEAD 2>/dev/null || echo unknown)"

name=""
if tag="$(git -C "$dir" describe --tags --exact-match HEAD 2>/dev/null)"; then
    name="${tag#v}"
    case "$name" in *[!0-9.]*) echo "release_version.sh: тэг '$tag' не вида v1.2.3" >&2; exit 1 ;; esac
else
    base="$(sed -n 's/^version:[[:space:]]*\([0-9][0-9.]*\).*/\1/p' "$dir/pubspec.yaml" | head -n 1)"
    [ -n "$base" ] || base="0.0.0"
    if [ "${2:-}" = "--numeric" ] || [ "${1:-}" = "--numeric" ]; then
        name="$base"
    else
        name="${base}-dev.${sha}"
    fi
fi

code="${RELEASE_BUILD_CODE:-$(( $(date +%s) / 60 ))}"

if [ "$code" -lt 1 ] || [ "$code" -ge 2100000000 ]; then
    echo "release_version.sh: versionCode вне диапазона [1; 2100000000): $code" >&2
    exit 1
fi

case "${1:-}" in
    --flutter)
        printf -- '--build-name=%s --build-number=%s\n' "$name" "$code"
        ;;
    --json)
        printf '{"name":"%s","code":%s}\n' "$name" "$code"
        ;;
    ""|--numeric)
        printf 'NAME=%s\nCODE=%s\n' "$name" "$code"
        ;;
    *)
        echo "usage: release_version.sh [--flutter [--numeric] | --json]" >&2
        exit 2
        ;;
esac
