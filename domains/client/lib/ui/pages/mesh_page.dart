// Страница «Обмен по локальной сети» (шаг 51, PR 3): включение mesh (D5 —
// настройка названа честно), health маяка (sendHealthy/lastSendError —
// находка EPERM на A15: часть сетей блокирует broadcast), сопряжение по QR
// (D6: оффер + сканер + подтверждение на экране) и список сопряжённых
// устройств с отзывом («Забыть устройство»).
//
// Страница только читает состояние и зовёт публичные методы репозитория;
// подтверждение входящих запросов делает глобальный [MeshPairingListener]
// (диалог виден на любом экране).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import '../../repository/mesh/mesh.dart';
import '../../repository/repository.dart';
import '../keys.dart';
import '../ui.dart';
import 'qr_scanner.dart';

class MeshPage extends StatefulWidget {
  static const routeName = '/settings/mesh';

  const MeshPage(this.repository, {super.key, this.d});

  final Repository repository;

  /// Payload QR-оффера из диплинка `/meshPair?d=<payload>` (шаг 51 PR 4):
  /// заполняет поле ручного ввода - подключение остаётся за пользователем.
  final String? d;

  @override
  State<MeshPage> createState() => _MeshPageState();
}

class _MeshPageState extends State<MeshPage> {
  final _payloadController = TextEditingController();
  bool _pairingBusy = false;
  String? _pairingError;

  @override
  void initState() {
    super.initState();
    // Payload из диплинка - в поле ручного ввода (автоподключения нет:
    // сопряжение подтверждается на втором устройстве, решение за юзером).
    final d = widget.d;
    if (d != null && d.isNotEmpty) {
      _payloadController.text = d;
    }
  }

  @override
  void dispose() {
    _payloadController.dispose();
    super.dispose();
  }

  /// Включён ли mesh у текущего пользователя (D10: источник истины -
  /// per-user настройки).
  bool _isEnabled() {
    final userId = widget.repository.myId;
    if (userId == null) return false;
    final settings =
        widget.repository.localStorage.getUserSettings(userId) ?? const {};
    return Repository.isMeshEnabled(settings);
  }

  Future<void> _toggle(bool value) async {
    await widget.repository.setMeshEnabled(value);
    if (mounted) setState(() {});
  }

  /// Payload QR-оффера этого устройства (D6). Адрес - локальный адрес LAN:
  /// без него сопряжение возможно только по маяку.
  Future<String?> _buildOfferPayload() async {
    final mesh = widget.repository.mesh;
    if (mesh == null || !mesh.isStarted) return null;
    String? host;
    final link = mesh.link;
    if (link != null) {
      try {
        host = await link.localLanAddress();
      } on Object {
        host = null;
      }
    }
    try {
      final offer = await mesh.beginPairing(addressHost: host);
      return jsonEncode(offer.toJson());
    } on Object catch (e) {
      alphaLog('mesh.begin_pairing.failed', error: e);
      return null;
    }
  }

