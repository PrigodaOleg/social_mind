import 'dart:async' as async;

import 'package:bloc/bloc.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:equatable/equatable.dart';

/// Типизированная ошибка приглашений для UI (P2-10): человекочитаемый текст
/// - ARB-строки (en+ru), техническая причина - в лог. Сырые строки
/// ('Invalid QR code', e.toString()) в UI больше не показываются.
enum InvitationUiError { invalidQr, invitationNotFound, sendFailed, offline, generic }

/// Исход отправки знакомства (P0-8): sent - сервер подтвердил запись;
/// offline - ни одно хранилище не готово (нет сети); failed - запись не
/// подтверждена по другой причине (правила/сессия).
enum InvitationSendOutcome { sent, offline, failed }

/// Строка списка приглашений (входящих/исходящих): модель + готовое
/// отображаемое имя (у входящего знакомства - имя отправителя из title,
/// у исходящего - имя контакта-получателя).
class InvitationListItem extends Equatable {
  const InvitationListItem({required this.invitation, required this.displayName});

  final Invitation invitation;
  final String displayName;

  /// Решение ещё не принято - показываем кнопки «Принять»/«Отклонить».
  /// Семантика одна со списком входящих: actionable-фильтр сервиса
  /// ([InvitationService.isActionable], канон #190) - pending и approved
  /// domainJoin; прочие статусы из списка и так не доезжают.
  bool get isDecidable => InvitationService.isActionable(invitation);

  bool get isPending => invitation.status == InvitationStatus.pending;

  @override
  List<Object?> get props => [invitation, displayName];
}

/// Bloc управления знакомствами и приглашениями.
class InvitationBloc extends Bloc<InvitationEvent, InvitationState> {
  InvitationBloc({required Repository repository})
      : _repo = repository,
        _invitationService = InvitationService(repository),
        super(const InvitationState()) {
    on<InvitationStateInitRequested>(_onStateInit);
    on<AcquaintanceQrGenerated>(_onAcquaintanceQrGenerated);
    on<AcquaintanceQrScanned>(_onAcquaintanceQrScanned);
    on<IncomingInvitationsRefreshRequested>(_onIncomingRefresh);
    on<IncomingInvitationAccepted>(_onIncomingAccepted);
    on<IncomingInvitationDeclined>(_onIncomingDeclined);
    on<DomainInvitationCreated>(_onDomainInvitationCreated);
    on<DomainProposalsRefreshRequested>(_onDomainProposalsRefresh);
    on<DomainProposalVoted>(_onDomainProposalVoted);
    on<DomainInvitationWithdrawn>(_onDomainInvitationWithdrawn);
  }

  final Repository _repo;
  final InvitationService _invitationService;

  // # Автообновление инбокса (issue #190, UX-фактор и корень 2)
  //
  // Список входящих читался один раз при открытии экрана: прочитанное в окне
  // неготовности транспорта (гонка логина) навсегда выглядело «пусто» с
  // баннером неудачи, а приглашение, записанное ПОСЛЕ последнего чтения,
  // появлялось только по явному «Обновить». Механизмы:
  // 1) событийный переход canReadIncoming false→true - по событиям
  //    транспорта (соединение хранилища, исход цикла синка), без зондов
  //    сети (принципы docs/ai/11-ui-background-work.md);
  // 2) легкая перечитка данных, пока экран открыт: инбокс не приходит
  //    синком (приглашение - не модель синка), событийной доставки записей
  //    by-user нет - санкционированный вердиктом #190 опрос данных
  //    открытого экрана (не эвристика о состоянии сети). Таймер живет
  //    вместе с bloc - закрывается при уходе со страницы. dart:async
  //    под алиасом: barrel repository.dart экспортирует доменный
  //    `class Timer` (repository.dart), он перебивает Timer из dart:async.
  static const Duration _inboxAutoRefreshInterval = Duration(seconds: 10);

