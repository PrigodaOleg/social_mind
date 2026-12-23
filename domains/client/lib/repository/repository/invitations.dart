import 'dart:convert';

import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:hashlib/hashlib.dart';

import 'repository.dart';

/// Базовый URL лендинга приглашений (статическая страница web/join.html на
/// GitHub Pages). Центральная константа: при покупке доменов closee.app /
/// closee.dev меняется здесь в одном месте (например на
/// 'https://closee.app/join.html').
const String acquaintanceLinkBaseUrl = 'https://prigodaoleg.github.io/social_mind/join.html';

/// Кастомная схема приложения для deeplink-перехода с лендинга в приложение.
/// Каноническая форма ссылки: `kinnee://join?d=<payload>` (host 'join',
/// путь пустой или '/'), тот же параметр `d`, что и у https-лендинга.
const String acquaintanceAppScheme = 'kinnee';

/// Host кастомной схемы [acquaintanceAppScheme].
const String acquaintanceAppSchemeHost = 'join';

/// Строгий allowlist для ID, попадающих в пути удаленного хранилища.
/// Защита от path injection через поля QR-кодов (/, ., $, #, [, ] - спецсимволы путей).
final _safeIdRegExp = RegExp(r'^[A-Za-z0-9_-]+$');

bool isSafeRemotePathId(String? id) {
  if (id == null || id.isEmpty || id.length > 128) return false;
  return _safeIdRegExp.hasMatch(id);
}

/// Кодирование payload в параметр `d` URL:
/// base64url (RFC 4648 section 5, алфавит A-Za-z0-9_-) от UTF-8 байтов
/// JSON-объекта, БЕЗ padding (символы '=' удаляются). Декодирование
/// восстанавливает padding через base64Url.normalize.
String _encodeQrPayload(Map<String, dynamic> payload) {
  return base64Url.encode(utf8.encode(jsonEncode(payload))).replaceAll('=', '');
}

/// Декодирование параметра `d` (см. [_encodeQrPayload]).
/// Возвращает null для мусора/некорректного JSON/не-объекта.
Map<String, dynamic>? _decodeQrPayload(String encoded) {
  try {
    final decoded = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(encoded))));
    return decoded is Map<String, dynamic> ? decoded : null;
  } catch (_) {
    return null;
  }
}

/// Собрать URL приглашения для QR-кода: `<landingBaseUrl>?d=<payload>`.
String _buildInvitationUrl(Map<String, dynamic> payload) {
  return '$acquaintanceLinkBaseUrl?d=${_encodeQrPayload(payload)}';
}

/// Разобрать QR-данные приглашения (общая часть для знакомства и домена).
///
/// Принимаются три формы (с одинаковым payload в параметре `d`):
/// - https-URL лендинга [acquaintanceLinkBaseUrl]: scheme https, host и path
///   должны точно совпадать с лендингом;
/// - кастомная схема приложения: `kinnee://join?d=<payload>` (host 'join',
///   путь пустой или '/') - такую ссылку отдает лендинг и доставляют
///   app_links/in-app сканер;
/// - сам payload (base64url без URL-обертки): ровно его передает на страницу
///   приглашений deeplink-маршрут - mapInvitationLinkToRouterUri
///   (lib/ui/deep_links.dart) извлекает `d` и ведет на
///   `/invitations?d=<payload>`.
/// Все прочие данные (в т.ч. legacy raw JSON) отклоняются.
/// Возвращает декодированный JSON-payload из параметра `d` или null.
Map<String, dynamic>? _parseInvitationUrl(String qrData) {
  final Uri uri;
  try {
    uri = Uri.parse(qrData.trim());
  } catch (_) {
    return null;
  }
  final scheme = uri.scheme.toLowerCase();
  final String? d;
  if (scheme == 'https') {
    final landing = Uri.parse(acquaintanceLinkBaseUrl);
    if (uri.host.toLowerCase() != landing.host || uri.path != landing.path) return null;
    d = uri.queryParameters['d'];
  } else if (scheme == acquaintanceAppScheme) {
    if (uri.host.toLowerCase() != acquaintanceAppSchemeHost) return null;
    if (uri.path.isNotEmpty && uri.path != '/') return null;
    d = uri.queryParameters['d'];
  } else {
    // Голый payload без URL-обертки (см. док-комментарий): раньше
    // отвергался как «не URL», и диплинк знакомства показывал
    // «QR-код не распознан» (ферма A1). Legacy raw JSON и мусор
    // не проходят: base64Url.normalize/decode падает.
    return _decodeQrPayload(qrData.trim());
  }
  if (d == null || d.isEmpty) return null;
  return _decodeQrPayload(d);
}

/// Исход отправки знакомства (честная обратная связь, P0-8).
///
/// Приглашение всегда создано и сохранено локально; [sent] истинен, когда
/// сервер подтвердил запись хотя бы в одном подключенном хранилище (у
/// raw-записей очереди с повтором нет - неподтвержденная запись в инбокс
/// получателя не попадает). При sent=false [offline] подсказывает причину:
/// true - ни одно хранилище не готово (нет сети/аккаунта), false -
/// хранилища готовы, но запись не подтверждена (правила/сессия).
typedef InvitationSendResult = ({
  Invitation invitation,
  bool sent,
  bool offline,
  Set<String> confirmed,
});

