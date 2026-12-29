import 'package:flutter/material.dart';

import 'package:kinnee/ui/theme/app_theme.dart';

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
    this.onAssign,
    this.assignTooltip,
    this.executorName,
    this.dueAt,
    this.dueLabel,
    this.now,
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

  /// Явная точка входа «Назначить» (P1-8): открывает шторку деталей с
  /// существующим пикером исполнителя.
  final VoidCallback? onAssign;
  final String? assignTooltip;

  final String? executorName;

  /// Дедлайн задачи (P1-6); [dueLabel] — готовая компактная подпись
  /// (дата/время, форматирует вызывающая сторона с локалью).
  final DateTime? dueAt;
  final String? dueLabel;

  /// Точка «сейчас» для расчёта просрочки; null — DateTime.now().
  /// Тесты передают фиксированное время.
  final DateTime? now;

  final Color? backgroundColor;

  /// Правка ещё не подтверждена сервером (стоит в очереди синка):
  /// тихая метка-часы. Отказ уходит видимым откатом (docs/ai/11-ui-background-work.md).
  final bool pending;
  final String? pendingTooltip;

  bool get _hasExecutor => executorName != null && executorName!.isNotEmpty;

  /// Просрочка: дедлайн в прошлом, задача не завершена. Завершённая
  /// задача не подсвечивается. Цвет подсветки — существующая статусная
  /// палитра таймлайна: просрочено = коралл (TimelinePalette.statusFatigue).
  @visibleForTesting
  bool get isOverdue {
    final due = dueAt;
    if (due == null || value) return false;
    return due.isBefore(now ?? DateTime.now());
  }

  @override
  Widget build(BuildContext context) {
    final overdueColor = TimelinePalette.statusFatigue;
    final overdue = isOverdue;
    // return SizedBox(
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 0.0, vertical: 0.0),
      color: backgroundColor,
      // Подсветка просрочки (P1-6): рамка статусным кораллом поверх тайла
      // (радиус совпадает с шейпом Material снаружи). Завершённая задача
      // не подсвечивается (isOverdue учитывает value).
      foregroundDecoration: overdue
          ? BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: overdueColor, width: 1.5),
            )
          : null,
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
              // Фокус сразу - только новой (ещё безымянной) задаче. Автофокус
              // у каждого тайла давал фокус первой задаче списка при открытии:
              // EditableText прокручивал список к ней и отменял прокрутку к
              // подсвеченной задаче ниже первого экрана (тап по уведомлению,
              // user-scenario #190), плюс клавиатура на открытии списка.
              autofocus: title.isEmpty,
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
                // Подпись исполнителя под названием (мелкая строка, P1-1):
                // «Вы»/имя из профиля участника/плейсхолдер, пока профиль
                // не приехал, - форматит вызывающая сторона. Пустая строка =
                // исполнителя нет, helper не рисуем.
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
          if (dueAt != null && (dueLabel?.isNotEmpty ?? false))
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.schedule,
                      size: 13,
                      color: overdue
                          ? overdueColor
                          : Theme.of(context).colorScheme.onSurfaceVariant),
                  const SizedBox(width: 2),
                  Text(
                    dueLabel!,
                    style: TextStyle(
                      fontSize: 12,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      color: overdue
                          ? overdueColor
                          : Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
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
          if (onAssign != null)
            IconButton(
              tooltip: assignTooltip,
              icon: const Icon(Icons.person_add_outlined, size: 20),
              // Компактная кнопка: min 40x40 у IconButton держит высоту тайла.
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
              onPressed: onAssign,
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