  async.Timer? _autoRefreshTimer;
  final Map<RemoteStorage, async.StreamSubscription<bool>> _connectionSubscriptions = {};
  int? _syncActivityListenerId;

  /// Последнее известное значение [InvitationService.canReadIncoming] -
  /// перечитка делается только на переходе false→true.
  bool _transportWasReady = false;

  @override
  Future<void> close() {
    _autoRefreshTimer?.cancel();
    for (final subscription in _connectionSubscriptions.values) {
      subscription.cancel();
    }
    _connectionSubscriptions.clear();
    final listenerId = _syncActivityListenerId;
    if (listenerId != null) {
      _repo.removeSyncActivityListener(listenerId);
    }
    return super.close();
  }

  Future<void> _onStateInit(
    InvitationStateInitRequested event,
    Emitter<InvitationState> emit,
  ) async {
    final me = _repo.me;
    emit(state.copyWith(
      myId: () => me.id,
      myName: () => me.name,
    ));
    // Списки входящих/исходящих грузим сразу при открытии экрана; любое
    // действие и кнопка «Обновить» перечитывают их без перезахода (P1-16).
    _startInboxAutoRefresh();
    await _refreshLists(emit);
  }

  /// Подписаться на сигналы готовности транспорта и запустить перечитку
  /// открытого экрана (см. блок комментариев над полями).
  void _startInboxAutoRefresh() {
    _transportWasReady = _invitationService.canReadIncoming();
    _syncActivityListenerId = _repo.addSyncActivityListener((_) => _onTransportSignal());
    _watchStorageConnections();
    _autoRefreshTimer = async.Timer.periodic(_inboxAutoRefreshInterval, (_) => _onAutoRefreshTick());
  }

  /// Подписки на соединение каждого подключенного хранилища; дополняется
  /// на тиках, хранилища, выпавшие из подключенных, отписываются
  /// (зеркально _watchConnections в Repository). Ошибки потока гасятся
  /// с записью в лог: слушатель - UI, его падение не должно уходить
  /// необработанным исключением в зону (гочи Firebase-транспорта).
  void _watchStorageConnections() {
    _connectionSubscriptions.removeWhere((storage, subscription) {
      if (_repo.connectedStorages.containsValue(storage)) return false;
      subscription.cancel();
      return true;
    });
    for (final storage in _repo.connectedStorages.values) {
      _connectionSubscriptions.putIfAbsent(
        storage,
        () => storage.connection.listen(
          (_) => _onTransportSignal(),
          onError: (Object error) =>
              alphaLog('invitation.connection_stream.failed', status: storage.runtimeType.toString(), error: error),
        ),
      );
    }
  }

  /// Событие транспорта (соединение хранилища или исход цикла синка):
  /// перечитать инбокс на переходе готовности false→true. Так список,
  /// загруженный в окне неготовности сразу после логина, дозагружается без
  /// «Обновить» (#190). Возвращает true, если перечитка запрошена здесь.
  bool _onTransportSignal() {
    final ready = _invitationService.canReadIncoming();
    final wasReady = _transportWasReady;
    _transportWasReady = ready;
    if (ready && !wasReady) {
      add(const IncomingInvitationsRefreshRequested());
      return true;
    }
    return false;
  }

  /// Тик перечитки открытого экрана: ловит и приглашение, записанное уже
  /// при готовом транспорте, после последнего чтения (#190).
  void _onAutoRefreshTick() {
    _watchStorageConnections();
    // Переход готовности уже запросил перечитку - дубля не нужно: guard
    // по incomingLoading не видит чтение, еще не начавшееся в очереди.
    final refreshRequested = _onTransportSignal();
    if (!refreshRequested && _invitationService.canReadIncoming() && !state.incomingLoading) {
      add(const IncomingInvitationsRefreshRequested());
    }
  }