  Future<void> _showQrDialog() async {
    final l = AppLocalizations.of(context);
    final payload = await _buildOfferPayload();
    if (!mounted) return;
    if (payload == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l.meshQrDialogUnavailable)),
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => _PairingQrDialog(repository: widget.repository, payload: payload),
    );
  }

  /// Подключение по payload оффера (сканер или ручной ввод).
  Future<void> _pairFromPayload(String raw) async {
    final l = AppLocalizations.of(context);
    setState(() {
      _pairingBusy = true;
      _pairingError = null;
    });
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) throw const FormatException();
      final offer = MeshPairingOffer.tryParse(decoded);
      if (offer == null) throw const FormatException();
      final mesh = widget.repository.mesh;
      if (mesh == null) throw StateError('mesh is off');
      final peer = await mesh.confirmPairing(offer);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l.meshPairingSuccess(peer.name))),
        );
      }
    } on Object {
      if (mounted) {
        setState(() => _pairingError = l.meshPairingFailed);
      }
    } finally {
      if (mounted) setState(() => _pairingBusy = false);
    }
  }

  Future<void> _scanPayload() async {
    final payload = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScannerPage()),
    );
    if (payload == null || !mounted) return;
    await _pairFromPayload(payload);
  }

  Future<void> _unpair(MeshPeerInfo peer) async {
    final l = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.meshUnpairConfirmTitle),
        content: Text(l.meshUnpairConfirmText(peer.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l.meshReject),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.meshUnpair),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await widget.repository.mesh?.unpair(peer.deviceId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    final enabled = _isEnabled();
    return Scaffold(
      appBar: AppBar(title: Text(l.meshPageTitle)),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
            16, 16, 16, 24 + MediaQuery.of(context).padding.bottom),
        children: [
          _card(
            palette: palette,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Material-обёртка: фон секции (DecoratedBox) глушит чернила
                // ListTile - фреймворк требует Material под ним.
                Material(
                  type: MaterialType.transparency,
                  child: SwitchListTile(
                    key: UiKeys.meshEnabledSwitch,
                    contentPadding: EdgeInsets.zero,
                    title: Text(l.meshEnabledLabel),
                    value: enabled,
                    onChanged: _toggle,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    l.meshEnabledHint,
                    style: TextStyle(
                        color: palette.textSecondary, fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          if (enabled && widget.repository.mesh != null) ...[
            _statusCard(palette, l),
            const SizedBox(height: 16),
            _pairingCard(palette, l),
            const SizedBox(height: 16),
            _peersCard(palette, l),
          ],
        ],
      ),
    );
  }

  Widget _card(
      {required TimelinePalette palette, required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.border),
      ),
      child: child,
    );
  }

  /// Health маяка (sendHealthy/lastSendError) и fingerprint устройства:
  /// сети, блокирующие broadcast (находка A15), видны честной подписью.
  Widget _statusCard(TimelinePalette palette, AppLocalizations l) {
    final mesh = widget.repository.mesh!;
    final beacon = mesh.beacon;
    final healthy = beacon?.sendHealthy ?? true;
    return _card(
      palette: palette,
      child: Column(
        children: [
          _row(
            palette,
            label: l.meshDeviceLabel,
            value: mesh.ownDeviceId == null
                ? ''
                : mesh.ownDeviceId!.substring(0, 8),
          ),
          if (beacon != null)
            _row(
              palette,
              key: UiKeys.meshBeaconHealthRow,
              label: healthy ? l.meshBeaconHealthy : l.meshBeaconSendError,
              value: '',
              warn: !healthy,
            ),
        ],
      ),
    );
  }

  Widget _pairingCard(TimelinePalette palette, AppLocalizations l) {
    return _card(
      palette: palette,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l.meshPairingSection,
              style: TextStyle(
                color: palette.textSecondary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              l.meshPairingHint,
              style: TextStyle(color: palette.textSecondary, fontSize: 13),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: UiKeys.meshShowQrButton,
                    onPressed: _pairingBusy ? null : _showQrDialog,
                    icon: const Icon(Icons.qr_code_2),
                    label: Text(l.meshShowQr),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    key: UiKeys.meshScanQrButton,
                    onPressed: _pairingBusy ? null : _scanPayload,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: Text(l.meshScanQr),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              key: UiKeys.meshPayloadField,
              controller: _payloadController,
              decoration: InputDecoration(
                hintText: l.meshPayloadHint,
                border: const OutlineInputBorder(),
              ),
              minLines: 1,
              maxLines: 3,
            ),
            const SizedBox(height: 8),
            if (_pairingError != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  _pairingError!,
                  style: const TextStyle(color: Colors.redAccent),
                ),
              ),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                key: UiKeys.meshConnectButton,
                onPressed: _pairingBusy
                    ? null
                    : () =>
                        _pairFromPayload(_payloadController.text.trim()),
                child: Text(l.meshConnectButton),
              ),
            ),
            if (_pairingBusy)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        AppLocalizations.of(context).meshPairingWaiting,
                        style: TextStyle(
                            color: palette.textSecondary, fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _peersCard(TimelinePalette palette, AppLocalizations l) {
    final mesh = widget.repository.mesh;
    if (mesh == null) return const SizedBox.shrink();
    return _card(
      palette: palette,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l.meshPeersSection,
              style: TextStyle(
                color: palette.textSecondary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            StreamBuilder<List<MeshPeerInfo>>(
              stream: mesh.peers,
              builder: (context, snapshot) {
                final peers =
                    snapshot.data ?? mesh.peersSnapshot;
                if (peers.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      l.meshNoPeers,
                      style: TextStyle(
                          color: palette.textSecondary, fontSize: 13),
                    ),
                  );
                }
                return Column(
                  children: [
                    for (final peer in peers)
                      _peerRow(palette, l, peer),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _peerRow(
    TimelinePalette palette,
    AppLocalizations l,
    MeshPeerInfo peer,
  ) {
    final status = peer.connected ? l.meshPeerConnected : l.meshPeerOffline;
    return Padding(
      key: UiKeys.meshPeerRow(peer.deviceId),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(
            peer.connected ? Icons.lan : Icons.lan_outlined,
            size: 18,
            color: peer.connected ? Colors.green : palette.textSecondary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  peer.name.isEmpty
                      ? peer.deviceId.substring(0, 8)
                      : peer.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '${peer.deviceId.substring(0, 8)} · $status',
                  style: TextStyle(
                      color: palette.textSecondary, fontSize: 12),
                ),
              ],
            ),
          ),
          IconButton(
            key: UiKeys.meshUnpairButton(peer.deviceId),
            tooltip: l.meshUnpair,
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _unpair(peer),
          ),
        ],
      ),
    );
  }

  Widget _row(
    TimelinePalette palette, {
    Key? key,
    required String label,
    required String value,
    bool warn = false,
  }) {
    return Padding(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: warn ? Colors.orangeAccent : palette.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (value.isNotEmpty)
            Text(
              value,
              style: TextStyle(color: palette.textSecondary, fontSize: 13),
            ),
        ],
      ),
    );
  }
}

