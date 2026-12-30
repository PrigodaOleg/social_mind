import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/state/state.dart';
import '../ui.dart';

class DomainContentPage extends StatelessWidget {
  const DomainContentPage(this.repository, {super.key, this.id});

  static const routeName = '/domain';
  final Repository repository;
  final String? id;

  @override
  Widget build(BuildContext context) {
    final n = Navigator.of(context);
    if (id == null) {
      return TextButton(
          onPressed: () => n.pushNamed(DomainListPage.routeName),
          child: const Text('Domains'));
    }
    return MultiBlocProvider(
      providers: [
        BlocProvider(
          create: (_) => DomainContentBloc(repository: repository, domainId: id!)
            ..add(const DomainContentInitRequested()),
        ),
        // Приглашения домена (шаг 30): список предложений, приглашение
        // контакта, голос и отзыв. Свой экземпляр bloc - состояние
        // приглашений не делится с экраном «Приглашения».
        BlocProvider(
          create: (_) => InvitationBloc(repository: repository)
            ..add(DomainProposalsRefreshRequested(id!)),
        ),
      ],
      child: DomainContentView(repository),
    );
  }
}

class DomainContentView extends StatelessWidget {
  const DomainContentView(this.repository, {super.key});

  final Repository repository;

  Future<void> _createTaskList(BuildContext context, Domain domain) async {
    final l = AppLocalizations.of(context);
    final controller = TextEditingController();
    // Форма с валидатором: «Создать» с пустым именем больше не закрывает
    // диалог молча — под полем показывается ошибка, диалог остаётся открытым
    // (тот же паттерн, что в шторке контактов).
    final formKey = GlobalKey<FormState>();
    final created = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l.newTaskList),
        content: Form(
          key: formKey,
          child: TextFormField(
            key: UiKeys.newTaskListNameField,
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(labelText: l.taskListName),
            validator: (value) =>
                (value == null || value.trim().isEmpty)
                    ? l.taskListNameRequired
                    : null,
            onFieldSubmitted: (_) {
              if (formKey.currentState?.validate() ?? false) {
                Navigator.pop(dialogContext, true);
              }
            },
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(l.cancel)),
          FilledButton(
              key: UiKeys.newTaskListCreateButton,
              onPressed: () {
                if (formKey.currentState?.validate() ?? false) {
                  Navigator.pop(dialogContext, true);
                }
              },
              child: Text(l.create)),
        ],
      ),
    );
    if (created != true) return;
    final list = TaskList(title: controller.text.trim());
    await domain.linkTo(list);
    if (context.mounted) {
      Navigator.of(context).pushNamed('${TaskListPage.routeName}/${list.id}');
    }
  }

  /// Пригласить контакт в домен (шаг 30): пикер моих контактов без
  /// участников и pending-приглашённых; исход отправки - BlocListener
  /// по lastSendOutcome.
  Future<void> _invite(BuildContext context, Domain domain, Repository repository) async {
    final l = AppLocalizations.of(context);
    final candidates =
        await InvitationService(repository).inviteCandidates(domain.id);
    if (!context.mounted) return;
    if (candidates.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l.domainInviteNoCandidates)),
      );
      return;
    }
    final picked = await showContactPickerDialog(
      context,
      contacts: {for (final contact in candidates) contact.id: contact},
    );
    if (picked is! Contact || !context.mounted) return;
    context.read<InvitationBloc>().add(
          DomainInvitationCreated(domain: domain, contact: picked),
        );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final n = Navigator.of(context);
    return BlocListener<InvitationBloc, InvitationState>(
      // Исход приглашения в домен (шаг 30): честная обратная связь
      // (P0-8) - «не отправлено» не должно теряться молча.
      listenWhen: (previous, current) =>
          previous.lastSendOutcome != current.lastSendOutcome ||
          previous.error != current.error,
      listener: (context, state) {
        final messenger = ScaffoldMessenger.of(context);
        if (state.error != null) {
          messenger.showSnackBar(
            SnackBar(content: Text(_invitationErrorText(state.error!, l))),
          );
          return;
        }
        if (state.lastSendOutcome == null) return;
        final text = switch (state.lastSendOutcome!) {
          InvitationSendOutcome.sent => l.domainInviteSent,
          InvitationSendOutcome.offline => l.invitationsSendFailedOffline,
          InvitationSendOutcome.failed => l.invitationsSendFailed,
        };
        messenger.showSnackBar(SnackBar(content: Text(text)));
      },
      child: BlocBuilder<DomainContentBloc, DomainContentState>(
      builder: (context, state) {
        final domain = state.domain;
        // Пока я не разобрался, что делать, мы пришли в это окно по прямой
        // ссылке из WEB на домен, а его нет в репозитории
        if (domain == null) {
          return TextButton(
              onPressed: () => n.pushNamed(HomePage.routeName),
              child: const Text('Home'));
        }
        final bloc = context.read<DomainContentBloc>();
        return Scaffold(
          appBar: AppBar(
            // Заголовок из bloc: переименование из меню видно сразу.
            title: Text(domain.title),
            actions: [
              PopupMenuButton<String>(
                onSelected: (value) async {
                  if (value == 'invite') {
                    await _invite(context, domain, repository);
                    return;
                  }
                  if (value == 'connectStorage') {
                    // Подключить СВОЙ домен к хранилищу по QR-офферу
                    // (шаг 11, storageJoin). Участник карту владельца
                    // не переписывает - пункт только автору домена.
                    if (domain.originatorId != repository.myId) return;
                    final result = await showStorageConnectSheet(
                      context,
                      repository: repository,
                      domain: domain,
                    );
                    if (!context.mounted || result == null) return;
                    final l = AppLocalizations.of(context);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          result == StorageConnectResult.connected
                              ? l.storageConnectSuccess
                              : l.storageConnectFailed,
                        ),
                      ),
                    );
                    return;
                  }
                  if (value != 'rename') return;
                  final name = await showDomainNameDialog(
                    context,
                    title: l.renameDomain,
                    initial: domain.title,
                  );
                  if (name == null || name.trim().isEmpty) return;
                  bloc.add(DomainRenamed(name));
                },
                itemBuilder: (_) => [
                  // Личный домен не приглашает (шаг 16, D19): действие
                  // не показывается; сервис дублирует запретом StateError.
                  if (!domain.isPersonal)
                    PopupMenuItem(
                        value: 'invite', child: Text(l.domainInviteAction)),
                  // storageJoin тоже не для личного домена: хранилище
                  // подключается к общему домену.
                  if (domain.originatorId == repository.myId &&
                      !domain.isPersonal)
                    PopupMenuItem(
                      key: UiKeys.domainConnectStorageMenu,
                      value: 'connectStorage',
                      child: Text(l.domainConnectStorageAction),
                    ), (feat: QR-подключение домена к хранилищу — storageJoin клиентская часть (шаг 11 PR 3))
                  PopupMenuItem(
                      value: 'rename', child: Text(l.renameDomain)),
                ],
              ),
            ],
          ),
          body: ListView(
            padding: EdgeInsets.fromLTRB(
                16, 12, 16, 24 + MediaQuery.of(context).padding.bottom),
            children: [
              // Участники домена (P0-6): read-only обзор; «пригласить» и
              // «исключить» - другие шаги. Имена - только из карточек
              // профилей (чужая User-модель приватна).
              if (domain.participantsIds.isNotEmpty) ...[
                Text(
                  l.domainMembersTitle,
                  style: TextStyle(
                    color: TimelinePalette.of(Theme.of(context).brightness)
                        .textSecondary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final member in state.members)
                      _MemberChip(member: member),
                  ],
                ),
                const SizedBox(height: 16),
              ],
              // Приглашения домена (шаг 30): pending-предложения -
              // согласовать («все согласны»), моё - отозвать. Пушей нет:
              // список обновляется при открытии экрана и после действий.
              BlocBuilder<InvitationBloc, InvitationState>(
                builder: (context, invitationState) {
                  if (invitationState.domainProposals.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  final service = InvitationService(repository);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l.domainInvitationsTitle,
                        style: TextStyle(
                          color: TimelinePalette.of(Theme.of(context).brightness)
                              .textSecondary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final proposal in invitationState.domainProposals)
                        _ProposalTile(
                          proposal: proposal,
                          inviterName: _memberName(service, proposal.invitation.description,
                              proposal.invitation.originatorId),
                          inviteeName: _memberName(service, proposal.invitation.inviteeName,
                              proposal.invitation.inviteeId),
                          onVote: (approved) => context.read<InvitationBloc>().add(
                                DomainProposalVoted(
                                  proposal: proposal,
                                  domain: domain,
                                  approved: approved,
                                ),
                              ),
                          onWithdraw: () => context.read<InvitationBloc>().add(
                                DomainInvitationWithdrawn(proposal.invitation),
                              ),
                        ),
                      const SizedBox(height: 16),
                    ],
                  );
                },
              ),
              Text(
                l.tasksListsTitle,
                style: TextStyle(
                  color: TimelinePalette.of(Theme.of(context).brightness)
                      .textSecondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              for (final MapEntry<String, String> child in domain.children.entries)
                if (child.value == 'TaskList')
                  _ContentTile(
                    icon: Icons.task_alt,
                    title: repository.getModel<TaskList>(child.key)?.title ??
                        child.key,
                    onTap: () =>
                        n.pushNamed('${TaskListPage.routeName}/${child.key}'),
                  )
                else if (child.value == 'ThoughtInbox')
                  _InboxCard(repository: repository, inboxId: child.key),
              const SizedBox(height: 8),
              _ContentTile(
                key: UiKeys.domainAddTaskListTile,
                icon: Icons.playlist_add,
                title: l.addTaskList,
                highlighted: true,
                onTap: () => _createTaskList(context, domain),
              ),
            ],
          ),
        );
      },
      ),
    );
  }
}

