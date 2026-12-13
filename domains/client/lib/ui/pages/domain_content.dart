import 'package:flutter/material.dart';
import 'package:kinnee/repository/repository.dart';
import '../ui.dart';

class DomainContentPage extends StatelessWidget {
  const DomainContentPage(this.repository, {super.key, this.id});

  static const routeName = '/domain';
  final Repository repository;
  final String? id;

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
    if (id == null) {
      return TextButton(
          onPressed: () => n.pushNamed(DomainListPage.routeName),
          child: const Text('Domains'));
    }

    Domain? domain = repository.getModel<Domain>(id!);
    // Пока я не разобрался, что делать, мы пришли в это окно по прямой ссылке из WEB на домен,
    // а его нет в репозитории
    if (domain == null) {
      return TextButton(
          onPressed: () => n.pushNamed(HomePage.routeName),
          child: const Text('Home'));
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(domain.title),
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
            16, 12, 16, 24 + MediaQuery.of(context).padding.bottom),
        children: [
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
            icon: Icons.playlist_add,
            title: l.addTaskList,
            highlighted: true,
            onTap: () => _createTaskList(context, domain),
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
