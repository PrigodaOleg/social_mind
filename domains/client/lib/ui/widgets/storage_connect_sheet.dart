import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';

import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/repository/repository/storage_offer.dart';

import '../keys.dart';
import '../l10n/app_localizations.dart';
import '../pages/qr_scanner.dart';

/// Исход листа подключения домена к хранилищу (шаг 11, storageJoin).
enum StorageConnectResult { connected, declined, invalid }

/// Лист подключения домена к хранилищу по QR-офферу (шаг 11 ред. 2, 2.5).
///
/// Два шага в одном листе: ввод данных QR (сканер камеры или ручной payload,
/// как на странице знакомств) и подтверждение с честным описанием - кто
/// предлагает, адрес хранилища, что переедет. Fail-closed (K7): «назад» и
/// свайп вниз - отмена; при отказе ни одного сетевого вызова нет.
///
/// Секрета нет в памяти (после перезапуска он не хранится) - перед
/// подключением лист просит ввести секрет; пустой секрет отклоняется
/// транспортом репозитория. Повторное сканирование уже подключённого
/// хранилища идёт без листа подтверждения (сразу к цели).
Future<StorageConnectResult?> showStorageConnectSheet(
  BuildContext context, {
  required Repository repository,
  required Domain domain,
}) {
  return showModalBottomSheet<StorageConnectResult>(
    context: context,
    isScrollControlled: true,
    builder: (_) => StorageConnectSheet(repository: repository, domain: domain),
  );
}

class StorageConnectSheet extends StatefulWidget {
  const StorageConnectSheet({
    super.key,
    required this.repository,
    required this.domain,
  });

  final Repository repository;
  final Domain domain;

  @override
  State<StorageConnectSheet> createState() => _StorageConnectSheetState();
}

class _StorageConnectSheetState extends State<StorageConnectSheet> {
  final _payloadController = TextEditingController();
  StorageOffer? _offer;
  bool _busy = false;
  String? _invalid;

  @override
  void dispose() {
    _payloadController.dispose();
    super.dispose();
  }

  bool get _scanAvailable =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  Future<void> _parsePayload() async {
    final l = AppLocalizations.of(context);
    final offer = parseStorageJoinQr(_payloadController.text);
    if (offer == null) {
      setState(() => _invalid = l.qrNotRecognized);
      return;
    }
    setState(() {
      _invalid = null;
      _offer = offer;
    });
  }

  Future<void> _scanQr() async {
    final result = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScannerPage()),
    );
    if (!mounted || result == null || result.isEmpty) return;
    _payloadController.text = result;
    await _parsePayload();
  }

  Future<void> _connect() async {
    final offer = _offer;
    if (offer == null || _busy) return;
    setState(() => _busy = true);
    try {
      // Повторное сканирование уже подключённого хранилища - без диалога
      // (2.5): сразу к цели. Подтверждением считается сам шаг 2 листа.
      var connected = widget.repository.isStorageConnected(offer);
      try {
        connected = connected ||
            await widget.repository.connectStorage(
              offer,
              secret: await _secretForConnect(),
              onConfirm: (confirmedOffer) async => confirmedOffer == offer,
            );
        if (connected) {
          connected = await widget.repository
              .moveDomainToStorage(widget.domain, offer.connectKey);
        }
      } catch (e) {
        // Ошибка подписок/пробуждения после УСПЕШНОГО подключения не должна
        // теряться молча (она уходит своему вызвавшему по контракту
        // _enqueueRegistryWatch): пользователь видит честный отказ листа -
        // подключение само восстановится сессией при возврате сети.
        print('Storage connect sheet: $e');
        connected = false;
      }
      if (!mounted) return;
      Navigator.pop(
        context,
        connected
            ? StorageConnectResult.connected
            : StorageConnectResult.invalid,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Секрет из памяти или введённый в диалоге (секрет живёт только в памяти
  /// сессии; пустой - подключение отклоняется транспортом).
  Future<String> _secretForConnect() async {
    final me = widget.repository.me;
    final remembered = me.secret;
    if (remembered != null && remembered.isNotEmpty) return remembered;
    if (!mounted) return '';
    final l = AppLocalizations.of(context);
    final controller = TextEditingController();
    final secret = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l.storageConnectSecretTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: controller,
              autofocus: true,
              obscureText: true,
              decoration: InputDecoration(
                labelText: l.storageConnectSecretLabel,
                helperText: l.storageConnectSecretHint,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l.cancel),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: Text(l.confirm),
          ),
        ],
      ),
    );
    if (secret == null || secret.isEmpty) return '';
    me.secret = secret;
    return secret;
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final offer = _offer;
    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 16,
        bottom: 16 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.storageConnectSheetTitle, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          if (offer == null) ...[
            TextField(
              key: UiKeys.storageConnectPayloadField,
              controller: _payloadController,
              decoration: InputDecoration(
                labelText: l.storageConnectPayloadLabel,
                border: const OutlineInputBorder(),
                errorText: _invalid,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  key: UiKeys.storageConnectParseButton,
                  onPressed: _parsePayload,
                  child: Text(l.storageConnectContinue),
                ),
                if (_scanAvailable)
                  OutlinedButton(
                    onPressed: _scanQr,
                    child: Text(l.invitationsScanQr),
                  ),
              ],
            ),
          ] else ...[
            Text(l.storageConnectConfirmTitle,
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(l.storageConnectOfferedBy(
              offer.originatorName.isNotEmpty
                  ? offer.originatorName
                  : offer.originatorId,
            )),
            const SizedBox(height: 4),
            Text(l.storageConnectStorageAddress(offer.connectKey)),
            const SizedBox(height: 8),
            Text(l.storageConnectWhatMoves(widget.domain.title)),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  key: UiKeys.storageConnectConfirmButton,
                  onPressed: _busy ? null : _connect,
                  child: Text(l.storageConnectConnect),
                ),
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => Navigator.pop(context, StorageConnectResult.declined),
                  child: Text(l.cancel),
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}
