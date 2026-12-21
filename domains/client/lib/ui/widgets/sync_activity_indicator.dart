import 'dart:async' as async;

import 'package:flutter/material.dart';

import 'package:kinnee/repository/repository.dart';

import '../l10n/app_localizations.dart';

/// Амбиентный индикатор сетевой работы (принципы —
/// docs/ai/11-ui-background-work.md): маленькая неприметная иконка поверх
/// экранов, рисует только то, что репозиторий сообщает о фоне. Никаких
/// опросов сети и догадок: единственный источник — события
/// [Repository.syncActivity].
///
/// В свёрнутом виде — только иконка состояния (белый стиль приложения, без
/// рамки и цвета фона); по тапу раскрывается в облако с пояснением,
/// повторный тап сворачивает. Идущая синхронизация показывается с задержкой
/// [delayedShow], чтобы быстрые операции не мерцали; deferred и error —
/// устойчивые состояния, показываются сразу и держатся до idle. Скрытый
/// индикатор не перехватывает касания.
class SyncActivityIndicator extends StatefulWidget {
  const SyncActivityIndicator({super.key, required this.repository});

  final Repository repository;

  /// Задержка первого показа иконки синхронизации — единственный таймер
  /// этого индикатора (согласован в дизайне шага 15).
  static const delayedShow = Duration(milliseconds: 500);

  @override
  State<SyncActivityIndicator> createState() => _SyncActivityIndicatorState();
}

class _SyncActivityIndicatorState extends State<SyncActivityIndicator>
    with SingleTickerProviderStateMixin {
  late int _activitySubscription;
  late SyncActivity _activity;
  bool _shown = false;

  /// Тапом раскрытое облако живёт до сворачивания пользователем или до
  /// idle: ретраи фона его не мигают.
  bool _expanded = false;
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
        _expanded = false;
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

  /// Иконка состояния, цвет и текст пояснения (для облака и семантики).
  /// Коды транспортов пользователю не показываются: маппинг на строки
  /// словаря (offline - устойчивое «нет сети»).
  (IconData, Color, String) _content(AppLocalizations l, ColorScheme scheme) {
    switch (_activity.phase) {
      case SyncActivityPhase.syncing:
        return (Icons.sync, scheme.primary, l.syncActivitySyncing);
      case SyncActivityPhase.deferred:
        return _activity.code == 'offline'
            ? (
                Icons.cloud_off,
                scheme.onSurfaceVariant,
                l.syncActivityOffline,
              )
            : (Icons.sync_problem, scheme.primary, l.syncActivityDeferred);
      case SyncActivityPhase.error:
        return (Icons.error_outline, scheme.error, l.syncActivityError);
      case SyncActivityPhase.idle:
        return (Icons.sync, scheme.primary, '');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (icon, iconColor, label) = _content(
      AppLocalizations.of(context),
      scheme,
    );
    return IgnorePointer(
      // Скрытая иконка не перекрывает касания элементам под ней.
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
                : Semantics(
                    // Свёрнутая иконка объявляется текстом состояния.
                    button: true,
                    label: _expanded ? null : label,
                    child: Material(
                      // Белый стиль приложения: мягкая тень вместо рамки.
                      color: scheme.surface,
                      elevation: 2,
                      shadowColor: scheme.shadow.withValues(alpha: 0.25),
                      shape: const StadiumBorder(),
                      child: GestureDetector(
                        onTap: () => setState(() => _expanded = !_expanded),
                        child: AnimatedSize(
                          alignment: Alignment.topCenter,
                          duration: const Duration(milliseconds: 150),
                          child: _expanded
                              ? Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 6,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(icon, size: 16, color: iconColor),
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
                                )
                              : Padding(
                                  padding: const EdgeInsets.all(7),
                                  child: Icon(
                                    icon,
                                    size: 16,
                                    color: iconColor,
                                  ),
                                ),
                        ),
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
