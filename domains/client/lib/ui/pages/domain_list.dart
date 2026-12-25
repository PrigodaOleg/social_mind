import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kinnee/state/state.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import '../ui.dart';


class DomainListPage extends StatelessWidget {
  static const routeName = '/domains';
  const DomainListPage(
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
      create: (context) => DomainListBloc(repository: repository)..add(const DomainListStateInitRequested()),
      child: const DomainListView(),
    );
  }
}

class DomainListView extends StatelessWidget {
  const DomainListView({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final n = Navigator.of(context);
    final b = BlocProvider.of<DomainListBloc>(context);
    return BlocProvider<DomainListBloc>.value(
      value: context.read<DomainListBloc>(),
      // Метки «не подтверждено» по событиям очереди синка - без опросов
      // (docs/ai/11-ui-background-work.md). Репозиторий - синглтон:
      // экземпляр берётся глобально (замечание ревью шага 15).
      child: SyncPendingWatcher(
        repository: Repository.instance,
        builder: (context, pendingIds) =>
            BlocBuilder<DomainListBloc, DomainListState>(
          builder: (context, state) {
          final domains = state.domains.values.toList();
          return Scaffold(
            appBar: AppBar(
              title: Text(l.domainListPageName),
            ),
            floatingActionButton: FloatingActionButton(
              key: Keys.domainCreateFab,
              onPressed: () async {
                // Имя задаётся при создании (P0-5), не захардкожено.
                final name = await showDomainNameDialog(
                  context,
                  title: l.newDomainDialogTitle,
                );
                if (name == null || name.trim().isEmpty) return;
                b.add(DomainCreationRequested(name));
              },
              child: const Icon(Icons.add),
            ),
            body: domains.isEmpty
                ? Center(
                    child: Text(
                      l.domainListEmpty,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: TimelinePalette.of(Theme.of(context).brightness)
                            .textSecondary,
                        fontSize: 14,
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: EdgeInsets.fromLTRB(
                        16, 12, 16, 88 + MediaQuery.of(context).padding.bottom),
                    itemCount: domains.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final domain = domains[index];
                      return _DomainCard(
                        key: Keys.domainCard(domain.id),
                        title: domain.title,
                        pending: pendingIds.contains(domain.id),
                        pendingTooltip: l.taskNotConfirmedTooltip,
                        onTap: () => n.pushNamed(
                          '${DomainContentPage.routeName}/${domain.id}',
                          arguments: {'id': domain.id},
                        ),
                        // Переименование — под меню карточки (P0-4),
                        // не кнопкой на тайле.
                        onRename: () async {
                          final name = await showDomainNameDialog(
                            context,
                            title: l.renameDomain,
                            initial: domain.title,
                          );
                          if (name == null || name.trim().isEmpty) return;
                          b.add(DomainChangingRequested(
                            domain: domain,
                            title: name,
                          ));
                        },
                      );
                    },
                  ),
          );
          },
        ),
      ),
    );
  }
}

/// Карточка домена в стиле таймлайна: тонкая рамка, иконка в чипе, шеврон.
class _DomainCard extends StatelessWidget {
  const _DomainCard({
    super.key,
    required this.title,
    required this.onTap,
    this.pending = false,
    this.pendingTooltip,
    this.onRename,
  });

  final String title;
  final VoidCallback onTap;

  /// Переименование домена (меню карточки); null - меню не рисуется.
  final Future<void> Function()? onRename;

  /// Правка домена ещё не подтверждена сервером: тихая метка-часы
  /// (docs/ai/11-ui-background-work.md).
  final bool pending;
  final String? pendingTooltip;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final palette = TimelinePalette.of(Theme.of(context).brightness);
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
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: palette.chipBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: palette.border),
                ),
                child: Icon(
                  Icons.group_work,
                  size: 20,
                  color: palette.textPrimary,
                ),
              ),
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
              if (pending && (pendingTooltip?.isNotEmpty ?? false))
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Tooltip(
                    message: pendingTooltip ?? '',
                    child: Icon(
                      Icons.history,
                      size: 14,
                      color: palette.textSecondary,
                    ),
                  ),
                ),
              if (onRename != null)
                PopupMenuButton<String>(
                  padding: EdgeInsets.zero,
                  icon: Icon(
                    Icons.more_vert,
                    size: 18,
                    color: palette.textSecondary,
                  ),
                  onSelected: (value) {
                    if (value == 'rename') onRename!();
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                        value: 'rename', child: Text(l.renameDomain)),
                  ],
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
