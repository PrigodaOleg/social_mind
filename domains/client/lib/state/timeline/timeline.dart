/// TimelineBloc: загрузчик графа таймлайна + команды мутации.
///
/// Экран Life & Energy больше не держит собственный мок-стор: источником
/// моделей выступает локальное хранилище Repository (local-first). Bloc
/// собирает замкнутый набор моделей графа в [TimelineState.modelsById]:
/// пользователь (me) и его children, домены из me.domainsIds, участники
/// доменов и их children, задачи TaskList.tasks (задачи лежат в отдельной
/// карте списка, не в children). ResolvedContext на экране строится
/// GraphResolver'ом поверх этой map — резолвер ходит по lookup-функции и
/// не меняется.
///
/// Мутации этой нити: перенос события (TimelineRescheduled) и
/// создание общей задачи (TimelineSharedTaskCreated). Ввод статусов/сна —
/// отдельная нить; здесь статусные правки не события bloc'а, а прямые
/// сохранения через Repository + TimelineInit (пересборка).
library;

import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:kinnee/repository/repository.dart';

// --- События ---

abstract class TimelineCommand {
  const TimelineCommand();
}

/// Собрать/пересобрать граф из локального хранилища.
class TimelineInit extends TimelineCommand {
  const TimelineInit();
}

/// Перенос schedulable-модели (Task/TimelineEvent) на новый интервал
/// (драг в свободный слот / скраббер).
class TimelineRescheduled extends TimelineCommand {
  const TimelineRescheduled({required this.id, required this.range});

  final String id;
  final TimeRange range;
}

/// Создание общей задачи композером «+»: событие прилинковывается к
/// автору (me.children) и домену (domain.children + parents).
class TimelineSharedTaskCreated extends TimelineCommand {
  const TimelineSharedTaskCreated({required this.event, this.domainId});

  final TimelineEvent event;

  /// Домен, в контексте которого создано событие; null — личная канва.
  final String? domainId;
}

// --- Состояние ---

class TimelineState extends Equatable {
  const TimelineState({
    required this.modelsById,
    this.ready = false,
    this.revision = 0,
  });

  /// Полный набор моделей графа: id -> модель.
  final Map<String, Model> modelsById;

  /// true после первой сборки графа (стартовый экран загрузки).
  final bool ready;

  /// Монотонный счётчик эмиссий: пересборка графа возвращает ТЕ ЖЕ
  /// инстансы моделей (Repository.getModel читает кэш хранилища), и
  /// глубокое сравнение map'ов признавало новое состояние равным —
  /// emit глушался, BlocListener молчал, канва не перестраивалась
  /// после мутаций (рескедул, создание общей задачи).
  final int revision;

  TimelineState copyWith({
    Map<String, Model>? modelsById,
    bool? ready,
    int? revision,
  }) =>
      TimelineState(
        modelsById: modelsById ?? this.modelsById,
        ready: ready ?? this.ready,
        revision: revision ?? this.revision,
      );

  @override
  List<Object?> get props => [modelsById, ready, revision];
}

class TimelineBloc extends Bloc<TimelineCommand, TimelineState> {
  TimelineBloc({required this.repository})
      : super(const TimelineState(modelsById: {})) {
    on<TimelineInit>(_onInit);
    on<TimelineRescheduled>(_onEventRescheduled);
    on<TimelineSharedTaskCreated>(_onSharedTaskCreated);
    _subscriberId = repository.addSyncListener(_onRemoteChange, (_, __) {});
  }

  final Repository repository;
  late final int _subscriberId;

  /// Счётчик эмиссий состояния (см. TimelineState.revision).
  int _revision = 0;

  /// Входящие (remote) изменения моделей графа — пересобираем.
  void _onRemoteChange(String id, dynamic value) {
    add(const TimelineInit());
  }

  /// Рекурсивный сбор графа в [out]: дети по children (с защитой от
  /// циклов), задачи TaskList — из его карты [TaskList.tasks].
  void _collect(Model model, Map<String, Model> out, int depth) {
    if (out.containsKey(model.id)) return;
    out[model.id] = model;
    if (depth > 4) return;
    final childIds = <String>[
      ...model.children.keys,
      if (model is TaskList) ...model.taskIds,
    ];
    for (final childId in childIds) {
      final child = repository.getModel<Model>(childId, _subscriberId);
      if (child != null) _collect(child, out, depth + 1);
    }
  }

  Future<void> _onInit(
      TimelineInit event, Emitter<TimelineState> emit) async {
    final models = <String, Model>{};
    try {
      final me = repository.me;
      _collect(me, models, 0);
      // Домены пользователя + их участники (для группового вида). Домены
      // приходят и через children (демо-граф), и через domainsIds.
      final domainIds = <String>{
        ...me.domainsIds,
        for (final m in models.values)
          if (m is Domain) m.id,
      };
      for (final domainId in domainIds) {
        final domain = repository.getModel<Domain>(domainId, _subscriberId);
        if (domain == null) continue;
        _collect(domain, models, 0);
        for (final participantId in domain.participantsIds) {
          if (participantId == repository.myId) continue;
          // Чужая User-модель приватна (экспонирование): в граф кладём
          // карточку из профиля участника (id + имя), он лежит в домене.
          final card = Exposition.profileCard(
              repository, domainId, participantId, _subscriberId);
          if (card != null) models[participantId] = card;
        }
      }
      if (domainIds.isNotEmpty) {
        // Сверка оригиналов и копий экспонирования (отсутствующие копии,
        // отозванные расшаривания, удалённые оригиналы) - идемпотентна,
        // один раз на вход, а не по числу доменов.
        repository.reconcileExposition();
      }
    } catch (e) {
      // Нет залогиненного пользователя (свежая установка до входа) —
      // пустой граф, экран покажет empty-state.
      alphaLog('timeline.init.failed', error: e);
    }
    emit(TimelineState(
      modelsById: models,
      ready: true,
      revision: ++_revision,
    ));
  }

  Future<void> _onEventRescheduled(
      TimelineRescheduled event, Emitter<TimelineState> emit) async {
    final model = state.modelsById[event.id];
    if (model is! Schedulable) return;
    model.timeRange = event.range;
    try {
      await repository.saveModels([model], _subscriberId);
    } catch (e) {
      // Local-first: мутация уже применена в стейте, экран не ждёт сеть.
      alphaLog('timeline.reschedule.save_failed', id: model.id, error: e);
    }
    // Пересборка: объект в map может отличаться от сохранённого.
    add(const TimelineInit());
  }

  Future<void> _onSharedTaskCreated(
      TimelineSharedTaskCreated event, Emitter<TimelineState> emit) async {
    final ev = event.event;
    final models = <Model>[ev];
    final me = state.modelsById[repository.myId];
    if (me is User) {
      me.children[ev.id] = ev.type;
      models.add(me);
    }
    if (event.domainId != null) {
      final domain = state.modelsById[event.domainId];
      if (domain is Domain) {
        domain.children[ev.id] = ev.type;
        ev.parents[domain.id] = 'Domain';
        models.add(domain);
      }
    }
    try {
      await repository.saveModels(models, _subscriberId);
    } catch (e) {
      alphaLog('timeline.shared_task.save_failed', error: e);
    }
    add(const TimelineInit());
  }

  @override
  Future<void> close() async {
    repository.removeSyncListener(_subscriberId);
    await super.close();
  }
}
