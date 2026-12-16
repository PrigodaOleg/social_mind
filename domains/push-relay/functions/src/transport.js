// # Релей пушей: транспорт доставки.
//
// Два канала, выбор по полю provider записи устройства в push_tokens:
//   - gms: FCM HTTP v1 через firebase-admin (android/ios/macos);
//   - rustore: RuStore Push Kit S2S (android без GMS), формат FCM legacy.
// Все сообщения - data-only: пуш - не путь данных, содержимое клиент
// добирает сам из локального хранилища; title/body - только для
// локального показа уведомления на устройстве.

const PRIORITY = 'normal';

/**
 * @param {Object} deps
 * @param {(message: Object) => Promise<void>} deps.fcmSend - firebase-admin getMessaging().send
 * @param {() => string} deps.getRustoreProjectId - ленивый резолв параметра
 *        (defineString.value() допустим только внутри вызова функции).
 * @param {() => string} deps.getRustoreServiceToken
 */
function createTransport({ fcmSend, getRustoreProjectId, getRustoreServiceToken }) {
  /**
   * @param {'gms'|'rustore'} provider
   * @param {string} token
   * @param {string} platform - 'android'|'ios'|'macos'|...
   * @param {Object<string,string>} data - плоская строковая карта.
   * @returns {Promise<{ok: boolean, invalidToken?: boolean}>}
   */
  return async function send(provider, token, platform, data) {
    try {
      if (provider === 'rustore') {
        await sendRustore(token, data, getRustoreProjectId(), getRustoreServiceToken());
      } else {
        await sendFcm(fcmSend, token, platform, data);
      }
      return { ok: true };
    } catch (e) {
      // Стандартный код FCM для отозванных/несуществующих токенов. У RuStore
      // подобное приходит в теле ошибки - считаем invalid по подстроке.
      const code = e && (e.code || e.errorCode || '');
      const message = String(e && e.message || e || '');
      const invalid = String(code).includes('registration-token-not-registered') ||
        message.includes('registration-token-not-registered') ||
        message.includes('not a valid FCM registration token');
      console.error('Push send failed:', provider, code || '', message);
      return { ok: false, invalidToken: invalid };
    }
  };
}

// data-only: уведомление показывает сам клиент (локальный show) - см.
// PushNotificationService._handlePushMessage. На Android этого достаточно;
// на iOS/macOS локальный show работает только из фона (background isolate не
// подвластен delegate'у), а в форграунде его глушит delegate
// firebase_messaging (пустые presentation options чужим локальным
// уведомлениям - диагностика 12.12 и 13.12, iPhone 8: баннера нет).
// Поэтому для iOS/macOS добавляем notification payload: баннер показывает
// сама система (форграунд - через setForegroundNotificationPresentationOptions,
// фон/локскрин - без делегата). contentAvailable заодно будит приложение
// в фоне, чтобы Dart-код получил data.
async function sendFcm(fcmSend, token, platform, data) {
  const message = { token, data };
  if (platform === 'ios' || platform === 'macos') {
    if (data.title || data.body) {
      message.notification = { title: data.title || '', body: data.body || '' };
    }
    message.apns = { payload: { aps: { contentAvailable: true } } };
  } else {
    message.android = { priority: PRIORITY === 'high' ? 'high' : 'normal' };
  }
  await fcmSend(message);
}

// FCM legacy-формат (совместимо с RuStore S2S API):
// POST https://vkpns.rustore.ru/v1/projects/<ID>/messages:send, Bearer.
// Токен сервиса приходит из Secret Manager (env RUSTORE_SERVICE_TOKEN) -
// он не секрет проекта, но и не должен попадать в репозиторий.
async function sendRustore(token, data, projectId, serviceToken) {
  const response = await fetch(
    `https://vkpns.rustore.ru/v1/projects/${projectId}/messages:send`,
    {
      method: 'POST',
      headers: {
        'Authorization': `Bearer ${serviceToken}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ to: token, data }),
    });
  if (!response.ok) {
    const text = await response.text().catch(() => '');
    throw new Error(`RuStore send ${response.status}: ${text}`);
  }
}

module.exports = { createTransport };
