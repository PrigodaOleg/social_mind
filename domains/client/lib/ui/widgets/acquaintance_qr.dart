// QR-код знакомства: общий виджет страницы приглашений и профиля (P1-19).
import 'package:flutter/material.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import 'package:kinnee/repository/repository.dart';
import '../l10n/app_localizations.dart';

/// QR-код знакомства текущего пользователя.
///
/// Payload (URL лендинга с base64url-JSON
/// {type:'acquaintance', userId, name, storageKey, storageInstance})
/// собирает [InvitationService.acquaintanceQrPayload] - единственное место
/// сборки: страницу приглашений и профиль кормят виджету один и тот же
/// payload, дублирования нет. Полноту виджет проверяет разобранным
/// [InvitationService.parseAcquaintanceQr]: без имени или ключа хранилища
/// знакомство не обслуживается (пустое имя партнёра даёт контакт без
/// имени), поэтому вместо QR показывается подсказка заполнить профиль.
class AcquaintanceQr extends StatelessWidget {
  const AcquaintanceQr({super.key, required this.payload, this.size = 200});

  /// Полный URL-payload знакомства (см. [InvitationService.acquaintanceQrPayload]).
  final String payload;

  /// Сторона QR-кода.
  final double size;

  @override
  Widget build(BuildContext context) {
    final acquaintance = InvitationService.parseAcquaintanceQr(payload);
    final complete = acquaintance != null &&
        acquaintance.name.trim().isNotEmpty &&
        acquaintance.storageKey.isNotEmpty;
    if (!complete) {
      final l = AppLocalizations.of(context);
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          l.acquaintanceQrFillProfile,
          textAlign: TextAlign.center,
        ),
      );
    }
    // QR всегда на белой «тихой зоне»: модули QR остаются тёмными, и на
    // тёмной карточке без белой подложки они не видны.
    //
    // Рендер - точный эквивалент deprecated PrettyQr со страницы приглашений
    // (рабочий QR): QrCode.fromData, error correction M, чёрные модули без
    // скругления (roundFactor 0) в SizedBox.square - на текущем API пакета
    // (PrettyQrView), deprecated-обёртка не используется.
    final qrImage = QrImage(
      QrCode.fromData(data: payload, errorCorrectLevel: QrErrorCorrectLevel.M),
    );
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.all(24),
      child: SizedBox.square(
        dimension: size,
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
    );
  }
}