  /// Сгенерировать QR-данные для знакомства (показать свою сторону).
  Future<void> _onAcquaintanceQrGenerated(
    AcquaintanceQrGenerated event,
    Emitter<InvitationState> emit,
  ) async {
    final qrUrl = _invitationService.acquaintanceQrPayload();
    emit(state.copyWith(acquaintanceQrPayload: () => qrUrl));
  }

  /// Отсканирован QR инициатора знакомства - отправляем ответное приглашение.
  Future<void> _onAcquaintanceQrScanned(
    AcquaintanceQrScanned event,
    Emitter<InvitationState> emit,
  ) async {
    final parsed = InvitationService.parseAcquaintanceQr(event.qrData);
    if (parsed == null) {
      emit(state.copyWith(error: () => InvitationUiError.invalidQr));
      return;
    }
    try {
      final (:invitation, :sent, :offline, :confirmed) = await _invitationService.sendAcquaintanceInvitation(
        initiatorId: parsed.userId,
        initiatorName: parsed.name,
        storageKey: parsed.storageKey,
        storageInstance: parsed.storageInstance,
      );
      emit(state.copyWith(
        // 'acquaintance_sent' - контракт e2e; утверждать «sent» при
        // неподтвержденной записи было бы ложью для телеметрии.
        lastAction: () =>
            sent ? 'acquaintance_sent:${invitation.id}' : 'acquaintance_send_unconfirmed:${invitation.id}',
        lastSendOutcome: () => sent
            ? InvitationSendOutcome.sent
            : (offline ? InvitationSendOutcome.offline : InvitationSendOutcome.failed),
      ));
      // Исходящие пополнились - перечитываем список (статус pending виден
      // сразу, без перезахода на экран).
      await _refreshLists(emit);
    } catch (e) {
      // Техническая причина - в лог, в UI - человекочитаемый ARB-текст.
      alphaLog('invitation.send_acquaintance.failed', error: e);
      emit(state.copyWith(error: () => InvitationUiError.sendFailed));
    }
  }

  /// Перечитать входящие и исходящие приглашения (списки с актуальными
  /// статусами). Также по кнопке «Обновить».
  Future<void> _onIncomingRefresh(
    IncomingInvitationsRefreshRequested event,
    Emitter<InvitationState> emit,
  ) async {
    await _refreshLists(emit);
  }

  /// Принять ОДНО входящее приглашение (P0-9: вслепую принимать всё
  /// подряд нельзя).
  Future<void> _onIncomingAccepted(
    IncomingInvitationAccepted event,
    Emitter<InvitationState> emit,
  ) async {
    // Офлайн: транспорт не различает «пусто» и «не удалось прочитать» -
    // тап молча ничего не делал. Честный исход: типизированная ошибка.
    if (!_invitationService.canReadIncoming()) {
      emit(state.copyWith(error: () => InvitationUiError.offline));
      return;
    }
    try {
      final domain = await _invitationService.acceptIncomingInvitation(event.invitationId);
      if (domain != null) {
        emit(state.copyWith(
          createdDomains: () => [...state.createdDomains, domain],
          lastAction: () => 'acquaintance_accepted:${event.invitationId}',
        ));
      }
      // Мини-обновление: статус карточки меняется без перезахода (P1-16).
      await _refreshLists(emit);
    } catch (e) {
      alphaLog('invitation.accept.failed', id: event.invitationId, error: e);
      emit(state.copyWith(error: () => InvitationUiError.generic));
    }
  }

  /// Отклонить ОДНО входящее приглашение.
  Future<void> _onIncomingDeclined(
    IncomingInvitationDeclined event,
    Emitter<InvitationState> emit,
  ) async {
    if (!_invitationService.canReadIncoming()) {
      emit(state.copyWith(error: () => InvitationUiError.offline));
      return;
    }
    try {
      final declined = await _invitationService.declineIncomingInvitation(event.invitationId);
      if (declined) {
        emit(state.copyWith(lastAction: () => 'invitation_declined:${event.invitationId}'));
      }
      await _refreshLists(emit);
    } catch (e) {
      alphaLog('invitation.decline.failed', id: event.invitationId, error: e);
      emit(state.copyWith(error: () => InvitationUiError.generic));
    }
  }

