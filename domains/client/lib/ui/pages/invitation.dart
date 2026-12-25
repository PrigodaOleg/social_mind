// Страница приглашений: знакомство (QR) и приглашение в домен.
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import 'package:kinnee/state/state.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import '../ui.dart';
import '../widgets.dart';

class InvitationPage extends StatelessWidget {
  static const routeName = '/invitations';
  const InvitationPage(this.repository, {super.key, this.d});
  final Repository repository;

  // Данные приглашения из deeplink/веб-ссылки: /invitations?d=<payload>
  // (см. mapInvitationLinkToRouterUri в deep_links.dart).
  final String? d;

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) => InvitationBloc(repository: repository)
        ..add(const InvitationStateInitRequested()),
      child: InvitationView(d: d, repository: repository),
    );
  }
}

class InvitationView extends StatefulWidget {
  const InvitationView({super.key, this.d, required this.repository});

  final String? d;

  // Локальные данные страницы (имя создателя домена - из контактов):
  // читаются напрямую из хранилища, сетевых операций нет (local-first).
  final Repository repository;

  @override
  State<InvitationView> createState() => _InvitationViewState();
}

class _InvitationViewState extends State<InvitationView> {
  final _qrInputController = TextEditingController();

  // Имя создателя домена для карточки domainJoin - из контактов; сервис
  // без состояния, держим одним полем (как в bloc).
  late final InvitationService _invitationService = InvitationService(widget.repository);

  // Deeplink-приглашение обрабатывается один раз за жизнь страницы
  // (защита от повторного срабатывания на rebuild).
  bool _deepLinkProcessed = false;

