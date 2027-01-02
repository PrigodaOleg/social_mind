/// Заглушка лоадера моделей для web (D13): движка на web нет, загрузка
/// модели не доходит (UI PR 2 не показывает баннер без движка). Честные
/// no-op с той же поверхностью API, что у [SttModelStore] на dart:io.
library;

import 'package:flutter/foundation.dart';

import 'stt_models.dart';

class SttModelStore extends SttModelStoreCommon {
  SttModelStore({
    super.isWifi,
    super.ramMb,
    super.catalog,
    // dart:io-ветка принимает каталог-инъекцию (тесты); на web игнорируется.
    Future<dynamic> Function()? directory,
  });

  final stateNotifier = ValueNotifier<SttModelState>(const SttModelState());

  SttModelState get state => stateNotifier.value;

  Future<String?> pathFor(String name) async => null;

  Future<bool> has(String name) async => false;

  Future<void> download(String name) async {
    stateNotifier.value = const SttModelState(error: 'unsupported');
  }

  Future<void> delete(String name) async {}
}