  /// Загрузить оба списка: входящие из инбокса удаленного хранилища,
  /// исходящие - локальные копии моих приглашений.
  Future<void> _refreshLists(Emitter<InvitationState> emit) async {
    // Офлайн: чтение инбокса невозможно, «пусто» и «ошибка» неотличимы -
    // не стираем уже загруженный список и честно сообщаем о неудаче.
    if (!_invitationService.canReadIncoming()) {
      emit(state.copyWith(incomingLoading: () => false, incomingLoadFailed: () => true));
      return;
    }
    emit(state.copyWith(incomingLoading: () => true));
    // Исходящие domainJoin: статусы не синхронизируются (приглашение - не
    // модель синка) - перечитываем канонические записи; approved без копии
    // в инбоксе приглашаемого доставляем (запасной путь, шаг 30).
    await _invitationService.refreshOutgoingInvitations();
    final incoming = await _invitationService.readIncomingInvitations();
    final outgoing = _invitationService.outgoingInvitations();
    final contactName = _invitationService.contactNameFor;
    emit(state.copyWith(
      incomingItems: () => [
        for (final invitation in incoming)
          InvitationListItem(
            invitation: invitation,
            displayName: InvitationService.incomingDisplayName(invitation),
          ),
      ],
      outgoingItems: () => [
        // Имя получателя - из контакта; нет контакта - честный userId.
        for (final invitation in outgoing)
          InvitationListItem(
            invitation: invitation,
            displayName:
                invitation.invitationType == InvitationType.acquaintance
                    ? (contactName(invitation.inviteeId) ?? invitation.inviteeId)
                    : invitation.title,
          ),
      ],
      incomingLoading: () => false,
      incomingLoadFailed: () => false,
    ));
  }

  /// Пригласить контакт в существующий домен (шаг 30, P0-2): каноническая
  /// запись, индекс для голосующих, выдача в инбокс при кворуме.
  Future<void> _onDomainInvitationCreated(
    DomainInvitationCreated event,
    Emitter<InvitationState> emit,
  ) async {
    if (!_invitationService.canReadIncoming()) {
      emit(state.copyWith(error: () => InvitationUiError.offline));
      return;
    }
    try {
      final (:invitation, :sent, :offline, :confirmed) =
          await _invitationService.inviteToDomain(
        domain: event.domain,
        contact: event.contact,
      );
      emit(state.copyWith(
        lastAction: () => sent
            ? 'domain_invitation_created:${invitation.id}'
            : 'domain_invitation_send_unconfirmed:${invitation.id}',
        lastSendOutcome: () => sent
            ? InvitationSendOutcome.sent
            : (offline ? InvitationSendOutcome.offline : InvitationSendOutcome.failed),
      ));
      await _refreshLists(emit);
    } catch (e) {
      alphaLog('invitation.create_domain.failed', error: e);
      emit(state.copyWith(error: () => InvitationUiError.generic));
    }
  }

  /// Перечитать предложения домена (список «Приглашения», шаг 30).
  Future<void> _onDomainProposalsRefresh(
    DomainProposalsRefreshRequested event,
    Emitter<InvitationState> emit,
  ) async {
    if (!_invitationService.canReadIncoming()) return;
    try {
      final proposals = await _invitationService.readDomainProposals(event.domainId);
      emit(state.copyWith(domainProposals: () => proposals));
    } catch (e) {
      alphaLog('invitation.read_proposals.failed', id: event.domainId, error: e);
    }
  }

