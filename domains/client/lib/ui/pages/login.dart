import 'dart:async';

import 'package:kinnee/notifications/push_notification_service.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../ui.dart';
import 'login_storage_draft.dart';
import 'login_storage_modal.dart';
import 'login_user_create.dart';
import 'login_user_existing.dart';
import 'login_user_save_credentials.dart';

// Логика тут такая.
// Если пользователь в первый раз открывает впервые установленное приложение,
// его нужно отправить на приветственно-вводную страничку, где он может создать нового пользователя.
// Когда он создал нового пользователя, он может прикопать где-то его логин (пароля пока нет)
// путем отправки его в соседние приложения, такие как мессенджеры или менеджеры паролей.
// После создания пользователя возвращаемся на эту страницу с уже заполненным ID.
// Если пользователь открывает приложение повторно, то пользователь уже сохранен,
// и эта страница вовсе скипается.
// Если пользователь открывает вновь установленное приложение или приложение на новом устройстве или в web,
// то ему нужно предложить залогиниться путем ввода ID.
// Итого, эта страница должна предлагать перейти на страницу создания нового пользователя
// или предложить залогиниться с текущим. Никакой стейт ей не нужен.
//
// Шаг 52 (редизайн v2): лист входа - быстрые действия (три точки входа
// столбцом) + незаметная кнопка хранилищ в углу: «Попробовать» (временный
// пользователь без учётных данных), «Войти» (существующий, со слиянием
// данных временного - опционально), «Создать пользователя». Выбор «дома»
// и креды подключения - в тихой модалке ([LoginStorageModalPage]), выбор
// применяется к создаваемому пользователю (входящий существующий использует
// свои сохраненные настройки). Черновик выбора - [LoginStorageDraft], состояние
// уровня UI: репозиторий его не хранит.
class LoginPage extends StatelessWidget {
  static const routeName = '/login';
  final Repository repository;

  /// Инициализация пушей после входа во всех трёх ветках логина (по
  /// умолчанию - [PushNotificationService.initOnLogin]; в тестах подменяется
  /// шпионом, чтобы не поднимать плагины).
  final Future<void> Function(Repository repository)? onLoggedIn;

  /// Черновик выбора хранилищ (тихая модалка). Явный экземпляр - для тестов
  /// (проверяют применение выбора к создаваемому пользователю).
  final LoginStorageDraft storageDraft;
  LoginPage(
    this.repository, {
    super.key,
    this.onLoggedIn,
    LoginStorageDraft? storageDraft,
  }) : storageDraft = storageDraft ?? LoginStorageDraft();