/// Приглашение в домен: предложение на согласование (шаг 30). Карточка
/// «кто кого приглашает» + кнопки: моё pending - «Отозвать», чужое без
/// моего голоса - «Согласен»/«Не согласен», остальное - статус.
class _ProposalTile extends StatelessWidget {
  const _ProposalTile({
    required this.proposal,
    required this.inviterName,
    required this.inviteeName,
    required this.onVote,
    required this.onWithdraw,
  });

  final DomainProposal proposal;
  final String inviterName;
  final String inviteeName;
  final ValueChanged<bool> onVote;
  final VoidCallback onWithdraw;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final t = Theme.of(context);
    final invitation = proposal.invitation;
    final Widget action;
    if (proposal.authoredByMe) {
      // Моё предложение: автоголос автора уже стоит в approvals - «Отозвать»
      // (пока pending; решённое предложение не показывается вовсе).
      action = TextButton(
        onPressed: onWithdraw,
        child: Text(l.domainInviteWithdraw),
      );
    } else if (!proposal.votedByMe) {
      action = Wrap(
        spacing: 8,
        children: [
          ElevatedButton(
            onPressed: () => onVote(true),
            child: Text(l.domainInviteApprove),
          ),
          TextButton(
            onPressed: () => onVote(false),
            child: Text(l.domainInviteReject),
          ),
        ],
      );
    } else {
      action = Text(
        _proposalStatusLabel(invitation.status, l),
        style: t.textTheme.bodySmall
            ?.copyWith(color: t.colorScheme.onSurfaceVariant),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l.domainInviteProposal(inviterName, inviteeName),
            style: t.textTheme.titleSmall,
          ),
          const SizedBox(height: 4),
          action,
        ],
      ),
    );
  }
}

