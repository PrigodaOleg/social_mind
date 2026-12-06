# AGENTS.md

## 1. Проект

Клиентское Flutter-приложение "Closers" (пакет `closers`) — таск-менеджер с доменами,
пользователями и задачами. Хранит данные локально (Isar) и синхронизирует их с удалённым
хранилищем (Firebase Realtime Database) через собственный слой `Repository`.

## 2. Команды

- Установка зависимостей: `flutter pub get` — `.github/workflows/dart.yml:40`
- Тесты: `flutter test` — `.github/workflows/dart.yml:56`
- Сборка APK: `flutter build apk --split-per-abi --dart-define ...` — `.github/workflows/dart.yml:66-72`
- Сборка web: `flutter build web --release --base-href /social_mind/ --dart-define ...` — `.github/workflows/dart.yml:77-82`
- Настройка Firebase/FlutterFire (разово, локально): `firebase_setup.ps1`

Кодогенерация: команда запуска `build_runner` в репозитории не найдена (пакет есть в
`pubspec.yaml:89`, но скрипта вызова нет). Существующий `lib/local_storage/isar/isar_storage.g.dart`
сгенерирован ранее, `build.yaml` отсутствует.

## 3. Тесты

- Расположение: `test/` — `repository_test.dart`, `models_test.dart`, `local_database_test.dart`.
- Логику с зависимостями (`Repository`) тестировать через моки: `class MockX extends LocalStorage`
  / `extends RemoteStorage` с `@override` нужных методов — `test/repository_test.dart:6-60`.
- Чистые функции (например `JsonHelper` в `models.dart`) — простые `test()` без моков,
  см. `test/models_test.dart`.
- Тесты, требующие реальную Isar-БД, инициализируют нативный бинарник в `setUpAll`
  (`test/isar_windows_x64.dll` / `test/libisar_linux_x64.so`) и закрывают БД в `tearDownAll` —
  `test/local_database_test.dart:16-38`.
- Тесты истории очереди (`Check history of ...` в `local_database_test.dart`) сбрасывают
  хранилище целиком (`resetStorage`) — `clearHistoryQueueHead` чистит только head-пакет,
  строки прошлых тестов на других индексах искажают семантику очереди.
- Device-e2e знакомства (`tool/run_acquaintance_e2e.sh` → `integration_test/acquaintance_e2e_body.dart`)
  работает НЕ на IsarStorage, а на in-memory заглушке `MemoryLocalStorage` из
  `acquaintance_e2e_body.dart`. Фиксы семантики очереди истории (база для 3-way ребейза:
  снимок состояния ДО изменения, неразрушающее чтение до `clearHistoryQueueHead`)
  нужно зеркалить и туда, и в `isar_storage.dart` — рассинхрон маскирует баги
  (rename домена не доезжал до второй стороны, хотя Isar-версия уже была исправлена).
- Стиль: `flutter_test`, `group('...', () { test('...', () async {...}); });`.
- Новый тест — файл `test/<name>_test.dart`, импорт кода через `package:closers/...`.

## 4. Правила правки кода

- Модели данных → `lib/repository/models/` (новый файл — `part of 'models.dart'`, см. `user.dart`, `task.dart`).
- Работа с хранилищами/синхронизация → `lib/repository/repository/repository.dart`.
- Локальное хранилище → `lib/local_storage/` (интерфейс `local_storage.dart`, реализация `isar/`).
- Удалённое хранилище → `lib/remote_storage/` (интерфейс `remote_storage.dart`, реализация `firebase_realtime_database.dart`).
- Бизнес-логика (BLoC) → `lib/state/<feature>/<feature>.dart`, регистрируется в `lib/state/state.dart`.
- Экраны → `lib/ui/pages/`, общие виджеты → `lib/ui/widgets/`, экспорт — в `lib/ui/ui.dart`.
- Роутинг/маршруты → добавлять страницу в таблицу `routes` в `lib/app.dart`.
- Локализация → строки в `lib/ui/l10n/app_en.arb` и `app_ru.arb`.
- В проекте применяется принцип local-first: локальное хранилище — источник истины, все записи моделей сначала локально, обмен с удалёнными хранилищами — только в фоне (таймер + подписки на реестры); UI и bloc'и не должны ожидать сетевых операций. Подробно — `docs/ai/01-architecture.md` (раздел «Принцип local-first»).

