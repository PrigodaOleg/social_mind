// Сценарии видимости таймлайна #195 (требование пользователя: позитив и
// негативы). Каноническая семантика (пользователь, 26–27.12.2026):
//   1. ПОЗИТИВ: таймлайн ДОМЕНА — ВСЕ задачи домена видны всем участникам
//      всегда, полными карточками и БЕЗ выделения нити: своя — пилюля в
//      своей колонке, чужая — в колонке исполнителя;
//   2. НЕГАТИВ: ЛИЧНЫЙ таймлайн — только свои дела (чужие доменные задачи и
//      чужие личные дела на нём отсутствуют);
//   3. НЕГАТИВ (маскировка): личное дело участника со временем экспонируется
//      в общий домен копией «Занят» — под другим участником это маска
//      «Занят • Личное время» (busyMaskLabel, строка не локализована —
//      одинакова на любой локали), а не полная карточка с названием.
//
// Слияние учёток (задачи остаются видимыми, executorId перепривязан) требует
// второго устройства/аккаунта-донора — покрыто user-scenario #190 и
// widget-тестами (test/timeline/domain_task_visibility_test.dart), в
// одноустройственный Patrol-сценарий не входит.
//
// Одно устройство, пара свежих prod-аккаунтов на прогон, актёры через
// relogin (паттерн smoke_test.dart). Селекторы — по ключам UiKeys
// (navTimelineTab/navDashboardTab/taskListsCard добавлены под этот сценарий);
// текст — придуманный тестом (имена, задачи) и продуктовая строка маски.
//
// Время задачам назначается прямой записью модели — той же, что делает
// шторка деталей (TaskDetailsSaved → task.withExecutor(id).copyWith(
// timeRange: …) → saveModel): системные showDatePicker/showTimePicker не
// дают селекторов по Key и зависят от локали и формата часов устройства;
// предмет сценария — видимость на канве, а не UX пикеров.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/pages/home.dart';
import 'package:kinnee/ui/timeline/timeline_painters.dart';
import 'package:patrol/patrol.dart';
import 'package:uuid/uuid.dart';
import 'common.dart';

/// Строки ARB по локали устройства (эмулятор CI — en, ферма — ru):
/// фолбэк на en, как в MaterialApp.localeResolutionCallback.
AppLocalizations deviceLabels() {
  final locale = WidgetsBinding.instance.platformDispatcher.locale;
  final match = AppLocalizations.supportedLocales.firstWhere(
    (l) => l.languageCode == locale.languageCode,
    orElse: () => const Locale('en'),
  );
  return lookupAppLocalizations(match);
}

bool _inCurrentPage(Element el, double viewportW) {
  final box = el.renderObject;
  if (box is! RenderBox || !box.hasSize) return false;
  final left = box.localToGlobal(Offset.zero).dx;
  return left > -0.5 && left < viewportW - 0.5;
}

/// Пейнтеры ТЕКУЩЕЙ страницы пейджера таймлайна. Соседние страницы
/// смонтированы (allowImplicitScrolling) и попадают в глобальные finder'ы —
/// docs/ai/10-timeline.md «Тест-гочи»; скоуп по x-положению во вьюпорте.
List<T> currentPagePainters<T>(PatrolIntegrationTester $) {
  final view = $.tester.view;
  final viewportW = view.physicalSize.width / view.devicePixelRatio;
  return $.tester
      .elementList(find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is T,
      ))
      .where((el) => _inCurrentPage(el, viewportW))
      .map((el) => (el.widget as CustomPaint).painter as T)
      .toList();
}

/// Тексты текущей страницы пейджера таймлайна (см. [currentPagePainters]).
List<String> currentPageTexts(PatrolIntegrationTester $) {
  final view = $.tester.view;
  final viewportW = view.physicalSize.width / view.devicePixelRatio;
  return $.tester
      .elementList(find.byType(Text))
      .where((el) => _inCurrentPage(el, viewportW))
      .map((el) => (el.widget as Text).data ?? '')
      .toList();
}

