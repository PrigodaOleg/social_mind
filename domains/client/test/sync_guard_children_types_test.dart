// Guard кросс-ссылок окна записи (_blockedByLockedRef, шаг 57) читает
// легаси-ссылки me.children, где лежат НЕ только домены (ContactList
// знакомства: me.linkTo(list) идет через базовый Model.linkTo).
//
// Регресс 01.01.2027 (краснота main после мержа #222, patrol smoke и
// e2e): guard читал getItems<Domain> - на Isar-семантике выборки
// (значение строится фабрикой по json['type'], слепой каст на вставке
// в реифицированный Map<String, T>) ContactList по такому id бросал
// «type 'ContactList' is not a subtype of type 'Domain'» и РОНИЛ ВЕСЬ
// цикл синка каждые ~5 с: очередь знакомства не подтверждалась никогда
// (patrol: «sync queue not empty before logout (8/9 changes left)»,
// syncBlockedCode=null), при том что raw-запись приглашения сервер
// подтверждал. MemoryLocalStorage.getItems фильтрует по `is T` - на
// стабе баг невидим; стаб ниже зеркалит семантику IsarStorage.
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';

import 'testing/memory_local_storage.dart';

class _IsarLikeGetItemsStorage extends MemoryLocalStorage {
  // ЗЕРКАЛО IsarStorage.getItems: значение строится фабрикой без
  // проверки типа, каст - на чтении типизированного map (см. isar_storage
  // getItems). Рассинхрон с фильтрующим `is T` базового стаба маскировал
  // регресс: на MemoryLocalStorage красноты не было.
  @override
  Map<String, T> getItems<T>(List<String> ids) => {
        for (final id in ids)
          if (modelsMap[id] != null) id: modelsMap[id]! as T,
      };
}

void main() {
  test('guard не роняет цикл на легаси-ссылке me.children не на домен', () {
    final storage = _IsarLikeGetItemsStorage();
    final repo = Repository(localStorage: storage);
    final contactList = ContactList(
      id: 'cl-1',
      originatorId: 'other',
    );
    storage.modelsMap[contactList.id] = contactList;
    final me = User(id: 'me', name: 'me');
    me.children[contactList.id] = 'ContactList';

    // До фикса здесь летел TypeError из getItems<Domain> - исключение
    // валило _doDelayedSync целиком (Sync failed ... каждые ~5 с).
    expect(
      () => repo.blockedByLockedRefForTest(me, <String>{}),
      returnsNormally,
    );
    // Разблокированное окно: не-доменная ссылка - не блок (домен ещё
    // доезжает / ссылка не на домен вовсе).
    expect(repo.blockedByLockedRefForTest(me, <String>{}), isFalse);
  });

  test('легаси-ссылка на домен: поведение guard без изменений', () {
    final storage = _IsarLikeGetItemsStorage();
    final repo = Repository(localStorage: storage);
    final domain = Domain(id: 'd-1', title: 'd', originatorId: 'me');
    storage.modelsMap[domain.id] = domain;
    final me = User(id: 'me', name: 'me');
    me.children[domain.id] = 'Domain';

    // Домен без реестра: в разблокированном окне - пропуск («домен ещё
    // доезжает»), под замком в очереди - hold.
    expect(repo.blockedByLockedRefForTest(me, <String>{}), isFalse);
    expect(repo.blockedByLockedRefForTest(me, <String>{'d-1'}), isTrue);

    // Домен на сервере (registryId непуст) - не блок и под замком.
    final synced = Domain(id: 'd-2', title: 'd2', originatorId: 'me');
    synced.registryId = 'r-2';
    storage.modelsMap[synced.id] = synced;
    me.children[synced.id] = 'Domain';
    expect(repo.blockedByLockedRefForTest(me, <String>{'d-2'}), isFalse);
  });
}