## 5. Запреты (не редактировать)

- `lib/**/*.g.dart` (генерируется, напр. `isar_storage.g.dart`)
- `lib/ui/l10n/app_localizations*.dart` (генерируются из `.arb`)
- `lib/firebase_options.dart` (генерируется FlutterFire CLI)
- `pubspec.lock`, `.dart_tool/`, `build/`
- `android/`, `ios/`, `macos/`, `windows/`, `linux/`, `web/` (нативные проекты Flutter)
- `.env`, `android/app/google-services.json` (секреты/креды)

## 6. docs/ai/

- `docs/ai/00-overview.md` — факты о структуре, слоях, роутинге, зависимостях, тестах и CI проекта.
- `docs/ai/01-architecture.md` — слои, зависимости между ними, границы ответственности, поток данных от UI до хранения.
- `docs/ai/02-conventions.md` — соглашения Dart/Flutter в проекте: именование файлов и классов, структура виджетов, обработка ошибок, логирование, работа с асинхронностью.
- `docs/ai/03-state.md` — выбранный подход к состоянию, где живёт бизнес-логика, как состояние передаётся между экранами, как тестируется.
- `docs/ai/04-navigation.md` — роутинг, список экранов, вложенность, передача параметров, deeplinks, созранение истории навигации между запусками.
- `docs/ai/05-build.md` — сборка, flavors, переменные окружения, кодогенерация, тесты, CI — с точными командами.
- `docs/ai/07-glossary.md` — доменные термины проекта и их соответствие классам в коде.
- `docs/ai/08-supabase-setup.md` — настройка облачного проекта Supabase: создание проекта, миграции, ключи, realtime, RLS и стоимость.
- `docs/ai/09-fcm-setup.md` — настройка Firebase Cloud Messaging: кабинеты Firebase/Apple, APNs, платформенная поддержка, отправка и тест пушей.

## 7. Доменные термины

- `Model` — базовый класс всех сущностей (`id`, `children`/`parents`-связи, `sync`).
- `Domain`, `User`, `Task` — конкретные модели, наследники `Model`.
- `Registry`/`Transaction` — журнал изменений модели для разрешения конфликтов синхронизации.
- `Repository` — фасад, объединяющий локальное и удалённое хранилище, точка входа для UI/BLoC.
- `LocalStorage`/`RemoteStorage` — абстракции хранения (Isar / Firebase Realtime Database).
- `SyncStatus` — состояние синхронизации модели (`synced`/`syncing`/`no`).
- `NavStackEntry` — элемент сохранённого стека навигации (декларативный роутер).
- rebase/merge conflict — процедура слияния локальных и удалённых изменений модели.

## 8. Гочхи Flutter UI (таймлайн)

- `Positioned` обязан оборачивать `GestureDetector`, а не наоборот: ParentData из Stack
  проходит только через компонентные виджеты; вложенный в GestureDetector `Positioned`
  падает при монтировании (`ParentData is not a subtype of StackParentData`). В widget-тестах и
  голден-тестах это выглядит как «не спозиционировано», а в release ломает весь слой
  канвы (серый оверлей) — золотые тесты чистые, release сломан. Доверять release+logcat,
  а не голденам.
- Фоновым `Positioned.fill` + `CustomPaint` на Stack, поверх которого лежат тапабельные
  блоки, нужен `IgnorePointer`: default `CustomPainter.hitTest` возвращает true и слой
  глотает тапы у блоков под собой (симптом: тап по блоку «не работает» без исключений).
- Ветвление виджета, лежащего прямым ребёнком канвы Stack'а, НЕ должно возвращать
  bare `SizedBox.shrink()`/`Container()` — только `Positioned` (можно нулевой размер).
  Non-positioned ребёнок переключает RenderStack с `constraints.biggest` на
  «max ширины non-positioned детей» → канва схлопывается в нулевую ширину, Column
  (crossAxisAlignment center) центрирует её, и весь контент (Positioned, Clip.none)
  рисуется от центра вправо на пол-экрана. Воспроизводилось и тапом по дню ≠ сегодня
  (`_NowLine`), и сменой режима пинчем/упором (`_SmartGapBlock` при высоте окна < 40 px),
  а widget-тесты чистой цепочки Column→Expanded→SV это не ловят (там Tight-ширина).
  Страховка: `SizedBox(width: double.infinity)` вокруг канвы Stack'а — тугая ширина
  делает Stack иммунным к non-positioned детям.
