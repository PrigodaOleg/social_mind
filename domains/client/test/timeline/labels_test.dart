import 'dart:async';
import 'dart:ui' as ui;
import 'dart:typed_data';

import 'package:closers/local_storage/local_storage.dart';
import 'package:closers/repository/models/models.dart';
import 'package:closers/repository/repository.dart';
import 'package:closers/timeline/collision_layout.dart';
import 'package:closers/timeline/coordinate_mapper.dart';
import 'package:closers/timeline/schedule_engine.dart';
import 'package:closers/ui/l10n/app_localizations.dart';
import 'package:closers/ui/timeline/life_timeline_screen.dart';
import 'package:closers/ui/timeline/timeline_painters.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _EmptyLocalStorage extends LocalStorage {
  @override
  Future<void> init() async {}
  @override
  String? getUserId() => null;
  @override
  Future<void> setUserId(String id) async {}
  @override
  String? getOperational(String key) => null;
  @override
  Future<void> setOperational(String key, String value) async {}
  @override
  Uint8List? getImage(String id) => null;
  @override
  Future<void> storeImage(String id, Uint8List imageBytes) async {}
  @override
  dynamic getOpItem(String id) => null;
  @override
  Future<void> storeOpItem(String id, dynamic item) async {}
  @override
  Model? getItem({required String id}) => null;
  @override
  Future<void> storeItem(dynamic item) => super.storeItem(item);
  @override
  Future<void> deleteItem(String id) => super.deleteItem(id);
}

class FakeRepository extends Repository {
  FakeRepository(User meUser)
      : super(localStorage: _EmptyLocalStorage(), remoteStorages: const {}) {
    me = meUser;
  }
}

/// Часовой пейнтер личной канвы (boundary-метки) и осевой пейнтер
/// (метки пилюль) текущего дня.
(HoursPainter?, LifeAxisPainter?) _painters(WidgetTester tester) {
  HoursPainter? hours;
  LifeAxisPainter? axis;
  for (final p in tester.widgetList<CustomPaint>(find.byType(CustomPaint))) {
    if (p.painter is HoursPainter) hours = p.painter as HoursPainter;
    if (p.painter is LifeAxisPainter) axis = p.painter as LifeAxisPainter;
  }
  return (hours, axis);
}

