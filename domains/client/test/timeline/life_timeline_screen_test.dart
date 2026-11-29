import 'dart:typed_data';

import 'package:closers/local_storage/local_storage.dart';
import 'package:closers/repository/models/models.dart';
import 'package:closers/repository/repository.dart';
import 'package:closers/ui/timeline/life_timeline_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Фейковый Repository: таймлайн-экран в демо работает на моковом графе,
/// достаточно чтобы me.id существовал и init не требовался.
class FakeRepository extends Repository {
  FakeRepository(User meUser)
      : super(
          localStorage: _EmptyLocalStorage(),
          remoteStorages: const {},
        ) {
    me = meUser;
  }
}

class _EmptyLocalStorage extends LocalStorage {
  @override
  Future<void> init() async {}

  @override
  String? getUserId() => null;

  @override
  Future<void> setUserId(String id) async {}

  @override
  String? getOperational(String key) => null;

  @override
  Future<void> setOperational(String key, String value) async {}

  @override
  Uint8List? getImage(String id) => null;

  @override
  Future<void> storeImage(String id, Uint8List imageBytes) async {}

  @override
  dynamic getOpItem(String id) => null;

  @override
  Future<void> storeOpItem(String id, dynamic item) async {}

  @override
  Model? getItem({required String id}) => null;

  @override
  Future<void> storeItem(dynamic item) async {}

  @override
  Future<void> deleteItem(String id) async {}

  @override
  List<Model> getAllModels() => [];

  @override
  List<Model> getItemsByType(String type) => [];

  @override
  Map<String, List<Model>> getAllLists() => {};
}

void main() {
  test('мок-граф строится и содержит семью, группу и состояния', () {
    final models = buildMockGraph('me');
    final ids = models.map((m) => m.id).toSet();
    expect(ids, containsAll([
      'domain-family',
      'domain-team',
      'event-gym',
      'task-bread',
      'state-sleep',
      'state-mood-me',
    ]));
    final me = models.firstWhere((m) => m.id == 'me') as User;
    // Все дочерние ноды присутствуют в графе.
    for (final childId in me.children.keys) {
      expect(ids, contains(childId));
    }
  });

  test('snap 15 минут: 7 -> 0, 22 -> 15, 38 -> 45', () {
    int snap(int raw) => (raw / 15).round() * 15;
    expect(snap(7), 0);
    expect(snap(22), 15);
    expect(snap(38), 45);
  });
}