/// Сервис знакомства и приглашений.
///
/// Знакомство (acquaintance):
/// 1. Инициатор показывает QR со своим userId (и instance своего хранилища).
/// 2. Приглашаемый сканирует QR, добавляет инициатора в контакты, создает
///    Invitation (acquaintance) и кладет его в путь invitations/by-user/<userId
///    инициатора> в удаленном хранилище.
/// 3. Инициатор при возврате онлайн читает входящие приглашения, создает
///    общий домен на двоих и контакт.
///
/// Приглашение в домен (domainJoin):
/// 1. Участник домена создает Invitation (domainJoin) в удаленном хранилище
///    домена по пути invitations/<invitationId>; payload содержит только IDs
///    (никаких чувствительных данных).
/// 2. Приглашаемому лично передается QR с invitationId (+ ключом шифрования
///    payload, когда payload будет содержать чувствительные данные).
/// 3. При принятии: подключение хранилища домена (с подтверждением) и
///    авто-регистрация пользователя в нем.
/// 4. Участники домена голосуют (approvals), при достижении кворума
///    приглашаемый добавляется в participantsIds домена.
///
/// Формат QR-данных: URL лендинга [acquaintanceLinkBaseUrl] с параметром `d`,
/// содержащим base64url-закодированный JSON-payload (см. [_encodeQrPayload]).
/// Тип приглашения различается полем `type` внутри JSON ('acquaintance' /
/// 'domainJoin'). Legacy raw-JSON формат не поддерживается (clean break).
class InvitationService {
  InvitationService(this._repo);

  final Repository _repo;

  // # Знакомство

  /// Полный URL для QR-кода инициатора знакомства:
  /// `<acquaintanceLinkBaseUrl>?d=<base64url(utf8(json))>`, где json -
  /// {type: 'acquaintance', userId, name, storageKey, storageInstance}.
  String acquaintanceQrPayload() {
    final me = _repo.me;
    return _buildInvitationUrl({
      'type': 'acquaintance',
      'userId': me.id,
      'name': me.name,
      'storageKey': me.storageKey.isNotEmpty
          ? me.storageKey
          : _repo.connectedStorages.keys.firstOrNull ?? '',
      'storageInstance': me.settings.getDeep('remote_storages.${me.storageKey}.instance') ?? '',
    });
  }

  /// Разбор QR-кода инициатора (URL-форма, см. [_parseInvitationUrl]).
  static ({String userId, String name, String storageKey, String storageInstance})? parseAcquaintanceQr(String qrData) {
    try {
      final json = _parseInvitationUrl(qrData);
      if (json == null) return null;
      if (json['type'] != 'acquaintance') return null;
      final userId = json['userId'] as String;
      if (!isSafeRemotePathId(userId)) return null;
      return (
        userId: userId,
        name: (json['name'] ?? '') as String,
        storageKey: (json['storageKey'] ?? '') as String,
        storageInstance: (json['storageInstance'] ?? '') as String,
      );
    } catch (_) {
      return null;
    }
  }

  /// Шаг приглашаемого: отправить ответное приглашение-знакомство инициатору.
  /// Приглашение кладется в путь invitations/by-user/<userId инициатора>
  /// в удаленном хранилище, доступном обеим сторонам.
  ///
  /// Возвращает честный исход [InvitationSendResult]: приглашение всегда
  /// создано и сохранено локально, но [InvitationSendResult.sent] истинен
  /// только когда сервер подтвердил запись хотя бы в одном хранилище -
  /// офлайн-отправка без этой обратной связи терялась молча (P0-8).
  Future<InvitationSendResult> sendAcquaintanceInvitation({
    required String initiatorId,
    required String initiatorName,
    required String storageKey,
    required String storageInstance,
  }) async {
    final me = _repo.me;
    final invitation = Invitation(
      originatorId: me.id,
      inviteeId: initiatorId,
      invitationType: InvitationType.acquaintance,
      title: 'Знакомство с ${me.name.trim()}',
      storageKey: storageKey,
      storageInstance: storageInstance,
    );
    // Локально сохраняем приглашение (приглашаемому оно нужно для отслеживания статуса)
    await _repo.saveModel(invitation);
    // Кладем в путь инициатора в удаленном хранилище: результат записи
    // поднимаем наверх - false у raw-записи означает «не доехало» (очереди
    // с повтором нет), и UI обязан показать «не отправлено», а не успех.
    final confirmed = await _putInvitationAtPath('by-user/$initiatorId/${invitation.id}', invitation);
    // Записываем контакт (имя - из QR инициатора)
    await _addContact(me.id, initiatorId, contactName: initiatorName);
    await _rememberOutgoingId(invitation.id);
    // Офлайн = ни одно хранилище не готово (нет сети/аккаунта); если
    // хранилища готовы, а подтверждения нет - запись отклонена (правила,
    // сессия) и «нет сети» пользователю показывать было бы ложью.
    final offline = _repo.connectedStorages.values.every((storage) => !storage.isReady);
    return (
      invitation: invitation,
      sent: confirmed.isNotEmpty,
      offline: offline,
      confirmed: confirmed,
    );
  }

  /// Шаг инициатора: прочитать входящие приглашения и принять их.
  /// - acquaintance: создается домен на двоих, контакт, участники; новому
  ///   знакомому сразу отправляется приглашение в этот домен (domainJoin) -
  ///   иначе второй участник о создании домена не узнает.
  /// - domainJoin: подключение к хранилищу домена (второй шаг знакомства на
  ///   стороне приглашенного).
  /// Возвращает список доменов (созданных или присоединенных).
  Future<List<Domain>> acceptAcquaintanceInvitations() async {
    final accepted = <Domain>[];
    final incoming = await _readInvitationsAtPath('by-user/${_repo.me.id}');
    for (final invitation in incoming) {
      if (invitation.status != InvitationStatus.pending) continue;
      final domain = await _acceptIncomingInvitation(invitation);
      if (domain != null) accepted.add(domain);
    }
    return accepted;
  }

