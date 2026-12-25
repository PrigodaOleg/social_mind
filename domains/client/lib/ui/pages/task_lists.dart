import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kinnee/state/state.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import '../ui.dart';

class TaskListsPage extends StatelessWidget {
  static const routeName = '/tasklists';
  const TaskListsPage(
    this.repository,
    {
      super.key,
      this.title,
    }
  );
  final String? title;
  final Repository repository;

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) => TaskListsBloc(repository: repository)..add(const TaskListsStateInitRequested()),
      child: const TaskListsView(),
    );
  }
}

class TaskListsView extends StatelessWidget {
  const TaskListsView({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final n = Navigator.of(context);
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    return BlocProvider<TaskListsBloc>.value(
      value: context.read<TaskListsBloc>(),
      child: BlocBuilder<TaskListsBloc, TaskListsState>(
        builder: (context, state) {
          final lists = state.lists.values.toList();
          return Scaffold(
            appBar: AppBar(
              title: Text(l.taskListsPageName),
            ),
            floatingActionButton: FloatingActionButton(
              key: Keys.taskListCreateFab,
              onPressed: () {
                context.read<TaskListsBloc>().add(
                  TaskListCreationRequested(l.taskListDefaultName)
                );
              },
              child: const Icon(Icons.add),
            ),
            body: lists.isEmpty
                ? Center(
                    child: Text(
                      l.taskListsEmpty,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 14,
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: EdgeInsets.fromLTRB(
                        16, 12, 16, 88 + MediaQuery.of(context).padding.bottom),
                    itemCount: lists.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final list = lists[index];
                      return _TaskListCard(
                        key: Keys.taskListCard(list.id),
                        palette: palette,
                        title: list.title,
                        onTap: () =>
                            n.pushNamed('${TaskListPage.routeName}/${list.id}'),
                      );
                    },
                  ),
          );
        }
      )
    );
  }
}

/// Карточка списка задач в стиле таймлайна: тонкая рамка, иконка, шеврон.
class _TaskListCard extends StatelessWidget {
  const _TaskListCard({
    super.key,
    required this.palette,
    required this.title,
    required this.onTap,
  });

  final TimelinePalette palette;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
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
              Icon(Icons.task_alt, size: 20, color: palette.textSecondary),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Icon(
                Icons.chevron_right,
                size: 20,
                color: palette.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