/// Диалог QR-оффера: код + ожидание подтверждения/сопряжения. Закрывается
/// сам, когда у устройства появился новый пир (второе устройство прошло
/// скан и это устройство подтвердило запрос).
class _PairingQrDialog extends StatefulWidget {
  const _PairingQrDialog({required this.repository, required this.payload});

  final Repository repository;
  final String payload;

  @override
  State<_PairingQrDialog> createState() => _PairingQrDialogState();
}

class _PairingQrDialogState extends State<_PairingQrDialog> {
  StreamSubscription<List<MeshPeerInfo>>? _sub;

  @override
  void initState() {
    super.initState();
    final mesh = widget.repository.mesh;
    if (mesh != null) {
      _sub = mesh.peers.listen((_) {
        if (mounted && Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
      });
    }
  }

  @override
  void dispose() {
    // Окно сопряжения допуска закрывается вместе с диалогом.
    widget.repository.mesh?.cancelPairing();
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    // Рендер - эквивалент QR знакомства (acquaintance_qr.dart):
    // QrCode.fromData, error correction M, чёрные модули без скругления.
    final qrImage = QrImage(
      QrCode.fromData(
        data: widget.payload,
        errorCorrectLevel: QrErrorCorrectLevel.M,
      ),
    );
    return AlertDialog(
      title: Text(l.meshQrDialogTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(
            dimension: 220,
            child: PrettyQrView(
              qrImage: qrImage,
              decoration: const PrettyQrDecoration(
                shape: PrettyQrSmoothSymbol(
                  color: Color(0xFF000000),
                  roundFactor: 0,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            l.meshQrDialogHint,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.meshReject),
        ),
      ],
    );
  }
}
