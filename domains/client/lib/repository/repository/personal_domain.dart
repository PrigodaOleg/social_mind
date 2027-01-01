part of 'repository.dart';

/// Личный домен пользователя (шаг 16, D3/D4): обычный [Domain] с
/// `isPersonal: true` (семантика #130 - оригиналы без копий, дела видны
/// партнерам только маской «Занят»), участник - только владелец. Создается
/// при первом захвате мысли, если его еще нет; внутри - контейнеры
/// ([ThoughtInbox] и обычные списки задач).
///
/// Общий API для любых личных моделей: им же воспользуются будущие личные
/// контейнеры. Класс - part библиотеки repository.dart: методы ходят по
/// приватному состоянию репозитория (очередь, getModel) без вынесения
/// внутренностей наружу.
extension PersonalDomainRepository on Repository {
  /// Первый личный домен (по [Domain.id] - детерминированно) среди доменов
  /// пользователя. Более одного - штатная гонка первых захватов на двух
  /// устройствах (R11): берется первый, лишний остается обычным доменом,
  /// пользователь видит его и удаляет; предупреждение в лог.
  Domain? personalDomain() {
    // Не залогинен (старт приложения до входа, logout): WorkshopBloc
    // пересобирается на старте - без гварда me бросил StateError и крэшил
    // debug-сборки (e2e-web/patrol, шаг 16).
    if (myId == null) return null;
    final me = this.me;
    Domain? first;
    var extra = 0;
    for (final domainId in me.domainsIds) {
      final domain = getModel<Domain>(domainId);
      if (domain == null || !domain.isPersonal) continue;
      if (first == null || domain.id.compareTo(first.id) < 0) {
        if (first != null) extra++;
        first = domain;
      } else {
        extra++;
      }
    }
    if (extra > 0) {
      print('PersonalDomain: $extra extra personal domain(s) found; '
          'using ${first!.id}');
    }
    return first;
  }

  /// Контейнер «Неразобранные мысли» домена (null - домена нет или
  /// контейнер еще не создан). Id детерминирован ([ThoughtInbox.idFor]):
  /// контейнер в домене никогда не дублируется.
  ThoughtInbox? thoughtInboxOf(Domain? domain) {
    if (domain == null) return null;
    return getModel<ThoughtInbox>(ThoughtInbox.idFor(domain.id));
  }

  /// Готовит личный домен и контейнер мыслей к захвату ([child] - первая
  /// мысль или null, если нужен только контейнер).
  ///
  /// Домен уже есть и контейнер есть - ничего не создается ([child] пишется
  /// одной пачкой с КОПИЕЙ контейнера: экземпляр из хранилища может стоять
  /// в очереди синка, и синк унес бы ссылку на ребёнка без ребёнка).
  /// Домена нет - создается одна пачкой [домен, контейнер, child?, me]:
  ///   - [Domain] с `isPersonal: true`, участник - владелец,
  ///     `storageKey: me.storageKey` (адрес хранилища явно - как
  ///     `createMutualDomain`), [title] - локализованный «Личное»/"Personal"
  ///     на момент создания (переименовать можно);
  ///   - связи: `me.link(to: domain)` (-> domainsIds), `domain.link(to: inbox)`,
  ///     `inbox.link(to: child)`;
  ///   - `updateRegistryWatches()` - новый реестр (как в domain_list).
  ///
  /// Заголовок [title] обязателен при создании нового домена; при
  /// существующем не используется.
  Future<({Domain domain, ThoughtInbox inbox, bool createdDomain})>
      ensurePersonalDomain({
    String title = '',
    Model? child,
  }) async {
    final me = this.me;
    final existing = personalDomain();
    if (existing != null) {
      var inbox = thoughtInboxOf(existing);
      if (inbox == null) {
        // Домен есть, контейнера нет (создан вручную/старой версией):
        // контейнер добавляем одной пачкой (с копией домена - новая
        // ссылка на ребёнка).
        inbox = ThoughtInbox(id: ThoughtInbox.idFor(existing.id));
        final domainCopy = existing.copyWith();
        domainCopy.link(to: inbox);
        inbox.link(from: domainCopy);
        await saveModels(child != null
            ? [domainCopy, inbox, _linkChild(inbox, child)]
            : [domainCopy, inbox]);
        updateRegistryWatches();
        return (domain: domainCopy, inbox: inbox, createdDomain: false);
      }
      if (child != null) {
        // Копия контейнера с новым ребёнком, не экземпляр из хранилища
        // (грабля «копия в очереди без ребёнка»).
        final inboxCopy = inbox.copyWith();
        inboxCopy.link(to: child);
        child.link(from: inboxCopy);
        await saveModels([inboxCopy, child]);
        return (domain: existing, inbox: inboxCopy, createdDomain: false);
      }
      return (domain: existing, inbox: inbox, createdDomain: false);
    }

    // Первого личного домена нет - создаем домен, контейнер и первую мысль
    // ОДНОЙ пачкой (дизайн 4.1.2): отказ записи у УХ откатит всё целиком.
    final domain = Domain(
      title: title,
      originatorId: me.id,
      isPersonal: true,
      storageKey: me.storageKey,
    );
    domain.participantsIds.add(me.id);
    final inbox = ThoughtInbox(id: ThoughtInbox.idFor(domain.id));
    // Адрес хранилища домена едет с записью пользователя (шаг 11 ред. 2).
    if (me.storageKey.isNotEmpty) {
      me.domainStorages[domain.id] = me.storageKey;
    }
    // User.link(to: Domain) кладет домен ТОЛЬКО в domainsIds (children не
    // трогает); parents домена - отдельная связь.
    me.link(to: domain);
    domain.link(from: me);
    domain.link(to: inbox);
    inbox.link(from: domain);
    final batch = <Model>[domain, inbox];
    if (child != null) batch.add(_linkChild(inbox, child));
    batch.add(me);
    await saveModels(batch);
    updateRegistryWatches();
    return (domain: domain, inbox: inbox, createdDomain: true);
  }

  Model _linkChild(ThoughtInbox inbox, Model child) {
    inbox.link(to: child);
    child.link(from: inbox);
    return child;
  }
}