  /// Голос участника по предложению домена (шаг 30).
  Future<void> _onDomainProposalVoted(
    DomainProposalVoted event,
    Emitter<InvitationState> emit,
  ) async {
    if (!_invitationService.canReadIncoming()) {
      emit(state.copyWith(error: () => InvitationUiError.offline));
      return;
    }
    try {
      await _invitationService.voteOnDomainProposal(
        event.proposal,
        event.domain,
        approved: event.approved,
      );
      emit(state.copyWith(
        lastAction: () => 'domain_proposal_voted:${event.approved}',
      ));
      await _invitationService.refreshOutgoingInvitations();
      await _refreshLists(emit);
      await _onDomainProposalsRefresh(
        DomainProposalsRefreshRequested(event.domain.id),
        emit,
      );
    } catch (e) {
      alphaLog('invitation.vote.failed', id: event.domain.id, error: e);
      emit(state.copyWith(error: () => InvitationUiError.generic));
    }
  }

  /// Автор отзывает своё pending-предложение (шаг 30).
  Future<void> _onDomainInvitationWithdrawn(
    DomainInvitationWithdrawn event,
    Emitter<InvitationState> emit,
  ) async {
    if (!_invitationService.canReadIncoming()) {
      emit(state.copyWith(error: () => InvitationUiError.offline));
      return;
    }
    try {
      await _invitationService.withdrawDomainProposal(event.invitation);
      emit(state.copyWith(
        lastAction: () => 'domain_invitation_withdrawn:${event.invitation.id}',
      ));
      await _invitationService.refreshOutgoingInvitations();
      await _refreshLists(emit);
    } catch (e) {
      alphaLog('invitation.withdraw.failed', error: e);
      emit(state.copyWith(error: () => InvitationUiError.generic));
    }
  }
}

class InvitationState extends Equatable {
  const InvitationState({
    this.myId = '',
    this.myName = '',
    this.acquaintanceQrPayload,
    this.createdDomains = const [],
    this.incomingItems = const [],
    this.outgoingItems = const [],
    this.domainProposals = const [],
    this.incomingLoading = false,
    this.incomingLoadFailed = false,
    this.lastInvitation,
    this.lastAction,
    this.lastSendOutcome,
    this.error,
  });

  final String myId;
  final String myName;
  final String? acquaintanceQrPayload;
  final List<Domain> createdDomains;

  /// Входящие приглашения (карточки с именем отправителя и статусом).
  final List<InvitationListItem> incomingItems;

  /// Исходящие приглашения (мои, со статусами).
  final List<InvitationListItem> outgoingItems;

  /// Предложения домена для списка «Приглашения» (шаг 30).
  final List<DomainProposal> domainProposals;

  /// Идет перечитывание входящих (кнопка «Обновить», действия).
  final bool incomingLoading;

  /// Прочитать входящие не удалось (офлайн): список не стирался, но и не
  /// освежался - UI показывает «не удалось загрузить», а не «нет входящих».
  final bool incomingLoadFailed;
  final Invitation? lastInvitation;

  /// Машиночитаемый исход последнего действия (логика/e2e); тексты для
  /// пользователя - ARB. Префикс 'acquaintance_sent' - контракт e2e
  /// знакомства (integration_test/acquaintance_e2e_body.dart).
  final String? lastAction;

  /// Честный исход последней отправки знакомства (P0-8).
  final InvitationSendOutcome? lastSendOutcome;

  /// Типизированная ошибка: текст - ARB (en+ru), причина - в лог (P2-10).
  final InvitationUiError? error;

