import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/repository/repository/storage_offer.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/widgets/storage_connect_sheet.dart';

import 'storage_connect_test.dart'
    show RecordingStorage, StorageConnectLocalStorage;

// Ширина 800 и масштаб 0.75 - квадратный тестовый шрифт (glyph = 1em):
// кириллические подписи листа на ширине телефона дают RenderFlex overflow,
// хотя на устройстве помещаются (см. login_sheet_keyboard_test.dart).
const _screenW = 800.0;
const _screenH = 812.0;
const _textScale = 0.75;

class _SheetRepository extends Repository {
  _SheetRepository({required StorageConnectLocalStorage localStorage})
      : created = RecordingStorage(),
        super(localStorage: localStorage);

  final RecordingStorage created;

  @override
  late final knownRemoteStorages = <String, Function()>{
    'FirebaseRealtimeDatabase': () => created,
  };
}

class _Probe extends StatefulWidget {
  const _Probe({required this.repository, required this.domain});

  final Repository repository;
  final Domain domain;

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  StorageConnectResult? result;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final outcome = await showStorageConnectSheet(
        context,
        repository: widget.repository,
        domain: widget.domain,
      );
      if (mounted) setState(() => result = outcome);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(body: Center(child: Text('result: $result')));
  }
}

void main() {  // Репозиторий с моим доменом; секрет в памяти - диалог секрета не
  // всплывает в этих сценариях (путь диалога покрыт руками на устройстве).
  (_SheetRepository, Domain) setup() {
    final storage = StorageConnectLocalStorage();
    final repo = _SheetRepository(localStorage: storage);
    final user = User(id: 'me', name: 'me');
    Repository.applyHomeStorage(user, 'FirebaseRealtimeDatabase');
    user.secret = 'my-secret';
    repo.me = user;
    final domain = Domain(title: 'Дача', originatorId: 'me');
    user.domainsIds.add(domain.id);
    return (repo, domain);
  }

  Future<_ProbeState> openSheet(WidgetTester tester, _SheetRepository repo,
      Domain domain) async {
    tester.view.physicalSize = const Size(_screenW, _screenH);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = _textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('ru'),
        home: _Probe(repository: repo, domain: domain),
      ),
    );
    await tester.pumpAndSettle();
    return tester.state<_ProbeState>(
      find.byWidgetPredicate((widget) => widget is _Probe),
    );
  }

  testWidgets('invalid payload shows the error and creates no transport',
      (tester) async {
    final (repo, domain) = setup();
    await openSheet(tester, repo, domain);
    await tester.enterText(
      find.byKey(UiKeys.storageConnectPayloadField),
      'не payload вовсе',
    );
    await tester.tap(find.byKey(UiKeys.storageConnectParseButton));
    await tester.pumpAndSettle();
    expect(find.text('QR-код не распознан'), findsOneWidget);
    // Ни одного транспорта: отказ ДО подтверждения бесплатен.
    expect(repo.created.initCalls, 0);
  });

  testWidgets('valid offer shows the confirmation; cancel connects nothing',
      (tester) async {
    final (repo, domain) = setup();
    final state = await openSheet(tester, repo, domain);
    await tester.enterText(
      find.byKey(UiKeys.storageConnectPayloadField),
      storageJoinQrPayload(
        storageType: 'FirebaseRealtimeDatabase',
        instance: 'partner-project',
        params: const {
          'apiKey': 'a',
          'appId': 'b',
          'messagingSenderId': 'c',
          'databaseURL': 'https://partner-project-default-rtdb.firebasedatabase.app',
        },
        originatorName: 'Олег',
      ),
    );
    await tester.tap(find.byKey(UiKeys.storageConnectParseButton));
    await tester.pumpAndSettle();
    // Подтверждение с честным описанием: кто предлагает, адрес, что уедет.
    expect(find.textContaining('Олег'), findsWidgets);
    expect(
      find.textContaining('FirebaseRealtimeDatabase@partner-project'),
      findsOneWidget,
    );
    expect(find.textContaining('Дача'), findsOneWidget);

    // «Отмена» - fail-closed: ни одного сетевого вызова.
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(state.result, StorageConnectResult.declined);
    expect(repo.created.initCalls, 0);
    expect(
      repo.me.settings.getDeep(
        'remote_storages.FirebaseRealtimeDatabase@partner-project',
      ),
      isNull,
    );
  });
}
