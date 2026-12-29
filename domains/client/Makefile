# Makefile для Flutter-приложения "Kinnee (Близкие)" (/workspace/social_mind/domains/client)

# Секреты сборки (KEY=VALUE) — НЕ коммитить, содержимое не показывать
BUILD_ENV_FILE ?= /tmp/pw-secrets/build.env
GOOGLE_SERVICES_SRC ?= /tmp/pw-secrets/google-services.json

# iMac (macOS) для iOS-сборки
IMAC_HOST ?= pwworker@192.168.88.19
IMAC_KEY ?= /tmp/pw-imac-key
IMAC_DIR ?= /Users/pwworker/personal_worker/client

SSH_OPTS := -i $(IMAC_KEY) -o StrictHostKeyChecking=accept-new

# Преобразуем KEY=VALUE из build.env в аргументы --dart-define
DART_DEFINES := $(shell [ -f "$(BUILD_ENV_FILE)" ] && sed -E 's/^([A-Za-z_][A-Za-z0-9_]*)=(.*)$$/--dart-define \1=\2/' $(BUILD_ENV_FILE))

.PHONY:all analyze build-apk build-aab build-ipa patrol-smoke patrol-smoke-debug patrol-visibility test-emulator supabase-migrate build-linux build-web clean deps format help ios ios-build ios-sync release-version rustore-draft secrets setup-host test test-acquaintance-e2e test-auth-e2e test-auth-e2e-android test-auth-e2e-android-debug test-auth-e2e-android-interactive test-auth-e2e-debug test-auth-e2e-interactive test-auth-e2e-ios test-auth-e2e-ios-debug test-auth-e2e-ios-interactive

help: ## Показать список целей
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'

setup-host: ## Установить хостовый тулинг (Flutter, Android SDK, Firebase CLI и т.д.)
ifeq ($(OS),Windows_NT)
	tool/setup_host.bat
else
	tool/setup_host.sh
endif

deps: ## Установить зависимости (flutter pub get)
	flutter pub get

format: ## Форматирование кода
	dart format .

analyze: ## Статический анализ
	flutter analyze

secrets: ## Скопировать google-services.json в android/app/ (если его там нет)
	@if [ ! -f android/app/google-services.json ]; then \
		if [ -f "$(GOOGLE_SERVICES_SRC)" ]; then \
			install -m 600 "$(GOOGLE_SERVICES_SRC)" android/app/google-services.json; \
			echo "google-services.json скопирован"; \
		else \
			echo "WARNING: $(GOOGLE_SERVICES_SRC) не найден"; \
		fi; \
	else \
		echo "android/app/google-services.json уже существует"; \
	fi


test: ## Запустить тесты
	flutter test

test-auth-e2e: ## E2E-тесты авторизации на Firebase-эмуляторе (web, продакшн-правила)
	tool/run_auth_e2e_tests.sh

test-auth-e2e-debug: ## E2E-тесты авторизации в режиме отладки (verbose)
	tool/run_auth_e2e_tests.sh --debug

test-auth-e2e-interactive: ## Интерактивный запуск web-версии против эмулятора (ручное тестирование)
	tool/run_auth_e2e_tests.sh --interactive

test-auth-e2e-ios: ## E2E-тесты авторизации на iOS-симуляторе (macOS; Firebase-эмулятор на той же машине)
	tool/run_auth_e2e_tests.sh --platform ios

test-auth-e2e-ios-debug: ## E2E-тесты авторизации на iOS-симуляторе в режиме отладки (verbose)
	tool/run_auth_e2e_tests.sh --platform ios --debug

test-auth-e2e-ios-interactive: ## Интерактивный запуск iOS-приложения на симуляторе против эмулятора (ручное тестирование)
	tool/run_auth_e2e_tests.sh --platform ios --interactive

test-auth-e2e-android: ## E2E-тесты авторизации на android-эмуляторе (headless)
	tool/run_auth_e2e_tests.sh --platform android

