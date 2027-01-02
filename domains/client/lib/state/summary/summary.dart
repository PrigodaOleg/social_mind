/// SummaryBloc: KPI-данные «Сводки» (RFC #191, этап 2).
///
/// Источники — только существующие, без AI и без новых полей схемы:
/// - «Сегодня»/«Просрочено» — локальный расчёт по `Task.dueAt` задач
///   списков (`TaskList.tasks` — основной путь, как в TaskListBloc и
///   collectBacklog таймлайна; в `children` списков задач нет);
/// - «Необработанные» — выборка таймлайна `GraphResolver.collectBacklog`
///   (дела без времени — те же, что предлагает «Вставить в окно»);
/// - «Входящие» считает InvitationBloc (actionable-предикат сервиса) —
///   здесь его не дублируем.
///
/// Пересборка — по sync-событиям (тот же механизм, что у TaskListsBloc и
/// TimelineBloc); таймеров нет. Чтения — локальный кэш (local-first), UI
/// сетевых операций не ждёт.
library;

import 'dart:async' as async;

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/timeline/graph_resolver.dart';

/// Задача «Сегодня»/«Просрочено» вместе со списком, где она лежит:
/// тайлу «Сводки» нужен список — тап ведёт на страницу списка задач.
class SummaryTaskEntry extends Equatable {
  const SummaryTaskEntry({
    required this.task,
    required this.listId,
    required this.listTitle,
    required this.domainId,
  });

  final Task task;

  /// Список задач, в котором лежит задача (переход по тапу).
  final String listId;

  /// Название списка (подпись источника на плитке).
  final String listTitle;

  /// Домен списка ('' — личный список): из него берутся карточки
  /// участников для имени исполнителя (см. [SummaryBloc.userName]).
  final String domainId;

  @override
  List<Object?> get props => [task, listId, listTitle, domainId];
}

class SummaryState extends Equatable {
  const SummaryState({
    this.today = const [],
    this.overdue = const [],
    this.backlogCount = 0,
    this.incomingCount = 0,
  });

  /// Незавершённые задачи с дедлайном сегодня (по местному времени).
  final List<SummaryTaskEntry> today;

  /// Незавершённые задачи с дедлайном в прошлом (до начала сегодняшнего
  /// дня). Задача «сегодня 00:00» при «сейчас» 00:00 ещё не просрочена.
  final List<SummaryTaskEntry> overdue;

  /// «Необработанные» — размер бэклога таймлайна (дела без времени);
  /// collectBacklog таймлайна.
  final int backlogCount;

  /// «Входящие» — счёт actionable-приглашений (фильтр сервиса
  /// isActionable, #201). 0 при неготовом транспорте — счётчик не стирает
  /// последнее известное значение, перечитка вернёт его сама.
  final int incomingCount;

  /// Точечная правка счётчика «Входящих» (сбор задач не трогается).
  SummaryState copyWithIncoming({int? incomingCount}) => SummaryState(
        today: today,
        overdue: overdue,
        backlogCount: backlogCount,
        incomingCount: incomingCount ?? this.incomingCount,
      );

  @override
  List<Object?> get props => [today, overdue, backlogCount, incomingCount];
}

sealed class SummaryEvent extends Equatable {
  const SummaryEvent();

  @override
  List<Object?> get props => [];
}

/// Собрать KPI из локального хранилища (открытие «Сводки»).
final class SummaryStateInitRequested extends SummaryEvent {
  const SummaryStateInitRequested();
}

/// Пересобрать KPI (приехавшая с синком модель).
final class SummaryRefreshRequested extends SummaryEvent {
  const SummaryRefreshRequested();
}

/// Завершить/вернуть задачу прямо с «Сводки» (чекбокс тайла #168):
/// та же семантика, что TaskCompletionRequested в TaskListBloc.
final class SummaryTaskCompletionRequested extends SummaryEvent {
  const SummaryTaskCompletionRequested(this.task, this.isCompleted);

  final Task task;
  final bool isCompleted;

  @override
  List<Object?> get props => [task, isCompleted];
}

/// Перечитать счётчик «Входящих» (готовность транспорта пришла или
/// изменилось локальное приглашение).
final class SummaryIncomingRefreshRequested extends SummaryEvent {
  const SummaryIncomingRefreshRequested();
}

class SummaryBloc extends Bloc<SummaryEvent, SummaryState> {
  SummaryBloc({
    required Repository repository,
    DateTime Function()? nowSource,
  })  : _repo = repository,
        _now = nowSource ?? DateTime.now,
        _invitationService = InvitationService(repository),
        super(const SummaryState()) {
    on<SummaryStateInitRequested>(_onInit);
    on<SummaryRefreshRequested>(_onRefresh);
    on<SummaryTaskCompletionRequested>(_onComplete);
    on<SummaryIncomingRefreshRequested>(_onIncomingRefresh);
    _subscriberId = repository.addSyncListener(_onRemoteChange, (_, __) {});
    _inboxActivityListenerId =
        repository.addSyncActivityListener((_) => _onTransportSignal());
  }