  @override
  Widget build(BuildContext context) {
    final n = Navigator.of(context);
    final l = AppLocalizations.of(context);
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    return Scaffold(
      body: Stack(
        children: [
          Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      l.loginHelloLabel,
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l.loginActionLabel,
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 24),
                    // Быстрые действия (шаг 52): три точки входа столбцом.
                    FilledButton(
                      key: UiKeys.loginBlankUserButton,
                      // Попробовать (временный пользователь)
                      onPressed: () async {
                        User blankUser = User(name: '');
                        // «Дом» временного пользователя - выбор тихой
                        // модалки хранилищ (шаг 52), RTDB по умолчанию.
                        storageDraft.applyTo(blankUser);
                        bool? isPerformed = await showModalBottomSheet(
                          context: context,
                          isScrollControlled: true,
                          useSafeArea: true,
                          builder: (BuildContext context) {
                            return SaveUserCredentialsPage(repository, blankUser);
                          }
                        );
                        if (isPerformed == true) {
                          repository.me = blankUser;
                          n.pushReplacementNamed(HomePage.routeName);
                          // local-first: инициализация/создание учеток хранилищ - в фоне, после перехода
                          unawaited(_finishLoginSetup(() async {
                            await repository.initRemoteStorages();
                            String secret = const Uuid().v4();
                            await repository.createUserRemoteStorages(secret);
                            repository.me.secret = secret;
                          }));
                        }
                      },
                      child: Text(l.loginBlankUserButtonText)
                    ),
                    const SizedBox(height: 8),
                    FilledButton.tonal(
                      key: UiKeys.loginExistingUserButton,
                      // Войти (существующий пользователь; опционально -
                      // со слиянием данных временного)
                      onPressed: () async {
                        final trying = await showModalBottomSheet<({User user, String? mergeFromUserId})>(
                          context: context,
                          isScrollControlled: true,
                          useSafeArea: true,
                          builder: (BuildContext context) {
                            return LoginUserExistingPage(repository);
                          }
                        );
                        if (trying == null) return;
                        final tryingUser = trying.user;
                        final mergeFrom = trying.mergeFromUserId;
                        repository.me = tryingUser;
                        n.pushReplacementNamed(HomePage.routeName);
                        // Асинхронная версия set me: сохраняет пользователя,
                        // инициализирует и аутентифицирует удаленные хранилища -
                        // иначе на свежем устройстве /home остается без синхронизации.
                        unawaited(_finishLoginSetup(() async {
                          await repository.asyncSetMe(tryingUser);
                          // Слияние данных временного пользователя (шаг 52):
                          // после входа (личность хранилищ - вошедший),
                          // пачка пишется под ним.
                          if (mergeFrom != null) {
                            await repository.mergeLocalUserData(mergeFrom);
                          }
                        }));
                      },
                      child: Text(l.loginExistingUserButtonText),
                    ),
                    const SizedBox(height: 8),
                    FilledButton.tonal(
                      key: UiKeys.loginNewUserButton,
                      // Новый пользователь
                      onPressed: () async {
                        User? tryingUser = await showModalBottomSheet(
                          context: context,
                          isScrollControlled: true,
                          useSafeArea: true,
                          builder: (BuildContext context) {
                            return CreateUserPage(
                              repository,
                              draft: storageDraft,
                            );
                          }
                        );
                        if (null == tryingUser) return;
                        bool? isPerformed = await showModalBottomSheet(
                          context: context,
                          isScrollControlled: true,
                          useSafeArea: true,
                          builder: (BuildContext context) {
                            return SaveUserCredentialsPage(repository, tryingUser);
                          }
                        );
                        if (isPerformed == false) return;
                        repository.me = tryingUser;
                        n.pushReplacementNamed(HomePage.routeName);
                        // local-first: инициализация/создание учеток хранилищ - в фоне, после перехода
                        unawaited(_finishLoginSetup(() async {
                          await repository.initRemoteStorages();
                          await repository.createUserRemoteStorages(tryingUser.secret);
                        }));
                      },
                      child: Text(l.loginNewUserButtonText),
                    )
                  ],
                ),
              ),
            ),
          ),
          // Тихая кнопка хранилищ (шаг 52): мелкая, в углу листа входа.
          // Модалка не мешает быстрым действиям: выбранный «дом» и креды
          // применяются к создаваемому/входящему пользователю.
          Align(
            alignment: Alignment.topRight,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.only(top: 4, right: 8),
                child: IconButton(
                  tooltip: l.loginStorageModalTooltip,
                  // Мелкая и незаметная: приглушенный цвет, малый размер.
                  color: palette.textSecondary.withValues(alpha: 0.45),
                  iconSize: 18,
                  icon: const Icon(Icons.dns_outlined),
                  onPressed: () async {
                    await showModalBottomSheet(
                      context: context,
                      isScrollControlled: true,
                      useSafeArea: true,
                      builder: (BuildContext context) {
                        return LoginStorageModalPage(
                          repository,
                          storageDraft,
                        );
                      },
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _finishLoginSetup(Future<void> Function() setup) async {
    try {
      await setup();
      await Repository.instance.updateRegistryWatches();
    } catch (error) {
      alphaLog('login.background_setup.failed', error: error);
    }
    // Пуши после входа: раньше провайдеры инициализировались только при
    // старте приложения (App.locateUser), и токен push_tokens/<uid> появлялся
    // в remote лишь после перезапуска. Идемпотентно по провайдерам; ошибки
    // входу не мешают.
    unawaited(
      (onLoggedIn ?? PushNotificationService.instance.initOnLogin)(repository)
          .catchError(
        (Object error) {
          alphaLog('push.init.failed', error: error);
        },
      ),
    );
  }
}