/// «Лично» → страница домена: свайп влево по канве; коммит у пейджера —
/// по порогу на отпускании (арена съедает ~35px жеста — драг ≥ 140px,
/// docs/ai/10-timeline.md). Факт прихода — пейнтеры нитей ТЕКУЩЕЙ страницы.
Future<void> swipeToGroupPage(PatrolIntegrationTester $) async {
  bool onGroup() => currentPagePainters<ParticipantThreadPainter>($).isNotEmpty;
  for (var attempt = 0; attempt < 3 && !onGroup(); attempt++) {
    final view = $.tester.view;
    final w = view.physicalSize.width / view.devicePixelRatio;
    final h = view.physicalSize.height / view.devicePixelRatio;
    final gesture = await $.tester.startGesture(Offset(w * 0.5, h * 0.4));
    for (var i = 0; i < 12; i++) {
      await gesture.moveBy(Offset(-w / 14, 0));
      // Реальная пауза между событиями: мгновенные moveBy на CI (медленный
      // софтверный рендеринг — события с под-мс таймстемпами) давали
      // velocity в миллионы px/s, ballistic _TabSnapPhysics уезжал в
      // коррапченный offset пейджера (32 млн px) и debug-ассерт
      // SliverFillViewport убивал приложение при следующем открытии
      // таймлайна (CI ран #202 28.12). Человеческая скорость: флинга нет,
      // коммит — по порогу 60px на отпускании (docs/ai/10-timeline.md).
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await $.pump();
    }
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await gesture.up();
    await waitFor($, () async => onGroup(), timeout: const Duration(seconds: 15));
  }
  if (!onGroup()) {
    fail('patrol: domain page of the timeline did not open in 3 swipes');
  }
}

/// Создать задачу через FAB страницы списка: название вводится по IME done
/// (hideKeyboard: false — иначе Patrol снимает фокус и performAction молча
/// отбрасывается, patrol_test/smoke_test.dart).
Future<void> createTaskViaFab(PatrolIntegrationTester $,
    {required String title}) async {
  await $(UiKeys.taskListAddTaskFab).tap();
  await $(TextField).enterText(title, hideKeyboard: false);
  await $.tester.testTextInput.receiveAction(TextInputAction.done);
  await $.pump();
  final titleField = $.tester.state<EditableTextState>(
    find.descendant(
      of: $(TextField).first,
      matching: find.byType(EditableText),
      matchRoot: true,
    ),
  );
  expect(titleField.widget.focusNode.hasFocus, isFalse,
      reason: 'IME done did not reach onFieldSubmitted for "$title"');
}

/// Дождаться в модели списка задачи с названием [title], вернуть её id.
/// Задачи списка живут в карте tasks (TaskList.addTask), не в children.
Future<String> waitForTaskInList(
  PatrolIntegrationTester $, {
  required String listId,
  required String title,
}) async {
  String? taskId;
  final got = await waitFor(
    $,
    () async {
      final list = await Repository.instance.getModelNow<TaskList>(listId);
      final entry = list?.tasks.entries
          .where((e) => e.value == 'Task')
          .map((e) => e.key)
          .firstOrNull;
      if (entry == null) return false;
      final task = await Repository.instance.getModelNow<Task>(entry);
      if (task == null) return false;
      taskId = task.id;
      return task.title == title;
    },
    timeout: const Duration(seconds: 60),
  );
  expect(got, isTrue, reason: 'task "$title" was not created in list $listId');
  return taskId!;
}

/// Список задач в домене (страница содержимого домена открыта): создать
/// списком «Добавить список задач» и дождаться модели.
Future<String> createDomainList(
  PatrolIntegrationTester $, {
  required String domainId,
  required String listTitle,
}) async {
  await $(HomePage.groupKey(domainId)).tap();
  await $(UiKeys.domainAddTaskListTile).tap();
  await $(UiKeys.newTaskListNameField).enterText(listTitle);
  await $(UiKeys.newTaskListCreateButton).tap();

  String? listId;
  final gotList = await waitFor(
    $,
    () async {
      final domain = await Repository.instance.getModelNow<Domain>(domainId);
      // В домене могут быть списки прошлых фаз (A создаёт первый, B —
      // второй): ищем по названию среди ВСЕХ чайлдов-списков, а не первым —
      // порядок children зависит от порядка прихода синка (CI ран #202:
      // первым под B оказывался список A, waitFor честно таймаутил).
      for (final child
          in domain?.children.entries ?? const <MapEntry<String, String>>[]) {
        if (child.value != 'TaskList') continue;
        final list = await Repository.instance.getModelNow<TaskList>(child.key);
        if (list != null && list.title == listTitle) {
          listId = list.id;
          return true;
        }
      }
      return false;
    },
    timeout: const Duration(seconds: 60),
  );
  expect(gotList, isTrue, reason: 'task list was not created in domain');
  return listId!;
}