  @override
  void initState() {
    super.initState();
    if (widget.d != null && widget.d!.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _processDeepLink());
    }
  }

  // Обработка d из deeplink: разбор и диалог подтверждения перед отправкой
  // события в bloc. Нераспознанные данные - SnackBar.
  void _processDeepLink() {
    if (!mounted || _deepLinkProcessed) return;
    _deepLinkProcessed = true;
    final d = widget.d!;
    final acquaintance = InvitationService.parseAcquaintanceQr(d);
    if (acquaintance != null) {
      final l = AppLocalizations.of(context);
      _showConfirmDialog(
        title: l.invitationsConfirmAcquaintanceTitle,
        body: l.invitationsConfirmAcquaintanceBody(acquaintance.name),
        onConfirm: () => _dispatchParsed(d),
      );
      return;
    }
    _showNotRecognized();
  }

  // Отправить в bloc событие, соответствующее типу разобранного приглашения.
  void _dispatchParsed(String data) {
    final b = BlocProvider.of<InvitationBloc>(context);
    if (InvitationService.parseAcquaintanceQr(data) != null) {
      b.add(AcquaintanceQrScanned(data));
    } else {
      _showNotRecognized();
    }
  }

  void _showNotRecognized() {
    if (!mounted) return;
    final l = AppLocalizations.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l.qrNotRecognized)),
    );
  }

  Future<void> _showConfirmDialog({
    required String title,
    required String body,
    required VoidCallback onConfirm,
  }) async {
    final l = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l.confirm),
          ),
        ],
      ),
    );
    if (confirmed == true) onConfirm();
  }

  // Сканирование QR камерой (только android/ios): ждем строку из QrScannerPage.
  Future<void> _scanQr() async {
    final result = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScannerPage()),
    );
    if (!mounted || result == null || result.isEmpty) return;
    _dispatchParsed(result);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final l = AppLocalizations.of(context);
    final b = BlocProvider.of<InvitationBloc>(context);
    final scanQrAvailable = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    return Scaffold(
      appBar: AppBar(
        title: Text(l.invitationsPageTitle),
      ),
      body: BlocBuilder<InvitationBloc, InvitationState>(
        builder: (context, state) {
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // # Знакомство: показать мой QR
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l.invitationsAcquaintanceTitle, style: t.textTheme.titleLarge),
                      const SizedBox(height: 8),
                      Text(l.invitationsAcquaintanceHint),
                      const SizedBox(height: 8),
                      ElevatedButton(
                        key: Keys.invitationShowMyQrButton,
                        onPressed: () => b.add(const AcquaintanceQrGenerated()),
                        child: Text(l.invitationsShowMyQr),
                      ),
                      if (state.acquaintanceQrPayload != null)
                        Center(
                          // Общий виджет QR знакомства (тот же, что в
                          // профиле): payload собран InvitationService,
                          // неполный профиль - подсказка вместо QR.
                          child: AcquaintanceQr(
                            payload: state.acquaintanceQrPayload!,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              // # Знакомство: отсканировать чужой QR (сканер или ввод данных QR вручную)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l.invitationsSendByQrTitle),
                      const SizedBox(height: 8),
                      TextField(
                        key: Keys.invitationQrDataField,
                        controller: _qrInputController,
                        decoration: InputDecoration(
                          labelText: l.invitationsQrDataLabel,
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          ElevatedButton(
                            key: Keys.invitationSendAcquaintanceButton,
                            onPressed: () => _dispatchParsed(_qrInputController.text),
                            child: Text(l.invitationsSendAcquaintance),
                          ),
                          if (scanQrAvailable)
                            ElevatedButton(
                              onPressed: _scanQr,
                              child: Text(l.invitationsScanQr),
                            ),
                        ],
                      ),
                      // Честный исход отправки (P0-8): введенные данные не
                      // очищаются - при неудаче можно повторить попытку.
                      if (state.lastSendOutcome != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Row(
                            key: Keys.invitationSendOutcomeRow,
                            children: [
                              Icon(
                                state.lastSendOutcome == InvitationSendOutcome.sent
                                    ? Icons.check_circle
                                    : Icons.error_outline,
                                size: 18,
                                color: state.lastSendOutcome == InvitationSendOutcome.sent
                                    ? t.colorScheme.primary
                                    : t.colorScheme.error,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  switch (state.lastSendOutcome!) {
                                    InvitationSendOutcome.sent => l.invitationsSentOk,
                                    InvitationSendOutcome.offline => l.invitationsSendFailedOffline,
                                    InvitationSendOutcome.failed => l.invitationsSendFailed,
                                  },
                                  style: TextStyle(
                                    color: state.lastSendOutcome == InvitationSendOutcome.sent
                                        ? t.colorScheme.primary
                                        : t.colorScheme.error,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              // # Входящие: список по одному, решение по каждому (P0-9)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l.invitationsIncomingTitle),
                      const SizedBox(height: 8),
                      ElevatedButton(
                        key: Keys.invitationRefreshButton,
                        onPressed: () => b.add(const IncomingInvitationsRefreshRequested()),
                        child: Text(l.invitationsRefresh),
                      ),
                      if (state.incomingLoading)
                        const Padding(
                          padding: EdgeInsets.only(top: 8),
                          child: SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                      if (state.incomingLoadFailed)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            l.invitationsIncomingLoadFailed,
                            style: TextStyle(color: t.colorScheme.error),
                          ),
                        )
                      else if (!state.incomingLoading && state.incomingItems.isEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            l.invitationsNoIncoming,
                            style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
                          ),
                        ),
                      // Карточка на каждое приглашение: имя отправителя,
                      // статус, кнопки только пока решение не принято.
                      // domainJoin - отдельная карточка «вход в общий домен»:
                      // партнёр путал её с новым знакомством.
                      for (final item in state.incomingItems)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (item.invitation.invitationType ==
                                      InvitationType.domainJoin &&
                                  item.invitation.description.isNotEmpty) ...[
                                // Новая форма (шаг 30): заголовок собирает
                                // читающая сторона, снимки - в записи.
                                Text(
                                  _incomingTitle(item, l),
                                  style: t.textTheme.titleSmall,
                                ),
                                Text(
                                  l.domainInviteFrom(
                                      item.invitation.description),
                                  style: t.textTheme.bodySmall
                                      ?.copyWith(color: t.colorScheme.onSurfaceVariant),
                                ),
                              ] else if (item.invitation.invitationType ==
                                  InvitationType.domainJoin) ...[
                                // Легаси domainJoin (#156): карточка «вход в
                                // общий домен» - партнёр путал её с новым
                                // знакомством. Имя домена - в заголовке
                                // приглашения.
                                Text(l.invitationsIncomingDomainJoinTitle,
                                    style: t.textTheme.titleSmall),
                                if (item.displayName.isNotEmpty)
                                  Text(
                                    item.displayName,
                                    style: t.textTheme.bodySmall?.copyWith(
                                        color: t.colorScheme.onSurfaceVariant),
                                  ),
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(_domainJoinBody(item, l),
                                      style: t.textTheme.bodySmall),
                                ),
                              ] else
                                Text(
                                  item.displayName.isEmpty ? l.invitationsUnknownSender : item.displayName,
                                  style: t.textTheme.titleSmall,
                                ),
                              Text(
                                _statusLabel(item.invitation.status, l),
                                style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
                              ),
                              if (item.isDecidable)
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Wrap(
                                    spacing: 8,
                                    children: [
                                      ElevatedButton(
                                        key: Keys.invitationAcceptButton,
                                        onPressed: () => b.add(IncomingInvitationAccepted(item.invitation.id)),
                                        child: Text(l.invitationsAccept),
                                      ),
                                      TextButton(
                                        onPressed: () => b.add(IncomingInvitationDeclined(item.invitation.id)),
                                        child: Text(l.invitationsDecline),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                      for (final domain in state.createdDomains)
                        ListTile(
                          leading: const Icon(Icons.domain),
                          title: Text(domain.title),
                          subtitle: Text(l.invitationsDomainCreated(domain.participantsIds.length)),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              // # Исходящие: мои приглашения со статусами (P1-16)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l.invitationsOutgoingTitle),
                      if (state.outgoingItems.isEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            l.invitationsOutgoingEmpty,
                            style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
                          ),
                        ),
                      for (final item in state.outgoingItems)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(item.displayName, style: t.textTheme.titleSmall),
                              Text(
                                _statusLabel(item.invitation.status, l),
                                style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (state.error != null)
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(
                    _errorMessage(state.error!, l),
                    style: TextStyle(color: t.colorScheme.error),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  // Тело карточки domainJoin: кто создал домен. Имя создателя - из
  // контакта, записанного при отправке знакомства; контакта нет
  // (легаси-приглашение) - формулировка без имени. contactNameFor
  // читает локальное хранилище напрямую и синк не будит.
  String _domainJoinBody(InvitationListItem item, AppLocalizations l) {
    // Нет пользователя (myId == null) - до контактов не дойти: me бросил бы
    // StateError; честный вариант формулировки без имени.
    if (widget.repository.myId == null) return l.invitationsIncomingDomainJoinBodyWithoutName;
    final creator = _invitationService.contactNameFor(item.invitation.originatorId);
    final name = creator?.trim() ?? '';
    return name.isEmpty
        ? l.invitationsIncomingDomainJoinBodyWithoutName
        : l.invitationsIncomingDomainJoinBody(name);
  }

  // Человекочитаемая метка статуса приглашения (P1-16), ARB en+ru.
  /// Заголовок входящей карточки (шаг 30): у domainJoin новой формы -
  /// «Приглашение в группу «домен»» (префикс - ARB читающей стороны);
  /// легаси-записи (title собран на устройстве автора, description пуст)
  /// и знакомства - как раньше, displayName.
  String _incomingTitle(InvitationListItem item, AppLocalizations l) {
    final invitation = item.invitation;
    if (invitation.invitationType == InvitationType.domainJoin &&
        invitation.description.isNotEmpty) {
      return l.domainInviteCard(invitation.title);
    }
    return item.displayName.isEmpty ? l.invitationsUnknownSender : item.displayName;
  }

  String _statusLabel(InvitationStatus status, AppLocalizations l) {
    switch (status) {
      case InvitationStatus.pending:
        return l.invitationsStatusPending;
      case InvitationStatus.approved:
        return l.invitationsStatusApproved;
      case InvitationStatus.declined:
        return l.invitationsStatusDeclined;
      case InvitationStatus.accepted:
        return l.invitationsStatusAccepted;
      case InvitationStatus.canceled:
        return l.invitationsStatusCanceled;
    }
  }

  // Человекочитаемый текст ошибки (P2-10): без сырых строк и деталей
  // исключения - техническая причина уходит в лог в bloc.
  String _errorMessage(InvitationUiError error, AppLocalizations l) {
    switch (error) {
      case InvitationUiError.invalidQr:
        return l.invitationsErrorInvalidQr;
      case InvitationUiError.invitationNotFound:
        return l.invitationsErrorNotFound;
      case InvitationUiError.sendFailed:
        return l.invitationsSendFailed;
      case InvitationUiError.offline:
        return l.invitationsErrorOffline;
      case InvitationUiError.generic:
        return l.invitationsErrorGeneric;
    }
  }

  @override
  void dispose() {
    _qrInputController.dispose();
    super.dispose();
  }
}
