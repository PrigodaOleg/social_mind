# Шаг 47: рабочий QR знакомства в профиле (P1-19)

- **Дата:** 24.12.2026
- **Ветка:** `feat/profile-qr`, PR [**#167**](https://github.com/PrigodaOleg/social_mind/pull/167) (в main НЕ мержить — ревью пользователя)
- **Территория:** `lib/ui/widgets/acquaintance_qr.dart` (новый), `lib/ui/widgets.dart`, `lib/ui/pages/user_profile.dart`, `lib/ui/pages/invitation.dart`, `lib/ui/l10n/app_*.arb` (+ gen-l10n), `test/profile_qr_test.dart` (новый); механика знакомства (`invitations.dart`), парсер payload, `state/invitation/` не тронуты.

## Проблема (симптом из аудита P1-19)

Кнопка QR в профиле показывала захардкоженный «Hello, world in QR form!»
(`user_profile.dart`: `QrCode(4, L)..addData(...)` на каждом build'е), хотя рабочий
QR знакомства давно существует на странице приглашений (`invitation.dart`, payload
от `InvitationService.acquaintanceQrPayload()`). QR в профиле был бесполезен:
второе устройство, отсканировав его, знакомство не создаёт.

## Что сделано (коммит cd56ee0)

**Общий виджет `AcquaintanceQr`** (`lib/ui/widgets/acquaintance_qr.dart`), параметр —
payload знакомства:

1. **Сборка payload не дублируется**: и профиль, и страница приглашений кормят
   виджету строку от `InvitationService.acquaintanceQrPayload()` — единственного
   места сборки (`{type:'acquaintance', userId, name, storageKey, storageInstance}`,
   URL лендинга с base64url-JSON). Виджет проверяет полноту payload'а разобранным
   `InvitationService.parseAcquaintanceQr` (парсер только используется, не правится):
   имя (после trim) и ключ хранилища непусты — иначе QR не показывается вовсе.
2. **Неполный профиль — состояние «заполни имя»** вместо QR: ARB
   `acquaintanceQrFillProfile` (ru «Заполните имя в профиле, чтобы показать
   QR-код знакомства», en "Fill in your name in the profile to show your
   acquaintance QR code"). Мотивация: пустое имя партнёра даёт «Знакомство с »
   и контакт без имени (см. AGENTS.md, грабли прод-RTDB) — такой QR знакомство
   не обслуживает.
3. **Рендер — точный эквивалент рабочего QR страницы приглашений**, но на текущем
   API пакета: `QrImage(QrCode.fromData(data, errorCorrectLevel: M))` +
   `PrettyQrView` с `PrettyQrDecoration(shape: PrettyQrSmoothSymbol(roundFactor: 0))`
   в `SizedBox.square` — ровно то, что строила deprecated-обёртка `PrettyQr`
   (проверена по исходнику пакета 3.6.0). Deprecated API в новом коде не
   используется; QR лежит на белой «тихой зоне» (модули тёмные — в тёмной теме
   без белой подложки не видны; комментарий переехал из профиля).

**Профиль** (`user_profile.dart`): захардкоженный `qrCode/qrImage` и метод
`qrview` удалены; кнопка QR на тап строит payload текущего пользователя через
`InvitationService(bloc.repository)` (guard `myId == null` — до логина QR нет) и
показывает шторку с `AcquaintanceQr` (SafeArea снизу, `Center` — шторка даёт
tight-ширину, без Center белый QR прилипал к левому краю; замечание ревью).
Payload строится на тап — свежий `me` (имя могли только что отредактировать в
этом же экране), а не на build.

**Страница приглашений** (`invitation.dart`): карточка «Знакомство: показать мой
QR» рендерит `AcquaintanceQr` вместо инлайн `PrettyQr`; domainJoin-QR (строка 412)
не тронут — у него другой тип payload, общий виджет знакомства ему не подходит.

## Тесты (`test/profile_qr_test.dart`, 3/3)

- **Виджет рендерит реальный payload**: `Repository` на `MemoryLocalStorage`
  (`late = false`, `myId` выставлен — `postponeSync` тихо расходится), payload
  собран `InvitationService`, обратно разобран `parseAcquaintanceQr`
  (userId/name/storageKey совпадают), `AcquaintanceQr` рисует `PrettyQrView`.
- **Кнопка в профиле открывает QR**: тап по `Icons.qr_code_2` → шторка с
  `AcquaintanceQr` и `PrettyQrView`; заглушки «Hello, world in QR form!» нет.
- **Неполный профиль**: пользователь без имени → подсказка
  `acquaintanceQrFillProfile` вместо QR.
- Геометрия — рабочая пара из AGENTS.md (ширина 800 + textScale 0.75, квадратный
  тестовый шрифт).

## Анализатор

`flutter analyze`: 0 ошибок; по затронутым файлам только репо-норма
(deprecated `flutter/material.dart` — 508 существующих infos по всему проекту) и
pre-existing deprecated `PrettyQr` domainJoin-QR (`invitation.dart:412`, вне
территории шага).

## Приёмка QR сканированием

Ферма в этой сессии не задействована — приёмка код-ревью: payload собирается тем
же сервисом и тем же форматом, что проверенный сканированием QR страницы
приглашений (error correction M, квадратные модули, белая тихая зона 24px);
рендер побайтово эквивалентен (эквивалентность сверкой с исходником пакета).
