// Каноническая видимость таймлайна (пользователь, 26–27.12.2026) и слияние
// учёток (шаг 52; user-scenario #190, PR #195) — на РЕАЛЬНОМ приложении:
// прод-бэкенд, одно устройство, пара свежих аккаунтов за прогон.
//
// Сценарии:
//  - позитив: в виде домена ВСЕ задачи домена видны каждому участнику
//    полной карточкой и без выделения нити — своя пилюля в своей колонке,
//    чужая в колонке исполнителя;
//  - негатив: личный таймлайн прячет чужие дела;
//  - экспонированные копии («Занят») замаскированы: название личного дела
//    партнёра не раскрывается, на его нити — маскированная капсула;
//  - после слияния учёток задача временного пользователя остаётся на
//    личном таймлайне вошедшего (executorId перепривязан).
//
// Пара и общий домен собираются как в smoke-сценарии (QR-payload тест
// передаёт «партнёру» сам). Время задач, личное событие партнёра и дело
// временного пользователя ставятся на уровне моделей через Repository:
// в шторке деталей нет ключей у полей времени, событие «+» на таймлайне
// создаётся жестом. Проверяемое здесь — экран таймлайна и слияние, а не
// ввод времени; список, задачи и назначение исполнителя — через UI.
//
// Селекторы — только по ключам (lib/ui/keys.dart) и по тексту названий,
// придуманных тестом. Пилюли нитей рисует канва: тест читает капсулы
// пейнтера нити участника (ParticipantThreadPainter.capsules).
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/state/timeline/timeline.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/pages/home.dart';
import 'package:kinnee/ui/timeline/timeline_painters.dart';
import 'package:patrol/patrol.dart';
import 'package:uuid/uuid.dart';
import 'common.dart';

/// Элемент — на текущей странице пейджера таймлайна: соседние страницы
/// смонтированы и попадают в глобальные finder'ы (docs/ai/10-timeline.md,
/// «Тест-гочи»).
bool _inCurrentPage(Element el, double viewportW) {
  final box = el.renderObject;
  if (box is! RenderBox || !box.hasSize) return false;
  final left = box.localToGlobal(Offset.zero).dx;
  return left > -0.5 && left < viewportW - 0.5;
}

double _viewportW(PatrolIntegrationTester $) =>
    $.tester.view.physicalSize.width / $.tester.view.devicePixelRatio;

/// Непустые тексты текущей страницы пейджера.
List<String> _pageTexts(PatrolIntegrationTester $) => $.tester
    .elementList(find.byType(Text))
    .where((el) => _inCurrentPage(el, _viewportW($)))
    .map((el) => (el.widget as Text).data ?? '')
    .where((t) => t.isNotEmpty)
    .toList();

bool _hasText(PatrolIntegrationTester $, String text) =>
    _pageTexts($).contains(text);

/// Ждать [text] на текущей странице: график таймлайна строится блоком
/// после открытия вкладки — на медленном устройстве карточки появляются
/// не в первом кадре.
Future<bool> waitPageText(
  PatrolIntegrationTester $,
  String text, {
  Duration timeout = const Duration(seconds: 20),
}) =>
    waitFor($, () async => _hasText($, text),
        timeout: timeout, step: const Duration(milliseconds: 300));

/// Диагностика для reason: задачи/связи, как их читает таймлайн.
Future<String> _modelsDump(
    PatrolIntegrationTester $, String domainId, String listId, List<String> taskIds) async {
  final repo = Repository.instance;
  final me = repo.me;
  final domain = await repo.getModelNow<Domain>(domainId);
  final list = await repo.getModelNow<TaskList>(listId);
  final sb = StringBuffer('me.domainsIds=${me.domainsIds} '
      'me.children=${me.children.keys.toList()} '
      'domain.children=${domain?.children} domain.participants=${domain?.participantsIds} '
      'list.tasks=${list?.tasks} list.parents=${list?.parents}');
  for (final id in taskIds) {
    final t = await repo.getModelNow<Task>(id);
    sb.write(' | task $id: range=${t?.timeRange?.start}..${t?.timeRange?.end} '
        'executor=${t?.executorId} participants=${t?.participantIds} parents=${t?.parents} sync=${t?.sync}');
  }
  // Граф таймлайна, как его собрал блок страницы.
  final tab = $(UiKeys.timelinePersonalTab);
  if (tab.exists) {
    final bloc = BlocProvider.of<TimelineBloc>($(UiKeys.timelinePersonalTab).evaluate().first);
    sb.write(' | timeline: ready=${bloc.state.ready} models=${bloc.state.modelsById.keys.length} '
        'hasList=${bloc.state.modelsById.containsKey(listId)} '
        'hasTasks=${taskIds.map((id) => bloc.state.modelsById.containsKey(id)).toList()} '
        'hasDomain=${bloc.state.modelsById.containsKey(domainId)}');
  }
  return sb.toString();
}