  /// Принять ОДНО входящее приглашение по id (список входящих, P0-9:
  /// вслепую принимать всё подряд нельзя). null - приглашение не найдено,
  /// адресатом является не текущий пользователь или оно уже не pending.
  Future<Domain?> acceptIncomingInvitation(String invitationId) async {
    final me = _repo.me;
    if (!isSafeRemotePathId(invitationId)) return null;
    final invitation = await _readInvitationAtPath('by-user/${me.id}/$invitationId');
    if (invitation == null || invitation.inviteeId != me.id) return null;
    if (invitation.status != InvitationStatus.pending) return null;
    return _acceptIncomingInvitation(invitation);
  }

  /// Отклонить ОДНО входящее приглашение по id (P0-9). Статус declined
  /// дублируется в обе копии: каноническую (для domainJoin - её читают
  /// участники домена; у acquaintance канонической записи на сервере нет,
  /// ровно как при accept) и копию инбокса ([_syncInboxStatus]).
  /// false - не найдено/не мое/уже не pending (guard идемпотентности:
  /// обрабатывается только pending).
  Future<bool> declineIncomingInvitation(String invitationId) async {
    final me = _repo.me;
    if (!isSafeRemotePathId(invitationId)) return false;
    final invitation = await _readInvitationAtPath('by-user/${me.id}/$invitationId');
    if (invitation == null || invitation.inviteeId != me.id) return false;
    if (invitation.status != InvitationStatus.pending) return false;
    invitation.status = InvitationStatus.declined;
    // Локальная копия - источник статуса для UI этой стороны.
    await _repo.saveModel(invitation);
    if (invitation.invitationType == InvitationType.domainJoin) {
      // Каноническая копия существует (ее создал автор); адресат может
      // писать статус дочерним путем (правила invitations/$iid).
      await _putInvitationStatus(invitation.id, invitation);
    }
    await _syncInboxStatus(invitation);
    return true;
  }

  /// Тело обработки входящего приглашения - общее для «принять всё»
  /// ([acceptAcquaintanceInvitations]) и «принять по одному»
  /// ([acceptIncomingInvitation]). Возвращает созданный/присоединенный
  /// домен или null. Guard идемпотентности не менялся: обрабатывается
  /// только pending; локальная копия в ЛЮБОМ не-pending статусе (после
  /// кворума это approved, не accepted) - только дозапись статуса в копию
  /// инбокса, без повторного создания домена.
  Future<Domain?> _acceptIncomingInvitation(Invitation invitation) async {
    final me = _repo.me;
    // Идемпотентность: если приглашение уже было обработано локально
    // (запись статуса не дошла до remote), не создаем дубликат домена -
    // только дозаписываем статус в копию инбокса.
    final localCopy = _repo.getModel<Invitation>(invitation.id);
    if (localCopy != null && localCopy.status != InvitationStatus.pending) {
      // Только статус дочерним путем: запись локальным снапшотом
      // перезаписывала бы копию инбокса целиком.
      await _putInvitationStatus('by-user/${me.id}/${invitation.id}', localCopy);
      return null;
    }
    if (invitation.invitationType == InvitationType.acquaintance) {
      // Создаем домен на двоих (дедуп повторного/встречного знакомства
      // возвращает существующий домен с created: false)
      final (:domain, :created) =
          await createMutualDomain(otherUserId: invitation.originatorId, otherUserName: invitation.title);
      // Отмечаем приглашение принятым
      invitation.status = InvitationStatus.accepted;
      await _repo.saveModel(invitation);
      // Статус дочерним путем: правила by-user могут отклонить whole-object
      // запись (см. [_putInvitationChild]) - статус критичен для
      // идемпотентности (повторный accept не создает дубликат домена).
      await _syncInboxStatus(invitation);
      // Отправляем новому знакомому приглашение в домен (по пути by-user):
      // он примет его через [acceptDomainInvitation] и подключится к
      // хранилищу домена. Голос создателя уже учтен в [invitation.approve].
      // Только для реально нового домена: участник существующего и так
      // в нем состоит, а повторная отправка при дедупе порождала в его
      // инбоксе дубликат pending domainJoin (ферма A5), который
      // обрабатывался заново на каждом опросе.
      if (created) {
        try {
          final joinInvitation = await createDomainInvitation(domain: domain, inviteeId: invitation.originatorId);
          await _putInvitationAtPath('by-user/${invitation.originatorId}/${joinInvitation.id}', joinInvitation);
        } catch (e) {
          print('Failed to send domain join invitation to ${invitation.originatorId}: $e');
        }
      }
      return domain;
    }
    // domainJoin: присоединяемся к домену инициатора знакомства
    final joined = await acceptDomainInvitation(invitation);
    if (joined == null) return null;
    final domain = _repo.getModel<Domain>(invitation.domainId);
    if (domain != null) {
      // Голос за приглашение: кворум = все участники (создатель уже
      // проголосовал при создании) - приглашение уйдет в approved.
      await voteForInvitation(invitation, domain);
    }
    // Копию в инбоксе обновляем и здесь: acceptDomainInvitation и
    // voteForInvitation пишут статус только в каноническую копию
    // invitations/<id>, а входящие читаются из by-user/<uid>/<id> -
    // копия оставалась pending, и каждый опрос обрабатывал
    // приглашение заново (prod: POCO, 6 domainJoin от P20).
    await _syncInboxStatus(invitation);
    return domain;
  }

