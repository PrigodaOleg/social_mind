import 'package:bloc/bloc.dart';
import 'package:kinnee/repository/repository.dart';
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
    on<DomainInvitationQrScanned>(_onDomainInvitationQrScanned);
    on<DomainInvitationAccepted>(_onDomainInvitationAccepted);
    on<InvitationVoted>(_onInvitationVoted);
  }

  final Repository _repo;
  final InvitationService _invitationService;

  @override
  Future<void> close() {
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
    await _refreshLists(emit);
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
      print('InvitationBloc: send acquaintance failed: $e');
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
      print('InvitationBloc: accept ${event.invitationId} failed: $e');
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
      print('InvitationBloc: decline ${event.invitationId} failed: $e');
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

  /// Создать приглашение в домен (участником).
  Future<void> _onDomainInvitationCreated(
    DomainInvitationCreated event,
    Emitter<InvitationState> emit,
  ) async {
    try {
      final invitation = await _invitationService.createDomainInvitation(
        domain: event.domain,
        inviteeId: event.inviteeId,
        role: event.role,
      );
      final qrData = _invitationService.domainInvitationQrPayload(invitation);
      emit(state.copyWith(
        domainInvitationQrPayload: () => qrData,
        lastInvitation: () => invitation,
        lastAction: () => 'domain_invitation_created:${invitation.id}',
      ));
      await _refreshLists(emit);
    } catch (e) {
      print('InvitationBloc: create domain invitation failed: $e');
      emit(state.copyWith(error: () => InvitationUiError.generic));
    }
  }

  /// Отсканирован QR приглашения в домен - читаем приглашение и принимаем.
  Future<void> _onDomainInvitationQrScanned(
    DomainInvitationQrScanned event,
    Emitter<InvitationState> emit,
  ) async {
    final parsed = InvitationService.parseDomainInvitationQr(event.qrData);
    if (parsed == null) {
      emit(state.copyWith(error: () => InvitationUiError.invalidQr));
      return;
    }
    try {
      final invitation = await _invitationService.readDomainInvitation(parsed.invitationId);
      if (invitation == null) {
        emit(state.copyWith(error: () => InvitationUiError.invitationNotFound));
        return;
      }
      emit(state.copyWith(lastInvitation: () => invitation, lastAction: () => 'domain_invitation_read'));
    } catch (e) {
      print('InvitationBloc: read domain invitation failed: $e');
      emit(state.copyWith(error: () => InvitationUiError.generic));
    }
  }

  /// Приглашаемый принимает приглашение в домен.
  Future<void> _onDomainInvitationAccepted(
    DomainInvitationAccepted event,
    Emitter<InvitationState> emit,
  ) async {
    try {
      final invitation = await _invitationService.acceptDomainInvitation(event.invitation);
      emit(state.copyWith(lastInvitation: () => invitation, lastAction: () => 'domain_invitation_accepted'));
    } catch (e) {
      print('InvitationBloc: accept domain invitation failed: $e');
      emit(state.copyWith(error: () => InvitationUiError.generic));
    }
  }

  /// Участник голосует за приглашение (консенсус).
  Future<void> _onInvitationVoted(
    InvitationVoted event,
    Emitter<InvitationState> emit,
  ) async {
    try {
      await _invitationService.voteForInvitation(event.invitation, event.domain, approved: event.approved);
      emit(state.copyWith(lastAction: () => 'voted:${event.approved}'));
    } catch (e) {
      print('InvitationBloc: vote failed: $e');
      emit(state.copyWith(error: () => InvitationUiError.generic));
    }
  }
}

class InvitationState extends Equatable {
  const InvitationState({
    this.myId = '',
    this.myName = '',
    this.acquaintanceQrPayload,
    this.domainInvitationQrPayload,
    this.createdDomains = const [],
    this.incomingItems = const [],
    this.outgoingItems = const [],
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
  final String? domainInvitationQrPayload;
  final List<Domain> createdDomains;

  /// Входящие приглашения (карточки с именем отправителя и статусом).
  final List<InvitationListItem> incomingItems;

  /// Исходящие приглашения (мои, со статусами).
  final List<InvitationListItem> outgoingItems;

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
    String Function()? domainInvitationQrPayload,
    List<Domain> Function()? createdDomains,
    List<InvitationListItem> Function()? incomingItems,
    List<InvitationListItem> Function()? outgoingItems,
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
      domainInvitationQrPayload:
          domainInvitationQrPayload != null ? domainInvitationQrPayload() : this.domainInvitationQrPayload,
      createdDomains: createdDomains != null ? createdDomains() : this.createdDomains,
      incomingItems: incomingItems != null ? incomingItems() : this.incomingItems,
      outgoingItems: outgoingItems != null ? outgoingItems() : this.outgoingItems,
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
        domainInvitationQrPayload,
        createdDomains,
        incomingItems,
        outgoingItems,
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

final class DomainInvitationCreated extends InvitationEvent {
  const DomainInvitationCreated({required this.domain, required this.inviteeId, this.role = InvitationRole.participant});
  final Domain domain;
  final String inviteeId;
  final InvitationRole role;

  @override
  List<Object?> get props => [domain, inviteeId, role];
}

final class DomainInvitationQrScanned extends InvitationEvent {
  const DomainInvitationQrScanned(this.qrData);
  final String qrData;

  @override
  List<Object?> get props => [qrData];
}

final class DomainInvitationAccepted extends InvitationEvent {
  const DomainInvitationAccepted(this.invitation);
  final Invitation invitation;

  @override
  List<Object?> get props => [invitation];
}

final class InvitationVoted extends InvitationEvent {
  const InvitationVoted({required this.invitation, required this.domain, required this.approved});
  final Invitation invitation;
  final Domain domain;
  final bool approved;

  @override
  List<Object?> get props => [invitation, domain, approved];
}
