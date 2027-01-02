import 'package:equatable/equatable.dart';
import 'package:flutter/foundation.dart';

import 'package:kinnee/repository/alpha_log.dart';
import 'package:kinnee/repository/models/models.dart';

/// Контракт стадий конвейера мысли (шаг 16, дизайн 5.5): каркас для шагов
/// 17 (расшифровка) и 18 (классификация). В PR 16 стадий нет - только
/// последовательный исполнитель и состояние.
///
/// Стадия декларирует, из какого статуса мысли она работает ([ThoughtStage.from]
/// - например `raw_audio` у расшифровки), и переводит копию мысли в следующий
/// статус (запись - за ней). Каждая стадия перечитывает свежую копию
/// (контракт владения полями 3.5: конвейер пишет `status`/`transcript`,
/// перед записью - getModelNow, ретрай при откате).
abstract class ThoughtStage {
  /// Статус-источник: стадия обрабатывает мысли в этом статусе.
  String get from;

  /// Имя стадии (состояние UI, метки в логе конвейера).
  String get name;

  /// Обработать мысль. true - мысль переведена в следующий статус
  /// (конвейер идёт дальше); false - сейчас не удалась (останется в [from],
  /// повтор на следующем прогоне). [thought] - уже свежая копия; обновлённую
  /// копию стадия сохраняет [ThoughtStageContext.save].
  Future<bool> process(ThoughtStageContext context);

  /// Прервать текущую задачу мысли (конвейер abort, 3.3): флаг движку
  /// (C-шим), не isolate.kill (D9). По умолчанию - no-op (каркас PR 16).
  void abort(String thoughtId) {}
}

/// Доступ стадии к мысли и сохранению: слои конвейера не ходят в
/// Repository напрямую - прод-реализация подставляется шагом 17
/// (Repository.saveModel свежей копии), тесты - фейк-сейвером.
abstract class ThoughtStageContext {
  /// Свежая копия мысли (перечитана перед стадией).
  RawThought get thought;

  /// Сохранить обновлённую копию (локально + очередь синка).
  Future<void> save(RawThought copy);

  /// Перечитать строку из хранилища (getModelNow): финальная запись
  /// стадии обязана проверить, что её заявка ещё жива (3.5.8 - архив/
  /// удаление во время задачи выбрасывают результат молча). null - строки
  /// больше нет.
  Future<RawThought?> fresh();
}

/// Состояние конвейера для UI (принцип 2 docs/ai/11: амбиентный сигнал,
/// не модальные экраны).
class PipelineState extends Equatable {
  const PipelineState({
    this.running = false,
    this.thoughtId = '',
    this.stageName = '',
  });

  /// Идёт ли обработка прямо сейчас.
  final bool running;

  /// Мысль в обработке (пусто - конвейер простаивает).
  final String thoughtId;

  /// Текущая стадия.
  final String stageName;

  @override
  List<Object?> get props => [running, thoughtId, stageName];
}

/// Последовательный конвейер: стадии идут по порядку, каждая берёт мысли
/// своего статуса-источника. Запуск - по app start/foreground/новой
/// `raw_audio`-мысли (шаги 17/18 регистрируют стадии и триггеры; PR 16 -
/// только контракт). Состояние - ValueListenable ([stateNotifier]) на
/// амбиентный индикатор.
class ThoughtPipeline {
  ThoughtPipeline({
    List<ThoughtStage> stages = const [],
    Future<void> Function(RawThought copy)? saver,
    Future<RawThought?> Function(String thoughtId)? reader,
    Future<List<RawThought>> Function()? candidates,
    Future<bool> Function()? newTasksAllowed,
  })  : _stages = List.of(stages),
        _saver = saver,
        _reader = reader,
        _candidates = candidates,
        _newTasksAllowed = newTasksAllowed;

  final List<ThoughtStage> _stages;

  /// Сохранение обновлённой копии мысли. null - каркас без стадий (PR 16);
  /// шаг 17 подставит Repository.saveModel свежей копии.
  final Future<void> Function(RawThought copy)? _saver;

  /// Перечитывание строки (context.fresh, 3.5.8): Repository.getModelNow.
  final Future<RawThought?> Function(String thoughtId)? _reader;

  /// Кандидаты прогона: мысли инбокса личного домена (шаг 17, 3.1).
  final Future<List<RawThought>> Function()? _candidates;

  /// Гейт новых задач (3.2): передний план, не идёт запись, нет звонка.
  /// Текущая задача доезжает всегда - гейт проверяется только перед
  /// стартом очередной мысли.
  final Future<bool> Function()? _newTasksAllowed;

