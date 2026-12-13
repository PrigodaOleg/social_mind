// Демо-данные таймлайна. Используются ТОЛЬКО тестами и e2e-сценариями:
// прод-экран не импортирует этот файл. Перенесено из life_timeline_screen.dart,
// чтобы реальный граф UserRepository не смешивался с тестовым сеянием.

import 'package:kinnee/repository/models/models.dart';

/// Реалистичные демо-данные: пользователь в двух доменах («Семья»,
/// «Музыкальная группа»), 3 участника со статусами, спортзал с дорогой,
/// репетиция с буфером мимо магазина, список покупок семьи.
///
/// События заполняют всю текущую неделю (Пн..Вс): сегодня - базовые ноды
/// с исходными id, остальные дни - копии с суффиксом `_d<N>`.
List<Model> buildDemoGraph(String myId) {
  final me = User(id: myId, name: 'Дима');
  final wife = User(id: 'user-anya', name: 'Аня');
  final drummer = User(id: 'user-olya', name: 'Оля');
  final guitarist = User(id: 'user-lev', name: 'Лёв');

  final family = Domain(
    id: 'domain-family',
    title: 'Семья',
    originatorId: myId,
    participantsIds: [myId, wife.id],
  );
  final band = Domain(
    id: 'domain-music',
    title: 'Музыкальная группа',
    originatorId: myId,
    participantsIds: [myId, drummer.id, guitarist.id],
  );
  me.children[family.id] = family.type;
  me.children[band.id] = band.type;

  final realNow = DateTime.now();
  final today = DateTime(realNow.year, realNow.month, realNow.day);
  final monday = today.subtract(Duration(days: today.weekday - 1));

  final models = <Model>[
    me,
    wife,
    drummer,
    guitarist,
    family,
    band,
  ];

  DateTime at(DateTime day, int hour, [int minute = 0]) =>
      DateTime(day.year, day.month, day.day, hour, minute);

  /// Сон участника на конкретную ночь.
  SleepState sleepFor(User owner, DateTime day, DateTime end, String idSuffix) {
    final s = SleepState(
      id: 'state-sleep-${owner.id}$idSuffix',
      ownerId: owner.id,
      intensity: 0.2,
      minutesAsleep: end.difference(at(day, 0)).inMinutes,
      quality: 0.8,
    );
    s.validRange = TimeRange(start: at(day, 0), end: end);
    return s;
  }

  void registerUserNode(User owner, Model node) {
    owner.children[node.id] = node.type;
  }

  // --- События недели ---
  for (var d = 0; d < 7; d++) {
    final day = monday.add(Duration(days: d));
    final isToday = day == today;
    final sfx = isToday ? '' : '_d$d';
    final isWeekend = d >= 5;

    // Сон всех участников: каждый день недели.
    final sleepMe = sleepFor(me, day, at(day, 7, 30), sfx);
    final sleepWife = sleepFor(wife, day, at(day, 7, 30), sfx);
    final sleepDrummer = sleepFor(drummer, day, at(day, 7), sfx);
    final sleepGuitarist = sleepFor(guitarist, day, at(day, 8), sfx);
    for (final (owner, sleep) in [
      (me, sleepMe),
      (wife, sleepWife),
      (drummer, sleepDrummer),
      (guitarist, sleepGuitarist),
    ]) {
      registerUserNode(owner, sleep);
      models.add(sleep);
    }
    // Сон «меня» и Ани виден в семье, участников группы - в группе.
    family.children[sleepMe.id] = sleepMe.type;
    sleepMe.parents[family.id] = 'Domain';
    family.children[sleepWife.id] = sleepWife.type;
    sleepWife.parents[family.id] = 'Domain';
    band.children[sleepMe.id] = sleepMe.type;
    sleepMe.parents[band.id] = 'Domain';
    band.children[sleepDrummer.id] = sleepDrummer.type;
    sleepDrummer.parents[band.id] = 'Domain';
    band.children[sleepGuitarist.id] = sleepGuitarist.type;
    sleepGuitarist.parents[band.id] = 'Domain';

    // Спортзал: Пн/Ср/Пт (или сегодня - базовые ноды).
    if (isToday || d == 0 || d == 2 || d == 4) {
      final gym = TimelineEvent(
        id: 'event-gym$sfx',
        title: 'Спортзал',
        originatorId: myId,
        timeRange: TimeRange(start: at(day, 8), end: at(day, 9, 30)),
        prepBuffer: TimeBuffer(
          duration: const Duration(minutes: 30),
          startGeo: const GeoPoint(lat: 55.7558, lng: 37.6173, label: 'Дом'),
          endGeo: const GeoPoint(lat: 55.7522, lng: 37.6156, label: 'Зал'),
          routeLabel: 'Дорога в зал',
        ),
        recoveryDuration: const Duration(minutes: 20),
      );
      registerUserNode(me, gym);
      models.add(gym);
    }

    // Фокус-блок: будни 11:00-13:00.
    if (isToday || !isWeekend) {
      final deepWork = TimelineEvent(
        id: 'event-deep-work$sfx',
        title: 'Фокус-блок: демо трека',
        originatorId: myId,
        timeRange: TimeRange(start: at(day, 11), end: at(day, 13)),
      );
      registerUserNode(me, deepWork);
      models.add(deepWork);
    }

    // Семейный ужин: ежедневно 17:30-18:45.
    final dinner = TimelineEvent(
      id: 'event-dinner$sfx',
      title: 'Семейный ужин',
      originatorId: myId,
      timeRange: TimeRange(start: at(day, 17, 30), end: at(day, 18, 45)),
      participantIds: [wife.id],
    );
    family.children[dinner.id] = dinner.type;
    dinner.parents[family.id] = 'Domain';
    dinner.categoryLabel = 'Семейные дела';
    registerUserNode(me, dinner);
    models.add(dinner);

    // Демо множественных коллизий (сегодня): цепочка пересечений
    // «Обед ∩ Звонок ∩ Закупка» (14:00–17:00) — проверка зон пилюль,
    // контрастной области пересечения и границ карточек по центру зон.
    if (isToday) {
      final lunch = TimelineEvent(
        id: 'event-lunch',
        title: 'Обед с Аней',
        originatorId: myId,
        timeRange: TimeRange(start: at(day, 14), end: at(day, 15, 20)),
        participantIds: [wife.id],
      );
      family.children[lunch.id] = lunch.type;
      lunch.parents[family.id] = 'Domain';
      registerUserNode(me, lunch);
      models.add(lunch);

      final producerCall = TimelineEvent(
        id: 'event-producer-call',
        title: 'Звонок с продюсером',
        originatorId: myId,
        timeRange: TimeRange(start: at(day, 15), end: at(day, 16, 20)),
      );
      band.children[producerCall.id] = producerCall.type;
      producerCall.parents[band.id] = 'Domain';
      registerUserNode(me, producerCall);
      models.add(producerCall);

      final gear = TimelineEvent(
        id: 'event-gear',
        title: 'Закупка снаряжения',
        originatorId: myId,
        timeRange: TimeRange(start: at(day, 16), end: at(day, 17)),
      );
      registerUserNode(me, gear);
      models.add(gear);
    }

    // Репетиция: Пн и Чт 19:00-21:30 (сегодня - базовая нода с буфером).
    if (isToday || d == 0 || d == 3) {
      final rehearsal = TimelineEvent(
        id: 'event-rehearsal$sfx',
        title: 'Репетиция группы',
        originatorId: myId,
        timeRange: TimeRange(start: at(day, 19), end: at(day, 21, 30)),
        prepBuffer: isToday
            ? TimeBuffer(
                duration: const Duration(minutes: 40),
                startGeo:
                    const GeoPoint(lat: 55.7558, lng: 37.6173, label: 'Дом'),
                endGeo:
                    const GeoPoint(lat: 55.7601, lng: 37.6181, label: 'Студия'),
                routeLabel: 'Дорога в студию',
              )
            : null,
        participantIds: [drummer.id, guitarist.id],
      );
      if (isToday) {
        rehearsal.notificationPolicy = NotificationPolicy(
          mode: NotificationMode.whitelistOnly,
          allowedDomainIds: {family.id},
          allowUrgentBreakthrough: true,
          digestOnFinish: true,
        );
      }
      band.children[rehearsal.id] = rehearsal.type;
      rehearsal.parents[band.id] = 'Domain';
      registerUserNode(me, rehearsal);
      models.add(rehearsal);
    }

    // Прогноз усталости на вечер (только сегодня): isPredicted=true.
    if (isToday) {
      final predictedFatigue = FatigueState(
        id: 'state-fatigue-me-predicted',
        ownerId: myId,
        intensity: 0.8,
        isPredicted: true,
        description: 'Прогноз: 2 встречи и дорога днём, репетиция вечером',
      )..validRange = TimeRange(start: at(day, 21, 30), end: at(day, 23, 59));
      registerUserNode(me, predictedFatigue);
      models.add(predictedFatigue);

      // Базовые состояния на сегодня (чипы «Энергия/Настроение/Сон»).
      final moodMe = MoodState(
        id: 'state-mood-me',
        ownerId: myId,
        intensity: 0.75,
      );
      final hungerMe = HungerState(
        id: 'state-hunger-me',
        ownerId: myId,
        intensity: 0.35,
        lastMealAt: at(day, 8, 40),
      );
      final moodWife = MoodState(
        id: 'state-mood-anya',
        ownerId: wife.id,
        intensity: 0.9,
      );
      registerUserNode(me, moodMe);
      registerUserNode(me, hungerMe);
      registerUserNode(wife, moodWife);
      family.children[moodWife.id] = moodWife.type;
      moodWife.parents[family.id] = 'Domain';
      models.addAll([moodMe, hungerMe, moodWife]);

      // Йога Ани сегодня 6:30-7:30.
      final yoga = TimelineEvent(
        id: 'event-yoga-anya',
        title: 'Йога',
        originatorId: wife.id,
        timeRange: TimeRange(start: at(day, 6, 30), end: at(day, 7, 30)),
      );
      registerUserNode(wife, yoga);
      models.add(yoga);

      // Сведение трека Оли сегодня 15:00-16:30 (чужой домен, метка).
      final mastering = TimelineEvent(
        id: 'event-mastering-olya',
        title: 'Сведение трека',
        originatorId: drummer.id,
        timeRange: TimeRange(start: at(day, 15), end: at(day, 16, 30)),
      )..categoryLabel = 'На репетиции';
      registerUserNode(drummer, mastering);
      models.add(mastering);

      // Разбор записи Оли сегодня 18:00-19:30: пересекается с ОБЩЕЙ
      // репетицией 19:00-21:30 на её нити — коллизия пилюль + шторка
      // согласования (device-фидбек «в группе разрешение сложнее —
      // согласовать со всеми участниками»).
      final breakdown = TimelineEvent(
        id: 'event-breakdown-olya',
        title: 'Разбор записи',
        originatorId: drummer.id,
        timeRange: TimeRange(start: at(day, 18), end: at(day, 19, 30)),
      );
      registerUserNode(drummer, breakdown);
      models.add(breakdown);
    }

    // Йога Ани по будням (кроме сегодня - уже добавлена).
    if (!isToday && !isWeekend) {
      final yoga = TimelineEvent(
        id: 'event-yoga-anya$sfx',
        title: 'Йога',
        originatorId: wife.id,
        timeRange: TimeRange(start: at(day, 6, 30), end: at(day, 7, 30)),
      );
      registerUserNode(wife, yoga);
      models.add(yoga);
    }
  }

  // Политика домена группы: всё открыто.
  band.notificationPolicy =
      const NotificationPolicy(mode: NotificationMode.allowAll);

  // --- Список покупок семьи (бэклог; часть задач «по пути») ---
  final groceries = TaskList(
    id: 'list-groceries',
    title: 'Покупки семьи',
  );
  final shopPoint =
      const GeoPoint(lat: 55.7580, lng: 37.6175, label: 'Супермаркет у студии');
  final bread = Task(
    id: 'task-bread',
    title: 'Хлеб',
    originatorId: myId,
  )
    ..geoPoint = shopPoint
    ..geoRadiusMeters = 300;
  final milk = Task(
    id: 'task-milk',
    title: 'Молоко',
    originatorId: myId,
  )
    ..geoPoint = shopPoint
    ..geoRadiusMeters = 300;
  final cheese = Task(
    id: 'task-cheese',
    title: 'Сыр',
    originatorId: myId,
  )
    ..geoPoint = shopPoint
    ..geoRadiusMeters = 300;
  final callGrandma = Task(
    id: 'task-grandma',
    title: 'Позвонить бабушке',
    originatorId: myId,
  );
  groceries
    ..addTask(bread)
    ..addTask(milk)
    ..addTask(cheese)
    ..addTask(callGrandma);
  me.children[groceries.id] = groceries.type;
  for (final t in [bread, milk, cheese, callGrandma]) {
    groceries.children[t.id] = t.type;
    t.parents[groceries.id] = groceries.type;
  }
  models.addAll([groceries, bread, milk, cheese, callGrandma]);

  return models;
}
