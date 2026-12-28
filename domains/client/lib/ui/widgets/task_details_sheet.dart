import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:kinnee/repository/models/models.dart';
import '../keys.dart';
import '../l10n/app_localizations.dart';

/// Результат редактирования деталей задачи: исполнитель, дедлайн и время
/// исполнения. Сохранение — на вызывающей стороне (TaskListBloc из списка
/// задач; Repository + TimelineInit из таймлайна).
class TaskDetailsResult {
  const TaskDetailsResult({
    required this.executorId,
    this.dueAt,
    this.timeRange,
  });

  /// id исполнителя; пустая строка - исполнитель не назначен.
  final String executorId;
  final DateTime? dueAt;
  final TimeRange? timeRange;
}

/// Нижняя шторка деталей задачи (исполнитель, дедлайн, время).
/// Вид - по образцу шторок таймлайна (карточка с бордером, радиус 20),
/// цвета - из Material colorScheme, чтобы работать в обеих темах на любой
/// поверхности. [candidates] - список кандидатов в исполнители (первым
/// принято передавать локального пользователя).
Future<void> showTaskDetailsSheet({
  required BuildContext context,
  required Task task,
  required String meId,
  required List<User> candidates,
  required ValueChanged<TaskDetailsResult> onSave,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (sheetContext) => _TaskDetailsSheet(
      task: task,
      meId: meId,
      candidates: candidates,
      onSave: onSave,
    ),
  );
}

class _TaskDetailsSheet extends StatefulWidget {
  const _TaskDetailsSheet({
    required this.task,
    required this.meId,
    required this.candidates,
    required this.onSave,
  });

  final Task task;
  final String meId;
  final List<User> candidates;
  final ValueChanged<TaskDetailsResult> onSave;

  @override
  State<_TaskDetailsSheet> createState() => _TaskDetailsSheetState();
}

class _TaskDetailsSheetState extends State<_TaskDetailsSheet> {
  late String _executorId = widget.task.executorId;
  late DateTime? _dueAt = widget.task.dueAt;
  late TimeRange? _range = widget.task.timeRange;

  AppLocalizations get _l => AppLocalizations.of(context);
  ColorScheme get _colors => Theme.of(context).colorScheme;

  String _userName(User u) =>
      u.id == widget.meId ? _l.taskDetailsMe : u.name;

  Future<void> _pickDueDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _dueAt ?? now,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null) setState(() => _dueAt = picked);
  }

  /// Выбор времени исполнения: дата -> время начала. Длительность
  /// сохраняется прежняя (или 1 ч у задачи без времени), конец считается
  /// от начала; чипы длительности корректируют конец без пересмотра даты.
  Future<void> _pickTime() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: _range?.start ?? now,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (!mounted || date == null) return;
    final time = await showTimePicker(
      context: context,
      initialTime:
          TimeOfDay.fromDateTime(_range?.start ?? now),
    );
    if (!mounted || time == null) return;
    final duration =
        _range?.duration ?? const Duration(hours: 1);
    final start =
        DateTime(date.year, date.month, date.day, time.hour, time.minute);
    setState(() => _range = TimeRange(
          start: start,
          end: start.add(duration),
        ));
  }

  void _setDuration(Duration d) {
    final range = _range;
    if (range == null) return;
    setState(() => _range =
        TimeRange(start: range.start, end: range.start.add(d)));
  }

  @override
  Widget build(BuildContext context) {
    final range = _range;
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        margin: EdgeInsets.fromLTRB(
            12, 12, 12, 12 + MediaQuery.of(context).padding.bottom),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: _colors.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: _colors.outlineVariant),
        ),
        // Скролл обязателен: на компактных экранах (A15) Column с
        // исполнителем/дедлайном/временем не влезает и переполняется
        // (RenderFlex overflowed 12px, 25.12) - нижние чипы уходили за
        // клип и становились недостижимыми.
        child: SingleChildScrollView(
          child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.task.title.isEmpty
                  ? _l.taskListOpenDetails
                  : widget.task.title,
              style: TextStyle(
                color: _colors.onSurface,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              _l.taskDetailsExecutor,
              style:
                  TextStyle(color: _colors.onSurfaceVariant, fontSize: 12),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final u in widget.candidates)
                  FilterChip(
                    key: UiKeys.taskExecutorChip(u.id),
                    label: Text(_userName(u)),
                    selected: _executorId == u.id,
                    onSelected: (_) => setState(() {
                      // Повторный тап снимает назначение.
                      _executorId = _executorId == u.id ? '' : u.id;
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              _l.taskDetailsDeadline,
              style:
                  TextStyle(color: _colors.onSurfaceVariant, fontSize: 12),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                FilterChip(
                  label: Text(_dueAt != null
                      ? DateFormat('d MMM y', _l.localeName).format(_dueAt!)
                      : _l.taskDetailsSetDeadline),
                  selected: _dueAt != null,
                  onSelected: (_) => _pickDueDate(),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              _l.taskDetailsTime,
              style:
                  TextStyle(color: _colors.onSurfaceVariant, fontSize: 12),
            ),
            const SizedBox(height: 6),
            if (range == null)
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  FilterChip(
                    label: Text(_l.taskDetailsSetTime),
                    onSelected: (_) => _pickTime(),
                  ),
                ],
              )
            else ...[
              Row(
                children: [
                  Flexible(
                    child: Text(
                      '${DateFormat('d MMM', _l.localeName).format(range.start)}'
                      ' · ${DateFormat('HH:mm').format(range.start)}–'
                      '${DateFormat('HH:mm').format(range.end)}',
                      style: TextStyle(
                        color: _colors.onSurface,
                        fontSize: 13,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: _pickTime,
                    child: Text(_l.taskDetailsChangeTime),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final (lbl, d) in <(String, Duration)>[
                    (_l.taskDetailsDuration30m, const Duration(minutes: 30)),
                    (_l.taskDetailsDuration1h, const Duration(hours: 1)),
                    (_l.taskDetailsDuration2h, const Duration(hours: 2)),
                  ])
                    FilterChip(
                      label: Text(lbl),
                      selected: range.duration == d,
                      onSelected: (_) => _setDuration(d),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: TextButton(
                key: UiKeys.taskDetailsSaveButton,
                onPressed: () {
                  widget.onSave(TaskDetailsResult(
                    executorId: _executorId,
                    dueAt: _dueAt,
                    timeRange: _range,
                  ));
                  Navigator.of(context).pop();
                },
                style: TextButton.styleFrom(
                  backgroundColor: _colors.primaryContainer,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(
                  _l.save,
                  style: TextStyle(
                    color: _colors.onPrimaryContainer,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            ],
          ),
        ),
      ),
    );
  }
}
