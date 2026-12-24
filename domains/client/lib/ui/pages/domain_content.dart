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
    return BlocProvider(
      create: (_) => DomainContentBloc(repository: repository, domainId: id!)
        ..add(const DomainContentInitRequested()),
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

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final n = Navigator.of(context);
    return BlocBuilder<DomainContentBloc, DomainContentState>(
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
                  ),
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