  /// Входящие приглашения из инбокса (by-user/<me.id>) - для списка «по
  /// одному» (P0-9). Дубликаты одного id из нескольких хранилищ
  /// схлопываются: предпочтителен не-pending статус (одно хранилище уже
  /// подтвердило обработку, второе отстает).
  Future<List<Invitation>> readIncomingInvitations() async {
    final incoming = await _readInvitationsAtPath('by-user/${_repo.me.id}');
    final byId = <String, Invitation>{};
    for (final invitation in incoming) {
      final existing = byId[invitation.id];
      if (existing == null ||
          (existing.status == InvitationStatus.pending && invitation.status != InvitationStatus.pending)) {
        byId[invitation.id] = invitation;
      }
    }
    return byId.values.toList();
  }

  /// Можно ли сейчас прочитать инбокс входящих: есть готовое хранилище.
  /// Транспорты не различают «пусто» и «не удалось прочитать» (обе ситуации
  /// - пустой результат readRaw/readRawPrefix), поэтому честный исход
  /// загрузки списка и тапов по нему решается по готовности хранилищ
  /// ДО чтения: иначе офлайн выглядел бы как «нет приглашений» (та же
  /// честность обратной связи, что у отправки - P0-8).
  bool canReadIncoming() => _repo.connectedStorages.values.any((storage) => storage.isReady);

  /// Дозаписать статус приглашения в его копию в инбоксе
  /// (by-user/<uid>/<id>) - именно её читает [acceptAcquaintanceInvitations].
  /// Whole-object запись может не пройти правила, поэтому статус дублируем
  /// дочерним путем (см. [_putInvitationChild]).
  Future<void> _syncInboxStatus(Invitation invitation) async {
    final path = 'by-user/${_repo.me.id}/${invitation.id}';
    await _putInvitationAtPath(path, invitation);
    await _putInvitationStatus(path, invitation);
  }

  // # Списки приглашений для UI (P0-9, P1-16)

  /// Базовый ключ operational-хранилища: id моих исходящих приглашений.
  /// LocalStorage не умеет перечислять модели по типу - список id ведем
  /// сами; переживает перезапуск приложения.
  static const String _outgoingIdsOperationalKey = 'invitation_service.outgoing_invitation_ids';

  /// OperationalBox не делится по пользователям (глобален по ключу), поэтому
  /// ключ суффиксируется id пользователя - иначе список одного аккаунта
  /// устройства читал бы другой.
  String get _outgoingIdsKey => '$_outgoingIdsOperationalKey.${_repo.myId ?? ''}';

  List<String> _outgoingInvitationIds() {
    final raw = _repo.localStorage.getOperational(_outgoingIdsKey);
    if (raw == null || raw.isEmpty) return <String>[];
    try {
      final decoded = jsonDecode(raw);
      return decoded is List ? decoded.whereType<String>().toList() : <String>[];
    } catch (_) {
      return <String>[];
    }
  }

  Future<void> _rememberOutgoingId(String id) async {
    final ids = _outgoingInvitationIds();
    if (ids.contains(id)) return;
    ids.add(id);
    await _repo.localStorage.setOperational(_outgoingIdsKey, jsonEncode(ids));
  }

  /// Исходящие приглашения (созданные мной): локальные копии по
  /// сохраненному списку id, свежие сверху. Статус берется из локальной
  /// модели: для domainJoin она обновляется синком (приглашение живет в
  /// реестре домена), для acquaintance серверного канала статусов нет -
  /// остается pending до появления такого канала.
  List<Invitation> outgoingInvitations() {
    final me = _repo.me;
    final result = <Invitation>[];
    for (final id in _outgoingInvitationIds()) {
      final model = _repo.localStorage.getItem(id: id);
      if (model is Invitation && model.originatorId == me.id) result.add(model);
    }
    return result.reversed.toList();
  }

  /// Имя получателя исходящего знакомства из контакта (записан при
  /// отправке из QR инициатора); null - контакта нет. Читает локальное
  /// хранилище напрямую: getModel будил бы синк на каждом построении списка.
  String? contactNameFor(String userId) {
    final me = _repo.me;
    for (final entry in me.children.entries) {
      if (entry.value != 'ContactList') continue;
      final list = _repo.localStorage.getItem(id: entry.key);
      if (list is! ContactList) continue;
      for (final contactId in list.contactList) {
        final contact = _repo.localStorage.getItem(id: contactId);
        if (contact is Contact && contact.userId == userId) return contact.name;
      }
    }
    return null;
  }

  /// Отображаемое имя для карточки входящего приглашения: у знакомства в
  /// title лежит me.name отправителя с префиксом-заглушкой («Знакомство с
  /// Ольга» -> «Ольга»), у domainJoin - заголовок («Приглашение в домен X»).
  static String incomingDisplayName(Invitation invitation) =>
      invitation.invitationType == InvitationType.acquaintance
          ? _contactName(invitation.title)
          : invitation.title;

