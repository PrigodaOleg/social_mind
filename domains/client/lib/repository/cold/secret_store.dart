// RFC #211, D14: секреты холодного контура - secure storage per-user.
// В открытой Isar только метаданные (CloudAccountMeta); креды облаков,
// мастер-ключ - через этот интерфейс. WebDAV/S3/OAuth-реализации
// (`SecureSecretStore` на flutter_secure_storage) - PR-3/PR-5; в PR-1 -
// контракт и memory-реализация для тестов.
//
// Ключи хранения (конвенция D14): `cold.<uid>.mk` - мастер-ключ,
// `cold.<uid>.acct.<acct>` - креды аккаунта (JSON). Пер-user: выход
// пользователя ключи не стирает (как mesh-ключи: «сессия не переживает
// выход, ключи - да», D11).
library;

/// Секреты холодного контура: чтение/запись/удаление строк по ключу.
/// Реализации НЕ логируют значения (privacy: секреты/ключи не в чат/логи).
abstract class SecretStore {
  Future<String?> read(String key);

  Future<void> write(String key, String value);

  Future<void> delete(String key);
}

/// Тестовая и fallback-реализация в памяти: значения живут до конца
/// процесса (на web - до конца сессии при opt-in «запомнить» = нет, Q7).
class MemorySecretStore implements SecretStore {
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}