  InvitationState copyWith({
    String Function()? myId,
    String Function()? myName,
    String Function()? acquaintanceQrPayload,
    List<Domain> Function()? createdDomains,
    List<InvitationListItem> Function()? incomingItems,
    List<InvitationListItem> Function()? outgoingItems,
    List<DomainProposal> Function()? domainProposals,
    bool Function()? incomingLoading,
    bool Function()? incomingLoadFailed,
    Invitation? Function()? lastInvitation,
    String Function()? lastAction,
    InvitationSendOutcome Function()? lastSendOutcome,
    InvitationUiError Function()? error,
  }) {
    return InvitationState(
      myId: myId != null ? myId() : this.myId,
      myName: myName != null ? myName() : this.myName,
      acquaintanceQrPayload: acquaintanceQrPayload != null ? acquaintanceQrPayload() : this.acquaintanceQrPayload,
      createdDomains: createdDomains != null ? createdDomains() : this.createdDomains,
      incomingItems: incomingItems != null ? incomingItems() : this.incomingItems,
      outgoingItems: outgoingItems != null ? outgoingItems() : this.outgoingItems,
      domainProposals: domainProposals != null ? domainProposals() : this.domainProposals,
      incomingLoading: incomingLoading != null ? incomingLoading() : this.incomingLoading,
      incomingLoadFailed: incomingLoadFailed != null ? incomingLoadFailed() : this.incomingLoadFailed,
      lastInvitation: lastInvitation != null ? lastInvitation() : this.lastInvitation,
      lastAction: lastAction != null ? lastAction() : this.lastAction,
      lastSendOutcome: lastSendOutcome != null ? lastSendOutcome() : this.lastSendOutcome,
      error: error != null ? error() : this.error,
    );
  }

  @override
  List<Object?> get props => [
        myId,
        myName,
        acquaintanceQrPayload,
        createdDomains,
        incomingItems,
        outgoingItems,
        domainProposals,
        incomingLoading,
        incomingLoadFailed,
        lastInvitation,
        lastAction,
        lastSendOutcome,
        error,
      ];
}

sealed class InvitationEvent extends Equatable {
  const InvitationEvent();

  @override
  List<Object?> get props => [];
}

final class InvitationStateInitRequested extends InvitationEvent {
  const InvitationStateInitRequested();
}

final class AcquaintanceQrGenerated extends InvitationEvent {
  const AcquaintanceQrGenerated();
}

final class AcquaintanceQrScanned extends InvitationEvent {
  const AcquaintanceQrScanned(this.qrData);
  final String qrData;

  @override
  List<Object?> get props => [qrData];
}

/// Перечитать списки входящих/исходящих приглашений.
final class IncomingInvitationsRefreshRequested extends InvitationEvent {
  const IncomingInvitationsRefreshRequested();
}

/// Принять одно входящее приглашение по id (P0-9).
final class IncomingInvitationAccepted extends InvitationEvent {
  const IncomingInvitationAccepted(this.invitationId);
  final String invitationId;

  @override
  List<Object?> get props => [invitationId];
}

/// Отклонить одно входящее приглашение по id (P0-9).
final class IncomingInvitationDeclined extends InvitationEvent {
  const IncomingInvitationDeclined(this.invitationId);
  final String invitationId;

  @override
  List<Object?> get props => [invitationId];
}

/// Пригласить контакт в существующий домен (шаг 30).
final class DomainInvitationCreated extends InvitationEvent {
  const DomainInvitationCreated({required this.domain, required this.contact});
  final Domain domain;
  final Contact contact;

  @override
  List<Object?> get props => [domain, contact];
}

/// Перечитать предложения домена для списка «Приглашения» (шаг 30).
final class DomainProposalsRefreshRequested extends InvitationEvent {
  const DomainProposalsRefreshRequested(this.domainId);
  final String domainId;

  @override
  List<Object?> get props => [domainId];
}

/// Голос участника по предложению домена (шаг 30).
final class DomainProposalVoted extends InvitationEvent {
  const DomainProposalVoted({
    required this.proposal,
    required this.domain,
    required this.approved,
  });
  final DomainProposal proposal;
  final Domain domain;
  final bool approved;

  @override
  List<Object?> get props => [proposal, domain, approved];
}

/// Автор отзывает своё pending-предложение (шаг 30).
final class DomainInvitationWithdrawn extends InvitationEvent {
  const DomainInvitationWithdrawn(this.invitation);
  final Invitation invitation;

  @override
  List<Object?> get props => [invitation];
}
