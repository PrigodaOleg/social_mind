// Contact list page: shows the contacts of the current user's contact list.
// Contacts are created only through the acquaintance flow (QR/payload) and
// can be edited (alias) or deleted from the contact dialog.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/state/state.dart';
import '../ui.dart';

class ContactListPage extends StatelessWidget {
  static const routeName = '/contacts';

  const ContactListPage(
    this.repository, {
    super.key,
    this.title,
  });

  final String? title;
  final Repository repository;

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) => ContactListBloc(repository: repository)
        ..add(const ContactListInitRequested()),
      child: ContactListView(title: title),
    );
  }
}

class ContactListView extends StatelessWidget {
  const ContactListView({super.key, this.title});

  final String? title;

  @override
  Widget build(BuildContext context) {
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    final l = AppLocalizations.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(title ?? l.contactListPageName),
      ),
      body: BlocBuilder<ContactListBloc, ContactListState>(
        builder: (context, state) {
          if (state.status != ContactListStatus.ready) {
            return const Center(child: CircularProgressIndicator());
          }
          final contacts = state.contacts.values.toList()
            ..sort((a, b) => a.displayName.compareTo(b.displayName));
          if (contacts.isEmpty) {
            return Center(
              child: Text(
                l.contactListEmpty,
                textAlign: TextAlign.center,
                style: TextStyle(color: palette.textSecondary, fontSize: 14),
              ),
            );
          }
          return ListView.separated(
            padding: EdgeInsets.fromLTRB(
                16, 12, 16, 88 + MediaQuery.of(context).padding.bottom),
            itemCount: contacts.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final contact = contacts[index];
              return Material(
                color: palette.card,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: palette.border),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => _showContactDialog(context, contact),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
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
                            Icons.person,
                            size: 20,
                            color: palette.textSecondary,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                contact.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: palette.textPrimary,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (contact.userId.isNotEmpty)
                                Text(
                                  contact.userId,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: palette.textSecondary,
                                    fontSize: 12,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: l.contactListAdd,
        // Контакты создаются только через знакомство (QR/payload):
        // ручного ввода UUID нет.
        onPressed: () => Navigator.of(context)
            .pushNamed(InvitationPage.routeName),
        child: const Icon(Icons.person_add),
      ),
    );
  }

  Future<bool> _confirmDelete(BuildContext context, Contact contact) async {
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(AppLocalizations.of(dialogContext).contactListDelete),
            content: Text(
              AppLocalizations.of(dialogContext)
                  .contactListDeleteConfirm(contact.displayName),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(MaterialLocalizations.of(dialogContext)
                    .cancelButtonLabel),
              ),
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(AppLocalizations.of(dialogContext).contactListDelete),
              ),
            ],
          ),
        ) ??
        false;
  }

  /// Диалог контакта: read-only userId с копированием, правка псевдонима
  /// и удаление (редкое действие — не на тайле).
  Future<void> _showContactDialog(
    BuildContext context,
    Contact contact,
  ) async {
    final b = BlocProvider.of<ContactListBloc>(context);
    final l = AppLocalizations.of(context);
    final aliasController = TextEditingController(text: contact.alias ?? '');

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(contact.displayName, maxLines: 2),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // userId — идентификатор модели, неизменяем: только показать
            // и скопировать, редактирование запрещено.
            Row(
              children: [
                Expanded(
                  child: Text(
                    contact.userId,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color:
                          Theme.of(dialogContext).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.copy, size: 18),
                  tooltip: l.contactListCopyId,
                  onPressed: () async {
                    await Clipboard.setData(
                        ClipboardData(text: contact.userId));
                    if (dialogContext.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(l.contactListCopied)),
                      );
                    }
                  },
                ),
              ],
            ),
            TextFormField(
              controller: aliasController,
              // Единственное поле правки: псевдоним. Пустое значение =
              // показывать имя носителя (placeholder показывает текущее
              // отображаемое имя).
              decoration: InputDecoration(
                labelText: l.contactListAliasLabel,
                hintText: contact.displayName,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.of(dialogContext).pop();
              final confirmed = await _confirmDelete(context, contact);
              if (confirmed && context.mounted) {
                b.add(ContactListContactDeleted(contactId: contact.id));
              }
            },
            child: Text(
              AppLocalizations.of(dialogContext).contactListDelete,
              style: TextStyle(
                color: Theme.of(dialogContext).colorScheme.error,
              ),
            ),
          ),
          TextButton(
            onPressed: () {
              b.add(ContactListContactEdited(
                contactId: contact.id,
                alias: aliasController.text.trim(),
              ));
              Navigator.of(dialogContext).pop();
            },
            child:
                Text(MaterialLocalizations.of(dialogContext).okButtonLabel),
          ),
        ],
      ),
    );
  }
}