test-auth-e2e-android-debug: ## E2E-тесты на android-эмуляторе в режиме отладки (verbose)
	tool/run_auth_e2e_tests.sh --platform android --debug

test-auth-e2e-android-interactive: ## Интерактивный запуск на android-эмуляторе (ручное тестирование)
	tool/run_auth_e2e_tests.sh --platform android --interactive

patrol-smoke: ## Patrol smoke-сценарий на android-эмуляторе (prod-аккаунты; CLOSERS_* в окружении)
	tool/run_patrol_smoke.sh

patrol-smoke-debug: ## Patrol smoke-сценарий на android-эмуляторе (verbose)
	tool/run_patrol_smoke.sh --debug

patrol-visibility: ## Patrol-сценарии видимости таймлайна #195 (ферма; CLOSERS_* в окружении)
	PATROL_TARGET=patrol_test/visibility_test.dart tool/run_patrol_smoke.sh

rules-compat-check: ## Проверка обратной совместимости Firebase RTDB правил (эмулятор; old = origin/main)
	python3 tool/check_rules_backward_compatibility.py --base origin/main

build-linux: ## Сборка под Linux
	flutter build linux

build-web: ## Сборка web (release) с dart-define из build.env
	flutter build web --release --base-href /social_mind/ $(DART_DEFINES)

build-apk: ## Сборка APK (release, split-per-abi) с dart-define из build.env; версия — tool/release_version.sh
	flutter build apk --release --split-per-abi $$(tool/release_version.sh --flutter) $(DART_DEFINES)

build-aab: ## Сборка AAB (release) для Google Play с dart-define из build.env; версия — tool/release_version.sh
	flutter build appbundle --release $$(tool/release_version.sh --flutter) $(DART_DEFINES)

build-ipa: ## Сборка IPA (release, подпись — Xcode) для ручного TestFlight-выката; версия — tool/release_version.sh --numeric
	flutter build ipa --release --export-options-plist=ios/ExportOptions.plist $$(tool/release_version.sh --flutter --numeric) $(DART_DEFINES)

release-version: ## Показать release-версию HEAD: versionName/versionCode (tool/release_version.sh)
	tool/release_version.sh

rustore-draft: ## Черновик бета-версии в RuStore: make rustore-draft APK=<путь.apk> [WHATS_NEW="..."] (секреты — RUSTORE_* в env)
	python3 tool/rustore_draft_upload.py --apk "$(APK)" $(if $(WHATS_NEW),--whats-new "$(WHATS_NEW)",)

ios-sync: ## Скопировать проект на iMac (без build-артефактов)
	tar -C . --exclude=build --exclude=.dart_tool -cf - . | \
		ssh $(SSH_OPTS) $(IMAC_HOST) 'mkdir -p $(IMAC_DIR) && tar -xf - -C $(IMAC_DIR)'

ios-build: ## iOS-сборка на iMac (без подписи). ВНИМАНИЕ: тесты на iMac не запускать — isar_plus на macOS тестах падает из-за отсутствия нативного символа
	ssh $(SSH_OPTS) $(IMAC_HOST) 'cd $(IMAC_DIR) && flutter build ios --release --no-codesign'

ios: ios-sync ios-build ## iOS: копирование + сборка на iMac

all: deps secrets test build-linux build-web build-apk ios ## Полный цикл проверок и сборок

test-emulator: ## Интеграционные тесты на Firebase-эмуляторах (запускает эмуляторы, если они не запущены)
	@tool/run_emulator_tests.sh

test-acquaintance-e2e: ## E2E знакомства на ДВУХ физ. устройствах (QR камерой + синхронизация домена; Firebase-эмуляторы)
	tool/run_acquaintance_e2e.sh

supabase-migrate: ## Пересоздать локальную базу Supabase (накатить миграции из supabase/migrations)
	(cd supabase && supabase db reset)

clean: ## Очистить артефакты сборки
	flutter clean
