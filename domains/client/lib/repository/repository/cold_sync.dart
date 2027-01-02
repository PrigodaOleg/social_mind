/// Интеграция холодного контура с репозиторием (RFC #211, D2) - по образцу
/// [MeshSync]: класс над экземпляром Repository, крючки - init()
/// (автостарт при известном myId), myId-сеттер (вход -> старт, выход ->
/// stop), wakeRemoteStorages() -> wake(). Настройка `cold.enabled` по
/// умолчанию ВЫКЛ: до первой настройки контур - полный no-op (ни таймера,
/// ни потоков, ни провайдеров).
///
/// Холодный контур НЕ RemoteStorage (D2): в `_remoteStorages` не входит,
/// цикл синка не трогает - циклы бэкапа запускаются на сигналах
/// репозитория (init, вход/выход, wake); собственный таймер цикла (6 ч,
/// D15) - follow-up вместе с дельтами/компакцией. Провайдеры
/// (WebDAV/S3/файл/OAuth) - PR-3/4/5, поэтому прод-сессия
/// без подключённых аккаунтов - no-op даже при включённой настройке
/// ([accountsSource] отсутствует - циклы не запускаются).
library;

import '../cold/cold.dart';
import '../../local_storage/migrations.dart';
import '../models/models.dart';
import 'repository.dart';

/// Подключённый аккаунт холодного контура: метаданные + провайдер +
/// секреты аккаунта (секреты контура НЕ в Isar - D14).
class ColdAccountRuntime {
  ColdAccountRuntime({
    required this.meta,
    required this.provider,
    required this.secretStore,
  });

  final CloudAccountMeta meta;
  final ColdBlobProvider provider;
  final SecretStore secretStore;
}

/// Источник аккаунтов текущего пользователя: прод-сессия получает его в
/// PR-3 (WebDAV/S3 из SecureSecretStore), тесты - на MemoryColdBlobProvider.
typedef ColdAccountsSource = Future<List<ColdAccountRuntime>> Function(
    Repository repo);

class ColdSync {
  ColdSync(this._repo, {this.accountsSource});

  final Repository _repo;

  /// null - прод-сборка до PR-3: контур no-op даже при включённой настройке.
  final ColdAccountsSource? accountsSource;

  bool _running = false;
  bool _stopped = false;

  /// Включён ли контур в настройках текущего пользователя (по умолчанию
  /// ВЫКЛ - D2: до первой настройки полный no-op).
  static bool isEnabled(Map<String, dynamic> settings) =>
      settings.getDeep('cold.enabled', defaultValue: false) == true;

  /// Пересобирает контур по настройке текущего пользователя: цикл бэкапа
  /// по каждому подключённому аккаунту. Ошибки - только в лог (D16).
  Future<void> applySettings() async {
    final userId = _repo.myId;
    if (userId == null || _stopped) return;
    if (!isEnabled(_repo.localStorage.getUserSettings(userId) ?? {})) return;
    final source = accountsSource;
    if (source == null) return; // PR-2: прод-провайдеров ещё нет
    if (_running) return; // один цикл за раз (R2: один inflight на аккаунт)
    _running = true;
    try {
      final accounts = await source(_repo);
      for (final account in accounts) {
        if (_stopped || _repo.myId != userId) return;
        if (account.meta.paused) continue;
        try {
          final backup = ColdBackup(
            storage: _repo.localStorage,
            provider: account.provider,
            secretStore: account.secretStore,
            userId: userId,
            accountId: account.meta.id,
            deviceId: _deviceId(),
            userName: _repo.me.name,
            dataVersion: kCurrentDataVersion,
            appVersion: _repo.appVersion,
          );
          final result = await backup.run(paused: account.meta.paused);
          if (result.status == 'error') {
            print('Cold backup error (account ${account.meta.id}): '
                '${result.detail}');
          }
        } on Object catch (e) {
          // offline/error - ретрай следующего сигнала (D16), синк не трогаем.
          print('Cold backup failed (account ${account.meta.id}): $e');
        }
      }
    } on Object catch (e) {
      print('Cold backup cycle failed: $e');
    } finally {
      _running = false;
    }
  }

  /// Сигнал wakeRemoteStorages: сеть вернулась / приложение на переднем
  /// плане - попробовать цикл (D16).
  Future<void> wake() => applySettings();

  /// Выход пользователя: текущий цикл добивается или прерывается, новый
  /// не стартует до следующего входа (D10: сессия не переживает выход).
  Future<void> stop() async {
    _stopped = true;
    while (_running) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    _stopped = false;
  }

  /// Идентификатор устройства в манифесте: стабильный per-install
  /// (OperationalBox, вне синка).
  String _deviceId() {
    const key = 'cold.device_id';
    var id = _repo.localStorage.getOperational(key);
    id ??= 'dev-${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
    _repo.localStorage.setOperational(key, id);
    return id;
  }
}
