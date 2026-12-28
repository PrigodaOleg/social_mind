import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/pages/invitation.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';

import 'fake_local_storage.dart';
import 'invitation_feedback_test.dart';

void main() {
  // Виджет-тесты с подписями: на тестовом шрифте тексты шире - рабочая
  // пара из login_sheet_keyboard_test: экран 800 + textScale 0.75.
  Future<void> pumpPage(WidgetTester tester, Repository repo) async {
    tester.platformDispatcher.textScaleFactorTestValue = 0.75;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: InvitationPage(repo),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('incoming list: names, statuses and per-item buttons (P0-9)', (tester) async {
    final storage = FakeLocalStorage();
    final remote = ControllableRemoteStorage();
    final r = Repository(localStorage: storage, remoteStorages: {'rs': remote});
    Repository.instance = r;
    storage.storedModels['me'] = User(id: 'me', name: 'Me', storageKey: 'rs');
    r.myId = 'me';

    final inv1 = Invitation(
      id: 'inv1',
      originatorId: 'user2',
      inviteeId: 'me',
      title: 'Знакомство с Alice',
    );
    final inv2 = Invitation(
      id: 'inv2',
      originatorId: 'user3',
      inviteeId: 'me',
      title: 'Знакомство с Bob',
    );
    await remote.saveRaw('invitations/by-user/me/inv1', inv1.toJson());
    await remote.saveRaw('invitations/by-user/me/inv2', inv2.toJson());

    await pumpPage(tester, r);

    // Список входящих с именами отправителей (из me.name отправителя).
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('Pending'), findsNWidgets(2));
    // Решение по одному: у каждой карточки свои кнопки, «принять всё» нет.
    expect(find.widgetWithText(ElevatedButton, 'Accept'), findsNWidgets(2));
    expect(find.text('Decline'), findsNWidgets(2));
    expect(find.text('Accept incoming acquaintances'), findsNothing);
  });

  testWidgets('accept one: status changes in place, second stays pending (P1-16)', (tester) async {
    final storage = FakeLocalStorage();
    final remote = ControllableRemoteStorage();
    final r = Repository(localStorage: storage, remoteStorages: {'rs': remote});
    Repository.instance = r;
    storage.storedModels['me'] = User(id: 'me', name: 'Me', storageKey: 'rs');
    r.myId = 'me';
    remote.lastModels['user2'] = User(id: 'user2', name: 'Alice');

    final inv1 = Invitation(
      id: 'inv1',
      originatorId: 'user2',
      inviteeId: 'me',
      title: 'Знакомство с Alice',
    );
    await remote.saveRaw('invitations/by-user/me/inv1', inv1.toJson());

    await pumpPage(tester, r);
    expect(find.text('Pending'), findsOneWidget);

    await tester.tap(find.widgetWithText(ElevatedButton, 'Accept'));
    await tester.pumpAndSettle();

    // Обратная связь тапа (P1-16, канон #190): обработанная карточка
    // уходит из «Входящих» (accepted - история решений).
    expect(find.text('Accepted'), findsNothing);
    // Единственный оставшийся «Pending» - не входящее, а новое исходящее:
    // accept создал домен и отправил партнёру domainJoin (он виден в
    // «Исходящих» со своим статусом).
    expect(find.text('Pending'), findsOneWidget);
    // Кнопки решения исчезли - решение принято.
    expect(find.widgetWithText(ElevatedButton, 'Accept'), findsNothing);
  });

  testWidgets('send outcome: Sent after server-confirmed write (P0-8)', (tester) async {
    final storage = FakeLocalStorage();
    final remote = ControllableRemoteStorage();
    final r = Repository(localStorage: storage, remoteStorages: {'rs': remote});
    Repository.instance = r;
    storage.storedModels['me'] = User(id: 'me', name: 'Me', storageKey: 'rs');
    r.myId = 'me';
    remote.lastModels[testInitiatorId] = User(id: testInitiatorId, name: 'Alice');

    await pumpPage(tester, r);

    final qr = buildAcquaintanceQrUrl(userId: testInitiatorId, name: 'Alice', storageKey: 'rs');
    await tester.enterText(find.byType(TextField), qr);
    await tester.tap(find.widgetWithText(ElevatedButton, 'Send acquaintance'));
    await tester.pumpAndSettle();

    expect(find.text('Sent'), findsOneWidget);
    expect(find.text('Not sent: no network. Try again'), findsNothing);
    // Введенные данные не очищены - повторная попытка возможна.
    expect(find.text(qr), findsOneWidget);
    // Исходящие: отправленное приглашение видно со статусом pending;
    // имя получателя - из контакта, созданного при отправке (имя из QR).
    expect(find.text('Outgoing invitations'), findsOneWidget);
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Pending'), findsOneWidget);
  });

  testWidgets('offline send: honest failure text, form data kept (P0-8)', (tester) async {
    final storage = FakeLocalStorage();
    final remote = ControllableRemoteStorage()
      ..ready = false
      ..saveRawResult = false;
    final r = Repository(localStorage: storage, remoteStorages: {'rs': remote});
    Repository.instance = r;
    storage.storedModels['me'] = User(id: 'me', name: 'Me', storageKey: 'rs');
    r.myId = 'me';

    await pumpPage(tester, r);

    final qr = buildAcquaintanceQrUrl(userId: testInitiatorId, name: 'Alice', storageKey: 'rs');
    await tester.enterText(find.byType(TextField), qr);
    await tester.tap(find.widgetWithText(ElevatedButton, 'Send acquaintance'));
    await tester.pumpAndSettle();

    expect(find.text('Not sent: no network. Try again'), findsOneWidget);
    expect(find.text('Sent'), findsNothing);
  });

  testWidgets('offline incoming load shows failure text, not "No incoming" (P0-8 class)', (tester) async {
    final storage = FakeLocalStorage();
    final remote = ControllableRemoteStorage()..ready = false;
    final r = Repository(localStorage: storage, remoteStorages: {'rs': remote});
    Repository.instance = r;
    storage.storedModels['me'] = User(id: 'me', name: 'Me', storageKey: 'rs');
    r.myId = 'me';

    await pumpPage(tester, r);

    expect(find.text("Couldn't load incoming invitations. Try again"), findsOneWidget);
    expect(find.text('No incoming invitations'), findsNothing);
  });

  testWidgets('auto-refresh: copy appears after transport is ready, no manual refresh (#190)', (tester) async {
    final storage = FakeLocalStorage();
    final remote = ControllableRemoteStorage()..ready = false;
    final r = Repository(localStorage: storage, remoteStorages: {'rs': remote});
    Repository.instance = r;
    storage.storedModels['me'] = User(id: 'me', name: 'Me', storageKey: 'rs');
    r.myId = 'me';

    await pumpPage(tester, r);
    // Окно неготовности (гонка логина): честный баннер неудачи.
    expect(find.text("Couldn't load incoming invitations. Try again"), findsOneWidget);

    // Партнёр записал приглашение; транспорт поднялся (событие соединения).
    // «Обновить» не нажимаем - карточка появляется сама.
    final invite = Invitation(
      id: 'inv190',
      originatorId: 'user2',
      inviteeId: 'me',
      title: 'Знакомство с Alice',
    );
    await remote.saveRaw('invitations/by-user/me/inv190', invite.toJson());
    remote.ready = true;
    remote.connectionController.add(true);
    await tester.pumpAndSettle();

    expect(find.text('Alice'), findsOneWidget);
    expect(find.text("Couldn't load incoming invitations. Try again"), findsNothing);
    expect(find.text('No incoming invitations'), findsNothing);
  });

  testWidgets('invalid QR typed into the field shows the localized snackbar', (tester) async {
    final storage = FakeLocalStorage();
    final r = Repository(localStorage: storage, remoteStorages: {'rs': ControllableRemoteStorage()});
    Repository.instance = r;
    storage.storedModels['me'] = User(id: 'me', name: 'Me', storageKey: 'rs');
    r.myId = 'me';

    await pumpPage(tester, r);

    await tester.enterText(find.byType(TextField), 'not a qr payload');
    await tester.tap(find.widgetWithText(ElevatedButton, 'Send acquaintance'));
    await tester.pumpAndSettle();

    expect(find.text('QR code is not recognized'), findsOneWidget);
    // Прогнать таймер SnackBar, чтобы не оставить их висеть.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('incoming domain join: honest shared-domain card, not acquaintance', (tester) async {
    final storage = FakeLocalStorage();
    final remote = ControllableRemoteStorage();
    final r = Repository(localStorage: storage, remoteStorages: {'rs': remote});
    Repository.instance = r;
    final me = User(id: 'me', name: 'Me', storageKey: 'rs');
    // Контакт создателя домена записан при отправке знакомства - его имя
    // попадает в тело карточки.
    me.children['cl1'] = 'ContactList';
    storage.storedModels['me'] = me;
    storage.storedModels['cl1'] = ContactList(id: 'cl1', originatorId: 'me', contactList: ['c1']);
    storage.storedModels['c1'] = Contact(id: 'c1', userId: 'user2', name: 'Alice');
    r.myId = 'me';

    final join = Invitation(
      id: 'join1',
      originatorId: 'user2',
      inviteeId: 'me',
      invitationType: InvitationType.domainJoin,
      domainId: 'domain1',
      title: 'Приглашение в домен Me',
    );
    await remote.saveRaw('invitations/by-user/me/join1', join.toJson());

    await pumpPage(tester, r);

    // Карточка читается как вход в общий домен, а не новое знакомство.
    expect(find.text('Joining a shared domain'), findsOneWidget);
    // Имя домена видно (строка с заголовком приглашения).
    expect(find.text('Приглашение в домен Me'), findsOneWidget);
    // В теле - кто создал и что произойдет при принятии.
    expect(find.textContaining('Alice invites you to join a shared domain'), findsOneWidget);
    // Решение по одному: кнопки на месте.
    expect(find.widgetWithText(ElevatedButton, 'Accept'), findsOneWidget);
    expect(find.text('Decline'), findsOneWidget);
  });

  testWidgets('incoming domain join without contact: body without creator name', (tester) async {
    final storage = FakeLocalStorage();
    final remote = ControllableRemoteStorage();
    final r = Repository(localStorage: storage, remoteStorages: {'rs': remote});
    Repository.instance = r;
    storage.storedModels['me'] = User(id: 'me', name: 'Me', storageKey: 'rs');
    r.myId = 'me';

    final join = Invitation(
      id: 'join1',
      originatorId: 'stranger',
      inviteeId: 'me',
      invitationType: InvitationType.domainJoin,
      domainId: 'domain1',
      title: 'Приглашение в домен Me',
    );
    await remote.saveRaw('invitations/by-user/me/join1', join.toJson());

    await pumpPage(tester, r);

    // Контакта нет - формулировка без имени, карточка остается честной.
    expect(find.text('Joining a shared domain'), findsOneWidget);
    expect(find.textContaining('you are invited to join a shared domain'), findsOneWidget);
  });

  testWidgets('domain invite card: approved - кнопки решения, группа и пригласивший (шаг 30)', (tester) async {
    final storage = FakeLocalStorage();
    final remote = ControllableRemoteStorage();
    final r = Repository(localStorage: storage, remoteStorages: {'rs': remote});
    Repository.instance = r;
    storage.storedModels['me'] = User(id: 'me', name: 'Me', storageKey: 'rs');
    r.myId = 'me';

    // Новая форма записи (шаг 30): title - имя домена, description -
    // имя пригласившего; приглашение уже одобрено группой (approved).
    final invite = Invitation(
      id: 'inv9',
      originatorId: 'user2',
      inviteeId: 'me',
      invitationType: InvitationType.domainJoin,
      status: InvitationStatus.approved,
      title: 'Family',
      description: 'Alice',
      inviteeName: 'Me',
    );
    await remote.saveRaw('invitations/by-user/me/inv9', invite.toJson());

    await pumpPage(tester, r);

    // Заголовок новой формы: префикс собирает читающая сторона (ARB);
    // карточка «вход в общий домен» (#156) - для легаси-записей.
    expect(find.text('Invitation to the group \u201cFamily\u201d'), findsOneWidget);
    expect(find.text('from Alice'), findsOneWidget);
    expect(find.text('Joining a shared domain'), findsNothing);
    // approved приглашению в домен решение ещё доступно
    expect(find.widgetWithText(ElevatedButton, 'Accept'), findsOneWidget);
    expect(find.text('Decline'), findsOneWidget);
  });

  testWidgets('actionable-only list (#190): duplicates collapse, resolved hidden', (tester) async {
    final storage = FakeLocalStorage();
    final remote = ControllableRemoteStorage();
    final r = Repository(localStorage: storage, remoteStorages: {'rs': remote});
    Repository.instance = r;
    storage.storedModels['me'] = User(id: 'me', name: 'Me', storageKey: 'rs');
    r.myId = 'me';

    // Прод #190 (кейс Ольги): несколько approved-дубликатов ОДНОГО домена.
    for (final id in ['d1', 'd2', 'd3']) {
      final invite = Invitation(
        id: id,
        originatorId: 'user2',
        inviteeId: 'me',
        invitationType: InvitationType.domainJoin,
        status: InvitationStatus.approved,
        domainId: 'dom1',
        title: 'Family',
        description: 'Alice',
        inviteeName: 'Me',
      );
      await remote.saveRaw('invitations/by-user/me/$id', invite.toJson());
    }
    // Решённая копия (accepted знакомство) - история, не «Входящие».
    final resolved = Invitation(
      id: 'done1',
      originatorId: 'user3',
      inviteeId: 'me',
      status: InvitationStatus.accepted,
      title: 'Знакомство с Bob',
    );
    await remote.saveRaw('invitations/by-user/me/done1', resolved.toJson());

    await pumpPage(tester, r);

    // Дубликаты схлопнулись: одна карточка предложения на домен.
    expect(find.text('Invitation to the group \u201cFamily\u201d'), findsOneWidget);
    // Решённая копия скрыта целиком: ни имени, ни метки статуса.
    expect(find.text('Bob'), findsNothing);
    expect(find.text('Accepted'), findsNothing);
    // Кнопки решения - только на единственной карточке предложения.
    expect(find.widgetWithText(ElevatedButton, 'Accept'), findsOneWidget);
    expect(find.text('Decline'), findsOneWidget);
  });
}