- Release-дебаг на устройстве: фреймворк-исключения видны только в
  `adb logcat -d | grep flutter`; debugPrint работает и в release. Бисект слоёв канвы —
  временно отключать слои Stack по одному и смотреть скриншот+logcat.
  Диагностика раскладки в release: лог `RenderBox.localToGlobal` + размеры цепочки
  предков (`box.parent` до 10-20 уровней) в postFrameCallback — tree-shaken `toString`
  у Offset/Size в AOT печатает «Instance of ...», форматировать dx/dy вручную.
- Упор-жесты (overscroll pull) на канве таймлайна, три корня мёртвой логики:
  (1) при `BouncingScrollPhysics` во время драга `OverscrollNotification` НЕ приходит —
  позиция свободно выходит за границу, упор виден только как `ScrollUpdateNotification`
  с `pixels` вне диапазона; (2) короткий контент (min == max, день не вмещает скролла)
  с чистым Bouncing отказываюсь от ЛЮБОГО драга (`shouldAcceptUserOffset == false`) —
  ни скролла, ни нотификаций; нужен `AlwaysScrollableScrollPhysics(parent: Bouncing)`;
  (3) `scrollDelta` за границей фрикционно демпфируется до ~0.5 px на событие —
  копить порог из него нельзя, брать сырую дельту пальца `dragDetails.delta.dy`
  (+ мёртвая зона 1 px против под-пиксельного шума, иначе смена направления
  обнуляет накопление). Обновления БЕЗ `dragDetails` (откат пружины, баллистика
  после отпускания) упором не считаются — обратный ход пружины успевал переключать
  режим/день обратно. Образец: `_handleDayPull` в `life_timeline_screen.dart`.
- Инверсия упора (семантика календаря, ФИНАЛЬНАЯ): `dayDelta = -sign` в
  `_processPullDelta` — упор ВВЕРХ (палец вверх у нижней границы) = СЛЕДУЮЩИЙ
  день, упор ВНИЗ = ПРЕДЫДУЩИЙ. Режим не менялся: вниз → «Сжатый», вверх →
  «Шкала». История: семантика менялась несколько раз (вниз=следующий →
  вверх=следующий); если у пользователя «неправильное направление» — это
  финальная семантика, менять только по явной просьбе.
- Слайд дня: смена дня по упору/тапу скраббера — плавный слайд 350ms
  easeOutCubic (`_startDaySlide`/`_endDaySlide`/обёртка AnimatedBuilder в
  `_buildTimeline`, pageKey 'personal'). Уходящий день строится ОТДЕЛЬНОЙ
  канвой через `_dayBuildOverride` в `_dayStart` + `_resolve()` под ним
  (pageKey 'slide-out', свой контроллер, смещение восстанавливается
  Transform.translate — initialScrollOffset за границами чужой раскладки
  даёт assert). Направление слайда = направлению жеста: упор ВВЕРХ — текущий
  день уезжает ВВЕРХ, следующий въезжает СНИЗУ; тап по дню правее текущего
  в скраббере — слайд «вверх», левее — «вниз», по текущему — ничего.
  `debugSetViewedDay` — мгновенно, БЕЗ анимации (тестовый вход); во время
  слайда `_handleDayPull` отдыхает (return false). Слайд «съедает» ЖИВОЙ
  драг: смена дня перестраивает канву, старый скроллбл уходит из дерева,
  драг умирает вместе с ним — режим по упору в том же жесте недостижим,
  только отдельной тягой. Тесты «живой драг за границу» и «откат пружины»
  построены на этом: 1-й жест — смена дня (режим остаётся «Сжатым»),
  режим — 2-й жест/тестовый ввод; на краях недели (Пн/Вс, смена дня
  невозможна) живой драг доживает до порога режима — тест «откат пружины»
  ставится на воскресенье.
