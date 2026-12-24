import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kinnee/state/state.dart';
import 'package:kinnee/state/user_profile/user_profile.dart';
import '../widgets/profile_item_tile.dart';
import '../theme/app_theme.dart';
import '../widgets.dart';
import '../l10n/app_localizations.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:image_picker/image_picker.dart';

class UserProfilePage extends StatelessWidget {
  static const routeName = '/user_profile';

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
      child: const UserProfileView(),
    );
  }
}

class UserProfileView extends StatelessWidget {
  const UserProfileView({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final t = Theme.of(context);
    final palette = TimelinePalette.of(t.brightness);
    return BlocBuilder<ProfilePageBloc, ProfilePageState>(
      builder: (context, state) {
        return LayoutBuilder(builder: (context, constraints) {
          //logic
          const double avatarRadius = 60.0;
          const double wideScreenMinWidth = 600;
          final screenWidth = MediaQuery.of(context).size.width;
          Alignment adaptiveAlignment =
              screenWidth > 600 ? Alignment.topLeft : Alignment.topCenter;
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
                        itemCount: state.userProfileRecords.length,
                        itemBuilder: (context, index) {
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
