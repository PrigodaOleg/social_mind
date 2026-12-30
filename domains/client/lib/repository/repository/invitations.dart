import 'dart:convert';

import 'package:equatable/equatable.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';

import 'repository.dart';
import 'storage_offer.dart';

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

/// Строгий формат UUID v4 - как клиент генерирует id моделей (Uuid().v4
/// в Model). QR-приглашение кладет копию в путь by-user/<userId>: payload
/// с «почти-UUID» уезжал в инбокс несуществующего аккаунта, куда не
/// доберется никто никогда (issue #190, корень 1). Одна опечатка при
/// ручном вводе base64url мутирует 1-3 байта JSON - структура остается
/// валидной, портится значение userId; isSafeRemotePathId такой мусор
/// пропускает. Кривой payload отвергается разбором ДО записи - вместо
/// тихого «Отправлено» в никуда пользователь видит «QR-код не распознан».
final _uuidV4RegExp =
    RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');

/// Клиентский id (UUID v4; регистр гекс-символов не важен).
bool isUuidV4(String? id) =>
    id != null && _uuidV4RegExp.hasMatch(id.toLowerCase());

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

/// Публичный мост к общему QR-конверту приглашений для соседних форматов
/// (storageJoin, шаг 11): тот же URL лендинга/схемы и то же кодирование `d`.
String buildQrPayloadUrl(Map<String, dynamic> payload) =>
    _buildInvitationUrl(payload);

/// Публичный мост к разбору общего QR-конверта (URL лендинга, схема
/// приложения или голый payload). Возвращает декодированный JSON-payload
/// из параметра `d` или null.
Map<String, dynamic>? parseQrPayloadJson(String qrData) =>
    _parseInvitationUrl(qrData);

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

/// Предложение в домене для списка «Приглашения» (шаг 30): каноническая
/// запись в pending плюс то, что решает UI, - голосовал ли я и моё ли это
/// предложение («Отозвать» вместо голоса).
class DomainProposal extends Equatable {
  const DomainProposal({
    required this.invitation,
    required this.votedByMe,
    required this.authoredByMe,
  });

  final Invitation invitation;

  /// Мой голос уже стоит в approvals (голосовать повторно нельзя).
  final bool votedByMe;

  /// Предложение создано мной (кнопка «Отозвать» вместо «Согласен»).
  final bool authoredByMe;

