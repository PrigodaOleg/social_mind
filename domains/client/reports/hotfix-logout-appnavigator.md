# Хотфикс: краш логаута — AppNavigator не умеет штатный pushNamedAndRemoveUntil

- **Дата:** 23.12.2026
- **Ветка:** `fix/logout-appnavigator`, PR [**#153**](https://github.com/PrigodaOleg/social_mind/pull/153) (в main НЕ мержить — ревью пользователя)
- **Характер:** внеочередной хотфикс, краш на всех устройствах

## Симптом

Кнопка «Выйти» крашится на всех устройствах:

```
Null check operator used on a null value
NavigatorState._routeNamed (navigator.dart:4693)
  → pushNamedAndRemoveUntil
  → home.dart:183
```

## Корень

`AppRouterDelegate.build()` строит `AppNavigator` на `pages:` **без** `onGenerateRoute`
(`lib/ui/navigation.dart`, build :143-161). `AppNavigatorState` переопределял только
`pushNamed` (:26) и `pushReplacementNamed` (:32). Вызов `home.dart:183`
`pushNamedAndRemoveUntil(LoginPage.routeName, (_) => false)` уходил в унаследованный
штатный `NavigatorState.pushNamedAndRemoveUntil` → `_routeNamed` → `widget.onGenerateRoute!`
→ null-check.

## Фикс (коммит 08a876c)

`AppNavigatorState.pushNamedAndRemoveUntil` (`lib/ui/navigation.dart`): в router-режиме
чистка стека — это полный replace у делегата:

```dart
replaceNavigationStack([NavStackEntry(newRouteName, args)]);
```

- `Map<String, dynamic>`-аргументы прокидываются в запись стека (иначе `{}` — логин зовётся без args);
- predicate игнорируется: в проекте он всегда `(_) => false` (выход чистит стек целиком);
- `repository.myId = null` уже выставлен до вызова (home.dart:179), поэтому pending-link-логика
  `replaceNavigationStack` на logout не срабатывает.

## Проверки

- Регресс `test/app_navigator_logout_test.dart` (новый, 2 теста, изоляция — зелёный):
  1. дословный вызов `Navigator.of(context).pushNamedAndRemoveUntil('/login', (_) => false)`
     со «домашнего» экрана — стек `['/login']`, `currentConfiguration == '/login'`, без исключений
     (до фикса валится null-check в `_routeNamed`);
  2. `pushNamed` по-прежнему ходит через делегата (стек растёт, не replace).
- `flutter analyze` — новых error нет (фон 410 info/warnings — существующий).
- CI PR #153 (run 51378067567) — зелёный: build, build-linux, build-windows, e2e-android,
  e2e-linux, e2e-web, firebase-rules-compat, supabase-tests; skip ожидаемые
  (build-ios, e2e-ios-simulator — отключены; deploy-rules — только на main).

## Документация

Грабль зафиксирован одной строкой в AGENTS.md (раздел «Правила правки кода», роутинг):
AppNavigator переопределяет только pushNamed/pushReplacementNamed — любые штатные
`*_until`/`popAndPushNamed` через NavigatorState кидают null-check; стектрейс `_routeNamed` —
признак такого вызова.