- Бесшовный лист (итерация 4, item 7): живой драг за границу дня — соседняя
  канва строится лениво (`_buildNeighborTimeline`, pageKey 'slide-out',
  `_dayBuildOverride`) и ставится ОВЕРЛЕЕМ — Positioned-ребёнком В КОНЕ
  канвас-Stack (Stack с Clip.none; добавление в конец сохраняет элементы
  существующих детей → живой драг не умирает; SizedBox(height: canvasHeight)
  обязателен — канва это Column с Expanded, unbounded height = краш).
  Движение обеих канв за пальцем — НАТИВНОЕ (Bouncing rubber-band), ручной
  трассировки нет: `_dayDragOffset` — накопитель порога из сырых дельт
  пальца, НЕ геометрия. Прежняя схема «ClipRect-обёртка вокруг timeline +
  анимация offset» ПРОВАЛЬНА: обёртка пересоздаёт элемент
  SingleChildScrollView посреди драга (reparent) → позиция умирает → день
  не коммитится, тесты виснут. Коммит — только на отпускании
  (`_settleDayDrag`): за порогом 60px — `_switchDayTo` (существующий слайд
  350ms, `_viewedDay` коммитится им же), ниже — сброс, откат делает родная
  пружина; день НЕ коммитится посреди живого драга. Widget-тесты живого
  драга: ScrollEnd после `gesture.up()` в fake_async НЕ приходит (баллистика
  без velocity-трекинга не стартует) — отпускание в тестах = `debugPullEnd()`
  (тот же `_settleDayDrag`, что ScrollEnd-ветка); `_viewedDay` коммитится
  нормализованной полуночью — raw `DateTime.now()` в тесте нормализовать.
- Коллизии карточек/пилюль таймлайна: карточки НИКОГДА не наезжают, пилюли при
  коллизиях пересекаются, общая область — контрастный цвет (инверт среднего
  оттенка пары, `collisionZoneColor`), граница соседних карточек = ЦЕНТР
  пересечения их пилюль, иконка пилюли не попадает в зону (спускается ниже,
  clamp к низу капсулы). «Шкала»: движок `lib/timeline/collision_layout.dart`
  (resolveScaledCollisions) режет карточки, пилюли остаются время-истинными,
  prep-карточка — полноправный кусок в цепочке (prepHeight = cardTop − prepTop,
  НЕ bottom − prepTop — этот bug давал prep-карточку высотой в полдня).
  «Сжатый»: упаковщик `_packPersonalBlocks` растягивает пилюли смежных
  коллайдеров навстречу друг другу (pillTop/pillBottom в override, зона = 12px
  вокруг середины зазора), карточки пакованы последовательно. Движок чистый
  (без Flutter-виджетов) — юнит-тесты `test/timeline/collision_layout_test.dart`;
  пейнтер рисует зоны и опускает иконки (LifeAxisPainter.collisionZones).
  Free-карточки в «Шкале» (итерация 4, item 5): строятся ПОСЛЕ движка и
  клампятся к фактическим границам его карточек; верх rect события в UI —
  prep-зона (`prepTop ?? cardTop`), растянутая min-height карточка коллайдера
  заезжает в соседний free-слот; событие, НАЧИНАЮЩЕЕСЯ внутри free-интервала
  (занятость шире timeRange), режет его bottom до `prepTop`/`cardTop` события;
  слот мельче minCardHeight после резки не рисуется. Fallback «рисовать от
  naturalTop без клампа» запрещён — это и есть наезд.
- Дедупликация меток времени (колонка x 0..52): раскладка —
  `pillLabelLayout` в collision_layout.dart (видимость + `dy`-сдвиг +
  `suppressedAxis`); экран считает её в `_buildPersonalCanvas` ДО пейнтеров
  и раздаёт: LifeAxisPainter.timeLabels (готовые метки с dy),
  HoursPainter.hideHourLabelsAt (линия часа остаётся, метка — нет),
  boundary-метки фильтруются по индексам suppressedAxis. Совпадение текста
  (час+минута) → подавление осевой; разные тексты в пороге 12px → сдвиг
  (кандидаты = ось ± labelHeight), нет свободного Y → метка пилюли скрыта,
  скрытая/сдвинутая метка НЕ подавляет осевую. Геометрия пилюли: top =
  layout.pillTopY, height = (pillBottomY − top).clamp(30, ∞).