  final Repository _repo;

  /// Точка «сейчас» для отбора «сегодня/просрочено»; в тестах —
  /// фиксированное время (тот же приём, что TaskListTile.now).
  final DateTime Function() _now;

  final InvitationService _invitationService;

  late final int _subscriberId;
  late final int _inboxActivityListenerId;

  /// Подписки на соединение каждого подключённого хранилища — источник
  /// перечитки «Входящих» на переходе готовности (зеркало InvitationBloc).
  final Map<RemoteStorage, async.StreamSubscription<bool>>
      _connectionSubscriptions = {};

  /// Последнее известное значение [InvitationService.canReadIncoming] —
  /// перечитка только на переходе false→true.
  bool _transportWasReady = false;

  String get selfUserId => _repo.myId ?? '';

  void _onRemoteChange(String id, dynamic value) {
    if (isClosed) return;
    add(const SummaryRefreshRequested());
    // Решение по приглашению (принять/отклонить можно и в открытом
    // инбоксе) — локальное сохранение Invitation, счётчик перечитываем.
    if (value is Invitation) add(const SummaryIncomingRefreshRequested());
  }

  Future<void> _onInit(
    SummaryStateInitRequested event,
    Emitter<SummaryState> emit,
  ) async {
    _collect(emit);
    // Карточки участников доменов — подписка на синк (см. TaskListBloc):
    // getModel без подписки не добавляет id в очередь закачки, профили
    // никогда не доедут, и имена исполнителей на плитках останутся
    // плейсхолдерами.
    _subscribeDomainParticipants();
    // «Входящие»: первая перечитка, если транспорт уже готов (после
    // логина), и подписки на его события (см. блок про счётчик ниже).
    _transportWasReady = _invitationService.canReadIncoming();
    _watchStorageConnections();
    if (_transportWasReady) {
      add(const SummaryIncomingRefreshRequested());
    }
  }

  Future<void> _onRefresh(
    SummaryRefreshRequested event,
    Emitter<SummaryState> emit,
  ) async {
    _collect(emit);
  }

  // # Счётчик «Входящих» без своей периодики
  //
  // Счёт — чтение сервиса ([InvitationService.readIncomingInvitations]:
  // actionable-фильтр isActionable #201, схлопывание дубликатов).
  // Периодический опрос санкционирован #190 только для ОТКРЫТОГО экрана
  // инбокса (его InvitationBloc и остаётся единственным владельцем
  // таймера); счётчик «Сводки» перечитывается по событиям:
  // 1) переход готовности транспорта false→true (соединение хранилища,
  //    исход цикла синка) — тот же событийный механизм, что у инбокса
  //    (docs/ai/11-ui-background-work.md: без зондов сети);
  // 2) локальное решение по приглашению (sync-событие с Invitation).
  /// Событие транспорта: перечитать счётчик на переходе готовности
  /// false→true. Подписки на соединения дополняются новыми хранилищами
  /// (выпавшие отписываются) — как в InvitationBloc.
  bool _onTransportSignal() {
    _watchStorageConnections();
    final ready = _invitationService.canReadIncoming();
    final wasReady = _transportWasReady;
    _transportWasReady = ready;
    if (ready && !wasReady && !isClosed) {
      add(const SummaryIncomingRefreshRequested());
      return true;
    }
    return false;
  }

  /// Подписки на соединение каждого подключенного хранилища; дополняется
  /// на событиях, выпавшие из подключенных отписываются. Ошибки потока
  /// гасятся с записью в лог: слушатель — UI, его падение не должно
  /// уходить необработанным исключением в зону.
  void _watchStorageConnections() {
    _connectionSubscriptions.removeWhere((storage, subscription) {
      if (_repo.connectedStorages.containsValue(storage)) return false;
      subscription.cancel();
      return true;
    });
    for (final storage in _repo.connectedStorages.values) {
      _connectionSubscriptions.putIfAbsent(
        storage,
        () => storage.connection.listen(
          (_) => _onTransportSignal(),
          onError: (Object error) =>
              alphaLog('summary.connection_stream.failed', status: storage.runtimeType.toString(), error: error),
        ),
      );
    }
  }

  /// Перечитать счётчик «Входящих». Неготовый транспорт: чтение
  /// невозможно, «пусто» и «ошибка» неотличимы — последнее известное
  /// значение не стираем (как инбокс в [InvitationBloc._refreshLists]).
  Future<void> _onIncomingRefresh(
    SummaryIncomingRefreshRequested event,
    Emitter<SummaryState> emit,
  ) async {
    if (!_invitationService.canReadIncoming()) return;
    try {
      final incoming = await _invitationService.readIncomingInvitations();
      emit(state.copyWithIncoming(incomingCount: incoming.length));
    } catch (e) {
      alphaLog('summary.incoming_read.failed', error: e);
    }
  }

