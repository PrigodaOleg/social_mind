import 'dart:async';

import 'package:uuid/uuid.dart';

import 'package:kinnee/repository/repository.dart';

// # Публикатор push-интертов: моя модель уехала в облако -> интент получателю.
//
// Архитектурное решение (13.12, взамен серверного диффа моделей): интерпретация
// бизнес-событий и получатели решаются НА КЛИЕНТЕ (тот же принцип, что в
// event_interpreter.dart), релей (domains/push-relay) - модельно-независимый
// насос: интент {targetUid, kind, title, body, data} -> правила получателя ->
// токены -> FCM/RuStore. Новые типы моделей (цели, списки покупок, чаты)
// расширяются ТОЛЬКО здесь, функцию передеплоивать не нужно.
//
// Источник событий - исходящие модели, успешно синхронизированные с удаленным
// хранилищем (Repository.addOutgoingSyncListener): интент публикуется тогда же,
// когда данные доехали до облака. Fire-and-forget: сбой записи интента не
// влияет на данные (пуш - UX, не транспорт); потерянный пуш не повторяется.
//
// Диф - зеркальный к семантике релея до переделки (state хранил то же самое):
// в памяти держим последнее отправленное состояние задач; создание с
// исполнителем и смена executorId -> task_assigned исполнителю; isCompleted
// false->true -> task_completed участникам и наблюдателям домена. Актор себе
// ничего не отправляет.
class PushIntentPublisher {
  PushIntentPublisher(this._repo) {
    _subscriberId = _repo.addOutgoingSyncListener(_onOutgoingSynced);
  }

  final Repository _repo;
  late final int _subscriberId;
  final Uuid _uuid = const Uuid();

  /// Последнее отправленное состояние задач (taskId -> {executorId,
  /// isCompleted}) - база дифа, устойчивая к частым правкам одной модели.
  final Map<String, _SyncedTaskState> _taskStates = {};

  void dispose() {
    _repo.removeOutgoingSyncListener(_subscriberId);
  }

  void _onOutgoingSynced(List<Model> models) {
    final myId = _repo.myId;
    if (myId == null || myId.isEmpty) return;
    final actorName = _userName(myId);

    for (final model in models) {
      if (model is! Task) continue;
      final prev = _taskStates[model.id];
      final wasCompleted = prev?.isCompleted ?? false;

      // Назначение: пустой executorId - снятие, уведомлений не порождает.
      // Себе - не шлем (и не запоминаем как "уведомленных" - смена на себя
      // и обратно к другому должна сработать).
      final executorId = model.executorId;
      if (executorId.isNotEmpty &&
          executorId != myId &&
          executorId != (prev?.executorId ?? '')) {
        _publish(
          targetUid: executorId,
          kind: 'task_assigned',
          title: model.title,
          body: actorName != null ? '$actorName: назначена задача' : 'Вам назначена задача',
          data: {
            'modelId': model.id,
            'domainId': _domainIdOf(model),
            'actorId': myId,
          },
        );
      }

      // Выполнение: false->true; созданная сразу выполненной - уведомляем
      // (зеркалит прежнюю семантику релея и локальный интерпретатор).
      if (!wasCompleted && model.isCompleted) {
        for (final uid in _domainAudience(model, except: myId)) {
          _publish(
            targetUid: uid,
            kind: 'task_completed',
            title: model.title,
            body: actorName != null ? '$actorName: задача выполнена' : 'Задача выполнена',
            data: {
              'modelId': model.id,
              'domainId': _domainIdOf(model),
              'actorId': myId,
            },
          );
        }
      }

      _taskStates[model.id] = _SyncedTaskState(
        executorId: executorId,
        isCompleted: model.isCompleted,
      );
    }
  }

  /// Участники и наблюдатели домена задачи, кроме [except]. Домен - по parents
  /// задачи (связь TaskList -> Domain); актор включается всегда в кандидаты,
  /// поэтому в личном домене выполненная задача уведомляет участников.
  List<String> _domainAudience(Task task, {required String except}) {
    final domainId = _domainIdOf(task);
    if (domainId.isEmpty) return const [];
    final domain = _repo.getModel<Domain>(domainId, null);
    if (domain == null) return const [];
    return {...domain.participantsIds, ...domain.observersIds}
        .where((id) => id.isNotEmpty && id != except)
        .toList();
  }

  String _domainIdOf(Task task) {
    for (final entry in task.parents.entries) {
      if (entry.value == 'Domain') return entry.key;
    }
    // Косвенная связь: задача в списке внутри домена (Task -> TaskList ->
    // Domain). Без подъёма по родителям _domainAudience пуста, и интент
    // task_completed не публикуется ни для кого (диагностика 13.12).
    for (final entry in task.parents.entries) {
      if (entry.value != 'TaskList') continue;
      final list = _repo.getModel<TaskList>(entry.key);
      if (list == null) continue;
      for (final p in list.parents.entries) {
        if (p.value == 'Domain') return p.key;
      }
    }
    return '';
  }

  String? _userName(String userId) {
    final user = _repo.getModel<User>(userId, null);
    if (user == null) return null;
    if (user.firstName.isNotEmpty || user.lastName.isNotEmpty) {
      return [user.firstName, user.lastName].where((s) => s.isNotEmpty).join(' ');
    }
    return user.name;
  }

  /// Fire-and-forget во все подключенные хранилища (релей читает свою базу -
  /// интент должен быть в каждой, как coarseRules в publishCoarseRules).
  void _publish({
    required String targetUid,
    required String kind,
    required String title,
    required String body,
    required Map<String, String> data,
  }) {
    final json = {
      'targetUid': targetUid,
      'kind': kind,
      'title': title,
      'body': body,
      'data': data,
    };
    for (final entry in _repo.connectedStorages.entries) {
      // Не ждем: пуш - не путь данных (local-first); сбой одного хранилища
      // не должен ломать остальные.
      unawaited(
        entry.value.saveRaw('push_intents/${_uuid.v4()}', json).catchError((_) => false),
      );
    }
  }
}

class _SyncedTaskState {
  const _SyncedTaskState({required this.executorId, required this.isCompleted});
  final String executorId;
  final bool isCompleted;
}
