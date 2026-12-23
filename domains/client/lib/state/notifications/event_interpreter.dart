import 'package:kinnee/repository/repository.dart';

// # Интерпретатор бизнес-событий "изменились модели" (бизнес-слой).
//
// Слой реестров (внутри Repository) уведомляет об абстрактных
// [ModelsChangedEvent] (чужие изменения моделей) и ничего не знает о задачах,
// исполнителях и прочих деталях доменных моделей. Здесь, в бизнес-слое,
// решаем какие конкретные типы уведомлений порождает каждое событие.

/// Конкретное бизнес-событие, готовое к фильтрации правилами уведомлений.
class InterpretedNotificationEvent {
  const InterpretedNotificationEvent({
    required this.eventType,
    required this.subject,
    required this.actorId,
  });

  /// Тип события ('task_assigned', 'task_completed', 'task_uncompleted',
  /// ...). Код-константа, не UI-текст - локализация выполняется на UI-слое.
  final String eventType;

  /// Модель, о которой уведомляем.
  final Model subject;

  /// Кто внес изменение.
  final String actorId;
}

/// Интерпретировать абстрактное бизнес-событие "изменились модели".
/// Актор изменения всегда берется из [ModelsChangedEvent.actorId], а не из
/// поля модели-ориджинатора: модель может создать один пользователь, а
/// изменять - любой участник домена. Собственные изменения уведомлений не
/// порождают (страховка: слой реестров их уже отфильтровал).
///
/// Переходные события (выполнение false->true, снятие true->false) считаются
/// по дифу с последним виденным состоянием задачи: [lastTaskCompletion]
/// (taskId -> isCompleted) - база дифа, её двигает сам интерпретатор для
/// каждой задачи события, включая отфильтрованные собственные правки (иначе
/// после моей правки чужая сравнивалась бы с устаревшим состоянием).
/// null - переходных событий нет: задача считается ранее невыполненной,
/// событие завершения остается по-состоянию (как для созданной сразу
/// выполненной). Хранит базу дифа вызывающий (NotificationsBloc).
List<InterpretedNotificationEvent> interpretModelsChangedEvent(
  ModelsChangedEvent event, {
  required String myId,
  Map<String, bool>? lastTaskCompletion,
}) {
  final result = <InterpretedNotificationEvent>[];
  for (final model in event.changedModels.values) {
    // Маскированная копия «Занят» (экспонирование личной задачи в общий
    // домен) событием не является и базу дифа не двигает.
    if (model is Task && !model.isExpositionCopy) {
      final wasCompleted = lastTaskCompletion?[model.id] ?? false;
      lastTaskCompletion?[model.id] = model.isCompleted;
      // Чужие действия над моделями
      if (event.actorId == myId || myId.isEmpty) continue;
      if (model.executorId == myId && model.executorId.isNotEmpty) {
        result.add(InterpretedNotificationEvent(
          eventType: 'task_assigned',
          subject: model,
          actorId: event.actorId,
        ));
      } else if (!wasCompleted && model.isCompleted) {
        result.add(InterpretedNotificationEvent(
          eventType: 'task_completed',
          subject: model,
          actorId: event.actorId,
        ));
      } else if (wasCompleted && !model.isCompleted) {
        // Снятие галочки: партнёр должен узнать, что задача снова в работе.
        result.add(InterpretedNotificationEvent(
          eventType: 'task_uncompleted',
          subject: model,
          actorId: event.actorId,
        ));
      }
    }
  }
  return result;
}
