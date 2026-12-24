import 'package:flutter/material.dart';

class TaskListTile extends StatelessWidget {
  const TaskListTile({
    super.key,
    required this.title,
    required this.value,
    required this.onValueChanged,
    this.onTitleSubmitted,
    this.onTitleChanged,
    this.onTitleEditingComplete,
    this.onTitleTap,
    this.onTitleTapOutside,
    this.onDetails,
    this.detailsTooltip,
    this.detailsKey,
    this.executorName,
    this.backgroundColor,
    this.pending = false,
    this.pendingTooltip,
  });

  final String title;
  final bool value;
  final ValueChanged<bool>? onValueChanged;
  final ValueChanged<String>? onTitleSubmitted;
  final ValueChanged<String>? onTitleChanged;
  final VoidCallback? onTitleEditingComplete;
  final VoidCallback? onTitleTap;
  final VoidCallback? onTitleTapOutside;
  final VoidCallback? onDetails;
  final String? detailsTooltip;

  /// Ключ кнопки деталей (lib/ui/keys.dart) — для Patrol-тестов.
  final Key? detailsKey;
  final String? executorName;
  final Color? backgroundColor;

  /// Правка ещё не подтверждена сервером (стоит в очереди синка):
  /// тихая метка-часы. Отказ уходит видимым откатом (docs/ai/11-ui-background-work.md).
  final bool pending;
  final String? pendingTooltip;

  bool get _hasExecutor => executorName != null && executorName!.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    // return SizedBox(
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 0.0, vertical: 0.0),
      color: backgroundColor,
      child: Row(
        children: <Widget>[
          Checkbox(
            value: value,
            // Компактный чекбокс: стандартный тап-таргет 40px разувеличивает тайл.
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
            onChanged: (bool? newValue) {
              onValueChanged?.call(newValue!);
            },
          ),
          Expanded(
            child: TextFormField(
              initialValue: title,
              autofocus: true,
              maxLines: null,
              keyboardType: TextInputType.text,
              // Название задачи - одно действие «ввести и сохранить»:
              // без явного action multiline-клиент получает newline, и
              // Enter (IME done) не доходит до onFieldSubmitted - название
              // не сохраняется ни пользователем, ни Patrol-тестом (25.12).
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                border: InputBorder.none,
                // Явно гасим рамки во всех состояниях: иначе при фокусе
                // побеждает focusedBorder из темы (акцентный ободок вокруг
                // содержимого задачи).
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                isDense: true,
                contentPadding: const EdgeInsets.all(0.0),
                filled: true,
                fillColor: backgroundColor,
                // Подпись исполнителя под названием (назначение - в шторке
                // деталей): пустая строка = исполнителя нет, helper не рисуем.
                helperText: _hasExecutor ? executorName : null
              ),
              onChanged: (value) => onTitleChanged?.call(value),
              onFieldSubmitted:  (value) => onTitleSubmitted?.call(value),
              onTap: () => onTitleTap?.call(),
              onTapOutside:  (event) => onTitleTapOutside?.call(),
              // on
              // onEditingComplete: () => onTitleEditingComplete?.call(),
            )
          ),
          if (pending && (pendingTooltip?.isNotEmpty ?? false))
            Tooltip(
              message: pendingTooltip ?? '',
              child: Padding(
                padding: const EdgeInsets.only(right: 2),
                child: Icon(
                  Icons.history,
                  size: 14,
                  color: Theme.of(context).colorScheme.outline,
                ),
              ),
            ),
          if (onDetails != null)
            IconButton(
              key: detailsKey,
              tooltip: detailsTooltip,
              icon: const Icon(Icons.tune_outlined, size: 20),
              // Компактная кнопка: min 40x40 у IconButton держит высоту тайла.
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
              onPressed: onDetails,
            ),
        ],
      ),
    );
  }
}