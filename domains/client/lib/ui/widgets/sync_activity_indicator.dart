import 'dart:async' as async;

import 'package:flutter/material.dart';

import 'package:kinnee/repository/repository.dart';

import '../l10n/app_localizations.dart';

/// Амбиентный индикатор сетевой работы (принципы —
/// docs/ai/11-ui-background-work.md): маленькая капсула поверх экранов,
/// рисует только то, что репозиторий сообщает о фоне. Никаких опросов сети
/// и догадок: единственный источник — события [Repository.syncActivity].
///
/// Идущая синхронизация показывается с задержкой [delayedShow], чтобы
/// быстрые операции не мерцали; deferred и error — устойчивые состояния,
/// показываются сразу и держатся до idle. Скрытый индикатор не
/// перехватывает касания.
class SyncActivityIndicator extends StatefulWidget {
  const SyncActivityIndicator({super.key, required this.repository});

  final Repository repository;

  /// Задержка первого показа «Синхронизация…» — единственный таймер этого
  /// индикатора (согласован в дизайне шага 15).
  static const delayedShow = Duration(milliseconds: 500);

  @override
  State<SyncActivityIndicator> createState() => _SyncActivityIndicatorState();
}

class _SyncActivityIndicatorState extends State<SyncActivityIndicator> {
  late int _activitySubscription;
  late SyncActivity _activity;
  bool _shown = false;
  async.Timer? _delayTimer;

  @override
  void initState() {
    super.initState();
    // Начальное состояние применяется сразу: подписчик репозитория не ждёт
    // следующего перехода, чтобы увидеть текущий фон.
    _activity = widget.repository.syncActivity;
    _applyVisibility();
    _activitySubscription = widget.repository.addSyncActivityListener(
      _onActivity,
    );
  }

  @override
  void dispose() {
    widget.repository.removeSyncActivityListener(_activitySubscription);
    _delayTimer?.cancel();
    super.dispose();
  }

  void _onActivity(SyncActivity activity) {
    if (!mounted) return;
    setState(() {
      _activity = activity;
      _applyVisibility();
    });
  }

  void _applyVisibility() {
    switch (_activity.phase) {
      case SyncActivityPhase.idle:
        _delayTimer?.cancel();
        _delayTimer = null;
        _shown = false;
      case SyncActivityPhase.syncing:
        // Уже показан (после deferred/error) - не мигаем между циклами;
        // иначе ждём delayedShow: быстрые операции остаются невидимыми.
        _delayTimer ??= async.Timer(SyncActivityIndicator.delayedShow, () {
          if (!mounted) return;
          setState(() {
            _shown = true;
            _delayTimer = null;
          });
        });
      case SyncActivityPhase.deferred:
      case SyncActivityPhase.error:
        // Данные ждут сети или цикл сорвался - показывается сразу и до
        // исхода следующего цикла.
        _delayTimer?.cancel();
        _delayTimer = null;
        _shown = true;
    }
  }

  (IconData, String) _content(AppLocalizations l) {
    switch (_activity.phase) {
      case SyncActivityPhase.syncing:
        return (Icons.sync, l.syncActivitySyncing);
      case SyncActivityPhase.deferred:
        // Коды транспорта пользователю не показываются: маппинг на строки
        // словаря (offline - устойчивый «нет сети»).
        return _activity.code == 'offline'
            ? (Icons.cloud_off, l.syncActivityOffline)
            : (Icons.sync_problem, l.syncActivityDeferred);
      case SyncActivityPhase.error:
        return (Icons.error_outline, l.syncActivityError);
      case SyncActivityPhase.idle:
        return (Icons.sync, '');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (icon, label) = _content(AppLocalizations.of(context));
    return IgnorePointer(
      // Скрытая капсула не перекрывает касания элементам под ней.
      ignoring: !_shown,
      child: AnimatedOpacity(
        opacity: _shown ? 1 : 0,
        duration: const Duration(milliseconds: 150),
        child: SafeArea(
          minimum: const EdgeInsets.only(top: 8),
          child: Align(
            alignment: Alignment.topCenter,
            child: !_shown
                ? const SizedBox.shrink()
                : Material(
                    color: scheme.surface,
                    elevation: 2,
                    shape: StadiumBorder(
                      side: BorderSide(color: scheme.outline),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(icon, size: 16, color: scheme.primary),
                          const SizedBox(width: 6),
                          Text(
                            label,
                            style: TextStyle(
                              fontSize: 13,
                              color: scheme.onSurface,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
