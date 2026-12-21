import 'package:flutter/material.dart';

import 'package:kinnee/repository/repository.dart';

/// Подписка на счётчик неподтверждённых правок репозитория: пересобирает
/// [builder] при каждом изменении исходящей очереди синка. Источник истины —
/// события [Repository.pendingChangesCount], без опросов и таймеров
/// (принципы — docs/ai/11-ui-background-work.md). Метки «не подтверждено»
/// на элементах списка строятся по [Repository.pendingChangeIds].
class SyncPendingWatcher extends StatefulWidget {
  const SyncPendingWatcher({
    super.key,
    required this.repository,
    required this.builder,
  });

  final Repository repository;
  final Widget Function(BuildContext context, Set<String> pendingIds) builder;

  @override
  State<SyncPendingWatcher> createState() => _SyncPendingWatcherState();
}

class _SyncPendingWatcherState extends State<SyncPendingWatcher> {
  late int _subscription;
  late Set<String> _pendingIds;

  @override
  void initState() {
    super.initState();
    _pendingIds = widget.repository.pendingChangeIds;
    _subscription = widget.repository.addPendingChangesListener(_onChange);
  }

  @override
  void dispose() {
    widget.repository.removePendingChangesListener(_subscription);
    super.dispose();
  }

  void _onChange(int count) {
    if (!mounted) return;
    setState(() {
      _pendingIds = widget.repository.pendingChangeIds;
    });
  }

  @override
  Widget build(BuildContext context) {
    return widget.builder(context, _pendingIds);
  }
}
