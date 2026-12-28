import 'package:flutter/material.dart';
import '../keys.dart';
import '../l10n/app_localizations.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:url_launcher/url_launcher.dart';
import '../theme/app_theme.dart';

class SaveUserCredentialsPage extends StatelessWidget {
  static const routeName = '/save_credentials';
  final Repository repository;
  final User user;
  const SaveUserCredentialsPage(this.repository, this.user, {super.key});

  @override
  Widget build(BuildContext context) {
    final n = Navigator.of(context);
    final l = AppLocalizations.of(context);
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l.loginSaveCredentialsTitle,
              style: TextStyle(
                color: palette.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '${l.saveCredentialsUserValue(user.name.isEmpty ? user.id : user.name)}\n'
              '${l.saveCredentialsDateCreated(DateTime.now())}',
              style: TextStyle(color: palette.textSecondary, fontSize: 13),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                BackButton(
                  onPressed: () => n.pop(false),
                ),
                const SizedBox(width: 8),
                // Кнопка - в остатке ширины: на узком экране (360 dp) подпись
                // переполняла Row на 16 px (Patrol на AYYA T1 считает ошибку
                // переполнения падением теста).
                Expanded(
                  child: FilledButton(
                    child: Text(l.loginSaveCredentialsTitle,
                        textAlign: TextAlign.center, softWrap: true),
                    onPressed: () async {
                        bool result = false;
                        final String text = '^\n\n${l.saveCredentialsShareText(user.name, DateTime.now())}';
                        final String telegramUrl = 'tg://msg?text=${Uri.encodeComponent(user.id)}';
                        final String webTelegramUrl = 'https://t.me/share/url?url=${Uri.encodeComponent(user.id)}&text=${Uri.encodeComponent(text)}';
                        if (await canLaunchUrl(Uri.parse(telegramUrl))) {
                          result = await launchUrl(Uri.parse(telegramUrl));
                        }
                        else if (await canLaunchUrl(Uri.parse(webTelegramUrl))) {
                          result = await launchUrl(Uri.parse(webTelegramUrl));
                        }
                        if (result == true) {
                          n.pop(true);
                        }
                      },
                  ),
                ),
                IconButton(
                  key: UiKeys.saveCredentialsContinueButton,
                  onPressed: () => n.pop(true),
                  icon: const Icon(Icons.arrow_forward))
              ],
            ),
          ],
        ),
      ),
    );
  }
}