- Тонировка энергии под free-карточками: EnergyBackgroundPainter получает
  suppressRanges (интервалы free-карточек) и НЕ рисует тонировку свободных
  слотов внутри них — полупрозрачная карточка (alpha 0.45) пропускала полосу
  на всю ширину канвы, правее края карточки оставалась «бежевая полоса».
- Коллайдеры ВПЛОТНУЮ (Сжатый): упаковщик `_packPersonalBlocks` ставит
  коллайдер на `cursor` БЕЗ blockGap (инвариант границы == центру зоны без
  «висячих» 10px), помечает предыдущий блок `flushBottom` — `_EventCard`
  убирает нижний container-margin 3px, иначе геометрическая стыковка
  оставляла визуальную щель. Неколлайдеры — как раньше (blockGap 10).
- Слайд дня — «жёсткий лист»: `daySheetSlideGeometry` (coordinate_mapper.dart,
  чистая, юнит-тесты) возвращает (travel, inStart): обе канвы едут ОДНО
  расстояние travel, старт въезжающей = шов уходящей на момент отпускания
  (slideFrom = scroll-смещение за границей при живом драге / любое при тапе).
  Перезапуск слайда с нуля давал device-баг «новая страница выезжает вслед за
  старой, исчезает и приезжает с противоположной стороны». Деструктуризация
  именованного record — `final (:travel, :inStart) = ...`.
- Колонка меток времени: метки (часовые, boundary, пилюльные) центрируются
  по `TimelineGeometry.timeLabelX(w)` — центр между краем экрана и левым
  краем пилюли (axisX − pillWidth/2 = 43). Старый right-align к
  timeColWidth−6 = 46 заходил на пилюлю на 3px (device-баг «метки наезжают
  на пилюли»). Дедуп pillLabelLayout (Y-логика) не тронут.
- Сжатие free-слотов (итерация 6): порог сжатия личного Сжатого канваса —
  30 мин (`_makeMapper(personalCanvas:)` → `compressThreshold: 30`), слоты
  30–90 мин («Свободно 1 ч 10 мин») сжимаются в сегмент 56px, как события;
  групповой вид и Шкала — прежние 90 мин. Два разных порога: у маппера
  (`compressThreshold`) и у селектора слотов (`freeTimeIntervals` minFree 30) —
  править ВМЕСТЕ с `_boundaryMoments` (личный 30 / групповой 90), иначе
  boundary-метки расходятся с сегментами.
- Упаковщик Сжатого — курсор = истина: top блока = `cursor + blockGap`
  (коллайдер — `cursor`), НЕ `max(natural.top, cursor + blockGap)`.
  max подпускал real-scale огрызки busy (recovery 20 мин) между сжатыми
  сегментами — после free-карточки оставался зазор ~22px вместо 10.
  Canvas подрастает через `extra = (cursor − naturalBottom).clamp(0, ∞)`.
- Коммит дня — на отпускании пальца (onPointerUp в Listener, ветка
  `_handlePinchPointerUp` при `_activePointers.isEmpty`): `_settleDayDrag`
  ДО `_settleOverscrolledControllers` (шов = scroll-смещение за границей
  до отката). ScrollEnd приходит только после баллистики/отката (~0.5 c) —
  коммит по нему давал device-лаг «страница возвращается, потом соседняя
  выезжает». `_settleDayDrag` сам сбрасывает аккумуляторы — повторный вызов
  из debugPullEnd/ScrollEnd безвреден.
- Тесты упоров/дней НЕ привязывать к дню хоста: «вверх = следующий день»
  у края недели отказывает гард `_switchDayTo` (в Вс — Пн за границей).
  Якорить `debugSetViewedDay` на середину недели (оба соседа) или на Сб
  (Сб→Вс→край), направление живого драга выбирать от `weekday != sunday`.
- Тап по карточке события ВСЕГДА открывает шторку деталей (`_showEventDetails`),
  разворота карточки по тапу больше нет (`onToggleExpanded: null`, device-фидбек:
  разворот работал только на >90 мин карточках — непоследовательно; шторка —
  правильное поведение). Тест «prep не раскрывает родителя» теперь ждёт шторку.