/// Имя для карточки предложения: снимок из записи приглашения, затем
/// контакт, затем честный userId.
String _memberName(InvitationService service, String snapshot, String userId) {
  final name = snapshot.trim();
  if (name.isNotEmpty) return name;
  return service.contactNameFor(userId) ?? userId;
}

String _proposalStatusLabel(InvitationStatus status, AppLocalizations l) {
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

String _invitationErrorText(InvitationUiError error, AppLocalizations l) {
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

/// Карточка «Неразобранные мысли · N» (шаг 16): ThoughtInbox в children
/// домена, тап ведёт в «Мастерскую». Старый клиент тип пропускает
/// (фабрика -> null) - карточка не рисуется вовсе.
class _InboxCard extends StatelessWidget {
  const _InboxCard({required this.repository, required this.inboxId});

  final Repository repository;
  final String inboxId;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final inbox = repository.getModel<ThoughtInbox>(inboxId);
    // Контейнер мыслей личного домена; старый клиент тип пропускает
    // (фабрика -> null) - карточка не рисуется вовсе.
    if (inbox == null || inbox.children.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: _ContentTile(
        key: UiKeys.thoughtInboxCard,
        icon: Icons.notes,
        title: l.workshopInboxCard(inbox.children.length),
        onTap: () => Navigator.of(context).pushNamed(WorkshopPage.routeName),
      ),
    );
  }
}

/// Чип участника: кружок с инициалами имени + имя. Себе - метка «Вы»;
/// пока профиль не приехал - плейсхолдер.
class _MemberChip extends StatelessWidget {
  const _MemberChip({required this.member});

  final DomainMemberView member;

  static String _initials(String name) {
    final parts =
        name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '';
    return parts.take(2).map((p) => p[0].toUpperCase()).join();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    final name = member.name?.trim() ?? '';
    final label = member.isSelf
        ? l.domainMemberYou
        : (name.isEmpty ? l.domainMemberUnknown : name);
    final initials = _initials(name);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: palette.chipBg,
              shape: BoxShape.circle,
              border: Border.all(color: palette.border),
            ),
            alignment: Alignment.center,
            child: initials.isEmpty
                ? Icon(Icons.person, size: 15, color: palette.textSecondary)
                : Text(
                    initials,
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
          ),
          const SizedBox(width: 8),
          Text(
            label,
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// Строка содержимого домена в стиле таймлайна: карточка с тонкой рамкой,
/// иконка в чипе, шеврон. [highlighted] — строка действия («добавить»).
class _ContentTile extends StatelessWidget {
  const _ContentTile({
    super.key,
    required this.icon,
    required this.title,
    required this.onTap,
    this.highlighted = false,
  });

  final IconData icon;
  final String title;
  final VoidCallback onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    final tone =
        highlighted ? TimelinePalette.accent : palette.textPrimary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: palette.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: palette.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: palette.chipBg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: palette.border),
                  ),
                  child: Icon(icon, size: 20, color: tone),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: tone,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (!highlighted)
                  Icon(
                    Icons.chevron_right,
                    size: 20,
                    color: palette.textSecondary,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