  @override
  List<Object?> get props => [invitation, votedByMe, authoredByMe];
}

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
/// Приглашение в домен (domainJoin), шаг 30 - два пути:
/// - знакомство: принимающий знакомство создаёт домен на двоих и кладёт
///   инициатору в инбокс domainJoin (только для реально нового домена);
///   инициатор принимает его «Принять входящие» - accept = голос +
///   присоединение (обе стороны уже в participantsIds);
/// - существующий домен: участник приглашает контакт
///   ([InvitationService.inviteToDomain]) - каноническая запись, индекс
///   by-domain для голосующих, при кворуме («все согласны») копия
///   приезжает в инбокс приглашаемого со статусом approved; его
///   «Принять» - присоединение ([InvitationService._joinApprovedDomain]):
///   домен целиком кластером синка, self в participantsIds, профиль и
///   «Занят» - экспонированием.
///
/// Формат QR-данных знакомства: URL лендинга [acquaintanceLinkBaseUrl] с
/// параметром `d`, содержащим base64url-закодированный JSON-payload
/// (см. [_encodeQrPayload]). QR-ветка domainJoin удалена (шаг 30, D10):
/// приглашение в домен живёт по инбоксу и индексу, без QR.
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
      'storageKey': _repo.homeStorageKeyOrEmpty(),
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
      // Формат обязан быть клиентским UUID v4: isSafeRemotePathId защищает
      // путь от injection, но пропускал бы «почти-UUID» опечатки (issue #190).
      if (!isSafeRemotePathId(userId) || !isUuidV4(userId)) return null;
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
  /// адресатом является не текущий пользователь или решение уже принято.
  /// Обрабатываются pending (легаси-путь знакомства) и approved domainJoin
  /// (шаг 30: кворум набран - «Принять» и есть присоединение).
  Future<Domain?> acceptIncomingInvitation(String invitationId) async {
    final me = _repo.me;
    if (!isSafeRemotePathId(invitationId)) return null;
    final invitation = await _readInvitationAtPath('by-user/${me.id}/$invitationId');
    if (invitation == null || invitation.inviteeId != me.id) return null;
    if (!InvitationService.isActionable(invitation)) return null;
    return _acceptIncomingInvitation(invitation);
  }

  /// Отклонить ОДНО входящее приглашение по id (P0-9). Статус declined
  /// дублируется в обе копии: каноническую (для domainJoin - её читают
  /// участники домена; у acquaintance канонической записи на сервере нет,
  /// ровно как при accept) и копию инбокса ([_syncInboxStatus]).
  /// false - не найдено/не моё/решение уже принято. Решить можно pending
  /// и approved domainJoin (шаг 30: от предложения, набравшего кворум,
  /// тоже можно отказаться - до присоединения).
  Future<bool> declineIncomingInvitation(String invitationId) async {
    final me = _repo.me;
    if (!isSafeRemotePathId(invitationId)) return false;
    final invitation = await _readInvitationAtPath('by-user/${me.id}/$invitationId');
    if (invitation == null || invitation.inviteeId != me.id) return false;
    if (!InvitationService.isActionable(invitation)) return false;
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
      // Принять-присоединиться могло не получиться: пачка присоединения,
      // отвергнутая синком, откатывается локально (статус при этом уже
      // записан accepted). accepted без домена в domainsIds - повтор
      // присоединения (approved-приглашение, шаг 30); идемпотентность
      // сохранена: домен-дубль не создастся, повтор нужен только пока
      // я не в домене.
      if (localCopy.invitationType == InvitationType.domainJoin &&
          localCopy.status == InvitationStatus.accepted &&
          !me.domainsIds.contains(localCopy.domainId)) {
        // Повтор: вернётся домен, если присоединение удалось
        final retry = await _joinApprovedDomain(localCopy);
        return retry == null ? null : _repo.getModel<Domain>(localCopy.domainId);
      }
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
          final joinInvitation = await createDomainInvitation(
            domain: domain,
            inviteeId: invitation.originatorId,
            inviteeName: _contactName(invitation.title),
          );
          await _putInvitationAtPath('by-user/${invitation.originatorId}/${joinInvitation.id}', joinInvitation);
        } catch (e) {
          print('Failed to send domain join invitation to ${invitation.originatorId}: $e');
        }
      }
      return domain;
    }
    if (invitation.invitationType == InvitationType.domainJoin) {
      if (invitation.status == InvitationStatus.approved) {
        // Приглашение в существующий домен (шаг 30): кворум набран,
        // «Принять» и есть присоединение.
        final joinedInvitation = await _joinApprovedDomain(invitation);
        if (joinedInvitation == null) return null;
        return _repo.getModel<Domain>(invitation.domainId);
      }
      // Легаси-путь знакомства: pending domainJoin от создателя нового
      // домена - принять и проголосовать.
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
    return null;
  }

  /// Приглашение, требующее решения получателя (канон списка «Входящие»,
  /// #190): pending у получателя (знакомство и легаси-путь domainJoin) и
  /// approved domainJoin (кворум набран, ждёт решения адресата).
  /// Решённые статусы (accepted/declined/canceled) - история решений, ей
  /// не место во «Входящих»: обработанная карточка уходит из списка сразу
  /// после тапа (обратная связь P1-16 - через lastAction/createdDomains).
  static bool isActionable(Invitation invitation) =>
      invitation.status == InvitationStatus.pending ||
      (invitation.invitationType == InvitationType.domainJoin &&
          invitation.status == InvitationStatus.approved);

  /// Порядок статуса для выбора среди дубликатов: более «поздняя» копия
  /// информативнее (одно хранилище уже подтвердило обработку, второе
  /// отстает).
  static int _statusRank(InvitationStatus status) => switch (status) {
        InvitationStatus.pending => 0,
        InvitationStatus.approved => 1,
        InvitationStatus.accepted ||
        InvitationStatus.declined ||
        InvitationStatus.canceled =>
          2,
      };

  /// Ключ схлопывания дубликатов: одно предложение - одна карточка.
  /// У знакомства предложение определяется originator'ом (повторные и
  /// встречные копии), у domainJoin - доменом (прод #190: 4 approved-
  /// дубликата одного домена давали 4 карточки с кнопкой «Принять»).
  /// Предложение определить не удалось (пустые поля легаси/мусора) -
  /// копия не схлопывается.
  static String _proposalKey(Invitation invitation) {
    final subject = invitation.invitationType == InvitationType.domainJoin
        ? invitation.domainId
        : invitation.originatorId;
    return subject.isEmpty
        ? 'id:${invitation.id}'
        : '${invitation.invitationType.name}:$subject';
  }

  /// Входящие приглашения из инбокса (by-user/<me.id>) - для списка «по
  /// одному» (P0-9). Показываются только actionable ([InvitationService.isActionable]):
  /// раньше список рендерил ВСЕ копии без фильтра статуса, и карточки
  /// «Принято/Отклонено» висели вечно (issue #190, F1-хвост).
  /// Самолечение stale-копий: предложение, уже исполненное локальным
  /// состоянием, дозаписывается accepted в копию инбокса и исчезает из
  /// списка ([_healStaleCopy]) - без миграций и чистки сервера.
  /// Дубликаты одного id из нескольких хранилищ схлопываются по рангу
  /// статуса ([_statusRank]); дубликаты ОДНОГО предложения с разными id -
  /// по ключу [_proposalKey]. В базе ничего не удаляется.
  Future<List<Invitation>> readIncomingInvitations() async {
    final incoming = await _readInvitationsAtPath('by-user/${_repo.me.id}');
    final byId = <String, Invitation>{};
    for (final invitation in incoming) {
      final existing = byId[invitation.id];
      if (existing == null || _statusRank(invitation.status) > _statusRank(existing.status)) {
        byId[invitation.id] = invitation;
      }
    }
    final actionable = <Invitation>[];
    for (final invitation in byId.values) {
      if (!InvitationService.isActionable(invitation)) continue;
      if (await _healStaleCopy(invitation)) continue;
      actionable.add(invitation);
    }
    final byProposal = <String, Invitation>{};
    for (final invitation in actionable) {
      final key = _proposalKey(invitation);
      final existing = byProposal[key];
      if (existing == null || _statusRank(invitation.status) > _statusRank(existing.status)) {
        byProposal[key] = invitation;
      }
    }
    return byProposal.values.toList();
  }

  /// Самолечение stale-копии инбокса (вердикт #190, план п.2): предложение
  /// уже исполнено локальным состоянием - у знакомства originator уже в
  /// контактах (повторное принятие вернуло бы дедупнутый домен), у
  /// domainJoin домен уже в domainsIds (присоединение состоялось) - а
  /// копия в инбоксе осталась pending/approved и выглядела живой карточкой
  /// (прод: pending-дубликат знакомства от отправителя, чьё знакомство
  /// уже принято; approved-копии присоединённого домена). Дозапись
  /// accepted в копию инбокса [_syncInboxStatus]-путём затихает легаси-
  /// копии у каждого пользователя при первом открытии экрана, без
  /// миграций: после записи фильтр [isActionable] прячет карточку сам.
  /// true - копия была stale и запись запрошена (идемпотентно: решённая
  /// копия больше не actionable и не лечится повторно).
  Future<bool> _healStaleCopy(Invitation invitation) async {
    final stale = invitation.invitationType == InvitationType.acquaintance
        ? _originatorInContacts(invitation.originatorId)
        : invitation.domainId.isNotEmpty &&
            _repo.me.domainsIds.contains(invitation.domainId);
    if (!stale) return false;
    await _syncInboxStatus(invitation.copyWith(status: InvitationStatus.accepted));
    return true;
  }

  /// Originator знакомства уже в моих контактах: локальное чтение Contact-
  /// моделей (как в [contactNameFor]) - синк не будится.
  bool _originatorInContacts(String userId) {
    if (userId.isEmpty) return false;
    final me = _repo.me;
    for (final entry in me.children.entries) {
      if (entry.value != 'ContactList') continue;
      final list = _repo.localStorage.getItem(id: entry.key);
      if (list is! ContactList) continue;
      for (final contactId in list.contactList) {
        final contact = _repo.localStorage.getItem(id: contactId);
        if (contact is Contact && contact.userId == userId) return true;
      }
    }
    return false;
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
  /// модели и обновляется только [refreshOutgoingInvitations] (перечитывание
  /// канонических записей): приглашение - не модель синка, оно не лежит
  /// в реестре домена, синком оно не доезжает; у acquaintance серверного
  /// канала статусов нет - остается pending до появления такого канала.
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
  /// [User.storageKey] при обычном логине раньше не заполнялся (присваивался
  /// только при подключении доп. хранилища через приглашение, см.
  /// [_connectAndRegisterStorage]): домены создавались с пустым storageKey,
  /// и acceptDomainInvitation на другой стороне не находил хранилище -
  /// connectedStorages[''] -> null, тихий return null, домен не появлялся,
  /// приглашение навсегда pending (prod: Galaxy Fold 7 <-> iPhone 14).
  /// С шага 40 «дом» у нового пользователя явный ([Repository.applyHomeStorage]);
  /// адрес «дома» - резолвер [Repository.homeStorageKeyOrEmpty], для легаси
  /// с пустым ключом он же возвращает первое подключённое. Тот же метод -
  /// фолбэк ТОЛЬКО для легаси-приглашений с пустым storageKey
  /// (acceptDomainInvitation); новые приглашения приходят с хранилищем
  /// и фолбэк не используют.
  String _primaryStorageKey() => _repo.homeStorageKeyOrEmpty();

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
    // Карта «домен → хранилище» (шаг 11 ред. 2): домен создан в хранилище
    // _primaryStorageKey() - адрес едет с записью пользователя в домашнее
    // хранилище, все устройства видят, где лежит кластер домена.
    me.domainStorages[domain.id] = domain.storageKey;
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

  // # Приглашение в существующий домен (шаг 30)

  /// Создать приглашение в домен (участником домена).
  ///
  /// Форма записи (шаг 30): `title` - имя домена, `description` - имя
  /// пригласившего, `inviteeName` - имя приглашаемого; префиксы («Приглашение
  /// в группу…») рендерит читающая сторона из ARB. Легаси-записи с префиксом
  /// в title показываются как раньше (см. [incomingDisplayName]).
  /// Голос создателя учитывается сразу; запись канонической копии - на
  /// вызывающем ([inviteToDomain] пишет и индекс, и выдачу).
  Future<Invitation> createDomainInvitation({
    required Domain domain,
    required String inviteeId,
    String inviteeName = '',
    InvitationRole role = InvitationRole.participant,
  }) async {
    final me = _repo.me;
    // Хранилище приглашения обязано быть непустым (см. [_primaryStorageKey]):
    // домены, созданные вручную, несли пустой storageKey - acceptDomainInvitation
    // на другой стороне не находил хранилище.
    final storageKey =
        domain.storageKey.isNotEmpty ? domain.storageKey : _primaryStorageKey();
    final invitation = Invitation(
      originatorId: me.id,
      inviteeId: inviteeId,
      invitationType: InvitationType.domainJoin,
      status: InvitationStatus.pending,
      role: role,
      domainId: domain.id,
      title: domain.title,
      description: me.name,
      inviteeName: inviteeName,
      storageKey: storageKey,
      storageInstance: me.settings.getDeep('remote_storages.$storageKey.instance') ?? '',
    );
    // Голос создателя учитывается сразу
    invitation.approve(me.id);
    await _repo.saveModel(invitation);
    await _putInvitationAtPath('${invitation.id}', invitation);
    await _rememberOutgoingId(invitation.id);
    return invitation;
  }

  /// Пригласить контакт в существующий домен (P0-2, шаг 30).
  ///
  /// Последовательность: нормализация домена (создатель домена без
  /// участников вносится в participantsIds - без этого нет кворума,
  /// секции «Участники» и экспонирования; пустой storageKey резолвится
  /// на основное хранилище) -> каноническая запись -> индекс by-domain
  /// для голосующих -> выдача в инбокс приглашаемого, если кворум уже
  /// набран (один участник: голос создателя и есть кворум).
  ///
  /// Дубль на пару (домен, приглашаемый) не создаётся: возвращается
  /// существующее pending с sent: true. Не подтверждено ни одним
  /// хранилищем - локальная копия откатывается ([_forgetOutgoingInvitation]):
  /// у raw-записей очереди с повтором нет.
  Future<InvitationSendResult> inviteToDomain({
    required Domain domain,
    required Contact contact,
  }) async {
    final me = _repo.me;
    // Личный домен не приглашает (шаг 16, D19): иначе «Личное» становится
    // общим, а isPersonal - ложью. UI действие для личного домена не
    // показывает; на уровне сервиса - StateError (ошибка программиста).
    if (domain.isPersonal) {
      throw StateError('inviteToDomain: a personal domain cannot invite');
    }
    // Приглашает участник домена (шаг 30); правила участия автора в домене
    // при создании канонической записи не проверяют - клиент обязан.
    final isParticipant = domain.participantsIds.contains(me.id) ||
        (domain.participantsIds.isEmpty && domain.originatorId == me.id);
    if (!isParticipant) {
      throw StateError('inviteToDomain: only a domain participant can invite');
    }
    final existing = await _pendingInvitationFor(domain.id, contact.userId);
    if (existing != null) {
      return (
        invitation: existing,
        sent: true,
        offline: false,
        confirmed: const <String>{},
      );
    }
    var normalized = domain;
    if (normalized.participantsIds.isEmpty && normalized.originatorId == me.id) {
      // Само-регистрация создателя: домен, созданный вручную (не
      // знакомством), не имеет участников. Новый экземпляр (copyWith
      // переносит связи), не правка экземпляра из хранилища.
      normalized = normalized.copyWith(participantsIds: [me.id]);
      await _repo.saveModel(normalized);
    }
    final invitation = await createDomainInvitation(
      domain: normalized,
      inviteeId: contact.userId,
      inviteeName: contact.displayName,
    );
    final confirmed = await _putInvitationAtPath('${invitation.id}', invitation);
    if (confirmed.isNotEmpty) {
      await _putIndexEntries(invitation, confirmed);
      if (invitation.isQuorumReached(normalized.participantsIds.length)) {
        invitation.status = InvitationStatus.approved;
        await _repo.saveModel(invitation);
        await _putInvitationStatus('${invitation.id}', invitation);
        await _deliverApproved(invitation, storageKeys: confirmed);
      }
    } else {
      await _forgetOutgoingInvitation(invitation);
    }
    final offline = _repo.connectedStorages.values.every((storage) => !storage.isReady);
    return (
      invitation: invitation,
      sent: confirmed.isNotEmpty,
      offline: offline,
      confirmed: confirmed,
    );
  }

  /// pending-предложения домена по индексу by-domain (шаг 30) - их читают
  /// голосующие. Истина - каноническая запись: устаревшие записи индекса
  /// (приглашение уже решено) отфильтровываются по её статусу; дубликаты
  /// одного id из нескольких хранилищ схлопываются.
  Future<List<Invitation>> readDomainInvitations(String domainId) async {
    if (!isSafeRemotePathId(domainId)) return const [];
    final byId = <String, Invitation>{};
    for (var storageEntry in _repo.connectedStorages.entries) {
      final List<Map<String, dynamic>> entries;
      try {
        entries = await storageEntry.value
            .readRawPrefix('invitations/by-domain/$domainId');
      } catch (e) {
        print('Failed to read invitation index from ${storageEntry.key}: $e');
        continue;
      }
      for (final entry in entries) {
        final id = (entry['id'] ?? '') as String;
        if (!isSafeRemotePathId(id) || byId.containsKey(id)) continue;
        final canonical = await _readInvitationAtPath(id);
        if (canonical == null || canonical.status != InvitationStatus.pending) {
          continue;
        }
        if (canonical.domainId != domainId) continue;
        byId[id] = canonical;
      }
    }
    return byId.values.toList();
  }

  /// Список «Приглашения» на экране домена (шаг 30): предложения плюс
  /// признаки для UI - голосовал ли я, моё ли предложение.
  Future<List<DomainProposal>> readDomainProposals(String domainId) async {
    final myId = _repo.myId;
    final result = <DomainProposal>[];
    for (final invitation in await readDomainInvitations(domainId)) {
      result.add(DomainProposal(
        invitation: invitation,
        votedByMe: myId != null && invitation.approvals.containsKey(myId),
        authoredByMe: invitation.originatorId == myId,
      ));
    }
    return result;
  }

  /// Голос участника по предложению (шаг 30; порог - все участники, кроме
  /// автора: его голос стоит при создании). «Против» отменяет предложение
  /// (canceled; declined зарезервирован за решением приглашаемого). Каждый
  /// «за» пишет свой ключ и статус; последний «за» ставит approved и
  /// доставляет приглашение в инбокс приглашаемого (правила разрешают
  /// участнику домена создать копию только поверх канонической записи
  /// в approved). Приглашаемый при этом в participantsIds НЕ вносится -
  /// он подключит себя сам на «Принять» ([_joinApprovedDomain]).
  Future<bool> voteOnDomainProposal(
    DomainProposal proposal,
    Domain domain, {
    bool approved = true,
  }) async {
    final invitation = proposal.invitation;
    final myId = _repo.myId;
    if (myId == null || invitation.status != InvitationStatus.pending) {
      return false;
    }
    if (!domain.participantsIds.contains(myId)) return false;
    invitation.approve(myId, approved: approved);
    if (!approved) {
      invitation.status = InvitationStatus.canceled;
    } else if (invitation.isQuorumReached(domain.participantsIds.length)) {
      invitation.status = InvitationStatus.approved;
    }
    await _repo.saveModel(invitation);
    await _putInvitationChild('${invitation.id}/approvals/$myId', approved);
    await _putInvitationStatus('${invitation.id}', invitation);
    if (invitation.status == InvitationStatus.canceled && proposal.authoredByMe) {
      await _deleteIndexEntries(invitation);
    }
    if (invitation.status == InvitationStatus.approved) {
      await _deliverApproved(invitation);
    }
    return true;
  }

  /// Автор отзывает своё pending-предложение (шаг 30).
  Future<bool> withdrawDomainProposal(Invitation invitation) async {
    if (invitation.originatorId != _repo.myId ||
        invitation.status != InvitationStatus.pending) {
      return false;
    }
    invitation.status = InvitationStatus.canceled;
    await _repo.saveModel(invitation);
    await _putInvitationStatus('${invitation.id}', invitation);
    await _deleteIndexEntries(invitation);
    return true;
  }

  /// Перечитать канонические записи моих исходящих domainJoin-приглашений
  /// (шаг 30): приглашение - не модель синка, автор узнаёт о решениях
  /// только перечитыванием. approved без копии в инбоксе приглашаемого -
  /// доставить (запасной путь: закрывший кворум мог не успеть).
  Future<void> refreshOutgoingInvitations() async {
    for (final id in _outgoingInvitationIds()) {
      final local = _repo.localStorage.getItem(id: id);
      if (local is! Invitation) continue;
      if (local.invitationType != InvitationType.domainJoin) continue;
      if (local.status == InvitationStatus.accepted ||
          local.status == InvitationStatus.declined ||
          local.status == InvitationStatus.canceled) {
        continue;
      }
      final canonical = await _readInvitationAtPath(id);
      if (canonical == null || canonical.status == local.status) continue;
      final updated = local.copyWith(status: canonical.status);
      await _repo.saveModel(updated);
      if (canonical.status == InvitationStatus.approved) {
        final copy = await _readInvitationAtPath('by-user/${canonical.inviteeId}/$id');
        if (copy == null || copy.status != InvitationStatus.approved) {
          await _deliverApproved(updated);
        }
      }
    }
  }

  /// Доставить approved-приглашение в инбокс приглашаемого (шаг 30).
  /// Пишется слиянием без approvals (как в [_putInvitationAtPath]): голоса
  /// приглашаемому не нужны - он читает статус канонической записи.
  /// [storageKeys] - куда писать (подтвердившие исходную запись); пусто -
  /// во все подключённые хранилища.
  Future<void> _deliverApproved(
    Invitation invitation, {
    Set<String>? storageKeys,
  }) async {
    if (invitation.status != InvitationStatus.approved) return;
    final path = 'by-user/${invitation.inviteeId}/${invitation.id}';
    if (!path.split('/').every(isSafeRemotePathId)) return;
    final keys = (storageKeys == null || storageKeys.isEmpty)
        ? _repo.connectedStorages.keys
        : storageKeys;
    final json = invitation.toJson()..remove('approvals');
    for (final key in keys) {
      final storage = _repo.connectedStorages[key];
      if (storage == null) continue;
      // Замок схемы: в залоченное хранилище не-модели не пишутся (шаг 10,
      // follow-up #199/#210 - как в PushIntentPublisher.publishIntent).
      if (_repo.isStorageSchemaLocked(storage)) continue;
      try {
        await storage.saveRaw('invitations/$path', json, merge: true);
      } catch (e) {
        print('Failed to deliver invitation via ${key}: $e');
      }
    }
  }

  /// Индекс предложений by-domain/<did>/<iid> (шаг 30): по нему голосующие
  /// находят pending-предложения своего домена. Значение - объект с
  /// originatorId (readRawPrefix транспорта отдаёт только дочерние объекты,
  /// ключ ребёнка подставляется в поле id); правила разрешают запись только
  /// автору канонической записи. [storageKeys] - подтвердившие каноническую
  /// запись хранилища: индекс не нужен там, где нет самой записи.
  Future<void> _putIndexEntries(
    Invitation invitation,
    Set<String> storageKeys,
  ) async {
    final path = 'by-domain/${invitation.domainId}/${invitation.id}';
    if (!path.split('/').every(isSafeRemotePathId)) return;
    for (final key in storageKeys) {
      final storage = _repo.connectedStorages[key];
      if (storage == null) continue;
      // Замок схемы: в залоченное хранилище не-модели не пишутся (шаг 10,
      // follow-up #199/#210 - как в PushIntentPublisher.publishIntent).
      if (_repo.isStorageSchemaLocked(storage)) continue;
      try {
        await storage.saveRaw('invitations/$path', {
          'originatorId': invitation.originatorId,
        });
      } catch (e) {
        print('Failed to put invitation index to ${key}: $e');
      }
    }
  }

  /// Убрать записи индекса отозванного предложения (шаг 30; правила
  /// разрешают удаление только автору канонической записи). set(null)
  /// в RTDB удаляет узел.
  Future<void> _deleteIndexEntries(Invitation invitation) async {
    final path = 'by-domain/${invitation.domainId}/${invitation.id}';
    if (!path.split('/').every(isSafeRemotePathId)) return;
    for (var storageEntry in _repo.connectedStorages.entries) {
      // Замок схемы: в залоченное хранилище не-модели не пишутся (шаг 10,
      // follow-up #199/#210 - как в PushIntentPublisher.publishIntent).
      if (_repo.isStorageSchemaLocked(storageEntry.value)) continue;
      try {
        await storageEntry.value.saveRawChild('invitations/$path', null);
      } catch (e) {
        print('Failed to delete invitation index from ${storageEntry.key}: $e');
      }
    }
  }

  /// Откат невысланного приглашения: у raw-записи нет очереди с повтором,
  /// локальная копия без подтверждённой записи - мусор в исходящих.
  /// Убираем и из очереди синка (правка не должна уехать после удаления),
  /// и из локального хранилища.
  Future<void> _forgetOutgoingInvitation(Invitation invitation) async {
    _repo.deleteModel(invitation);
    await _repo.localStorage.deleteItem(invitation.id);
    final ids = _outgoingInvitationIds()..remove(invitation.id);
    await _repo.localStorage.setOperational(_outgoingIdsKey, jsonEncode(ids));
  }

  /// Живое приглашение на пару (домен, приглашаемый), если есть (шаг 30:
  /// дублей быть не должно). Живое - pending и approved (кворум набран, но
  /// приглашаемый ещё не решил); решённые (accepted/declined/canceled)
  /// повторной отправке не мешают. Индекс фильтруется по статусу здесь,
  /// а не в [readDomainInvitations] (тот отдаёт только pending для
  /// голосующих).
  Future<Invitation?> _pendingInvitationFor(String domainId, String inviteeId) async {
    for (var storageEntry in _repo.connectedStorages.entries) {
      final List<Map<String, dynamic>> entries;
      try {
        entries = await storageEntry.value
            .readRawPrefix('invitations/by-domain/$domainId');
      } catch (e) {
        print('Failed to read invitation index from ${storageEntry.key}: $e');
        continue;
      }
      for (final entry in entries) {
        final id = (entry['id'] ?? '') as String;
        if (!isSafeRemotePathId(id)) continue;
        final canonical = await _readInvitationAtPath(id);
        if (canonical == null ||
            canonical.domainId != domainId ||
            canonical.inviteeId != inviteeId) {
          continue;
        }
        if (canonical.status == InvitationStatus.pending ||
            canonical.status == InvitationStatus.approved) {
          return canonical;
        }
      }
    }
    return null;
  }

  /// Кандидаты для пикера приглашения в домен (шаг 30): мои контакты без
  /// участников домена и без приглашённых с pending-предложением в этом
  /// домене; сортировка по отображаемому имени.
  Future<List<Contact>> inviteCandidates(String domainId) async {
    final me = _repo.me;
    final contacts = <String, Contact>{};
    for (final entry in me.children.entries) {
      if (entry.value != 'ContactList') continue;
      final list = _repo.localStorage.getItem(id: entry.key);
      if (list is! ContactList) continue;
      for (final contactId in list.contactList) {
        final contact = _repo.localStorage.getItem(id: contactId);
        if (contact is Contact && contact.userId.isNotEmpty) {
          contacts.putIfAbsent(contact.userId, () => contact);
        }
      }
    }
    final exclude = <String>{...domainParticipantsOf(domainId)};
    for (final invitation in await readDomainInvitations(domainId)) {
      exclude.add(invitation.inviteeId);
    }
    final result =
        contacts.values.where((contact) => !exclude.contains(contact.userId)).toList()
          ..sort((a, b) => a.displayName.compareTo(b.displayName));
    return result;
  }

  /// Участники домена из локального хранилища (без пробуждения синка).
  Set<String> domainParticipantsOf(String domainId) {
    final domain = _repo.localStorage.getItem(id: domainId);
    return domain is Domain ? domain.participantsIds.toSet() : <String>{};
  }

  /// Присоединиться к существующему домену по approved-приглашению (шаг 30).
  ///
  /// Истина - каноническая запись (копия в инбоксе могла устареть: голос
  /// «против», отзыв) - статус обязан быть approved. Домен и голова его
  /// реестра читаются с транспорта (без головы синк создал бы второй
  /// реестр - как в [acceptDomainInvitation]), затем ОДНА пачка
  /// saveModels([domain', me]): новый экземпляр домена (copyWith переносит
  /// связи; экземпляр из хранилища не правится) с собой в participantsIds,
  /// я - с доменом в domainsIds. Экспонирование (профиль, «Занят»,
  /// расшаренные статусы) достраивается отдельными идемпотентными записями
  /// вслед за пачкой. Статус accepted - только после отправленной пачки;
  /// отказ (коллизия, правила) откатывается синком, повтор - по guard'у
  /// идемпотентности в [_acceptIncomingInvitation].
  Future<Invitation?> _joinApprovedDomain(
    Invitation invitation, {
    Future<bool> Function(String storageKey, String instance)? onStorageConfirm,
  }) async {
    final me = _repo.me;
    final canonical = await _readInvitationAtPath(invitation.id);
    if (canonical == null || canonical.status != InvitationStatus.approved) {
      // Копия в инбоксе устарела - показываем настоящее решение группы.
      if (canonical != null && canonical.status != invitation.status) {
        invitation.status = canonical.status;
        await _repo.saveModel(invitation);
        await _syncInboxStatus(invitation);
      }
      return null;
    }
    // 1. Хранилище домена (легаси-пустой storageKey - как в
    // [acceptDomainInvitation]; чужой инстанс - только с подтверждением).
    if (canonical.storageKey.isEmpty) {
      final primary = _primaryStorageKey();
      if (primary.isEmpty) {
        print('joinApprovedDomain: no connected remote storage to resolve empty storageKey');
        return null;
      }
      canonical.storageKey = primary;
    }
    var storage = _repo.connectedStorages[canonical.storageKey];
    if (storage == null && canonical.storageInstance.isNotEmpty) {
      final connected = await _connectAndRegisterStorage(
        canonical.storageKey,
        canonical.storageInstance,
        onConfirm: onStorageConfirm,
      );
      if (!connected) return null;
    }
    storage = _repo.connectedStorages[canonical.storageKey];
    // 2. Домен и голова его реестра
    final domain =
        await storage?.getItem(id: canonical.domainId) as Domain?;
    if (domain == null || storage == null) return null;
    if (domain.registryId.isNotEmpty) {
      final registry = await storage.readRegistry(domain.registryId);
      if (registry != null) {
        await _repo.localStorage.storeItems({registry.id!: registry});
      }
    }
    // 3. Одна пачка
    final joined = domain.copyWith(
      storageKey: canonical.storageKey,
      participantsIds: domain.participantsIds.contains(me.id)
          ? domain.participantsIds
          : [...domain.participantsIds, me.id],
    );
    if (!me.domainsIds.contains(joined.id)) me.domainsIds.add(joined.id);
    // Карта «домен → хранилище» (шаг 11 ред. 2): адрес домена из
    // канонической записи приглашения, как в [acceptDomainInvitation].
    me.domainStorages[joined.id] = canonical.storageKey;
    joined.link(from: me);
    me.link(to: joined);
    await _repo.saveModels([joined, me], null, true);
    _repo.updateRegistryWatches();
    // 4. Производное: сохранение me уже создало MemberProfile в домене
    // (домен теперь в sharedDomainIds экспонирования); «Занят» и
    // расшаренные статусы достраивает сверка.
    _repo.reconcileExposition();
    // 5. Статус accepted - вслед за отправленной пачкой
    invitation
      ..status = InvitationStatus.accepted
      ..domainId = canonical.domainId
      ..storageKey = canonical.storageKey
      ..storageInstance = canonical.storageInstance;
    await _repo.saveModel(invitation);
    await _putInvitationAtPath('${invitation.id}', invitation);
    await _putInvitationStatus('${invitation.id}', invitation);
    await _syncInboxStatus(invitation);
    // 6. Контакт на пригласившего, если его нет (решение 23.12.2026);
    // имя - снимок из записи.
    await _addContact(me.id, canonical.originatorId,
        contactName: canonical.description);
    return invitation;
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
    // Карта «домен → хранилище» (шаг 11 ред. 2): адрес домена из приглашения
    // едет с записью пользователя в домашнее хранилище - на новом устройстве
    // по нему находится кластер домена.
    me.domainStorages[domain.id] = invitation.storageKey;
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
    // Регистрируем пользователя с его собственным секретом. Пароль -
    // ЕДИНАЯ функция вывода с логином (dklen 32): hashlib без dklen
    // выводил 64 байта, и учетки, созданные этим путем, не совпадали с
    // производными при логине (ред. 2 дизайна, п. 8.2). Секрета нет в
    // памяти (после перезапуска он не хранится) - пароль не выводится,
    // подключение отклоняется (fail-closed, 2.5): лист подключения
    // попросит ввести секрет.
    final secret = me.secret;
    if (secret == null || secret.isEmpty) {
      print(
        'Storage connect: secret is not in memory - cannot derive password for $storageKey',
      );
      return false;
    }
    // Соль включает инстанс (он же endpoint для слота типа; вторые инстансы
    // с params из QR подключает Repository.connectStorage с солью endpoint).
    final password = Repository.deriveStoragePassword(secret, '$storageKey$instance');
    final success = await storage.createUserAndAuth(me.id, password);
    if (success) {
      me.secrets.setDeep('remote_storages.$storageKey.hashed_password', password);
      if (me.storageKey.isEmpty) me.storageKey = storageKey;
      await _repo.saveModel(me);
      // Per-user боксы: settings/secrets модели не синхронизируются, без
      // записи в них подключение терялось после перезапуска (п. 8.4).
      final localSettings = _repo.localStorage.getUserSettings(me.id) ?? me.settings;
      localSettings.setDeep('remote_storages.$storageKey.instance', instance);
      await _repo.localStorage.setUserSettings(me.id, localSettings);
      final localSecrets = _repo.localStorage.getUserSecrets(me.id) ?? me.secrets;
      localSecrets.setDeep('remote_storages.$storageKey.hashed_password', password);
      await _repo.localStorage.setUserSecrets(me.id, localSecrets);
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
      // Замок схемы: в залоченное хранилище не-модели не пишутся (шаг 10,
      // follow-up #199/#210 - как в PushIntentPublisher.publishIntent).
      if (_repo.isStorageSchemaLocked(storageEntry.value)) continue;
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
      // Замок схемы: в залоченное хранилище не-модели не пишутся (шаг 10,
      // follow-up #199/#210 - как в PushIntentPublisher.publishIntent).
      if (_repo.isStorageSchemaLocked(storageEntry.value)) continue;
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