/// Назначить исполнителя «я» в шторке деталей (чип из ARB) и назначить
/// время прямой записью модели — та же запись, что делает шторка
/// (см. шапку файла).
Future<void> assignSelfAndTime(
  PatrolIntegrationTester $, {
  required String taskId,
  required String meId,
  required String meChipLabel,
  required TimeRange range,
}) async {
  await $(UiKeys.taskDetailsButton).tap();
  await $(meChipLabel).waitUntilVisible(timeout: const Duration(seconds: 60));
  await $(meChipLabel).tap();
  await $(UiKeys.taskDetailsSaveButton).tap();
  final assigned = await waitFor(
    $,
    () async =>
        (await Repository.instance.getModelNow<Task>(taskId))?.executorId ==
        meId,
    timeout: const Duration(seconds: 60),
  );
  expect(assigned, isTrue, reason: 'executor (self) was not assigned');
  final task = await Repository.instance.getModelNow<Task>(taskId);
  await Repository.instance
      .saveModel(task!.withExecutor(meId).copyWith(timeRange: range));
  final timed = await waitFor(
    $,
    () async => (await Repository.instance.getModelNow<Task>(taskId))
        ?.timeRange ==
        range,
    timeout: const Duration(seconds: 60),
  );
  expect(timed, isTrue, reason: 'timeRange was not saved for task $taskId');
}

