// Глобальный слушатель входящих запросов сопряжения mesh (D6): «первое
// устройство подтверждает на экране». Живёт над Router'ом (app.dart
// builder) — диалог виден на любом экране, а не только в настройках mesh.
//
// ВАЖНО (баг фермы 31.12.2026): в router-режиме Navigator создаётся
// ВНУТРИ Router'а (AppRouterDelegate), у context'а слушателя из builder
// предка-Navigator НЕТ — showDialog по этому context бросает
// «Navigator operation requested with a context that does not include a
// Navigator», запрос терялся, обе стороны сидели до 120-секундного
// таймаута одобрения. Диалог показывается через navigatorKey делегата
// ([MeshPairingListener.navigatorKey]); сбой показа не залипает в
// очереди (finally) и честно отклоняет запрос пиру.
//
// Запросы встают в очередь: сопрягающие устройства могут прийти одновременно,
// ни один запрос не теряется; отказ/таймаут mesh (120 с) сам закрывает запрос
// на стороне MeshStorage — диалог при этом показан не останется (решение
// завершает approve/reject, дальше сессию дропает движок).
import 'dart:async';

import 'package:flutter/material.dart';

import '../../repository/mesh/mesh.dart';
import '../../repository/repository.dart';
import '../keys.dart';
import '../l10n/app_localizations.dart';

class MeshPairingListener extends StatefulWidget {
  const MeshPairingListener({
    super.key,
    required this.repository,
    this.navigatorKey,
  });

  final Repository repository;

  /// Navigator приложения (контекст с предком-Navigator): builder живёт
  /// НАД Router'ом (см. шапку). Ключ из [AppRouterDelegate.navigatorKey]
  /// (GlobalKey<AppNavigatorState> — подтип, ковариантность GlobalKey).
  final GlobalKey<NavigatorState>? navigatorKey;

  @override
  State<MeshPairingListener> createState() => _MeshPairingListenerState();
}

class _MeshPairingListenerState extends State<MeshPairingListener> {
  StreamSubscription<MeshPairingRequest>? _sub;
  final _queue = <MeshPairingRequest>[];
  bool _dialogOpen = false;

  @override
  void initState() {
    super.initState();
    // Стабильный поток репозитория: mesh создаётся лениво, подписка живёт
    // всегда (см. Repository.meshPairingRequests).
    _sub = widget.repository.meshPairingRequests.listen(_onRequest);
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _onRequest(MeshPairingRequest request) {
    _queue.add(request);
    unawaited(_showNext());
  }

  Future<void> _showNext() async {
    if (_dialogOpen || !mounted || _queue.isEmpty) return;
    final request = _queue.removeAt(0);
    _dialogOpen = true;
    final mesh = widget.repository.mesh;
    if (mesh == null) {
      _dialogOpen = false;
      return;
    }
    bool? approved;
    try {
      final l = AppLocalizations.of(context);
      // Context НАД Navigator'ом не годится (шапка): ключ делегата даёт
      // context, под которым живёт Navigator приложения.
      final navigatorContext =
          widget.navigatorKey?.currentContext ?? context;
      approved = await showDialog<bool>(
        context: navigatorContext,
        useRootNavigator: true,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: Text(l.meshIncomingTitle),
          content: Text(l.meshIncomingText(request.device.name)),
          actions: [
            TextButton(
              key: UiKeys.meshRejectPairingButton,
              onPressed: () => Navigator.pop(context, false),
              child: Text(l.meshReject),
            ),
            TextButton(
              key: UiKeys.meshApprovePairingButton,
              onPressed: () => Navigator.pop(context, true),
              child: Text(l.meshApprove),
            ),
          ],
        ),
      );
    } on Object catch (e) {
      // Показ не состоялся: НЕ залипать в очереди (баг фермы: флаг остался
      // true, следующие запросы молча копились) и честно отказать пиру -
      // иначе он висит до 120-секундного таймаута одобрения.
      meshLog('pairing dialog failed', e);
    } finally {
      _dialogOpen = false;
    }
    try {
      if (approved == true) {
        await mesh.approvePairing(request.device.deviceId);
      } else {
        await mesh.rejectPairing(request.device.deviceId);
      }
    } on Object catch (e) {
      // Пир ушёл/сессия умерла: запрос уже закрыт движком, пользователю
      // нечего сообщить сверх диалога.
      alphaLog('mesh.pairing_decision.failed', error: e);
    }
    unawaited(_showNext());
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
