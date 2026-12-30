import 'package:flutter/material.dart';
import 'package:kinnee/state/state.dart';

import '../keys.dart';
import '../l10n/app_localizations.dart';

/// Текстовый захват (6.1): лист «Записать мысль» — тап по «Ядру».
/// Autofocus, multiline, «Сохранить» по IME-действию; кнопки микрофона
/// в листе нет (D17). Пустой текст модель не создаёт (контроллер).
///
/// Лист живёт на корневом навигаторе (ВЫШЕ BlocProvider'ов из builder),
/// поэтому bloc передаётся аргументом, не читается из context.
Future<void> showTextCaptureSheet(BuildContext context, CaptureBloc bloc) async {
  final controller = TextEditingController();
  try {
    await _showSheet(context, bloc, controller);
  } finally {
    controller.dispose();
  }
}

Future<void> _showSheet(
  BuildContext context,
  CaptureBloc bloc,
  TextEditingController controller,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) {
      final l = AppLocalizations.of(sheetContext);
      return Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          16 + MediaQuery.of(sheetContext).viewInsets.bottom,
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
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  icon: const Icon(Icons.close, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              key: UiKeys.captureTextField,
              controller: controller,
              autofocus: true,
              maxLines: null,
              minLines: 2,
              textInputAction: TextInputAction.send,
              decoration: InputDecoration(
                hintText: l.textCaptureHint,
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (value) {
                // Сабмит по IME-действию; пустая строка - просто закрыть.
                if (value.trim().isEmpty) {
                  Navigator.of(sheetContext).pop();
                  return;
                }
                bloc.add(CaptureTextSubmitted(value));
                Navigator.of(sheetContext).pop();
              },
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: UiKeys.captureSubmit,
                onPressed: () {
                  final value = controller.text;
                  Navigator.of(sheetContext).pop();
                  if (value.trim().isNotEmpty) {
                    bloc.add(CaptureTextSubmitted(value));
                  }
                },
                child: Text(l.textCaptureSave),
              ),
            ),
          ],
        ),
      );
    },
  );
}
