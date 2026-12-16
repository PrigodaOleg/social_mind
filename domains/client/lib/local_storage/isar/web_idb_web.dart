// Web-реализация утилит пересоздания Isar-БД: удаление базы из IndexedDB
// (движок sqlite isar.wasm держит её там под жёстко зашитым именем
// 'isar-relaxed-idb', см. vfs/relaxed_idb.rs в wasm) и перезагрузка
// страницы с флагом-защитой от цикла в sessionStorage.
import 'package:web/web.dart' as web;

/// Ключ уже записан в sessionStorage у web-пользователей: не переименовывать,
/// иначе защита от цикла пересоздания БД сработает повторно.
const String kIsarRecreateFlag = 'closers.isarRecreateAttempted';

/// Просит IndexedDB удалить БД [name]; завершение не ждём, а даём
/// открытым соединениям время закрыться перед следующим open.
Future<void> deleteIdbDatabase(String name) async {
  web.window.indexedDB.deleteDatabase(name);
  await Future<void>.delayed(const Duration(milliseconds: 300));
}

/// Читает флаг «пересоздание уже предпринималось» в этой сессии страницы.
bool recreateAttempted() {
  try {
    return web.window.sessionStorage.getItem(kIsarRecreateFlag) != null;
  } catch (_) {
    return false;
  }
}

/// Ставит флаг «пересоздание уже предпринималось» в этой сессии страницы.
void markRecreateAttempted() {
  try {
    web.window.sessionStorage.setItem(kIsarRecreateFlag, '1');
  } catch (_) {}
}

/// Перезагружает страницу: на свежей загрузке нет открытых соединений БД,
/// deleteDatabase завершается, повторный Isar.open проходит.
void reloadPage() {
  web.window.location.reload();
}