void main() {
  patrolTest(
    'visibility #195: domain tasks for everyone, personal day private, '
    'busy copy masked',
    timeout: const Timeout(Duration(minutes: 30)),
    tags: ['android'],
    ($) async {
      // Свежие аккаунты на каждый прогон: прод-бэкенд, коллизии исключены
      // длиной суффикса (паттерн smoke_test.dart).
      final runId = const Uuid().v4().substring(0, 12);
      final aName = 'PatrolVA-$runId';
      final bName = 'PatrolVB-$runId';
      final aSecret = 'patrol-secret-A-$runId';
      final bSecret = 'patrol-secret-B-$runId';
      final labels = deviceLabels();
      final meChipLabel = labels.taskDetailsMe;
      final personalListTitle = labels.taskListDefaultName;

      // Три дела СЕГОДНЯШНЕГО дня (канва показывает текущий день; утро
      // внутри дня при любом времени прогона).
      final now = DateTime.now();
      DateTime todayAt(int hour) =>
          DateTime(now.year, now.month, now.day, hour);
      final rangeA = TimeRange(start: todayAt(8), end: todayAt(9));
      final rangeB = TimeRange(start: todayAt(10), end: todayAt(11));
      final rangeP = TimeRange(start: todayAt(12), end: todayAt(13));

      final listTitleA = 'Patrol list A $runId';
      final listTitleB = 'Patrol list B $runId';
      final taskATitle = 'Patrol task A $runId';
      final taskBTitle = 'Patrol task B $runId';
      final taskPTitle = 'Patrol private B $runId';
      // Продуктовая строка busyMaskLabel для копии без метки категории;
      // не локализована — одинакова на любой локали (см. шапку файла).
      const maskLabel = 'Занят • Личное время';

      // ------------------------------------------------- Фаза 1: A (QR) --
      await startApp($);
      final aId = await registerNewUser($, name: aName, secret: aSecret);

      await $(HomePage.emptyGroupsKey).tap();
      await $(UiKeys.invitationsShowMyQrButton).tap();
      final payload =
          InvitationService(Repository.instance).acquaintanceQrPayload();
      expect(
        InvitationService.parseAcquaintanceQr(payload),
        isNotNull,
        reason: 'QR payload must be parseable',
      );
      await goHome($);
      await logout($);

      // --------------------------------- Фаза 2: B (ввод payload руками) --
      final bId = await registerNewUser($, name: bName, secret: bSecret);
      await $(HomePage.emptyGroupsKey).tap();
      await $(UiKeys.invitationsPayloadField).enterText(payload);
      await $(UiKeys.invitationsSendAcquaintanceButton).tap();
      await $(Icons.check_circle)
          .waitUntilVisible(timeout: const Duration(seconds: 120));
      await goHome($);
      await logout($);

      // ---------------- Фаза 3: A (принять знакомство -> домен) -----------
      await loginExistingUser($, id: aId, secret: aSecret);
      await $(HomePage.emptyGroupsKey).tap();
      await $(UiKeys.invitationsRefreshButton).tap();
      await $(UiKeys.invitationsAcceptButton).scrollTo();
      await $(UiKeys.invitationsAcceptButton).tap();

      String? domainId;
      final gotDomain = await waitFor(
        $,
        () async {
          final me = Repository.instance.me;
          if (me.domainsIds.isEmpty) return false;
          final domain =
              await Repository.instance.getModelNow<Domain>(me.domainsIds.first);
          if (domain == null) return false;
          domainId = domain.id;
          return domain.participantsIds.contains(aId) &&
              domain.participantsIds.contains(bId);
        },
        timeout: const Duration(seconds: 120),
      );
      expect(gotDomain, isTrue, reason: 'shared domain was not created');
      await goHome($);
      await logout($);

      // ------------------- Фаза 4: B (войти в общий домен) ----------------
      await loginExistingUser($, id: bId, secret: bSecret);
      await $(HomePage.emptyGroupsKey).tap();
      await $(UiKeys.invitationsRefreshButton).tap();
      var bJoined = false;
      for (var attempt = 0; attempt < 3 && !bJoined; attempt++) {
        await ensureRemoteReady($);
        if ($(UiKeys.invitationsAcceptButton).exists) {
          await $(UiKeys.invitationsAcceptButton).scrollTo();
          await $(UiKeys.invitationsAcceptButton).tap();
        }
        bJoined = await waitFor(
          $,
          () async => Repository.instance.me.domainsIds.contains(domainId),
          timeout: const Duration(seconds: 40),
        );
      }
      expect(bJoined, isTrue, reason: 'B did not join the shared domain');
      await goHome($);
      await logout($);

      // ------- Фаза 5: A (домен: список, задача «с временем», себе) -------
      await loginExistingUser($, id: aId, secret: aSecret);
      final listAId = await createDomainList($,
          domainId: domainId!, listTitle: listTitleA);
      await createTaskViaFab($, title: taskATitle);
      final taskAId =
          await waitForTaskInList($, listId: listAId, title: taskATitle);
      await assignSelfAndTime($,
          taskId: taskAId, meId: aId, meChipLabel: meChipLabel, range: rangeA);
      await goHome($);
      await logout($);

      // --------- Фаза 6: B (своя доменная задача + личное дело) -----------
      await loginExistingUser($, id: bId, secret: bSecret);
      final listBId = await createDomainList($,
          domainId: domainId!, listTitle: listTitleB);
      await createTaskViaFab($, title: taskBTitle);
      final taskBId =
          await waitForTaskInList($, listId: listBId, title: taskBTitle);
      await assignSelfAndTime($,
          taskId: taskBId, meId: bId, meChipLabel: meChipLabel, range: rangeB);

      // Личное дело B (без исполнителя) со временем: «Сводка» → «Списки
      // задач» → создать список (FAB) → открыть → задача. Экспонирование
      // само положит копию «Занят» в общий домен (Repository.exposition).
      await goHome($);
      await $(HomePage.taskListsKey).tap();
      await $(FloatingActionButton).tap();
      await $(UiKeys.taskListsCard).waitUntilVisible(
          timeout: const Duration(seconds: 30));
      await $(UiKeys.taskListsCard).tap();

      String? personalListId;
      final gotPersonalList = await waitFor(
        $,
        () async {
          final me = Repository.instance.me;
          for (final entry in me.children.entries) {
            if (entry.value != 'TaskList') continue;
            final list =
                await Repository.instance.getModelNow<TaskList>(entry.key);
            if (list != null && list.title == personalListTitle) {
              personalListId = list.id;
              return true;
            }
          }
          return false;
        },
        timeout: const Duration(seconds: 60),
      );
      expect(gotPersonalList, isTrue, reason: 'personal task list was not created');
      await createTaskViaFab($, title: taskPTitle);
      final taskPId = await waitForTaskInList($,
          listId: personalListId!, title: taskPTitle);
      // Время — прямой записью (та же, что делает шторка деталей); у личного
      // дела исполнителя нет — копия «Занят» встаёт на нить владельца.
      final personalTask = await Repository.instance.getModelNow<Task>(taskPId);
      await Repository.instance
          .saveModel(personalTask!.copyWith(timeRange: rangeP));

      // Задача A (назначенная A, со временем) доехала до B кластером домена;
      // профиль A — карточка нити группового вида.
      final taskAArrived = await waitFor(
        $,
        () async {
          final task = await Repository.instance.getModelNow<Task>(taskAId);
          return task != null &&
              task.executorId == aId &&
              task.timeRange == rangeA;
        },
        timeout: const Duration(seconds: 180),
      );
      expect(taskAArrived, isTrue,
          reason: 'assigned timed task of A did not reach B through sync');
      final aProfileArrived = await waitFor(
        $,
        () async =>
            (await Repository.instance.getModelNow<MemberProfile>(
                Exposition.profileId(aId, domainId!))) !=
            null,
        timeout: const Duration(seconds: 120),
      );
      expect(aProfileArrived, isTrue,
          reason: "A's member profile did not arrive locally");

      // ---- Сценарий 2 (негатив) под B: личный день B — только свои дела --
      // С вкладки «Расписание» бар каркаса доступен только с корня вкладки:
      // со вложенной страницы списка — сначала назад на «Сводку».
      await goHome($);
      await $(UiKeys.navTimelineTab).tap();
      final bPersonalSanity = await waitFor(
        $,
        () async => currentPageTexts($).contains(taskPTitle),
        timeout: const Duration(seconds: 60),
      );
      expect(bPersonalSanity, isTrue,
          reason: 'own personal task is not on the personal timeline');
      final bPersonalTexts = currentPageTexts($);
      expect(bPersonalTexts, contains(taskBTitle),
          reason: 'своя доменная задача остаётся на личном дне');
      expect(bPersonalTexts, isNot(contains(taskATitle)),
          reason: 'СЦЕНАРИЙ 2: чужая доменная задача не попадает на личный день B');
      expect(bPersonalTexts, isNot(contains(maskLabel)),
          reason: 'копий «Занят» на личной странице нет');

      // ---- Сценарий 1 (позитив) под B: домен — все задачи, без выделения --
      await swipeToGroupPage($);
      final bGroupTexts = currentPageTexts($);
      expect(bGroupTexts, contains(taskATitle),
          reason:
              'СЦЕНАРИЙ 1: задача A видна B полной карточкой без выделения нити');
      expect(bGroupTexts, contains(taskBTitle),
          reason: 'своя задача домена — полная карточка');
      final threadsB = currentPagePainters<ParticipantThreadPainter>($);
      expect(threadsB.length, 2, reason: 'в домене две нити: B и A');
      expect(threadsB[0].capsules.any((c) => c.$1 == rangeA), isFalse,
          reason: 'пилюля задачи A не стоит на нити B');
      expect(threadsB[1].capsules.any((c) => c.$1 == rangeA && !c.$3), isTrue,
          reason:
              'СЦЕНАРИЙ 1: пилюля задачи A — в колонке исполнителя A, без маскировки');
      expect(threadsB[0].capsules.any((c) => c.$1 == rangeB && !c.$3), isTrue,
          reason: 'своя задача — пилюля в своей колонке');

      await $(UiKeys.navDashboardTab).tap();
      await logout($);

      // --------- Фаза 7: A (личный день, домен, копия «Занят») ------------
      await loginExistingUser($, id: aId, secret: aSecret);
      final taskBArrived = await waitFor(
        $,
        () async {
          final task = await Repository.instance.getModelNow<Task>(taskBId);
          return task != null &&
              task.executorId == bId &&
              task.timeRange == rangeB;
        },
        timeout: const Duration(seconds: 180),
      );
      expect(taskBArrived, isTrue,
          reason: 'assigned timed task of B did not reach A through sync');
      final busyCopyArrived = await waitFor(
        $,
        () async =>
            (await Repository.instance.getModelNow<Task>(
                Exposition.busyCopyId(taskPId, domainId!))) !=
            null,
        timeout: const Duration(seconds: 180),
      );
      expect(busyCopyArrived, isTrue,
          reason: "busy copy of B's personal task did not arrive to A");
      final bProfileArrived = await waitFor(
        $,
        () async =>
            (await Repository.instance.getModelNow<MemberProfile>(
                Exposition.profileId(bId, domainId!))) !=
            null,
        timeout: const Duration(seconds: 120),
      );
      expect(bProfileArrived, isTrue,
          reason: "B's member profile did not arrive locally");

      // ---- Сценарий 2 (негатив) под A: личный день A — только свои дела --
      await $(UiKeys.navTimelineTab).tap();
      final aPersonalSanity = await waitFor(
        $,
        () async => currentPageTexts($).contains(taskATitle),
        timeout: const Duration(seconds: 60),
      );
      expect(aPersonalSanity, isTrue,
          reason: 'own personal task is not on the personal timeline');
      final aPersonalTexts = currentPageTexts($);
      expect(aPersonalTexts, isNot(contains(taskBTitle)),
          reason: 'СЦЕНАРИЙ 2: задача B не попадает на личный день A');
      expect(aPersonalTexts, isNot(contains(taskPTitle)),
          reason: 'личное дело B не видно на личном дне A');
      expect(aPersonalTexts, isNot(contains(maskLabel)),
          reason: 'чужой занятости на личной странице нет');

      // - Сценарии 1+3 под A: домен — все задачи; копия «Занят» — маска, --
      await swipeToGroupPage($);
      final aGroupTexts = currentPageTexts($);
      expect(aGroupTexts, contains(taskATitle),
          reason: 'своя задача домена — полная карточка');
      expect(aGroupTexts, contains(taskBTitle),
          reason: 'СЦЕНАРИЙ 1 (симметрия): задача B видна A полной карточкой');
      expect(aGroupTexts, contains(maskLabel),
          reason:
              'СЦЕНАРИЙ 3: копия «Занят» показана маской «Занят • Личное время»');
      expect(aGroupTexts, isNot(contains(taskPTitle)),
          reason: 'СЦЕНАРИЙ 3: маска не раскрывает название личного дела B');
      final threadsA = currentPagePainters<ParticipantThreadPainter>($);
      expect(threadsA.length, 2, reason: 'в домене две нити: A и B');
      expect(threadsA[0].capsules.any((c) => c.$1 == rangeP), isFalse,
          reason: 'занятость B не встаёт на нить A');
      expect(threadsA[1].capsules.any((c) => c.$1 == rangeP && c.$3), isTrue,
          reason:
              'СЦЕНАРИЙ 3: копия «Занят» — маскированная капсула на нити владельца B');
      expect(threadsA[1].capsules.any((c) => c.$1 == rangeP && !c.$3), isFalse,
          reason: 'СЦЕНАРИЙ 3: полной капсулы личного дела B нет — только маска');
      expect(threadsA[0].capsules.any((c) => c.$1 == rangeA && !c.$3), isTrue,
          reason: 'своя задача — пилюля в своей колонке');
      expect(threadsA[1].capsules.any((c) => c.$1 == rangeB && !c.$3), isTrue,
          reason: 'пилюля задачи B — в колонке исполнителя B');
    },
  );
}