void main() {
  testWidgets('метки Сжатого: конец дня «00:00» виден у низа контента',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final repo = FakeRepository(User(id: 'me', name: 'Дима'));
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SafeArea(child: LifeTimelineView(repository: repo)),
      ),
    ));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    final (hours, _) = _painters(tester);
    expect(hours, isNotNull);
    expect(hours!.boundaryLabels, isNotEmpty,
        reason: 'в Сжатом есть boundary-метки');
    final limit = hours.paintLimit;
    expect(limit, isNotNull);

    // Прежде осевые boundary-метки рисовались по СЕТКЕ маппера: позиция
    // конца суток была ниже контентного низа, paintLimit её обрезал —
    // день «заканчивался в 21:30 вместо 00:00» (device-фидбек). Теперь
    // финальная «00:00» клампится к низу контента и видна.
    final endLabels = hours.boundaryLabels
        .where((l) => l.text == '00:00')
        .toList()
      ..sort((a, b) => a.y.compareTo(b.y));
    expect(endLabels.last.y, closeTo(limit!, 1.0),
        reason: 'метка конца дня сидит на нижней границе контента, '
            'а не за paintLimit');
  });

  testWidgets('метки Сжатого: осевые и пилюльные метки не дублируют текст',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final repo = FakeRepository(User(id: 'me', name: 'Дима'));
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SafeArea(child: LifeTimelineView(repository: repo)),
      ),
    ));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    final (hours, axis) = _painters(tester);
    expect(hours, isNotNull);
    expect(axis, isNotNull);

    // Прежде осевые boundary-метки считались по сетке маппера, а пилюли
    // рисованы в УПАКОВАННЫХ позициях: дедуп расходился, и осевая «19:00»
    // рисовалась на сеточном месте ниже пилюли репетиции, которая
    // заканчивается в 21:30 (device-фидбек «после репетиции метка 19:00»).
    // Теперь осевые метки берут упакованные позиции: текст момента
    // времени показывается ровно в одном месте.
    final pillTexts =
        (axis!.timeLabels ?? const []).map((l) => l.text).toSet();
    for (final label in hours!.boundaryLabels) {
      expect(pillTexts.contains(label.text), isFalse,
          reason: 'текст «${label.text}» показан и осью (@${label.y}), '
              'и меткой пилюли — момент времени задвоен');
    }
  });

  test('линия «сейчас» Сжатого: внутри события — по нарисованной пилюле',
      () {
    final day = DateTime(2026, 12, 4);
    final mapper = TimelineCoordinateMapper(
      mode: TimelineScaleMode.compressed,
      dayStart: day,
      pxPerHour: 40,
      compressible: [
        TimeRange(start: DateTime(2026, 12, 4, 0), end: DateTime(2026, 12, 4, 7, 30)),
        TimeRange(start: DateTime(2026, 12, 4, 21, 30), end: DateTime(2026, 12, 5, 0)),
      ],
    );
    // Событие 19:00–21:30, нарисовано в упакованном спане [692, 748]
    // (сетка маппера дала бы другие координаты после упаковки).
    const span = (top: 692.0, bottom: 748.0);
    final event = TimeRange(
      start: day.add(const Duration(hours: 19)),
      end: day.add(const Duration(hours: 21, minutes: 30)),
    );
    // 20:06 — 43% внутрь события: интерполяция по спану пилюли.
    final inside = day
        .add(const Duration(hours: 20, minutes: 6));
    final y = packedNowY(
      inside,
      eventRanges: [event],
      pillSpans: [span],
      freeCards: const [],
      mapper: mapper,
    );
    expect(y, closeTo(692 + (748 - 692) * 66.0 / 150.0, 0.5),
        reason: 'линия «сейчас» едет по УПАКОВАННОМУ спану пилюли, '
            'а не по сетке маппера (device-фидбек: линия на 19:46 '
            'стояла на позиции ~18:45)');
    // Вне событий и free-карточек (сон 22:30) — сетка маппера.
    final inSleep = day.add(const Duration(hours: 22, minutes: 30));
    expect(
      packedNowY(
        inSleep,
        eventRanges: [event],
        pillSpans: [span],
        freeCards: const [],
        mapper: mapper,
      ),
      mapper.yFor(inSleep),
    );
  });

  test('линия «сейчас» Сжатого: внутри free-карточки — по её границам',
      () {
    final day = DateTime(2026, 12, 4);
    final mapper = TimelineCoordinateMapper(
      mode: TimelineScaleMode.compressed,
      dayStart: day,
      pxPerHour: 40,
    );
    final range = TimeRange(
      start: day.add(const Duration(hours: 9, minutes: 50)),
      end: day.add(const Duration(hours: 11)),
    );
    final y = packedNowY(
      day.add(const Duration(hours: 10, minutes: 16)),
      eventRanges: const [],
      pillSpans: const [],
      freeCards: [(range, 300.0, 56.0)],
      mapper: mapper,
    );
    // 10:16 — 38.7% внутрь интервала 09:50–11:00.
    expect(y, closeTo(300 + 56 * 26.0 / 70.0, 0.5));
  });

  test('форма зоны — честное пересечение реальных капсул (разных ширин)',
      () {
    // Prep-коллизия «Дорога в студию»: пилюля 30px ∩ prep-капсула 24px.
    // Прежняя линза ОДИНАКОВЫХ капсул при 24×24 вырождалась в идеальный
    // КРУГ (device-фидбек), а синтетика не совпадала с капсулами
    // пиксель-в-пиксель — выглядывали каёмки. Честное пересечение RRect
    // капсул даёт веретено шириной УЗКОЙ капсулы.
    const zoneRect = Rect.fromLTWH(0, 0, 24, 24);
    // Событие: капсула 30px (радиус 16 → стадион 15), центр x=12,
    // y ∈ [-30, 24] (низ пилюли на верхней границе зоны).
    final eventPill = RRect.fromRectAndRadius(
      const Rect.fromLTWH(-3, -30, 30, 54),
      const Radius.circular(16),
    );
    // Prep: капсула 24px (радиус 12), y ∈ [0, 30] (верх на границе зоны).
    final prepPill = RRect.fromRectAndRadius(
      const Rect.fromLTWH(0, 0, 24, 30),
      const Radius.circular(12),
    );
    final path = collisionZonePath(zoneRect, [eventPill, prepPill]);
    final bounds = path.getBounds();
    // Пересечение = зона 24×24 (не круг: у круга те же bounds, поэтому
    // ниже проверяется ФОРМА — вершина и бока).
    expect(bounds.left, closeTo(0, 0.01));
    expect(bounds.top, closeTo(0, 0.01));
    expect(bounds.width, closeTo(24, 0.01));
    expect(bounds.height, closeTo(24, 0.01));
    // Вершина линзы (центр, верх) принадлежит пути; углы — нет (дуги).
    expect(path.contains(const Offset(12, 0.5)), isTrue);
    expect(path.contains(const Offset(12, 23.5)), isTrue,
        reason: 'нижняя вершина — на середине ширины, не срезана');
    expect(path.contains(const Offset(0.5, 12)), isTrue,
        reason: 'бок линзы доходит до края зоны (prep-капсула — самая '
            'узкая, её бока = бока зоны)');
    expect(path.contains(const Offset(1, 1)), isFalse,
        reason: 'углы зоны не покрыты — там дуги капсул, а не круг');
    // Зона НЕ должна вылезать за узкую prep-капсулу по горизонтали.
    expect(path.contains(const Offset(23.5, 12)), isTrue);
  });

  test('collisionZonePath: одиночная капсула — fallback-линза, не перекраска',
      () {
    // Без пары пересечение не строится: одиночная капсула НЕ перекрашивается
    // цветом зоны целиком — рисуется страховочная линза зоны.
    const zoneRect = Rect.fromLTWH(0, 0, 24, 24);
    final lone = RRect.fromRectAndRadius(
      const Rect.fromLTWH(-30, -100, 30, 300),
      const Radius.circular(16),
    );
    final path = collisionZonePath(zoneRect, [lone]);
    final bounds = path.getBounds();
    expect(bounds.width, closeTo(24, 0.01),
        reason: 'fallback-линза ограничена шириной зоны');
    expect(path.contains(const Offset(12, 12)), isTrue);
  });

  test('слайд дня: пробег = шов (склейка при отпускании живого драга)',
      () {
    // Отпускание живого драга (упор за нижнюю границу, Сжатый):
    // шов = outHeight − slideFrom мал (вьюпорт больше), но travel == шов —
    // иначе въезжающая канва стартует за экраном, сосед исчезает у шва и
    // переезжает с края («резкое появление страницы», device-фидбек).
    final next = daySheetSlideGeometry(
      motion: 1,
      slideFrom: 74.0, // rubber-band за границей
      outHeight: 814.0,
      inHeight: 780.0,
      viewportH: 800,
    );
    expect(next.travel, closeTo(814.0 - 74.0, 0.001),
        reason: 'пробег = шов: в t=0 въезжающая стоит на шве уходящей');
    expect(next.inStart, next.travel);
    // motion < 0: шов = inHeight + slideFrom (slideFrom отрицательный за
    // верхней границей).
    final prev = daySheetSlideGeometry(
      motion: -1,
      slideFrom: -50.0,
      outHeight: 814.0,
      inHeight: 780.0,
      viewportH: 800,
    );
    expect(prev.travel, closeTo(780.0 - 50.0, 0.001));
    expect(prev.inStart, -prev.travel);
  });

  test('слайд дня: фаза 2 для короткой въезжающей (motion<0)', () {
    // Новая страница 380px, вьюпорт 600: после фазы 1 верх новой у верха
    // (offset 0 — весь день у верха), видимый ниже шва хвост старой
    // уезжает вниз на travel2 = 600 − 380 = 220 (device-фидбек «часть
    // старой страницы плавно уезжает вниз»).
    final short = daySheetSlideGeometry(
      motion: -1,
      slideFrom: -40.0,
      outHeight: 814.0,
      inHeight: 380.0,
      viewportH: 600,
    );
    expect(short.travel, closeTo(380.0 - 40.0, 0.001));
    expect(short.travel2, closeTo(600.0 - 380.0, 0.001),
        reason: 'хвост старой уезжает ровно за нижний край');
    // Длинная въезжающая (720 > 600): низ примагничен к низу —
    // фаза 2 не нужна.
    final long = daySheetSlideGeometry(
      motion: -1,
      slideFrom: -40.0,
      outHeight: 814.0,
      inHeight: 720.0,
      viewportH: 600,
    );
    expect(long.travel2, 0.0);
  });

  test('нить состояния: пунктир от «сейчас» вниз, факт выше — сплошной', () async {
  // device-фидбек: будущее неизвестно (только прогноз по статусам) —
  // ниже «сейчас» нить рисуется пунктиром (штрих 5px, зазор 4px),
  // выше — сплошная. Проверка пикселями: в зазоре пунктира прозрачность.
  const pxPerHour = 30.0;
  final dayStart = DateTime(2026, 12, 7);
  final now = dayStart.add(const Duration(hours: 6));
  const widthFree = 5.0;
  final painter = LifeAxisPainter(
    dayStart: dayStart,
    pxPerHour: pxPerHour,
    slots: [
      TimelineSlot.empty(
        TimeRange(start: dayStart, end: dayStart.add(const Duration(hours: 24))),
      ),
    ],
    threadStops: [
      for (var h = 0; h <= 24; h++)
        ThreadStop(h, const Color(0xFF30D158)),
    ],
    widthFree: widthFree,
    widthBusy: widthFree,
    nowMoment: now,
  );
  const w = 100, h = 720;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  painter.paint(canvas, Size(w.toDouble(), h.toDouble()));
  final image = await recorder.endRecording().toImage(w, h);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final px = data!.buffer.asUint32List();
  int alphaAt(int x, int y) => px[y * w + x] >>> 24;

  // Факт (выше «сейчас»): сплошная нить — alpha > 0 и в зазоре, и в штрихе.
  expect(alphaAt(TimelineGeometry.axisX.round(), 100), greaterThan(0),
      reason: 'факт: сплошная нить');
  // Прогноз: штрих (0..5px от nowY) закрашен...
  expect(alphaAt(TimelineGeometry.axisX.round(), 6 * 30 + 2), greaterThan(0),
      reason: 'прогноз: штрих пунктира закрашен');
  // ...а зазор (5..9px от nowY) — прозрачен.
  expect(alphaAt(TimelineGeometry.axisX.round(), 6 * 30 + 7), 0,
      reason: 'прогноз: зазор пунктира прозрачен');
});

  test('групповая нить: пилюля события рисуется по layoutForRange (упаковка), '
      'не по сетке', () async {
    // device-фидбек «карточки не выровнены по пилюлям»: нить рисовала капсулы
    // по сетке mapper.yFor, а карточки выбранного — по упакованным
    // layoutForRange. Проверка пикселями: в Сжатом с оверрайдом упаковщика
    // пилюля стоит на УПАКОВАННОЙ позиции.
    final day = DateTime(2026, 12, 7);
    final mapper = TimelineCoordinateMapper(
      mode: TimelineScaleMode.compressed,
      dayStart: day,
      pxPerHour: 40,
      compressible: [
        TimeRange(start: day, end: day.add(const Duration(hours: 7))),
      ],
    );
    final event = TimeRange(
      start: day.add(const Duration(hours: 9)),
      end: day.add(const Duration(hours: 10, minutes: 30)),
    );
    final gridTop = mapper.yFor(event.start);
    // Упаковщик сдвинул пилюлю сильно ниже сетки (последовательная упаковка).
    const packedTop = 500.0;
    final packed = mapper.withLayoutOverrides({
      TimelineCoordinateMapper.keyForRange(CompressOrigin.event, event):
          const TimelineBlockLayout(top: packedTop, height: 30),
    });
    const pillColor = Color(0xFF7C5CFF);
    final painter = ParticipantThreadPainter(
      dayStart: day,
      pxPerHour: 40,
      stops: [
        for (var h = 0; h <= 24; h++) ThreadStop(h, const Color(0xFF30D158)),
      ],
      capsules: [(event, pillColor, false, 'event-1')],
      mapper: packed,
      columnCenterX: 16,
      widthFree: 5,
      widthBusy: 9,
      pillWidth: TimelineGeometry.pillWidth,
      maskedColor: Colors.grey,
    );
    const w = 32, h = 800;
    final recorder = ui.PictureRecorder();
    painter.paint(Canvas(recorder), Size(w.toDouble(), h.toDouble()));
    final image = await recorder.endRecording().toImage(w, h);
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final px = data!.buffer.asUint32List();
    // rawRgba + little-endian → слово ABGR; сравниваем поканально.
    final pillWord = px[(packedTop.round() + 2) * w + 16];
    expect((pillWord >> 16) & 0xFF, 0xFF, reason: 'B-канал цвета 0x7C5CFF');
    expect((pillWord >> 8) & 0xFF, 0x5C, reason: 'G-канал цвета 0x7C5CFF');
    expect(pillWord & 0xFF, 0x7C, reason: 'R-канал цвета 0x7C5CFF');
    expect(px[(gridTop.round() + 2) * w + 16], isNot(pillWord),
        reason: 'на сеточной позиции пилюли больше нет: рассинхрон '
            'с карточками устранён');
  });

  test('иконка пилюли спускается ниже зоны коллизии (личный и групповой '
      'пейнтеры — общий pillIconCenterY)', () {
    const top = 100.0;
    const height = 60.0;
    // Без зон: центр головки (pillMinHeight/2 от верха).
    expect(pillIconCenterY(top: top, height: height, zones: const []),
        closeTo(top + TimelineGeometry.pillMinHeight / 2, 0.01));
    // Зона пересекает головку: иконка спускается ниже нижней границы зоны.
    const zone = CollisionZone(
      top: 110,
      bottom: 130,
      width: 30,
      color: Color(0xFFFF0000),
    );
    final y = pillIconCenterY(
      top: top,
      height: height,
      zones: [zone],
    );
    expect(y, greaterThanOrEqualTo(zone.bottom + 0.01),
        reason: 'головка с иконкой не попадает в зону пересечения');
    // Кламп: короткая пилюля — иконка не вылезает за нижнюю границу.
    final clamped = pillIconCenterY(top: top, height: 30, zones: [zone]);
    expect(clamped, lessThanOrEqualTo(top + 30 - 13 + 0.01));
  });

  testWidgets('метки Шкалы: «00:00» конца суток видна, колонка монотонна '
      '(device-фидбек «пропала последняя метка 00:00»)', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final repo = FakeRepository(User(id: 'me', name: 'Дима'));
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SafeArea(child: LifeTimelineView(repository: repo)),
      ),
    ));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    // Пятница (d=4): спортзал, фокус-блок, ужин + свободный слот до 00:00.
    final n = DateTime.now();
    final monday =
        DateTime(n.year, n.month, n.day).subtract(Duration(days: n.weekday - 1));
    final state = tester.state(find.byType(LifeTimelineView)) as dynamic;
    state.debugSetViewedDay(monday.add(const Duration(days: 4)));
    for (var k = 0; k < 6; k++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // В Шкалу: двумя шагами, как в существующих тестах (порог накопительный).
    state.debugApplyPinchScale(1.1);
    state.debugApplyPinchScale(1.3);
    for (var k = 0; k < 6; k++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    // Раньше boundary-канал Шкалы строился из ПУСТОГО списка нарисованных
    // границ (часовые рисует сетка HoursPainter): колонка оставалась без
    // «00:00» конца суток и без подавления часовых. Теперь осевые Шкалы —
    // сам цикл h<=24, и «00:00» клампится к низу контента.
    final hoursPainters = <HoursPainter>[];
    for (final p in tester.widgetList<CustomPaint>(find.byType(CustomPaint))) {
      if (p.painter is HoursPainter) hoursPainters.add(p.painter as HoursPainter);
    }
    expect(hoursPainters, isNotEmpty);
    hoursPainters.sort((a, b) =>
        b.boundaryLabels.length.compareTo(a.boundaryLabels.length));
    final hours = hoursPainters.first;
    final limit = hours.paintLimit;
    expect(limit, isNotNull);
    final endLabels = hours.boundaryLabels
        .where((l) => l.text == '00:00')
        .toList()
      ..sort((a, b) => a.y.compareTo(b.y));
    expect(endLabels.length, greaterThanOrEqualTo(2),
        reason: '«00:00» начало и конец суток');
    expect(endLabels.last.y, closeTo(limit!, 1.0),
        reason: 'метка конца суток сидит на нижней границе контента');
    // Колонка монотонна по Y (без сортировки: часы по порядку).
    final labels = hours.boundaryLabels;
    for (var i = 1; i < labels.length; i++) {
      expect(labels[i].y, greaterThanOrEqualTo(labels[i - 1].y - 0.5),
          reason: '${labels[i - 1].text} должно быть не ниже ${labels[i].text}');
    }
  });
}
