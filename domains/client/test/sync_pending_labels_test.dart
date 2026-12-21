import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/widgets/sync_pending_watcher.dart';
import 'package:kinnee/ui/widgets/task_list_tile.dart';

import 'testing/memory_local_storage.dart';

/// Метки «не подтверждено»: SyncPendingWatcher пересобирается по событиям
/// очереди синка, тайл задачи показывает часы только пока правка не
/// подтверждена сервером.
void main() {
  Repository repo() => Repository(
        localStorage: MemoryLocalStorage(),
        remoteStorages: const {},
      );

  testWidgets('SyncPendingWatcher rebuilds on queue changes', (tester) async {
    final r = repo();
    Set<String>? seen;
    await tester.pumpWidget(MaterialApp(
      home: SyncPendingWatcher(
        repository: r,
        builder: (context, pendingIds) {
          seen = pendingIds;
          return const SizedBox.shrink();
        },
      ),
    ));
    expect(seen, isEmpty);

    // Правка уходит в очередь синка - watcher узнаёт по событию, без
    // опросов; повторное уведомление с тем же значением не приходит.
    await r.saveModel(Task(id: 't1', title: 't1', originatorId: 'me'), null, false);
    await tester.pump();
    expect(seen, {'t1'});

    await tester.pump();
    expect(seen, {'t1'});
  });

  testWidgets('task tile shows the pending clock only while pending', (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    Widget tile({required bool pending}) => MaterialApp(
          home: Scaffold(
            body: TaskListTile(
              title: 'Задача',
              value: false,
              onValueChanged: (_) {},
              pending: pending,
              pendingTooltip: 'Правка ещё не подтверждена сервером',
            ),
          ),
        );

    await tester.pumpWidget(tile(pending: true));
    expect(find.byIcon(Icons.history), findsOneWidget);

    await tester.pumpWidget(tile(pending: false));
    expect(find.byIcon(Icons.history), findsNothing);
  });
}
