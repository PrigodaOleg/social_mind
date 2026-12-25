import 'package:flutter/material.dart';

import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';

/// Диалог ввода имени домена — общий для создания и переименования
/// (шаг 25, P0-4/P0-5). Валидация: пустое/пробельное имя — ошибка под
/// полем, диалог остаётся открытым («Сохранить» не закрывает молча).
///
/// Контроллер принадлежит виджету диалога, а не вызывающему коду:
/// dispose после await showDialog срабатывает, пока exit-переход ещё
/// строит TextField с этим контроллером, что приводит к ассерту
/// фреймворка '_dependents.isEmpty' (см. pages/task_list.dart).
Future<String?> showDomainNameDialog(
  BuildContext context, {
  required String title,
  String? initial,
}) {
  return showDialog<String>(
    context: context,
    builder: (dialogContext) =>
        _DomainNameDialog(title: title, initial: initial),
  );
}

class _DomainNameDialog extends StatefulWidget {
  const _DomainNameDialog({required this.title, this.initial});

  final String title;
  final String? initial;

  @override
  State<_DomainNameDialog> createState() => _DomainNameDialogState();
}

class _DomainNameDialogState extends State<_DomainNameDialog> {
  late final TextEditingController _controller;
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initial ?? '');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (_formKey.currentState?.validate() ?? false) {
      Navigator.pop(context, _controller.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: Form(
        key: _formKey,
        child: TextFormField(
          key: Keys.dialogNameField,
          controller: _controller,
          autofocus: true,
          decoration: InputDecoration(labelText: l.domainName),
          validator: (value) =>
              (value == null || value.trim().isEmpty)
                  ? l.domainNameRequired
                  : null,
          onFieldSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l.cancel)),
        FilledButton(
            key: Keys.dialogSaveButton,
            onPressed: _submit,
            child: Text(l.save)),
      ],
    );
  }
}
