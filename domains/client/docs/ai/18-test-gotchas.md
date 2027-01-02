# 18. Грабли тестов: моки, Isar, widget-тесты, e2e

Переехало дословно из AGENTS.md §3 «Тесты» (ужатие 02.01.2027, карта переезда — `reports/agents-compression-map.md`).
Команды, Patrol, эмуляторы, харнесс e2e и CI — `docs/ai/05-build.md` («Тесты», «Patrol-тесты»,
«Эмуляторы», «CI/мерж и пуш-инфраструктура: детали»); стабы синка (очередь истории,
`getRegistry(parentId:)`, слепой каст `getItems<T>`) — `docs/ai/15-sync-gotchas.md`, «Стабы тестов
обязаны зеркалить Isar».

## Устройство тестов

- Логику с зависимостями (`Repository`) тестировать через моки: `class MockX extends LocalStorage`
  / `extends RemoteStorage` с `@override` нужных методов — `test/repository_test.dart:6-60`.
- Чистые функции (например `JsonHelper` в `models.dart`) — простые `test()` без моков,
  см. `test/models_test.dart`.
- Тесты истории очереди (`Check history of ...` в `local_database_test.dart`) сбрасывают
  хранилище целиком (`resetStorage`) — `clearHistoryQueueHead` чистит только head-пакет,
  строки прошлых тестов на других индексах искажают семантику очереди. Два пути
  закрытия окна (шаг 57): полный `clearHistoryQueueHead()` (все модели, H += 1) и
  по-модельный `confirmHistoryQueueHead(ids)` (частичная отправка) — семантика очереди
  обязана зеркалиться в `test/testing/memory_local_storage.dart` и `MergeLocalStorage`;
  тесты дублируются на реальном Isar (группа «partial window», A1–A7) и на стабе
  (`test/memory_local_storage_test.dart`, B).
- Device-e2e знакомства (`tool/run_acquaintance_e2e.sh` → `integration_test/acquaintance_e2e_body.dart`)
  работает НЕ на IsarStorage, а на in-memory заглушке `MemoryLocalStorage` из
  `acquaintance_e2e_body.dart`. Фиксы семантики очереди истории (база для 3-way ребейза:
  снимок состояния ДО изменения, неразрушающее чтение до `clearHistoryQueueHead`)
  нужно зеркалить и туда, и в `isar_storage.dart` — рассинхрон маскирует баги
  (rename домена не доезжал до второй стороны, хотя Isar-версия уже была исправлена).
- Стиль: `flutter_test`, `group('...', () { test('...', () async {...}); });`.
- Новый тест — файл `test/<name>_test.dart`, импорт кода через `package:kinnee/...`.
## Widget-тесты

- Widget-тесты с кириллическими подписями: в `flutter test` текст набран квадратным тестовым шрифтом (глиф = 1em), поэтому на ширине телефона подписи переполняют `Row`/`DropdownButton` (`RenderFlex overflowed` — тест падает ещё до expect-ов), хотя на устройстве помещаются. Рабочая пара: ширина экрана 800 + `tester.platformDispatcher.textScaleFactorTestValue = 0.75` (пример — `test/login_sheet_keyboard_test.dart`).
- Widget-тесты, тап по подписи из ARB: локаль раннера по умолчанию en-US — без
  `tester.platformDispatcher.localesTestValue = const [Locale('ru')]` страница
  рендерится с английскими подписями и `find.text('Тёмная')` не находится.
- Widget-тесты и fake-таймеры ДО первого pump: `await` на `Future.delayed(Duration.zero)`
  (любая ветка `FakeLocalStorage.setOperational/setUserSettings` — там `await Future.delayed(Duration.zero)`)
  до первого `tester.pump*` висит вечно до 10-минутного `TimeoutException` биндинга:
  fake_async прокручивает таймеры только в `elapse()` из `binding.pump`, `FakeAsync.run` сам их не
  стреляет (диагностика 25.12.2026, `test/settings_page_test.dart`). Укладку теста делать синхронной
  записью в поле фейка (`storage.operational[key] = ...`, `storage.storedModels[id] = ...`);
  `await` тех же методов ПОСЛЕ первого pump безопасен. Незавершённые файр-энд-форжет записи
  (`repo.myId = ...` внутри — setUserId) — не awaited и не мешают: стрельнут на первом pump.
- Widget-тесты навигации (`AppRouterDelegate` + `MaterialApp.router`, пример — `test/notification_tap_test.dart`): после `setNewRoutePath`/`replaceNavigationStack`/`pushNamed` нужен `tester.pumpAndSettle()` — один `pump()` дерево Navigator'а не обновляет (страничные переходы в нескольких кадрах). Делегат хранит в `navStack` КОРНЕВОЙ маршрут (`'/tasklist'`), а id из вложенного пути (`'/tasklist/<id>'`) живёт в `args['id']` — assert'ы по `navStack.last.path` писать на корень. Синтетические страницы — лямбды-конструкторы вида `(Repository r, {String? id}) => Text('page:$id')`, репозиторий — на стабе `LocalStorage` (в интерфейсе без дефолта только `getImage` — его перекрыть).
- Widget-тесты реальной страницы с живым `Repository`: тёплый тап/навигация требует `late == false`, но руками без таймера синка нельзя — `getModel` всегда зовёт `postponeSync` и роняет тест `LateInitializationError` (`_sync`). Делать полный `await repo.init()` (с `MemoryLocalStorage` и пустыми remote безопасно; `myId` null — remote-ветка пропускается) и завершать тест прогоном ≥5 с фейкового времени: FakeAsync invariant требует истечения ВСЕХ таймеров (отсчёт синка 5 тиков; `_delayedSync` сам себя не перезапускает, отсчёт завершается сам). Повторяющийся `AnimationController` (пульс подсветки) не переживает `pumpAndSettle` — кадры ждать явными `pump()`; окно пульса (`TaskListView._onHighlightTick`) идёт кадрами тикера только на переднем плане и после дотяжки тайла — в тестах состояния жизненного цикла выставляются через `tester.binding.handleAppLifecycleStateChanged` (`inactive` = iOS во время перехода на передний план, кадры идут; `paused` — кадров нет, `pump()` без запланированного кадра дерево не перестраивает; переходы задавать допустимой цепочкой `hidden → inactive → resumed` / `inactive → hidden → paused` — `AppLifecycleListener` в дереве проверяет). `autofocus` у тайлов задач — только новой безымянной задаче (`TaskListTile`): autofocus у каждого тайла давал фокус первой задаче при открытии списка, и `EditableText` прокручивал список к ней (анимация 100 мс), отменяя прыжок к подсвеченной задаче ниже первого экрана.
- `Repository.myId` при ЧТЕНИИ падает в персистентный `getUserId()` локального хранилища (локал-фёрст: выход не стирает локальные данные — комментарий у `_resetRemoteSessions`): в widget-тесте `expect(repo.myId, isNull)` после логаута неверен — async-запись `setUserId` успевает выполниться под `pumpAndSettle`, и геттер возвращает прежнего пользователя. Корректен только в plain `test()` без pump (там нулевой таймер записи не срабатывает — так зелёный nav_shell-тест выхода) или на стабе без записи. Контракт выхода проверять по стеку делегата: `[login]`, `canGoBack/canGoForward` false, страница логина.

## Сиды и фикстуры

- Тестовый сид (`test/testing/demo_graph.dart`) строит граф теми же копиями
  (`shareState`, `busyCopy`, `exposeProfiles`); чужие `User`-модели и нерасшарённые
  статусы в `Domain.children` не класть.
