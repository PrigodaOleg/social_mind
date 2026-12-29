// Глобальный слушатель входящих запросов сопряжения mesh (D6): «первое
// устройство подтверждает на экране». Живёт над Navigator'ом (app.dart
// builder) - диалог виден на любом экране, а не только в настройках mesh.
//
// Запросы встают в очередь: сопрягающие устройства могут прийти одновременно,
// ни один запрос не теряется; отказ/таймаутmesh (120 с) сам закрывает запрос
// на стороне MeshStorage - диалог при этом показан не останется (решение
// завершает approve/reject, дальше сессию дропает движок).
import 'dart:async';

import 'package:flutter/material.dart';

import '../../repository/mesh/mesh.dart';
import '../../repository/repository.dart';
import '../keys.dart';
import '../l10n/app_localizations.dart';

class MeshPairingListener extends StatefulWidget {
  const MeshPairingListener({super.key, required this.repository});

  final Repository repository;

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
    _showNext();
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
    final l = AppLocalizations.of(context);
    final approved = await showDialog<bool>(
      context: context,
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
    _dialogOpen = false;
    try {
      if (approved == true) {
        await mesh.approvePairing(request.device.deviceId);
      } else {
        await mesh.rejectPairing(request.device.deviceId);
      }
    } on Object catch (e) {
      // Пир ушёл/сессия умерла: запрос уже закрыт движком, пользователю
      // нечего сообщить сверх диалога.
      print('Mesh pairing decision failed: $e');
    }
    _showNext();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
