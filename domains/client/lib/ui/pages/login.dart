import 'dart:async';

import 'package:kinnee/repository/repository.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../ui.dart';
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
class LoginPage extends StatelessWidget {
  static const routeName = '/login';
  final Repository repository;
  const LoginPage(this.repository, {super.key});

  @override
  Widget build(BuildContext context) {
    final n = Navigator.of(context);
    final l = AppLocalizations.of(context);
    return Scaffold(
      body: Column(
        children: [
          Text(l.loginHelloLabel),
          Text(l.loginActionLabel),
          // Wrap вместо Row: три кнопки не влезают в строку на узких экранах
          // (на Samsung Galaxy A15 / 384dp Row переполнялся на 176px).
          Wrap(
            spacing: 8.0,
            runSpacing: 4.0,
            children: [
              TextButton(
                // Blank
                onPressed: () async {                  
                  User blankUser = User(name: '');
                  bool? isPerformed = await showModalBottomSheet(
                    context: context,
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
              TextButton(
                // Existing
                onPressed: () async {                  
                  User? tryingUser = await showModalBottomSheet(
                    context: context,
                    builder: (BuildContext context) {
                      return LoginUserExistingPage(repository);
                    }
                  );
                  if (null != tryingUser) {
                    repository.me = tryingUser;
                    n.pushReplacementNamed(HomePage.routeName);
                    // Асинхронная версия set me: сохраняет пользователя,
                    // инициализирует и аутентифицирует удаленные хранилища -
                    // иначе на свежем устройстве /home остается без синхронизации.
                    unawaited(_finishLoginSetup(() => repository.asyncSetMe(tryingUser)));
                  }
                },
                child: Text(l.loginExistingUserButtonText),
              ),
              TextButton(
                // New
                onPressed: () async {                  
                  User? tryingUser = await showModalBottomSheet(
                    context: context,
                    builder: (BuildContext context) {
                      return CreateUserPage(repository);
                    }
                  );
                  if (null == tryingUser) return;
                  bool? isPerformed = await showModalBottomSheet(
                    context: context,
                    builder: (BuildContext context) {
                      return SaveUserCredentialsPage(repository, tryingUser);
                    }
                  );
                  if (isPerformed == false) return;
                  // await repository.saveLoginSettings(tryingUser.id);
                  repository.me = tryingUser;
                  n.pushReplacementNamed(HomePage.routeName);
                  // local-first: инициализация/создание учеток хранилищ - в фоне, после перехода
                  unawaited(_finishLoginSetup(() async {
                    await repository.initRemoteStorages();
                    await repository.createUserRemoteStorages(tryingUser.secret);
                    await repository.saveNewUserLoginSettings();
                  }));
                },
                child: Text(l.loginNewUserButtonText),
              )
            ],
          )
        ],
      )
    );
  }

  Future<void> _finishLoginSetup(Future<void> Function() setup) async {
    try {
      await setup();
      await Repository.instance.updateRegistryWatches();
    } catch (error) {
      print('Background login setup failed: $error');
    }
  }
}
