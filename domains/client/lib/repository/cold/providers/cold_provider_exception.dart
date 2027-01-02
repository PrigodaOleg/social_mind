// RFC #211, D16: ошибки провайдеров холодного контура маппятся на три вида
// (контур переводит их в ColdStorageStatus): auth -> authRequired,
// quota -> quotaExceeded, transient -> offline (ретрай с бэкоффом).
// Провайдер бросает ТОЛЬКО этот тип (или голый TimeoutException из
// dart:async - тоже transient для контура); UI-строк здесь нет (D16: коды
// не показываются как есть).
library;

/// Вид ошибки провайдера (D16). «Прочие 4xx» идут в transient осознанно
/// (неизвестное); вечный ретрай обречённого 400/409 закрывает контур при
/// PR-4 (классификация на своей стороне).
enum ColdProviderErrorKind {
  /// Неверные креды или отозванный доступ (401/403).
  auth,

  /// Облако заполнено (507, 403-квота).
  quota,

  /// Сеть/сервер: ретрай с бэкоффом уместен (429, 5xx, таймаут).
  transient,
}

class ColdProviderException implements Exception {
  final ColdProviderErrorKind kind;
  final int? statusCode;
  final String message;
  ColdProviderException(this.kind, this.statusCode, this.message);

  @override
  String toString() =>
      'ColdProviderException(${kind.name}${statusCode == null ? '' : ' $statusCode'}) $message';

  /// Маппинг HTTP-кода на вид (D16): 401/403 - auth, 507 - quota,
  /// прочие 4xx - transient (они не лечатся ретраем того же запроса,
  /// но и не требуют перевойки - неизвестное), 5xx/429 - transient.
  /// S3-провайдер доуточняет 403 по коду квоты в теле (D16).
  static ColdProviderErrorKind kindOfStatusCode(int code,
      {bool quotaHint = false}) {
    switch (code) {
      case 401:
      case 403:
        return quotaHint ? ColdProviderErrorKind.quota : ColdProviderErrorKind.auth;
      case 507:
        return ColdProviderErrorKind.quota;
      default:
        return ColdProviderErrorKind.transient;
    }
  }
}
