import 'package:connectivity_plus/connectivity_plus.dart';

/// Системные события изменения сетевого интерфейса (Wi-Fi/LTE/нет).
/// Любое изменение = повод кикнуть транспорты: SDK RTDB на Android может
/// не заметить возврат сети сам (ферма 18.12: .info/connected молчит
/// 6-10+ минут при рабочем Wi-Fi).
Stream<void> systemConnectivityChanges() =>
    Connectivity().onConnectivityChanged.map((_) {});