/// Диагностика для reason: тексты текущей страницы (первые 30).
String _textsSample(PatrolIntegrationTester $) =>
    _pageTexts($).take(30).join(' | ');

/// Ждать нити обоих участников на канве дня (страница домена построена).
Future<bool> waitThreads(PatrolIntegrationTester $, String aId, String bId,
        DateTime day) =>
    waitFor(
      $,
      () async => _threadCapsules($, aId, day).isNotEmpty &&
          _threadCapsules($, bId, day).isNotEmpty,
      timeout: const Duration(seconds: 20),
      step: const Duration(milliseconds: 300),
    );

/// Капсулы нити участника [userId] на канве дня [today]: колонка нити
/// находится по ключу, пейнтер — под ней. «Бесшовный лист» держит и соседние
/// дни — их пейнтеры отсеиваются по дню.
List<(TimeRange, Color, bool, String)> _threadCapsules(
  PatrolIntegrationTester $,
  String userId,
  DateTime today,
) {
  return $.tester
      .elementList(find.descendant(
        of: find.byWidgetPredicate(
          (w) => UiKeys.isTimelineThreadOf(w.key, userId),
        ),
        matching: find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is ParticipantThreadPainter,
        ),
      ))
      .where((el) => _inCurrentPage(el, _viewportW($)))
      .map((el) =>
          (el.widget as CustomPaint).painter as ParticipantThreadPainter)
      .where((p) =>
          p.dayStart.year == today.year &&
          p.dayStart.month == today.month &&
          p.dayStart.day == today.day)
      .expand((p) => p.capsules)
      .toList();
}

/// Вкладка «Таймлайн» -> док с вкладками «Лично»/домены.
Future<void> openTimeline(PatrolIntegrationTester $) async {
  await $(UiKeys.navTab('timeline')).tap();
  await $(UiKeys.timelinePersonalTab)
      .waitUntilVisible(timeout: const Duration(seconds: 60));
  await $.pump(const Duration(seconds: 1));
}

/// Переключение страницы пейджера вкладкой дока (смена мгновенная —
/// jumpToPage); достаточно двух кадров.
Future<void> selectTimelineTab(PatrolIntegrationTester $, Key tab) async {
  await $(tab).tap();
  await $.pump();
  await $.pump(const Duration(milliseconds: 800));
}

/// Таймлайн -> «Сводка»: вкладкой нижнего бара (страницы вкладок back'ом
/// не guaranteed вернуть на доску — common.goHome рассчитан на вложенные
/// экраны).
Future<void> backToDashboard(PatrolIntegrationTester $) async {
  await $(UiKeys.navTab('dashboard')).tap();
  await $(HomePage.groupsSectionKey)
      .waitUntilVisible(timeout: const Duration(seconds: 30));
}