  /// Приоритетные мысли следующего прогона («Расшифровать снова»/kick
  /// после финализации): в голову FIFO.
  final List<RawThought> _priority = [];

  /// Перечень id текущих задач по стадиям (abort - 3.3).
  bool _draining = false;
  bool _rerun = false;

  /// ValueListenable-стиль состояния (для амбиентного индикатора UI).
  final stateNotifier = ValueNotifier<PipelineState>(const PipelineState());

  PipelineState get state => stateNotifier.value;

  /// Зарегистрировать стадию (по имени - повторная регистрация заменяет).
  void register(ThoughtStage stage) {
    _stages.removeWhere((s) => s.name == stage.name);
    _stages.add(stage);
  }

  /// Запуск прогона (шаг 17, 3.1): после stop() захвата, старт приложения,
  /// onResume, конец загрузки модели, «Расшифровать снова»/[priority].
  /// Один конвейер - maxConcurrent = 1: kick во время прогона ставит
  /// «повторить по завершении» (ре-ентерабельность - 3.1).
  Future<void> kick({RawThought? priority}) async {
    if (priority != null) {
      _priority.removeWhere((t) => t.id == priority.id);
      _priority.insert(0, priority);
    }
    if (_draining) {
      _rerun = true;
      return;
    }
    _draining = true;
    try {
      do {
        _rerun = false;
        await _drain();
      } while (_rerun);
    } finally {
      _draining = false;
    }
  }

  /// Прервать задачу мысли (3.3: «Отменить», удаление/архив во время
  /// задачи): флаг через стадию - воркер сам освобождает контекст (D9).
  void abort(String thoughtId) {
    for (final stage in _stages) {
      stage.abort(thoughtId);
    }
  }

  Future<void> _drain() async {
    // Кандидаты: приоритетные в голову, дальше FIFO по createdAt (3.1).
    final queue = <RawThought>[..._priority];
    _priority.clear();
    final provider = _candidates;
    if (provider != null) {
      try {
        final rest = await provider();
        rest.sort((a, b) {
          final aAt = a.createdAt?.millisecondsSinceEpoch ?? 0;
          final bAt = b.createdAt?.millisecondsSinceEpoch ?? 0;
          return aAt.compareTo(bAt);
        });
        for (final t in rest) {
          if (!queue.any((q) => q.id == t.id)) queue.add(t);
        }
      } catch (error) {
        print('ThoughtPipeline: candidates failed: $error');
      }
    }
    final stageFroms = _stages.map((s) => s.from).toSet();
    for (final thought in queue) {
      // archived и чужие статусы не берём (3.1).
      if (thought.status == RawThought.statusArchived) continue;
      if (!stageFroms.contains(thought.status)) continue;
      // Новые задачи - только на переднем плане (3.2); текущая доезжает.
      final allowed = _newTasksAllowed;
      if (allowed != null) {
        try {
          if (!await allowed()) continue;
        } catch (_) {
          continue;
        }
      }
      await runThrough(thought);
    }
  }

  /// Прогнать конвейер по мысли: стадии подряд, пока мысль в статусе-
  /// источнике очередной стадии. Стадия вернула false - мысль остаётся
  /// в своём статусе до следующего прогона.
  Future<void> runThrough(RawThought thought) async {
    for (final stage in _stages) {
      if (thought.status != stage.from) continue;
      stateNotifier.value = PipelineState(
        running: true,
        thoughtId: thought.id,
        stageName: stage.name,
      );
      try {
        await stage.process(_StageContext(thought, this));
      } catch (error) {
        // Стадия не роняет конвейер: мысль остаётся в статусе-источнике,
        // повтор - на следующем прогоне (триггеры шага 17).
        alphaLog('capture.pipeline_stage.failed', status: stage.name, error: error);
      }
    }
    stateNotifier.value = const PipelineState();
  }
}

class _StageContext implements ThoughtStageContext {
  _StageContext(this._thought, this._pipeline);

  RawThought _thought;
  final ThoughtPipeline _pipeline;

  @override
  RawThought get thought => _thought;

  @override
  Future<void> save(RawThought copy) async {
    _thought = copy;
    final saver = _pipeline._saver;
    if (saver != null) await saver(copy);
  }

  @override
  Future<RawThought?> fresh() async {
    final reader = _pipeline._reader;
    if (reader == null) return _thought;
    return await reader(_thought.id);
  }
}
