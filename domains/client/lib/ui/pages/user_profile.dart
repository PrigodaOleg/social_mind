import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kinnee/state/state.dart';
import 'package:kinnee/state/user_profile/user_profile.dart';
import '../navigation.dart';
import '../widgets/profile_item_tile.dart';
import '../theme/app_theme.dart';
import '../widgets.dart';
import '../keys.dart';
import '../l10n/app_localizations.dart';
import 'login.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:image_picker/image_picker.dart';

class UserProfilePage extends StatelessWidget {
  static const routeName = '/user_profile';

  /// Якорь тестов «Выйти» (шаг 32-PR2: действие переехало с Доски в профиль,
  /// D6/§2 дизайн-дока).
  static const signOutKey = Key('profileSignOut');

  const UserProfilePage(this.repository, {super.key, this.id});
  final Repository repository;
  final String? id;

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) => ProfilePageBloc(
        repository: repository,
        userId: id ?? repository.myId ?? '',
      )..add(const ProfilePageStateInitRequested()),
      child: UserProfileView(repository: repository),
    );
  }
}

class UserProfileView extends StatelessWidget {
  const UserProfileView({super.key, required this.repository});

  final Repository repository;

  // «Выйти» через делегат (шаг 32): корень [login], история стёрта (D3) —
  // без removeUntil копились дубли Home после «выйти → войти». Вне каркаса
  // (изолированные тесты) — прежний путь (регресс #153: у
  // AppNavigatorState перекрыты не все штатные методы навигатора).
  void _confirmSignOut(BuildContext context) {
    final l = AppLocalizations.of(context);
    final nav = Navigator.of(context);
    showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l.signOutConfirmTitle),
        content: Text(l.signOutConfirmBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l.cancel),
          ),
          TextButton(
            key: UiKeys.signOutConfirmButton,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: TextButton.styleFrom(
              foregroundColor: TimelinePalette.error,
            ),
            child: Text(l.signOutAction),
          ),
        ],
      ),
    ).then((confirmed) {
      if (confirmed != true) return;
      if (nav is AppNavigatorState) {
        nav.logout();
      } else {
        repository.myId = null;
        nav.pushNamedAndRemoveUntil(LoginPage.routeName, (route) => false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final t = Theme.of(context);
    final palette = TimelinePalette.of(t.brightness);
    // Свой профиль - необходимое условие конвертации временного пользователя.
    final blocUserId = context.read<ProfilePageBloc>().userId;
    return BlocBuilder<ProfilePageBloc, ProfilePageState>(
      builder: (context, state) {
        return LayoutBuilder(builder: (context, constraints) {
          //logic
          const double avatarRadius = 60.0;
          const double wideScreenMinWidth = 600;
          final screenWidth = MediaQuery.of(context).size.width;
          Alignment adaptiveAlignment =
              screenWidth > 600 ? Alignment.topLeft : Alignment.topCenter;
          // Конвертация временного пользователя (шаг 52): только свой
          // профиль и только без имени («Попробовать»).
          final isSelfAndTemporary = blocUserId == repository.myId &&
              (state.userProfileRecords
                      .where((r) => r['propId'] == 'name')
                      .firstOrNull?['value'] as String? ?? '')
                  .isEmpty;
          return Scaffold(
            appBar: AppBar(
              title: Text(l.userProfilePageName),
            ),
            body: Column(
              children: [
                Center(
                  child: SizedBox(
                    width: (avatarRadius * 2) + 20,
                    height: (avatarRadius * 2) + 20,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        // 1. The Main Circular Profile Image
                        CircularImage(
                          imageRadius: 60,
                          imageBytes: state.avatarBytes,
                        ),
                        // 2. Choose Image Button (Bottom Right)
                        Positioned(
                          bottom: 5,
                          right: 5,
                          child: _buildCircularButton(
                            icon: Icons.camera_alt,
                            backgroundColor: TimelinePalette.accent,
                            iconColor: Colors.white,
                            onPressed: () async {
                              XFile? image = await ImagePicker()
                                  .pickImage(source: ImageSource.gallery);
                              if (image != null) {
                                Uint8List imageBytes =
                                    await image.readAsBytes();
                                if (!context.mounted) return;
                                context
                                    .read<ProfilePageBloc>()
                                    .add(ProfileAvatarUpdateRequested(
                                      avatarDBName: state.avatarDBName,
                                      avatarBytes: imageBytes,
                                    ));
                              }
                            }, //todo need a bloc event here
                          ),
                        ),
                        // Delete Image Button (Top Left) - shown only
                        // when an avatar was stored before (not null in repo)
                        if (state.avatarBytes != null)
                          Positioned(
                            top: 5,
                            left: 5,
                            child: _buildCircularButton(
                              icon: Icons.delete_outline,
                              backgroundColor: palette.card,
                              iconColor: TimelinePalette.error,
                              onPressed: () {
                                context.read<ProfilePageBloc>().add(
                                      ProfileAvatarDeleteRequested(
                                        avatarDBName: state.avatarDBName,
                                      ),
                                    );
                              },
                            ),
                          ),
                        // 3. Show QR Code Button (Top Right / Alternative Side)
                        Positioned(
                          top: 5,
                          right: 5,
                          child: _buildCircularButton(
                            icon: Icons.qr_code_2,
                            backgroundColor: palette.card,
                            iconColor: palette.textPrimary,
                            onPressed: () async {
                              // Настоящий QR текущего пользователя: payload
                              // собирает InvitationService - тот же, что на
                              // странице приглашений; отрисовка - общий
                              // AcquaintanceQr (неполный профиль - подсказка
                              // вместо QR).
                              final repo =
                                  context.read<ProfilePageBloc>().repository;
                              if (repo.myId == null) return;
                              final payload = InvitationService(repo)
                                  .acquaintanceQrPayload();
                              await showModalBottomSheet(
                                context: context,
                                builder: (BuildContext sheetContext) {
                                  return SafeArea(
                                    top: false,
                                    // Шторка даёт tight-ширину: без Center
                                    // белая «тихая зона» тянется на всю
                                    // ширину, а QR прилипает к левому краю.
                                    child: Center(
                                      child: AcquaintanceQr(payload: payload),
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                    child: Align(
                  alignment: adaptiveAlignment,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: wideScreenMinWidth),
                    child: ListView.builder(
                        padding: EdgeInsets.only(
                            top: 10,
                            left: 10,
                            right: 10,
                            bottom: MediaQuery.of(context).padding.bottom),
                        // Последние строки - конвертация временного
                        // пользователя (шаг 52, путь «а», только для себя
                        // и без имени) и «Выйти» (редкое действие вглубь,
                        // реш. №3): после записей профиля, с подтверждением.
                        itemCount: state.userProfileRecords.length +
                            (isSelfAndTemporary ? 2 : 1),
                        itemBuilder: (context, index) {
                          if (isSelfAndTemporary &&
                              index == state.userProfileRecords.length) {
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: _ConvertTile(
                                label: l.profileConvertAction,
                                onTap: () => _convertTemporary(context),
                              ),
                            );
                          }
                          if (index == state.userProfileRecords.length +
                              (isSelfAndTemporary ? 1 : 0)) {
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 8, top: 16),
                              child: _SignOutTile(
                                key: UserProfilePage.signOutKey,
                                label: l.signOutAction,
                                onTap: () => _confirmSignOut(context),
                              ),
                            );
                          }
                          final visibleListElements = state.userProfileRecords;
                          final record = visibleListElements[index];
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: ProfileItemTile(
                            title: record['value'],
                            labelText: record['propId'],
                            isEditable: record['isEditable'],
                            backgroundColor: palette.card,
                            onTitleSubmitted: (submittedText) {
                              context.read<ProfilePageBloc>().add(
                                    ProfileRecordSubmitRequested(
                                        recordIndex: index,
                                        changedText: submittedText),
                                  );
                            },
                            onTitleChanged: (changedText) {
                              context.read<ProfilePageBloc>().add(
                                    ProfileRecordChangingRequested(
                                      recordIndex: index,
                                      changedText: changedText,
                                    ),
                                  );
                            },
                          ),
                          );
                        }),
                  ),
                )),
              ],
            ),
          );
        });
      },
    );
  }

  Widget _buildCircularButton({
    required IconData icon,
    required Color backgroundColor,
    required Color iconColor,
    required VoidCallback onPressed,
  }) {
    return Material(
      color: backgroundColor,
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: IconButton(
        constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
        padding: EdgeInsets.zero,
        icon: Icon(icon, size: 20, color: iconColor),
        onPressed: onPressed,
      ),
    );
  }

  // Конвертация временного пользователя в постоянного (шаг 52, путь «а»):
  // имя + учетные данные, genesis - в выбранный «дом». Данные остаются.
  // Композиция на уровне UI: переименование - обычная запись модели,
  // genesis учетки - [Repository.createUserRemoteStorages], когда учетки
  // еще нет ([Repository.storagePasswordStored]); существующая учетка
  // не трогается (смена пароля транспортом не поддерживается).
  Future<void> _convertTemporary(BuildContext context) async {
    final result = await showModalBottomSheet<({String name, String secret})>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => const _TemporaryUserConvertSheet(),
    );
    if (result == null || !context.mounted) return;
    final repository = context.read<ProfilePageBloc>().repository;
    final renamed = repository.me.copyWith(name: result.name);
    await repository.saveModel(renamed, null, true);
    if (!Repository.storagePasswordStored(
      repository.me,
      repository.me.storageKey,
    )) {
      await repository.createUserRemoteStorages(result.secret);
    }
    if (!context.mounted) return;
    // Профиль перечитывается: имя в записях и заголовок действия.
    context
        .read<ProfilePageBloc>()
        .add(const ProfilePageStateInitRequested());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(AppLocalizations.of(context).profileConvertDone),
      ),
    );
  }
}

/// Шторка конвертации временного пользователя (шаг 52, путь «а»):
/// имя и учетные данные. Секрет нужен для genesis учетки «дома», когда
/// ее еще нет (офлайн-временный); у онлайн-временного учетка уже есть -
/// прежний пароль сохраняется (смена пароля транспортом не поддерживается).
class _TemporaryUserConvertSheet extends StatefulWidget {
  const _TemporaryUserConvertSheet();

  @override
  State<StatefulWidget> createState() => _TemporaryUserConvertSheetState();
}

class _TemporaryUserConvertSheetState
    extends State<_TemporaryUserConvertSheet> {
  final nameController = TextEditingController();
  final secretController = TextEditingController();

  @override
  void dispose() {
    nameController.dispose();
    secretController.dispose();
    super.dispose();
  }

  void _submit() {
    final name = nameController.text.trim();
    final secret = secretController.text;
    // Секрет обязателен: genesis учётки «дома» (офлайн-временный) выводит
    // пароль из него - пустая строка дала бы пароль из пустого секрета.
    if (name.isEmpty || secret.isEmpty) return;
    Navigator.of(context).pop((name: name, secret: secret));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          24,
          16,
          24 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l.profileConvertAction,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              l.profileConvertHint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 16),
            TextField(
              controller: nameController,
              autofocus: true,
              decoration: InputDecoration(
                labelText: l.profileConvertNameLabel,
              ),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: secretController,
              decoration: InputDecoration(
                labelText: l.profileConvertSecretLabel,
              ),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: _submit,
                icon: const Icon(Icons.check),
                label: Text(l.profileConvertAction),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Строка конвертации временного пользователя (шаг 52, путь «а»):
/// редкое действие в конце профиля, стиль таймлайна без теней.
class _ConvertTile extends StatelessWidget {
  const _ConvertTile({
    required this.label,
    required this.onTap,
  });

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    return Material(
      color: palette.card,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: const Icon(Icons.person_add_alt_1),
        title: Text(label),
        onTap: onTap,
      ),
    );
  }
}

/// Строка «Выйти» (шаг 32-PR2): разрушительное действие в конце профиля,
/// стиль таймлайна без теней.
class _SignOutTile extends StatelessWidget {
  const _SignOutTile({
    super.key,
    required this.label,
    required this.onTap,
  });

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: palette.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: palette.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Row(
              children: [
                const Icon(Icons.exit_to_app,
                    size: 20, color: TimelinePalette.error),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    style: const TextStyle(
                      color: TimelinePalette.error,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class AvatarSection extends StatelessWidget {
  const AvatarSection({super.key, required this.image});

  static String defaultImage = 'defaultAvatar.bmp';
  final String image;

  @override
  Widget build(BuildContext context) {
    final avatar = image.trim().isNotEmpty ? image : defaultImage;
    return Padding(
      padding: EdgeInsets.only(bottom: 10),
      child: CircleAvatar(
        backgroundImage: AssetImage(avatar),
        minRadius: 50,
      ),
    );
  }
}