void main() {
  patrolTest(
    'domain timeline: all tasks visible to everyone, personal hides others, '
    'copies masked, merge keeps tasks',
    timeout: const Timeout(Duration(minutes: 45)),
    tags: ['domain-timeline', 'android'],
    ($) async {
      final runId = const Uuid().v4().substring(0, 12);
      // Имена короткие: длинное имя переполняло карточку знакомства на
      // 360 dp (ошибка переполнения = падение Patrol).
      final aName = 'PatA-$runId';
      final bName = 'PatB-$runId';
      final aSecret = 'patrol-secret-A-$runId';
      final bSecret = 'patrol-secret-B-$runId';
      final listTitle = 'Patrol list $runId';
      final aTaskTitle = 'Patrol task A $runId';
      final bTaskTitle = 'Patrol task B $runId';
      final personalTitle = 'Patrol personal $runId';
      final tempListTitle = 'Patrol temp list $runId';
      final tempTaskTitle = 'Patrol temp task $runId';


      // ------------------------------------------------- Фаза 1: A (QR) --
      await startApp($);
      final aId = await registerNewUser($, name: aName, secret: aSecret);
      await $(HomePage.emptyGroupsKey).tap();
      await $(UiKeys.invitationsShowMyQrButton).tap();
      final payload =
          InvitationService(Repository.instance).acquaintanceQrPayload();
      expect(InvitationService.parseAcquaintanceQr(payload), isNotNull,
          reason: 'QR payload must be parseable: $payload');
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
          final domain = await Repository.instance
              .getModelNow<Domain>(me.domainsIds.first);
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
      // До назначения исполнителей: чип исполнителя строится из MemberProfile
      // B, который публикует только сам B при входе в домен (см. smoke).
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

      // День фиксирован относительно «сейчас» (как в виджет-тестах
      // таймлайна): абсолютная дата однажды ушла бы с экрана «сегодня».
      // Берётся здесь, а не в начале теста: между расчётом времени задач и
      // открытием таймлайна не должна пройти полночь (грабли прогона 29.12
      // в 00:00: задачи остались «вчера», личный день пуст). Тест занимает
      // ~15 минут - не запускать в 23:50…00:05.
      final scheduledAt = DateTime.now();
      final scheduleDay =
          DateTime(scheduledAt.year, scheduledAt.month, scheduledAt.day);
      DateTime at(int hour) => DateTime(
          scheduleDay.year, scheduleDay.month, scheduleDay.day, hour);
      TimeRange range(int from, int to) =>
          TimeRange(start: at(from), end: at(to));
      final aRange = range(10, 11);
      final bRange = range(14, 15);
      final personalRange = range(13, 14);
      final tempRange = range(18, 19);

      // ------------- Фаза 5: A (список, две задачи с исполнителями) --------
      await loginExistingUser($, id: aId, secret: aSecret);
      final syncListenerId =
          Repository.instance.addSyncListener((id, item) {}, (a, b) {});
      Repository.instance.getModel<User>(bId, syncListenerId);
      await $(HomePage.groupKey(domainId!)).tap();
      await $(UiKeys.domainAddTaskListTile).tap();
      await $(UiKeys.newTaskListNameField).enterText(listTitle);
      await $(UiKeys.newTaskListCreateButton).tap();

      String? listId;
      final gotList = await waitFor(
        $,
        () async {
          final domain =
              await Repository.instance.getModelNow<Domain>(domainId!);
          final taskListChild = domain?.children.entries
              .where((e) => e.value == 'TaskList')
              .map((e) => e.key)
              .firstOrNull;
          if (taskListChild == null) return false;
          final list =
              await Repository.instance.getModelNow<TaskList>(taskListChild);
          if (list == null) return false;
          listId = list.id;
          return list.title == listTitle;
        },
        timeout: const Duration(seconds: 60),
      );
      expect(gotList, isTrue, reason: 'task list was not created in domain');

      final bProfileLocal = await waitFor(
        $,
        () async =>
            (await Repository.instance.getModelNow<MemberProfile>(
                Exposition.profileId(bId, domainId!))) !=
            null,
        timeout: const Duration(seconds: 120),
      );
      expect(bProfileLocal, isTrue,
          reason: "B's member profile did not arrive locally");

      /// Задача через UI (FAB -> название -> IME done), исполнитель — чип
      /// в шторке деталей тайла этой задачи (ключ по id кандидата: у «я»
      /// подпись чипа локализованная).
      Future<String> createAssignedTask(
        String title,
        String executorId,
        TimeRange timeRange,
      ) async {
        // Задачи до FAB: новая опознаётся по id (пустой заголовок).
        final before = (await Repository.instance
                .getModelNow<TaskList>(listId!))
                ?.tasks
                .keys
                .toSet() ??
            <String>{};
        await $(UiKeys.taskListAddTaskFab).tap();
        String? taskId;
        final created = await waitFor(
          $,
          () async {
            final list =
                await Repository.instance.getModelNow<TaskList>(listId!);
            final fresh =
                list?.tasks.keys.where((id) => !before.contains(id));
            if (fresh == null || fresh.isEmpty) return false;
            taskId = fresh.first;
            return true;
          },
          timeout: const Duration(seconds: 60),
        );
        expect(created, isTrue, reason: 'new task was not created');
        // Поле заголовка - именно новой задачи: с существующими задачами
        // первый TextField страницы принадлежит чужому тайлу (грабли
        // прогона 29.12: «вторая» задача вводилась в поле первой).
        final titleField = find.descendant(
          of: find.byKey(ValueKey(taskId!)),
          matching: find.byType(TextField),
        );
        await $(titleField).enterText(title, hideKeyboard: false);
        // Название сохраняется по IME done (TaskSubmitionRequested).
        await $.tester.testTextInput.receiveAction(TextInputAction.done);
        await $.pump();
        final titled = await waitFor(
          $,
          () async =>
              (await Repository.instance.getModelNow<Task>(taskId!))?.title ==
              title,
          timeout: const Duration(seconds: 60),
        );
        expect(titled, isTrue, reason: 'task "$title" title was not saved');
        // Шторка деталей именно этой задачи: тайл оборачан в Dismissible
        // с ключом по id задачи.
        final tile = find.byKey(ValueKey(taskId!));
        await $.tester.tap(find.descendant(
          of: tile,
          matching: find.byKey(UiKeys.taskDetailsButton),
        ));
        await $(UiKeys.taskDetailsSaveButton)
            .waitUntilVisible(timeout: const Duration(seconds: 15));
        await $.tester.tap(find.byKey(UiKeys.taskExecutorChip(executorId)));
        await $.pump();
        await $(UiKeys.taskDetailsSaveButton).tap();
        final assigned = await waitFor(
          $,
          () async =>
              (await Repository.instance.getModelNow<Task>(taskId!))?.executorId ==
              executorId,
          timeout: const Duration(seconds: 60),
        );
        expect(assigned, isTrue, reason: 'executor was not assigned');
        // Время — на уровне модели (см. шапку файла).
        final task = await Repository.instance.getModelNow<Task>(taskId!);
        await Repository.instance
            .saveModel(task!.copyWith(timeRange: timeRange));
        return taskId!;
      }

      final aTaskId = await createAssignedTask(aTaskTitle, aId, aRange);
      final bTaskId = await createAssignedTask(bTaskTitle, bId, bRange);

      await goHome($);
      await openTimeline($);
      // Негатив: личный таймлайн — только свои дела.
      final aOnPersonal = await waitPageText($, aTaskTitle);
      final models =
          await _modelsDump($, domainId!, listId!, [aTaskId, bTaskId]);
      expect(aOnPersonal, isTrue,
          reason: 'A: own task must be on the personal timeline; page texts: ${_textsSample($)}; '
              'models: $models');
      expect(_hasText($, bTaskTitle), isFalse,
          reason: 'A: partner task must be hidden on the personal timeline');
      // Позитив: вид домена — обе задачи полной карточкой без выделения
      // нити (нить «я» выделена по умолчанию), пилюли — по исполнителям.
      await selectTimelineTab($, UiKeys.timelineDomainTab(domainId!));
      expect(await waitThreads($, aId, bId, scheduleDay), isTrue,
          reason: 'domain page threads are painted');
      final aThread = _threadCapsules($, aId, scheduleDay);
      final bThread = _threadCapsules($, bId, scheduleDay);
      expect(aThread, isNotEmpty, reason: 'A: own thread is painted');
      expect(bThread, isNotEmpty, reason: 'A: partner thread is painted');
      expect(aThread.any((c) => c.$1 == aRange && !c.$3), isTrue,
          reason: 'A: own task pill is on own column');
      expect(aThread.any((c) => c.$1 == bRange), isFalse,
          reason: 'A: partner task is not on own column');
      expect(bThread.any((c) => c.$1 == bRange && !c.$3), isTrue,
          reason: 'A: partner task pill is on the executor column');
      expect(bThread.any((c) => c.$1 == aRange), isFalse,
          reason: 'A: own task is not on partner column');
      expect(await waitPageText($, aTaskTitle), isTrue,
          reason: 'A: own task card in the domain view; page texts: ${_textsSample($)}');
      expect(await waitPageText($, bTaskTitle), isTrue,
          reason: 'A: partner task is a full card without thread selection; page texts: ${_textsSample($)}');
      // Подписка на User-модель B больше не нужна: слушатель пережил бы
      // выход и все последующие входы (процесс один на весь тест).
      Repository.instance.removeSyncListener(syncListenerId);
      await backToDashboard($);
      await logout($);

      // --------------------- Фаза 6: B (свои/чужие, личное дело) ----------
      await loginExistingUser($, id: bId, secret: bSecret);
      final tasksArrived = await waitFor(
        $,
        () async {
          final a = await Repository.instance.getModelNow<Task>(aTaskId);
          final b = await Repository.instance.getModelNow<Task>(bTaskId);
          return a?.timeRange?.start == at(10) &&
              b?.timeRange?.start == at(14) &&
              b?.executorId == bId;
        },
        timeout: const Duration(seconds: 180),
      );
      expect(tasksArrived, isTrue,
          reason: 'tasks did not reach B through sync');

      // Личное дело B: в общий домен уходит маскированная копия «Занят»
      // (экспонирование из хуков saveModels), оригинал остаётся у B.
      // Ссылки — как у события «+» личной канвы: автор в children, у
      // события — родитель-владелец.
      final bEvent = TimelineEvent(
        id: 'event-patrol-$runId',
        title: personalTitle,
        originatorId: bId,
        timeRange: personalRange,
      );
      final bMe = Repository.instance.me;
      // Подсказки связи - прямыми записями в карты (как registerUserNode
      // в demo_graph): User -> TimelineEvent вне манифеста link(), assert
      // шага 22 такую связь не производит; бэклинк для правил тот же.
      bMe.children[bEvent.id] = bEvent.type;
      bEvent.parents[bMe.id] = 'User';
      await Repository.instance.saveModels([bEvent, bMe]);
      final busyCopyId = Exposition.busyCopyId(bEvent.id, domainId!);

      await openTimeline($);
      expect(await waitPageText($, bTaskTitle), isTrue,
          reason: 'B: own task must be on the personal timeline; page texts: ${_textsSample($)}');
      expect(_hasText($, aTaskTitle), isFalse,
          reason: 'B: partner task must be hidden on the personal timeline');
      await selectTimelineTab($, UiKeys.timelineDomainTab(domainId!));
      expect(await waitThreads($, aId, bId, scheduleDay), isTrue,
          reason: 'domain page threads are painted');
      expect(await waitPageText($, bTaskTitle), isTrue,
          reason: 'B: own task card in the domain view; page texts: ${_textsSample($)}');
      expect(await waitPageText($, aTaskTitle), isTrue,
          reason: 'B: partner task is a full card without thread selection; page texts: ${_textsSample($)}');
      final bOwnThread = _threadCapsules($, bId, scheduleDay);
      final aFromBThread = _threadCapsules($, aId, scheduleDay);
      expect(bOwnThread.any((c) => c.$1 == bRange && !c.$3), isTrue,
          reason: 'B: own task pill is on own column');
      expect(aFromBThread.any((c) => c.$1 == aRange && !c.$3), isTrue,
          reason: 'B: partner task pill is on the executor column');
      // Свою копию «Занят» владелец не видит даже маской.
      // Своё личное дело в виде домена владельцу показывается занятостью его
      // нити (нода вне кластера домена - маска даже для владельца); маска
      // ЧУЖОЙ копии проверяется на устройстве A (фаза 7) - там она по
      // сценарию. Здесь своё дело не ASSERT-им: семантика «своя нода вне
      // домена в групповом виде» отдельная и не входит в сценарий.
      // (Диагностика 29.12: на нити B интервал стоял и маской.)
      await backToDashboard($);
      await logout($);

      // ------------- Фаза 7: A (маскированная копия дела партнёра) ---------
      await loginExistingUser($, id: aId, secret: aSecret);
      final copyArrived = await waitFor(
        $,
        () async =>
            (await Repository.instance.getModelNow<Model>(busyCopyId)) != null,
        timeout: const Duration(seconds: 180),
      );
      expect(copyArrived, isTrue,
          reason: "B's busy copy did not reach A through sync");
      await openTimeline($);
      expect(await waitPageText($, aTaskTitle), isTrue,
          reason: 'A: own task card on the personal page; page texts: ${_textsSample($)}');
      expect(_hasText($, personalTitle), isFalse,
          reason: 'A: partner personal event is not on the personal page');
      await selectTimelineTab($, UiKeys.timelineDomainTab(domainId!));
      expect(await waitThreads($, aId, bId, scheduleDay), isTrue,
          reason: 'domain page threads are painted');
      final bThreadOnA = _threadCapsules($, bId, scheduleDay);
      final aThreadOnA = _threadCapsules($, aId, scheduleDay);
      final copyOnA = await Repository.instance.getModelNow<Schedulable>(busyCopyId);
      final domainOnA = await Repository.instance.getModelNow<Domain>(domainId!);
      String caps(List<(TimeRange, Color, bool, String)> caps) =>
          caps.map((c) => '${c.$1.start.hour}:${c.$1.start.minute}-${c.$1.end.hour}:${c.$1.end.minute} masked=${c.$3}').join(',');
      expect(bThreadOnA.any((c) => c.$1 == personalRange && c.$3), isTrue,
          reason: "A: partner's personal event is a MASKED pill; "
              'copy=${copyOnA == null ? "null" : "src=${copyOnA.sourceId} range=${copyOnA.timeRange?.start}..${copyOnA.timeRange?.end} part=${copyOnA.participantIds} parents=${copyOnA.parents} expired=${copyOnA.isExpiredCopy}"} '
              'domainHasCopy=${domainOnA?.children.containsKey(busyCopyId)} '
              'bThread=[${caps(bThreadOnA)}] aThread=[${caps(aThreadOnA)}] texts: ${_textsSample($)}');
      expect(aThreadOnA.any((c) => c.$1 == personalRange), isFalse,
          reason: "A: partner's personal event is not on own column");
      expect(_hasText($, personalTitle), isFalse,
          reason: 'A: busy copy does not reveal the title');
      expect(await waitPageText($, aTaskTitle), isTrue,
          reason: 'A: own task card in the domain view; page texts: ${_textsSample($)}');
      expect(await waitPageText($, bTaskTitle), isTrue,
          reason: 'A: partner task is a full card after the copy arrived; page texts: ${_textsSample($)}');
      await backToDashboard($);
      await logout($);

      // -------- Фаза 8: временный пользователь («Попробовать») -----------
      // «Попробовать» -> шторка сохранения учёток -> «Сводка»; учётка
      // хранилища создаётся в фоне. Личное дело временного: список и
      // задача, назначенная себе (как в кейсе #190: «Попробовать» →
      // назначил себе → вошёл существующим). Ссылки — как у продукта.
      await $(UiKeys.loginBlankUserButton).tap();
      // Блокирующее подтверждение сохранения кредов (PR-C, RFC #010).
      await $(UiKeys.saveCredentialsConfirmCheckbox).tap();
      await $(UiKeys.saveCredentialsContinueButton).tap();
      await $(HomePage.groupsSectionKey)
          .waitUntilVisible(timeout: const Duration(seconds: 60));
      final tempRemoteReady = await waitFor(
          $, () => remoteReady(Repository.instance),
          timeout: const Duration(seconds: 120));
      expect(tempRemoteReady, isTrue,
          reason: 'patrol: remote storage was not ready for the temp user');
      final tempId = Repository.instance.me.id;
      final tempMe = Repository.instance.me;
      final tempList =
          TaskList(id: 'patrol-list-$runId', title: tempListTitle);
      final tempTask = Task(
        id: 'patrol-task-$runId',
        title: tempTaskTitle,
        originatorId: tempId,
        timeRange: tempRange,
      ).withExecutor(tempId);
      tempList.addTask(tempTask);
      tempMe.link(to: tempList);
      tempList.link(from: tempMe);
      await Repository.instance.saveModels([tempMe, tempList, tempTask]);

      await openTimeline($);
      expect(await waitPageText($, tempTaskTitle), isTrue,
          reason: 'temp user: own task is on the personal timeline; page texts: ${_textsSample($)}');
      await backToDashboard($);
      await logout($);

      // Войти существующим (B) со слиянием данных временного.
      await loginExistingUser($,
          id: bId, secret: bSecret, mergePreviousUser: true);
      final merged = await waitFor(
        $,
        () async {
          final task =
              await Repository.instance.getModelNow<Task>(tempTask.id);
          return task != null &&
              task.executorId == bId &&
              task.participantIds.contains(bId) &&
              Repository.instance.me.children.containsKey(tempList.id);
        },
        timeout: const Duration(seconds: 120),
      );
      expect(merged, isTrue,
          reason: 'merge did not rebind the temp user task to B');
      await openTimeline($);
      expect(await waitPageText($, tempTaskTitle), isTrue,
          reason: 'after merge the temp task stays on the personal timeline; page texts: ${_textsSample($)}');
      expect(_hasText($, aTaskTitle), isFalse,
          reason: 'after merge the personal timeline still hides others');
      await backToDashboard($);
    },
  );
}
