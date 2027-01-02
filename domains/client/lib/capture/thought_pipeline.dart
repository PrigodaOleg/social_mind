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
}

/// Доступ стадии к мысли и сохранению: слои конвейера не ходят в
/// Repository напрямую - прод-реализация подставляется шагом 17
/// (Repository.saveModel свежей копии), тесты - фейк-сейвером.
abstract class ThoughtStageContext {
  /// Свежая копия мысли (перечитана перед стадией).
  RawThought get thought;

  /// Сохранить обновлённую копию (локально + очередь синка).
  Future<void> save(RawThought copy);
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
  })  : _stages = List.of(stages),
        _saver = saver;

  final List<ThoughtStage> _stages;

  /// Сохранение обновлённой копии мысли. null - каркас без стадий (PR 16);
  /// шаг 17 подставит Repository.saveModel свежей копии.
  final Future<void> Function(RawThought copy)? _saver;

  /// ValueListenable-стиль состояния (для амбиентного индикатора UI).
  final stateNotifier = ValueNotifier<PipelineState>(const PipelineState());

  PipelineState get state => stateNotifier.value;

  /// Зарегистрировать стадию (по имени - повторная регистрация заменяет).
  void register(ThoughtStage stage) {
    _stages.removeWhere((s) => s.name == stage.name);
    _stages.add(stage);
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
}
