/// Гейты конвейера STT (шаг 17, дизайн 3.2): НОВЫЕ задачи — только на
/// переднем плане; запись и звонок ставят паузу новых; текущая задача
/// доезжает всегда (проверяются только ПЕРЕД стартом очередной мысли).
library;

import 'package:flutter/foundation.dart';

typedef SttGateCheck = Future<bool> Function();

class SttGates {
  SttGates._();

  /// Единый чек «можно ли стартовать новую задачу сейчас».
  static SttGateCheck all({
    required bool Function() isForeground,
    required bool Function() isRecording,
    bool Function()? isPhoneCall,
  }) =>
      () async =>
          isForeground() && !isRecording() && !(isPhoneCall?.call() ?? false);

  /// Для тестов/вне UI: всегда разрешено.
  static SttGateCheck always() => () async => true;
}

/// Политика питания — хук без реализации в v1 (D14): battery_plus — v1.1.
class PowerPolicy {
  const PowerPolicy({this.allowed = true});

  final bool allowed;

  bool get allowsTranscription => allowed;
}

/// Передний план: конвейер вызывается из app.dart (onResume — kick, 
/// onPause — пометка). Держится ValueNotifier — гейт читает значение.
class ForegroundTracker {
  ForegroundTracker();

  final ValueNotifier<bool> _notifier = ValueNotifier<bool>(true);

  bool get value => _notifier.value;

  set foreground(bool v) => _notifier.value = v;

  bool get isForeground => _notifier.value;

  void dispose() => _notifier.dispose();
}
