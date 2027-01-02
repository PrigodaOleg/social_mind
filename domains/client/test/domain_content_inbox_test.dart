import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/pages/domain_content.dart';

import 'fake_local_storage.dart';

// # Страница домена и инбокс (шаг 16, 8.3): карточка «Неразобранные
// мысли · N» в children; у личного домена нет действия «Пригласить» (D19).
// Кириллица: ширина 800 + textScale 0.75, локаль ru.

Repository _repo() {
  final repo = Repository(localStorage: FakeLocalStorage());
  repo.late = false;
  repo.me = User(id: 'me', name: 'me', storageKey: 'remote1');
  repo.myId = 'me';
  return repo;
}

Future<void> _pumpDomainPage(
  WidgetTester tester,
  Repository repo,
  Domain domain,
) async {
  tester.platformDispatcher.textScaleFactorTestValue = 0.75;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  tester.platformDispatcher.localesTestValue = const [Locale('ru')];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  tester.view.physicalSize = const Size(800, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  // Домен и участники в хранилище до сборки (синхронная укладка).
  (repo.localStorage as FakeLocalStorage).storedModels[domain.id] = domain;
  (repo.localStorage as FakeLocalStorage).storedModels[repo.me.id] = repo.me;

  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: DomainContentPage(repo, id: domain.id),
    ),
  );
  await tester.pump();
  // pump(Duration): elapse продавливает нулевые таймеры setup'а
  // (FakeLocalStorage.setUserId) - pump() без Duration чистит только
  // микротаски (память «Widget-тесты каркаса: pump(Duration)»).
  await tester.pump(const Duration(milliseconds: 16));
}

Domain _personalDomain() {
  final domain = Domain(
    id: 'personal',
    title: 'Личное',
    originatorId: 'me',
    isPersonal: true,
    participantsIds: ['me'],
  );
  return domain;
}

void main() {
  testWidgets('карточка «Неразобранные мысли · N» в children домена',
      (tester) async {
    final repo = _repo();
    final domain = _personalDomain();
    final inbox = ThoughtInbox(id: ThoughtInbox.idFor(domain.id));
    domain.link(to: inbox);
    inbox.link(from: domain);
    final thought = RawThought(
      source: RawThought.sourceText,
      status: RawThought.statusTranscribed,
      text: 'Хлеб',
      createdAt: DateTime.utc(2026, 12, 30),
    );
    inbox.link(to: thought);
    thought.link(from: inbox);
    final storage = repo.localStorage as FakeLocalStorage;
    storage.storedModels[inbox.id] = inbox;
    storage.storedModels[thought.id] = thought;

    await _pumpDomainPage(tester, repo, domain);

    // Карточка с числом неразобранных (одна мысль).
    expect(find.byKey(UiKeys.thoughtInboxCard), findsOneWidget);
    expect(find.text('Неразобранные мысли · 1'), findsOneWidget);
  });

  testWidgets('без контейнера/мыслей карточки нет', (tester) async {
    final repo = _repo();
    final domain = _personalDomain();
    await _pumpDomainPage(tester, repo, domain);
    expect(find.byKey(UiKeys.thoughtInboxCard), findsNothing);
  });

  testWidgets('у личного домена нет действия «Пригласить» (D19)',
      (tester) async {
    final repo = _repo();
    final domain = _personalDomain();
    await _pumpDomainPage(tester, repo, domain);

    // Меню «⋮» — у личного домена только «Переименовать».
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.more_vert), findsOneWidget);
    expect(find.text('Переименовать'), findsOneWidget);
    expect(find.byType(PopupMenuItem<String>), findsOneWidget);
  });

  testWidgets('у обычного домена «Пригласить» есть', (tester) async {
    final repo = _repo();
    final domain = Domain(
      id: 'shared',
      title: 'Семья',
      originatorId: 'me',
      participantsIds: ['me', 'u2'],
    );
    await _pumpDomainPage(tester, repo, domain);

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    // «Пригласить» + «Подключить к хранилищу…» (автор) + «Переименовать».
    expect(find.byType(PopupMenuItem<String>), findsNWidgets(3));
  });
}