  /// Ключ удаленного хранилища домена для домена, создаваемого сейчас.
  ///
  /// Инвариант: приглашение ОБЯЗАНО нести хранилище (storageKey и
  /// storageInstance) - получатель может не знать, где лежит домен, в
  /// который его приглашают. Поэтому домен создается с непустым storageKey,
  /// а createDomainInvitation копирует его и instance в приглашение.
  ///
  /// [User.storageKey] при обычном логине не заполняется (присваивается
  /// только при подключении доп. хранилища через приглашение, см.
  /// [_connectAndRegisterStorage]): домены создавались с пустым storageKey,
  /// и acceptDomainInvitation на другой стороне не находил хранилище -
  /// connectedStorages[''] -> null, тихий return null, домен не появлялся,
  /// приглашение навсегда pending (prod: Galaxy Fold 7 <-> iPhone 14).
  /// Тот же метод - фолбэк ТОЛЬКО для таких легаси-приглашений с пустым
  /// storageKey (acceptDomainInvitation); новые приглашения приходят с
  /// хранилищем и фолбэк не используют.
  String _primaryStorageKey() {
    final me = _repo.me;
    if (me.storageKey.isNotEmpty && _repo.connectedStorages.containsKey(me.storageKey)) {
      return me.storageKey;
    }
    // Единственное подключенное хранилище - очевидный выбор; из нескольких
    // берем первое (набор хранилищ детерминирован настройками пользователя).
    return _repo.connectedStorages.keys.firstOrNull ?? '';
  }

  /// Создание общего домена на двоих (при знакомстве).
  ///
  /// Возвращает домен и признак [created]: true - домен создан сейчас,
  /// false - найден существующий (повторное принятие, встречное знакомство).
  /// Вызвавший шлет партнеру domainJoin только при created: повторная
  /// отправка при дедупе клала в инбокс партнера дубликат pending
  /// domainJoin в уже знакомый домен (ферма A5: POCO получил 1638dbf8
  /// в домен 1309a8e1).
  Future<({Domain domain, bool created})> createMutualDomain({required String otherUserId, required String otherUserName}) async {
    final me = _repo.me;
    // Идемпотентность встречных знакомств: обе стороны сканируют QR друг
    // друга, каждая обрабатывает входящее знакомство и создает СВОЙ домен -
    // на пару получается два дубля. Если домен с этими же участниками уже
    // есть, возвращаем его (приглашение все равно будет помечено принятым).
    for (final domainId in me.domainsIds) {
      final existing = _repo.getModel<Domain>(domainId);
      if (existing == null || existing.isPersonal) continue;
      if (existing.participantsIds.length == 2 &&
          existing.participantsIds.contains(me.id) &&
          existing.participantsIds.contains(otherUserId)) {
        // Контакт дозаполняем и на этом пути: раньше ранний return шел ДО
        // _addContact, и повторное принятие (дедуп домена) оставляло экран
        // «Контакты» пустым (prod: P20, домен есть - контакта нет).
        await _addContact(me.id, otherUserId, contactName: _contactName(otherUserName));
        return (domain: existing, created: false);
      }
    }
    final domain = Domain(
      title: otherUserName.trim().isNotEmpty ? otherUserName.trim() : 'Знакомство',
      originatorId: me.id,
      storageKey: _primaryStorageKey(),
    );
    domain.participantsIds.addAll([me.id, otherUserId]);
    me.domainsIds.add(domain.id);
    // Домен линкуется к создателю: правило RTDB models/$mid/domainsIds/$did
    // требует, чтобы домен $did в ТОЙ ЖЕ записи имел parents/$mid (запись
    // domainsIds у юзера отвергает весь батч [domain, me] - до remote не
    // доходило ничего, знакомство застревало: у B не появлялся общий домен).
    domain.link(from: me);
    me.link(to: domain);
    // Немедленная отправка: приглашение в домен кладется в инбокс партнера
    // сразу после этого, и он может прочитать его раньше, чем debounced
    // запись домена дойдет до remote (тогда acceptDomainInvitation не найдет
    // домен и вернется за ним на следующем опросе).
    await _repo.saveModels([domain, me], null, true);
    // Имя контакта - имя партнера без префикса-заглушки из title
    // приглашения («Знакомство с Ольга» -> «Ольга»).
    await _addContact(me.id, otherUserId, contactName: _contactName(otherUserName));
    _repo.updateRegistryWatches();
    return (domain: domain, created: true);
  }

  /// Имя контакта из title приглашения: срезаем префикс-заглушку
  /// («Знакомство с Ольга» -> «Ольга»).
  static String _contactName(String otherUserName) =>
      otherUserName.startsWith(_acquaintanceTitlePrefix)
          ? otherUserName.substring(_acquaintanceTitlePrefix.length).trim()
          : otherUserName.trim();

  /// Префикс-заглушка title знакомства (см. [_contactName] и
  /// [incomingDisplayName]).
  static const String _acquaintanceTitlePrefix = 'Знакомство с ';

  // # Приглашение в домен

  /// Создать приглашение в домен (участником домена).
  Future<Invitation> createDomainInvitation({
    required Domain domain,
    required String inviteeId,
    InvitationRole role = InvitationRole.participant,
  }) async {
    final me = _repo.me;
    final invitation = Invitation(
      originatorId: me.id,
      inviteeId: inviteeId,
      invitationType: InvitationType.domainJoin,
      status: InvitationStatus.pending,
      role: role,
      domainId: domain.id,
      title: 'Приглашение в домен ${domain.title}',
      storageKey: domain.storageKey,
      storageInstance: me.settings.getDeep('remote_storages.${domain.storageKey}.instance') ?? '',
    );
    // Голос создателя учитывается сразу
    invitation.approve(me.id);
    await _repo.saveModel(invitation);
    await _putInvitationAtPath('${invitation.id}', invitation);
    await _rememberOutgoingId(invitation.id);
    return invitation;
  }

