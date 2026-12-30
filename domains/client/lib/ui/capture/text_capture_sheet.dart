import 'package:flutter/material.dart';
import 'package:kinnee/state/state.dart';

import '../keys.dart';
import '../l10n/app_localizations.dart';

/// Текстовый захват (6.1): лист «Записать мысль» — тап по «Ядру».
/// Autofocus, multiline, «Сохранить» по IME-действию; кнопки микрофона
/// в листе нет (D17). Пустой текст модель не создаёт (контроллер).
///
/// Лист живёт на корневом навигаторе (ВЫШЕ BlocProvider'ов из builder),
/// поэтому bloc передаётся аргументом, не читается из context листа.
/// Контроллер поля - собственность листа (StatefulWidget): dispose в
/// State.dispose - exit-анимация шторки перестраивает TextField и после
/// pop, внешний dispose в finally ронял «used after being disposed».
Future<void> showTextCaptureSheet(BuildContext context, CaptureBloc bloc) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _TextCaptureSheet(bloc: bloc),
  );
}

class _TextCaptureSheet extends StatefulWidget {
  const _TextCaptureSheet({required this.bloc});

  final CaptureBloc bloc;

  @override
  State<_TextCaptureSheet> createState() => _TextCaptureSheetState();
}

class _TextCaptureSheetState extends State<_TextCaptureSheet> {
  final _controller = TextEditingController();

  void _submit(String value) {
    if (value.trim().isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    widget.bloc.add(CaptureTextSubmitted(value));
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        16 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l.textCaptureTitle,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            key: UiKeys.captureTextField,
            controller: _controller,
            autofocus: true,
            maxLines: null,
            minLines: 2,
            textInputAction: TextInputAction.send,
            decoration: InputDecoration(
              hintText: l.textCaptureHint,
              border: const OutlineInputBorder(),
            ),
            onSubmitted: _submit,
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              key: UiKeys.captureSubmit,
              onPressed: () => _submit(_controller.text),
              child: Text(l.textCaptureSave),
            ),
          ),
        ],
      ),
    );
  }
}
