// Юнит-тесты пометки «нет конфигурации сборки» (RemoteStorage.initUnconfigured)
// на SupabaseStorage: обе ветки отказа init (невалидный instance / пустой
// SUPABASE_ANON_KEY) не требуют сети и Flutter-биндингов - Supabase.initialize
// в них не вызывается.
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';

void main() {
  group('SupabaseStorage: init initUnconfigured', () {
    test('без anon key - false с пометкой «нет конфигурации»', () async {
      final storage = SupabaseStorage();
      expect(
        await storage.init('https://example.invalid/v1', anonKey: ''),
        isFalse,
      );
      // Это «нет конфигурации сборки»: tryLogin пропустит хранилище,
      // не валив логин.
      expect(storage.initUnconfigured, isTrue);
    });

    test('невалидный instance - отказ без пометки', () async {
      final storage = SupabaseStorage();
      expect(
        await storage.init('http://insecure.example', anonKey: 'p'),
        isFalse,
      );
      // Поврежденные настройки - не «нет конфигурации»: такой отказ
      // вали логин, как раньше.
      expect(storage.initUnconfigured, isFalse);
    });

    test('повторный init сбрасывает пометку на каждом пути', () async {
      // Сценарий re-use инстанса: сначала «нет ключа» (пометка true), затем
      // невалидный instance - битые настройки не должны маскироваться под
      // «нет конфигурации» протухшей пометкой (сброс обязателен на КАЖДОМ
      // пути init, зеркально AppwriteStorage).
      final storage = SupabaseStorage();
      expect(
        await storage.init('https://example.invalid/v1', anonKey: ''),
        isFalse,
      );
      expect(storage.initUnconfigured, isTrue);
      expect(
        await storage.init('http://insecure.example', anonKey: 'p'),
        isFalse,
      );
      expect(storage.initUnconfigured, isFalse);
    });
  });
}
