import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/pages/login.dart';

import 'fake_local_storage.dart';

// Тот же прием, что TestRepository в repository_test.dart: репозиторий с
// заглушкой вместо Firebase-фабрики.
class _OfflineRemoteStorage extends RemoteStorage {}

class _TestRepository extends Repository {
  _TestRepository({super.localStorage}) : super(remoteStorages: {});

  @override
  late final knownRemoteStorages = <String, Function()>{
    'FirebaseRealtimeDatabase': () => _OfflineRemoteStorage(),
  };
}

void main() {
  // Шторки логина открывались через showModalBottomSheet без
  // isScrollControlled: высота ограничивалась 9/16 экрана, и на iOS (клавиатура
  // не ресайзит окно, а накрывает его) поля ввода оказывались под клавиатурой -
  // текст вводился вслепую (iPhone 8). Теперь шторка может занять экран, а
  // useSafeArea не дает ее верху заехать под вырез/статус-бар.
  //
  // Геометрия по высоте как у iPhone с вырезом: 812, статус-бар 44,
  // клавиатура 336. Ширина 800 и масштаб текста 0.75 - из-за квадратного
  // тестового шрифта (glyph = 1em): на ширине телефона и в полном масштабе
  // реальные подписи («Добавить удалённое хранилище» в выпадашке шириной до
  // 420) дают RenderFlex overflow, хотя на устройстве помещаются (iPhone 8).
  const screenW = 800.0;
  const screenH = 812.0;
  const safeTop = 44.0;
  const keyboardH = 336.0;
  const keyboardTop = screenH - keyboardH;
  const textScale = 0.75;

  Future<void> openSheet(
    WidgetTester tester,
    String button, {
    required bool keyboard,
  }) async {
    tester.view.physicalSize = const Size(screenW, screenH);
    tester.view.devicePixelRatio = 1.0;
    tester.view.padding = const FakeViewPadding(top: safeTop);
    tester.view.viewPadding = const FakeViewPadding(top: safeTop);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('ru'),
        home: LoginPage(_TestRepository(localStorage: FakeLocalStorage())),
      ),
    );
    await tester.tap(find.text(button));
    await tester.pumpAndSettle();
    if (keyboard) {
      // Как на устройстве: шторка открывается без клавиатуры, а поле с
      // autofocus поднимает ее уже после - шторка должна подстроиться.
      tester.view.viewInsets = const FakeViewPadding(bottom: keyboardH);
      await tester.pumpAndSettle();
    }
  }

  // Подписи внутри шторки: ту же подпись ищет и текст страницы логина под
  // ней, поэтому ограничиваем поиск BottomSheet.
  Finder inSheet(String text) =>
      find.descendant(of: find.byType(BottomSheet), matching: find.text(text));

  const sheets = <({String button, bool keyboard, List<String> labels})>[
    // Полей ввода нет - клавиатуры не бывает; проверяем только, что шторка
    // открывается и ее кнопка на экране.
    (
      button: 'Пустой пользователь',
      keyboard: false,
      // Задача 27: хардкод кнопки 'Save user id?' переведён в ARB, в
      // ru-локали текст кнопки совпал с заголовком шторки - оба виджета
      // теперь с этим текстом, поиск ограничен снизу (.last в getRect).
      labels: ['Сохранить ID пользователя?'],
    ),
    (
      button: 'Существующий пользователь',
      keyboard: true,
      labels: ['ID', 'Secret', 'Существующий пользователь'],
    ),
    (
      button: 'Новый пользователь',
      keyboard: true,
      labels: ['Name', 'Secret', 'Новый пользователь'],
    ),
  ];

  for (final sheet in sheets) {
    final what = sheet.keyboard ? 'above the keyboard' : 'within the screen';
    testWidgets('"${sheet.button}": sheet stays $what', (tester) async {
      await openSheet(tester, sheet.button, keyboard: sheet.keyboard);

      // Шторка не заезжает под вырез и доходит до нижнего края экрана.
      final rect = tester.getRect(find.byType(BottomSheet));
      expect(rect.top, greaterThanOrEqualTo(safeTop), reason: '$rect');
      expect(rect.bottom, moreOrLessEquals(screenH), reason: '$rect');

      final visibleBottom = sheet.keyboard ? keyboardTop : screenH;
      for (final label in sheet.labels) {
        // .last: у шторки может быть два виджета с одним текстом (заголовок
        // и кнопка «Сохранить ID пользователя?»); нижний - ближе к краю
        // клавиатуры/экрана, для геометрии он важнее.
        final labelRect = tester.getRect(inSheet(label).last);
        expect(
          labelRect.bottom,
          lessThanOrEqualTo(visibleBottom),
          reason: '"$label" уходит под клавиатуру: $labelRect',
        );
        expect(
          labelRect.top,
          greaterThanOrEqualTo(safeTop),
          reason: '"$label" заезжает под вырез: $labelRect',
        );
      }
    });
  }
}