  /// Списки задач «Сводки»: личные (children пользователя) + списки
  /// доменов (children доменов из domainsIds) — та же видимость, что у
  /// collectBacklog таймлайна. Карта `TaskList.tasks` — основной путь к
  /// задачам (UI-создание пишет tasks + parents, но не children).
  List<TaskList> _taskLists(User me) {
    final ids = <String>[
      for (final entry in me.children.entries)
        if (entry.value == (TaskList).toString()) entry.key,
    ];
    final domains = _repo.getModels<Domain>(me.domainsIds, _subscriberId);
    for (final domain in domains.values) {
      ids.addAll([
        for (final entry in domain.children.entries)
          if (entry.value == (TaskList).toString()) entry.key,
      ]);
    }
    final lists = _repo.getModels<TaskList>(ids, _subscriberId).values
        .toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    return lists;
  }

  /// Отбор «сегодня/просрочено» + счётчик бэклога. Чистые чтения
  /// локального кэша: «Сводка» — точка входа, тяжёлых запросов нет.
  void _collect(Emitter<SummaryState> emit) {
    final me = _repo.me;
    final now = _now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final todayEnd = todayStart.add(const Duration(days: 1));
    final today = <SummaryTaskEntry>[];
    final overdue = <SummaryTaskEntry>[];
    for (final list in _taskLists(me)) {
      final domainId = _repo.ancestorIdOf<Domain>(list) ?? '';
      final tasks = _repo.getModels<Task>(list.taskIds, _subscriberId);
      for (final task in list.order(tasks.values)) {
        final due = task.dueAt;
        if (task.isCompleted || due == null) continue;
        final entry = SummaryTaskEntry(
          task: task,
          listId: list.id,
          listTitle: list.title,
          domainId: domainId,
        );
        if (due.isBefore(todayStart)) {
          overdue.add(entry);
        } else if (due.isBefore(todayEnd)) {
          today.add(entry);
        }
      }
    }
    // «Необработанные» — та же выборка, что у таймлайна: дела без времени
    // (timeRange == null) из children пользователя, списков и доменов.
    final backlogCount = GraphResolver(<T extends Model>(String id) =>
            _repo.getModel<T>(id))
        .collectBacklog(focusUserId: me.id)
        .length;
    emit(SummaryState(
      today: today,
      overdue: overdue,
      backlogCount: backlogCount,
    ));
  }

  /// Домен списка (null — личный список под пользователем): по нему ищем
  /// профили участников (зеркало TaskListBloc._domainId).
  User? _participantCard(String userId, String domainId) {
    if (domainId.isEmpty) {
      return userId == selfUserId ? _repo.getModel<User>(userId) : null;
    }
    return Exposition.profileCard(_repo, domainId, userId, _subscriberId);
  }

  /// Имя пользователя по id для подписи исполнителя на плитке «Сводки»;
  /// пустая строка — исполнителя нет или профиль ещё не приехал.
  String userName(String userId, String domainId) =>
      _participantCard(userId, domainId)?.name ?? '';

  void _subscribeDomainParticipants() {
    final me = _repo.me;
    for (final domainId in me.domainsIds) {
      final domain = _repo.getModel<Domain>(domainId, _subscriberId);
      if (domain == null) continue;
      for (final pid in domain.participantsIds) {
        if (pid.isEmpty || pid == selfUserId) continue;
        _repo.getModel<MemberProfile>(
            Exposition.profileId(pid, domainId), _subscriberId);
      }
    }
  }

  /// Завершить/вернуть задачу с «Сводки»: copyWith + saveModel — та же
  /// семантика, что TaskListBloc._onComplete (локально-первое сохранение,
  /// отказ сети не делает чекбокс мёртвым).
  Future<void> _onComplete(
    SummaryTaskCompletionRequested event,
    Emitter<SummaryState> emit,
  ) async {
    final task = event.task.copyWith(
      isCompleted: event.isCompleted,
      completedAt: event.isCompleted ? DateTime.now() : null,
    );
    try {
      await _repo.saveModel(task, _subscriberId);
    } catch (e) {
      alphaLog('summary.task_complete.failed', id: task.id, error: e);
    }
    _collect(emit);
  }

  @override
  Future<void> close() {
    _repo.removeSyncListener(_subscriberId);
    _repo.removeSyncActivityListener(_inboxActivityListenerId);
    for (final subscription in _connectionSubscriptions.values) {
      subscription.cancel();
    }
    _connectionSubscriptions.clear();
    return super.close();
  }
}
