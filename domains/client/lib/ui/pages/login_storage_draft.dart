import 'package:kinnee/repository/repository.dart';

/// Черновик выбора хранилищ до входа (шаг 52, тихая модалка листа входа).
///
/// Состояние УРОВНЯ UI: экраны входа (лист, модалка хранилищ, создание
/// пользователя) редактируют его и применяют к создаваемому пользователю.
/// Репозиторий этого состояния не держит - он умеет только применять выбор
/// к модели ([Repository.applyHomeStorage]); для входящего существующего
/// пользователя свой сохраненный выбор сильнее (легаси-настройки не
/// принуждаются - включение хранилища без учётки роняло бы вход, урок #117).
class LoginStorageDraft {
  /// Выбранный «дом» (RTDB по умолчанию). Изменяется только на offered-тип
  /// каталога ([Repository.homeStorageCatalog]).
  String homeType = Repository.defaultHomeStorageType;

  /// Креды подключения собственных хранилищ (endpoint/project/key):
  /// тип -> {instance, anon_key}.
  final Map<String, Map<String, String>> _config = {};

  /// Креды хранилища [type]; null - ввода не было (используется дефолтный
  /// инстанс каталога).
  Map<String, String>? configOf(String type) => _config[type];

  /// Записать креды хранилища [type] (null - поле оставлено пустым и не
  /// перезаписывает прежнее значение; пустая строка стирает).
  void setConfig(
    String type, {
    String? instance,
    String? anonKey,
  }) {
    assert(
      Repository.homeStorageCatalog.any((e) => e.type == type),
      'Unknown storage type $type',
    );
    final entry = _config.putIfAbsent(type, () => <String, String>{});
    if (instance != null) {
      if (instance.isEmpty) {
        entry.remove('instance');
      } else {
        entry['instance'] = instance;
      }
    }
    if (anonKey != null) {
      if (anonKey.isEmpty) {
        entry.remove('anon_key');
      } else {
        entry['anon_key'] = anonKey;
      }
    }
    if (entry.isEmpty) _config.remove(type);
  }

  /// Выбрать «дом» (offered-тип каталога).
  void selectHome(String type) {
    assert(
      Repository.homeStorageCatalog.any((e) => e.type == type && e.offered),
      'Home storage $type is not offered',
    );
    homeType = type;
  }

  /// Применить выбор к создаваемому пользователю: «дом» ([User.storageKey])
  /// + креды подключения ([User.settings.remote_storages]).
  void applyTo(User user) {
    Repository.applyHomeStorage(user, homeType);
    final entry = _config[homeType];
    if (entry != null && entry.isNotEmpty) {
      user.settings.setDeep('remote_storages.$homeType', {
        ...?user.settings.getDeep('remote_storages.$homeType') is Map
            ? (user.settings.getDeep('remote_storages.$homeType') as Map)
                .cast<String, dynamic>()
            : null,
        ...entry,
      });
    }
  }
}
