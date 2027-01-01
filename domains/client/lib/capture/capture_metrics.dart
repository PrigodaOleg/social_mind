import 'dart:developer' as developer;

/// Метрика захвата (шаг 16, дизайн 7): «тап → commit» - сколько от нажатия
/// (зажатия/сабмита) до локального commit строки мысли. Пишется в лог
/// (`CaptureMetrics: ...` - на ферме ловится `adb logcat | grep CaptureMetrics`)
/// и как Timeline-событие трассировки. Цель < 200 мс (проверяется на A15
/// и втором устройстве).
class CaptureMetrics {
  /// Тестируемый вывод: последние значения (прод - лог, тест - список).
  final List<CaptureMetricSample> samples = [];

  /// Зафиксировать задержку [ms] для вида захвата [kind]
  /// (`hold`/`text`/`interrupt`).
  void record(String kind, int ms) {
    final sample = CaptureMetricSample(kind, ms);
    samples.add(sample);
    // Timeline-событие (трассировка perfetto) + строка лога.
    developer.Timeline.timeSync(
      'CaptureMetrics',
      () {},
      arguments: {'kind': kind, 'ms': ms},
    );
    developer.log(
      'CaptureMetrics: $kind→commit $ms ms',
      name: 'CaptureMetrics',
    );
  }
}

/// Одно измерение: вид захвата и задержка в мс.
class CaptureMetricSample {
  const CaptureMetricSample(this.kind, this.ms);

  final String kind;
  final int ms;

  @override
  String toString() => '$kind $ms ms';
}