  /// Полный URL для QR-кода приглашения в домен (тот же лендинг, что и у
  /// знакомства; тип различается полем `type` внутри JSON-payload):
  /// `<acquaintanceLinkBaseUrl>?d=<base64url(utf8(json))>`, где json -
  /// {type: 'domainJoin', invitationId, storageKey, storageInstance}.
  String domainInvitationQrPayload(Invitation invitation) {
    return _buildInvitationUrl({
      'type': 'domainJoin',
      'invitationId': invitation.id,
      'storageKey': invitation.storageKey,
      'storageInstance': invitation.storageInstance,
    });
  }

  /// Разбор QR-кода приглашения в домен (URL-форма, см. [_parseInvitationUrl]).
  static ({String invitationId, String storageKey, String storageInstance})? parseDomainInvitationQr(String qrData) {
    try {
      final json = _parseInvitationUrl(qrData);
      if (json == null) return null;
      if (json['type'] != 'domainJoin') return null;
      final invitationId = json['invitationId'] as String;
      if (!isSafeRemotePathId(invitationId)) return null;
      return (
        invitationId: invitationId,
        storageKey: (json['storageKey'] ?? '') as String,
        storageInstance: (json['storageInstance'] ?? '') as String,
      );
    } catch (_) {
      return null;
    }
  }

  /// Прочитать приглашение по его ID (приглашаемым).
  Future<Invitation?> readDomainInvitation(String invitationId) async {
    final invitation = await _readInvitationAtPath('$invitationId');
    // Читаем приглашение только его получателю: иначе любой с invitationId
    // узнает storageKey/storageInstance домена.
    if (invitation != null && invitation.inviteeId == _repo.myId) {
      // Локально сохраняем и подписываемся на статус
      await _repo.saveModel(invitation);
      return invitation;
    }
    return null;
  }

  /// Приглашаемый принимает приглашение: регистрируется в хранилище домена
  /// (с его собственным секретом) и добавляет домен себе.
  /// [storageInstance] - instance хранилища домена (из QR/приглашения).
  /// [onStorageConfirm] - подтверждение пользователя на подключение нового
  /// хранилища (обязательно перед отправкой кредов на неизвестный сервер).
  Future<Invitation?> acceptDomainInvitation(Invitation invitation, {Future<bool> Function(String storageKey, String instance)? onStorageConfirm}) async {
    if (invitation.inviteeId != _repo.myId) return null;
    final me = _repo.me;
    // Легаси-приглашения (до фикса createMutualDomain) несут пустой
    // storageKey: резолвим на основное подключенное хранилище, иначе
    // connectedStorages[''] -> null, getItem не вызывается, тихий
    // return null ниже - и цикл вызывающего молча continue.
    if (invitation.storageKey.isEmpty) {
      final primary = _primaryStorageKey();
      if (primary.isEmpty) {
        print('acceptDomainInvitation: no connected remote storage to resolve empty storageKey');
        return null;
      }
      invitation.storageKey = primary;
    }
    // 1. Подключаем хранилище домена, если оно еще не подключено
    final storage = _repo.connectedStorages[invitation.storageKey];
    if (storage == null && invitation.storageInstance.isNotEmpty) {
      await _connectAndRegisterStorage(
        invitation.storageKey,
        invitation.storageInstance,
        onConfirm: onStorageConfirm,
      );
    }
    // 2. Читаем домен из хранилища и добавляем себе
    final storage2 = _repo.connectedStorages[invitation.storageKey];
    Domain? domain;
    try {
      domain = await storage2?.getItem(id: invitation.domainId) as Domain?;
    } catch (error) {
      // Транспорт по контракту бросает ошибку чтения вместо «объекта нет»:
      // трактуем как «домен еще не дочитан» - опрос повторит попытку.
      print('Invitation ${invitation.id}: domain read failed: $error');
    }
    // Домен может быть еще не записан создателем в remote (запись домена -
    // debounced, а приглашение кладется в инбокс сразу): НЕ отмечаем
    // принятие и возвращаем null, чтобы следующий опрос повторил попытку.
    // Иначе приглашение навсегда застрянет "принятым" без домена
    // (e2e acquaintance: сканер 5 минут опрашивал инбокс, имея локальную
    // копию в статусе accepted, и не мог присоединиться).
    if (domain == null || storage2 == null) return null;
    domain.storageKey = invitation.storageKey;
    // Подтягиваем реестр домена ДО сохранения модели: без него
    // _getRegistries создаст НОВЫЙ реестр (форк) вместо продолжения
    // цепочки транзакций создателя домена, и первая же запись в домен
    // упрётся в коллизию индексов (см. collaboration_emulator_test).
    if (domain.registryId.isNotEmpty) {
      final registry = await storage2.readRegistry(domain.registryId);
      if (registry != null) {
        await _repo.localStorage.storeItems({registry.id!: registry});
      }
    }
    if (!me.domainsIds.contains(domain.id)) me.domainsIds.add(domain.id);
    // Линкуем домен и юзера взаимно и пишем ОДНОЙ атомарной записью: правило
    // RTDB models/$mid/domainsIds/$did требует у домена parents/$mid, а
    // models/$mid/parents/$did - обратную ссылку domainsIds на юзера.
    // Раздельные saveModel отвергались правилами (в записи юзера домена нет,
    // в записи домена - юзера с обратной ссылкой): domainsIds юзера
    // отвергался на каждом sync-цикле, юзер и его реестр навсегда
    // застревали локальными (e2e acquaintance, сторона сканера).
    domain.link(from: me);
    me.link(to: domain);
    await _repo.saveModels([domain, me], null, true);
    _repo.updateRegistryWatches();
    // 3. Отмечаем принятие - ТОЛЬКО после успешного получения домена
    invitation.status = InvitationStatus.accepted;
    await _repo.saveModel(invitation);
    await _putInvitationAtPath('${invitation.id}', invitation);
    // Статус дочерним путем, вслед за записью слиянием: он критичен для
    // идемпотентности (повторный accept не создает дубль домена).
    await _putInvitationStatus('${invitation.id}', invitation);
    return invitation;
  }