- Free-карточки: Positioned.left = contentLeft − badgeSize/2 + 1 (внутренний
  margin 12 даёт визуальный край ровно как у карточек событий); прежний
  contentLeft − axisX наезжал на нить состояний. Вторая строка карточки —
  интервал времени «09:50–11:00».
- Градиент нити состояний — остановки через `mapper.yFor` (LifeAxisPainter
  shaderStops; ParticipantThreadPainter._paintMapped): в Сжатом часовые
  stop'ы едут по сегментам, иначе цвет расходится с карточками («синий тянется
  далеко после карточки сна»). `threadBottom` (низ последнего контента дня:
  пилюли/layout.bottom/free-карточки/сон) обрезает пустой хвост нити.
- Переход к ПРЕДЫДУЩЕМУ дню (motion < 0) открывает его КОНЕЦ: postFrame
  jumpTo(maxScrollExtent) в `_startDaySlide` — дни склеены швами, шов
  предыдущего дня на верхнем крае текущего. Следующий день — с начала.
- Пересечение prep-буфера события с предыдущим событием — ТОЖЕ коллизия
  (Сжатый упаковщик: prepStart < prevEventEnd; зона растягивания пилюль по
  bPrepStart < a.end). Маскировать нельзя: в Шкале режет движок, в Сжатом
  зона коллизии + вплотную упаковка.
- Слайд дня motion<0 (предыдущий день, открыть КОНЦОМ): въезжающая канва
  живёт в боксе min(вьюпорт, контент) — бокс высотой канвы убивал
  maxScrollExtent скролл-вью (оставался max = 24px паддингов), и
  postFrame jumpTo(max) в `_startDaySlide` ставил день в НАЧАЛО (в Сжатом
  незаметно: контент короче вьюпорта, max=0; в Шкале видно). После снятия
  слайд-обёртки — нормализация в `_endDaySlide` (postFrame jumpTo(max)).
- Высота личной канвы = КОНТЕНТНАЯ (contentBottom: пилюли/layout.bottom/
  free-карточки/сон), а не 24h: `paintLimit` пейнтеров (Hours, EnergyBg,
  LifeAxis threadBottom) режет сетку/метки/тонировку/нить, `_NowLine`
  не рисуется ниже контента. «Конец дня» у нижней границы вьюпорта.
- Тест-гоча упоров: ПРЕДЫДУЩИЙ день = драг ВНИЗ у ВЕРХНЕЙ границы
  (`debugScrollToBoundary(bottom: false)`); у нижней границы драг вниз
  уходит ВНУТРЬ диапазона (не overscroll) — день не сменится.
- Зона коллизии: ширина = ширина САМОЙ УЗКОЙ из встретившихся пилюль —
  prep-коллизия (события не пересекаются, prep B заходит в A) → 24px
  (prepPillWidth), иначе 30px; zone.width растёт из `_packPersonalBlocks`
  (device-фидбек «зона шире пилюли дороги»).
- Осевые boundary-метки Сжатого: HoursPainter получает ГОТОВЫЕ
  (text, y), а не моменты — экран считает y по УПАКОВАННЫМ позициям
  (событие — верх/низ пилюли, free-карточка — её границы, сон — сетка
  маппера); сеточный yFor расходился с упакованными пилюлями > 12px,
  дедуп не срабатывал, осевая «19:00» рисовалась на сеточном месте ниже
  пилюли репетиции (device-фидбек «после репетиции метка 19:00»).
  Метка КОНЦА дня «00:00» клампится к низу контента (threadBottom):
  сеточная позиция конца суток всегда за paintLimit, без клампа день
  «заканчивался в 21:30 вместо 00:00».
- Слайд дня при малом шве: `daySheetSlideGeometry(minTravel:)` — экран
  передаёт max(вьюпорт, канва); пробег = max(шов, minTravel). Без него
  мелкий упор при короткой канве (Сжатый) оставлял уходящую ВНУТРИ
  вьюпорта — резкое исчезновение на конце слайда, въезжающая появлялась
  скачком (device-фидбек). Тест на travel: natural travel = шов
  (outHeight−slideFrom / inHeight+slideFrom), НЕ «шов 30px при вьюпорте
  800» — шов включает высоту канвы, minTravel срабатывает только когда
  шов < вьюпорта.

