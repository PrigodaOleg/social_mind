// Выбор маршрута по тапу уведомления (UX-аудит 24, P0-1: тап -> релевантный
// экран).
//
// Маршрут строится как URI и передаётся штатному роутеру
// (AppRouterDelegate.setNewRoutePath) - ровно как join-диплинк: делегат сам
// решает холодный старт (репозиторий ещё не инициализирован) и отсутствие
// пользователя - отложенная цель (_pendingLink) применяется после
// splash-restore/логина, событие не теряется. Выбор маршрута - чистая
// функция; обратный поиск списка задач - инъекция lookup
// (Repository.ancestorIdOf, repository.dart не правится).
import 'package:kinnee/notifications/notification_payload.dart';

/// Маршрут-URI для тапа по уведомлению с [payload]; null - навигации нет
/// (прочие/неизвестные типы событий: тап просто открывает приложение,
/// стек не перестраивается).
///
/// [taskListId] - известный к моменту тапа id списка задач (из payload или
/// обратного поиска предка): с ним - список задач (`/tasklist/<id>`), без -
/// '/tasklists' (все списки задач - ближайший осмысленный экран; рендерится
/// и до загрузки моделей).
///
/// id задачи доносится query-параметром `highlightTaskId`: делегат
/// раскладывает query-параметры в аргументы страницы (см.
/// AppRouterDelegate._entryFromUri), страница списка задач подсвечивает её
/// тайл (шаг 36). Даже если списка ещё нет на устройстве получателя,
/// страница честно показывает состояние «подтянется при синке» и
/// наполняется, когда данные доедут.
Uri? notificationTapRouteUri(NotificationPayload? payload, {required String taskListId}) {
  if (payload == null || !notificationTapTaskEventTypes.contains(payload.type)) {
    return null;
  }
  if (taskListId.isNotEmpty) {
    final queryParameters = <String, String>{
      if (payload.modelId.isNotEmpty) highlightTaskIdQueryParam: payload.modelId,
    };
    return Uri(
      path: '/tasklist/$taskListId',
      // Пустой queryParameters оставил бы хвост '?' (мусор в адресной строке
      // и в аргументах страницы) - без подсветки параметр не передаётся вовсе.
      queryParameters: queryParameters.isEmpty ? null : queryParameters,
    );
  }
  return Uri(path: '/tasklists');
}

/// Query-параметр маршрута с id задачи для подсветки тайла; имя совпадает с
/// именованным аргументом [TaskListPage.highlightTaskId] (делегат передаёт
/// query-параметры в конструктор страницы как именованные аргументы).
const highlightTaskIdQueryParam = 'highlightTaskId';

/// Полный разбор payload уведомления в маршрут. Если в payload нет готового
/// taskListId, список ищется обратным поиском предка по задаче -
/// [taskListLookup] (`Repository.ancestorIdOf<TaskList>`; инъекция - чтобы
/// разбор оставался чистым и тестируемым без репозитория). Любая ошибка
/// lookup (репозиторий ещё не готов, модель не подгружена, фоновая
/// изоляция) даёт fallback '/tasklists' - тап не роняется.
Uri? resolveNotificationTapRoute(
  String? rawPayload, {
  String? Function(String taskId)? taskListLookup,
}) {
  final payload = parseNotificationPayload(rawPayload);
  var taskListId = payload?.taskListId ?? '';
  if (taskListId.isEmpty && payload != null && payload.modelId.isNotEmpty) {
    try {
      taskListId = taskListLookup?.call(payload.modelId) ?? '';
    } catch (_) {
      taskListId = '';
    }
  }
  return notificationTapRouteUri(payload, taskListId: taskListId);
}