  /// Голос участника домена за приглашение (консенсус).
  /// Вызывается участником, когда он увидел приглашение (по подписке на
  /// реестр домена - приглашение сохраняется в реестре домена).
  /// [voterId] - по умолчанию текущий пользователь (каждый участник голосует
  /// со своего устройства, где он и есть me).
  Future<void> voteForInvitation(Invitation invitation, Domain domain, {bool approved = true, String? voterId}) async {
    invitation.approve(voterId ?? _repo.myId!, approved: approved);
    if (!approved) {
      invitation.status = InvitationStatus.declined;
    } else if (invitation.isQuorumReached(domain.participantsIds.length)) {
      invitation.status = InvitationStatus.approved;
      // Кворум набран - добавляем приглашаемого в участники
      if (!domain.participantsIds.contains(invitation.inviteeId)) {
        domain.participantsIds.add(invitation.inviteeId);
      }
      if (invitation.role == InvitationRole.observer && !domain.observersIds.contains(invitation.inviteeId)) {
        domain.observersIds.add(invitation.inviteeId);
      }
      await _repo.saveModel(domain);
    }
    await _repo.saveModel(invitation, null, true); // немедленная отправка
    // Голос и статус пишем по дочерним путям: правило approvals/$voter
    // пропускает только свой ключ и только участника домена, а запись
    // приглашения целиком (set) стирала бы чужие голоса - .validate не
    // проверяет null.
    await _putInvitationChild('${invitation.id}/approvals/${voterId ?? _repo.myId!}', approved);
    await _putInvitationStatus('${invitation.id}', invitation);
  }

  // # Внутренние методы

  /// Подключение хранилища (создание записи в настройках пользователя) и
  /// регистрация в нем текущего пользователя (с его собственным секретом).
  /// Подключение нового удаленного хранилища по данным из приглашения.
  /// Требует явного подтверждения пользователя ([onConfirm]) - instance из QR
  /// может указывать на враждебный сервер, куда уйдет производный от секрета пароль.
  /// [onConfirm] получает человекочитаемое описание и решает, подключать ли.
  /// По умолчанию подключение отклоняется (fail-closed).
  Future<bool> _connectAndRegisterStorage(
    String storageKey,
    String instance, {
    Future<bool> Function(String storageKey, String instance)? onConfirm,
  }) async {
    // Валидация: storageKey попадает в пути настроек и БД. Валидация instance
    // выполняется самими реализациями удаленных хранилищ (storage.init).
    if (!isSafeRemotePathId(storageKey)) {
      print('Rejected unsafe storage key: $storageKey');
      return false;
    }
    final storageFactory = _repo.knownRemoteStorages[storageKey];
    if (storageFactory == null) return false;
    // Явное подтверждение пользователя (fail-closed по умолчанию)
    final confirmed = onConfirm != null && await onConfirm(storageKey, instance);
    if (!confirmed) return false;
    final me = _repo.me;
    me.settings.setDeep('remote_storages.$storageKey.instance', instance);
    final storage = storageFactory() as RemoteStorage;
    final anonKey = me.settings.getDeep('remote_storages.$storageKey.anon_key');
    if (!await storage.init(instance, anonKey: anonKey)) return false;
    // Регистрируем пользователя с его собственным секретом
    final password = scrypt(utf8.encode(me.secret ?? ''), utf8.encode('$storageKey$instance')).toString();
    final success = await storage.createUserAndAuth(me.id, password);
    if (success) {
      me.secrets.setDeep('remote_storages.$storageKey.hashed_password', password);
      if (me.storageKey.isEmpty) me.storageKey = storageKey;
      await _repo.saveModel(me);
      await storage.auth(me.id, password);
      _repo.addConnectedStorage(storageKey, storage);
    }
    return success;
  }

  /// Записать дочернее значение приглашения (голос/статус): whole-object
  /// запись с чужими голосами отклоняется правилами RTDB
  /// (approvals/$voter проверяет auth.token.email == voter@a.aa; RTDB .validate
  /// не умеет diff). Голос пишется как boolean, статус - как string, ровно
  /// как того требуют правила (см. database.rules.json).
  Future<void> _putInvitationChild(String path, Object? value) async {
    if (!path.split('/').every(isSafeRemotePathId)) {
      print('Rejected unsafe invitation path: $path');
      return;
    }
    for (var storageEntry in _repo.connectedStorages.entries) {
      try {
        await storageEntry.value.saveRawChild('invitations/$path', value);
      } catch (e) {
        print('Failed to put invitation child to ${storageEntry.key}: $e');
      }
    }
  }

  /// Записать статус приглашения по дочернему пути (см. [_putInvitationChild]).
  Future<void> _putInvitationStatus(String path, Invitation invitation) =>
      _putInvitationChild('$path/status', invitation.status.name);

