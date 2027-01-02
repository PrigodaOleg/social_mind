import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/pages/login_user_save_credentials.dart';

import 'testing/memory_local_storage.dart';

/// PR-C (RFC #010): блокирующее подтверждение на шторке сохранения
/// ID/секрета при регистрации.
void main() {
  Future<bool?> openPage(WidgetTester tester, {bool confirm = false}) async {
    bool? popped;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('ru'),
      home: _HostPage(pageBuilder: () {
        return SaveUserCredentialsPage(
          Repository(localStorage: MemoryLocalStorage()),
          User(id: 'u1', name: 'Тест'),
        );
      }, onPopped: (v) => popped = v),
    ));
    await tester.pumpAndSettle();

    final checkbox = find.byKey(UiKeys.saveCredentialsConfirmCheckbox);
    final arrow = find.byKey(UiKeys.saveCredentialsContinueButton);
    expect(checkbox, findsOneWidget);
    expect(arrow, findsOneWidget);

    if (!confirm) {
      // Без подтверждения обе кнопки продолжения заблокированы.
      expect(tester.widget<IconButton>(arrow).onPressed, isNull);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      // Предупреждение «сброс в альфе недоступен» показано.
      expect(find.textContaining('Альфа'), findsWidgets);
      return null;
    }

    await tester.tap(checkbox);
    await tester.pump();
    expect(tester.widget<IconButton>(arrow).onPressed, isNotNull);

    await tester.tap(arrow);
    await tester.pumpAndSettle();
    return popped;
  }

  testWidgets(
      'без подтверждения продолжить нельзя: предупреждение и блокировка',
      (tester) async {
    final result = await openPage(tester, confirm: false);
    expect(result, isNull);
  });

  testWidgets('после подтверждения стрелка продолжает с pop(true)',
      (tester) async {
    final result = await openPage(tester, confirm: true);
    expect(result, isTrue);
  });
}

/// Хост, пушащий страницу как маршрут: ловит результат pop.
class _HostPage extends StatefulWidget {
  const _HostPage({required this.pageBuilder, required this.onPopped});

  final SaveUserCredentialsPage Function() pageBuilder;
  final ValueChanged<bool?> onPopped;

  @override
  State<StatefulWidget> createState() => _HostPageState();
}

class _HostPageState extends State<_HostPage> {
  bool _pushed = false;

  @override
  Widget build(BuildContext context) {
    if (!_pushed) {
      _pushed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Navigator.of(context)
            .push<bool>(MaterialPageRoute<bool>(
              builder: (_) => widget.pageBuilder(),
            ))
            .then(widget.onPopped);
      });
    }
    return const SizedBox.shrink();
  }
}
