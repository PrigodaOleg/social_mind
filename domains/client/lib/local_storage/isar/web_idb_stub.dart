// Заглушка для нативных платформ и тестов: IndexedDB и sessionStorage
// существуют только в браузере. На нативе БД Isar - файлы в каталоге
// документов; их удаление вслепую не делаем (осознанное решение, см.
// isar_storage.dart init()).
Future<void> deleteIdbDatabase(String name) async {}

bool recreateAttempted() => false;

void markRecreateAttempted() {}

void reloadPage() {}