  /// Записать приглашение в удаленное хранилище по пути. Возвращает ключи
  /// хранилищ, ПОДТВЕРДИВШИХ запись сервером: отправка знакомства показывает
  /// честный исход (P0-8), неподтвержденная raw-запись в инбокс получателя
  /// не попадает (очереди с повтором нет).
  Future<Set<String>> _putInvitationAtPath(String path, Invitation invitation) async {
    final confirmed = <String>{};
    // Защита от path injection: все сегменты пути должны быть безопасными ID
    if (!path.split('/').every(isSafeRemotePathId)) {
      print('Rejected unsafe invitation path: $path');
      return confirmed;
    }
    // Приглашения храним в выделенном пути remote storage (не в models/, чтобы
    // не смешивать с моделями и не требовать прав на запись models).
    // Голоса (approvals) в записываемый JSON не входят. Правило
    // approvals/$voter пропускает только свой ключ, а .validate в RTDB не
    // проверяет null: замена записи (set) СТИРАЕТ чужие голоса, о которых
    // пишущий не знает (после знакомства на сервере оставался только голос
    // приглашённого). Слияние (update) тут не спасает: вложенный map
    // заменяется целиком, и свой голос стёр бы чужие. Поэтому запись идёт
    // слиянием без approvals, а свой голос - дочерним путём сразу после
    // (как в voteForInvitation); кворум - за серверной частью
    // (см. database.rules.json).
    final json = invitation.toJson()..remove('approvals');
    final myId = _repo.myId ?? '';
    final ownVote = myId.isEmpty ? null : invitation.approvals[myId];
    for (var storageEntry in _repo.connectedStorages.entries) {
      try {
        final saved = await storageEntry.value.saveRaw('invitations/$path', json, merge: true);
        if (!saved) continue;
        confirmed.add(storageEntry.key);
        if (ownVote != null && isSafeRemotePathId(myId)) {
          await storageEntry.value.saveRawChild('invitations/$path/approvals/$myId', ownVote);
        }
      } catch (e) {
        print('Failed to put invitation to ${storageEntry.key}: $e');
      }
    }
    return confirmed;
  }
  /// Прочитать одно приглашение по пути.
  Future<Invitation?> _readInvitationAtPath(String path) async {
    if (!path.split('/').every(isSafeRemotePathId)) {
      print('Rejected unsafe invitation path: $path');
      return null;
    }
    for (var storageEntry in _repo.connectedStorages.entries) {
      try {
        final json = await storageEntry.value.readRaw('invitations/$path');
        if (json != null) {
          // Легаси-запись без поля id (см. withRemoteChildId): id - последний
          // сегмент пути.
          return Invitation.fromJson(withRemoteChildId(json, path.split('/').last));
        }
      } catch (e) {
        print('Failed to read invitation from ${storageEntry.key}: $e');
      }
    }
    return null;
  }

  /// Прочитать все приглашения по префиксу пути (входящие).
  Future<List<Invitation>> _readInvitationsAtPath(String pathPrefix) async {
    final result = <Invitation>[];
    if (!pathPrefix.split('/').every(isSafeRemotePathId)) {
      print('Rejected unsafe invitation path prefix: $pathPrefix');
      return result;
    }
    for (var storageEntry in _repo.connectedStorages.entries) {
      try {
        final jsons = await storageEntry.value.readRawPrefix('invitations/$pathPrefix');
        for (final json in jsons) {
          final invitation = Invitation.fromJson(json);
          if (invitation.inviteeId == _repo.myId) result.add(invitation);
        }
      } catch (e) {
        print('Failed to read invitations from ${storageEntry.key}: $e');
      }
    }
    return result;
  }

  /// Добавить пользователя в список контактов текущего пользователя.
  /// [contactId] - ID User-модели, [contactName] - отображаемое имя из
  /// приглашения. В [ContactList.contactList] хранятся ID Contact-моделей
  /// (см. ContactList.link), а не ID пользователей: запись туда сырого
  /// User ID оставляла экран «Контакты» пустым - партнер знакомства был
  /// невидим и там (prod: Galaxy Fold 7 <-> iPhone 14).
  Future<void> _addContact(String myId, String contactId, {String contactName = ''}) async {
    final me = _repo.me;
    // Ищем существующий ContactList пользователя среди детей
    final contactListIds = me.children.entries.where((e) => e.value == 'ContactList').map((e) => e.key);
    ContactList? contactList;
    for (final id in contactListIds) {
      final model = _repo.getModel<ContactList>(id);
      if (model != null) {
        contactList = model;
        break;
      }
    }
    if (contactList == null) {
      contactList = ContactList(originatorId: myId, title: 'Контакты');
      // Новый список линкуем к пользователю: ContactListBloc ищет его среди
      // детей me - несвязанный список он не увидит и создаст свой пустой.
      await me.linkTo(contactList);
    }
    // Contact на этого пользователя уже есть (повторное знакомство/встречный
    // домен) - не дублируем, при необходимости дозаполняем имя.
    Contact? existing;
    for (final id in contactList.contactList) {
      final model = _repo.getModel<Contact>(id);
      if (model != null && model.userId == contactId) {
        existing = model;
        break;
      }
    }
    final name = contactName.trim();
    if (existing == null) {
      final contact = Contact(userId: contactId, name: name);
      // linkTo пишет contact.id в [ContactList.contactList] и сохраняет
      // обе модели локально и в remote.
      await contactList.linkTo(contact);
    } else if (name.isNotEmpty && existing.name != name) {
      await _repo.saveModel(existing.copyWith(name: name));
    }
    // User-модель контакта подтягиваем в локальный кеш: чужая User-модель
    // без подписки на синк никогда не скачивается - участники общего
    // домена оставались невидимыми в UI (домен виден, партнер нет).
    try {
      final storage = _repo.connectedStorages[_primaryStorageKey()];
      final contact = await storage?.getItem(id: contactId) as User?;
      if (contact != null) {
        await _repo.localStorage.storeItems({contact.id: contact});
      }
    } catch (e) {
      print('Failed to fetch contact user $contactId: $e');
    }
  }
}
