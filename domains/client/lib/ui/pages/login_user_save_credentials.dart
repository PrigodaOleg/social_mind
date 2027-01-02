import 'package:flutter/material.dart';
import '../keys.dart';
import '../l10n/app_localizations.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:url_launcher/url_launcher.dart';
import '../theme/app_theme.dart';

/// Экран сохранения ID/секрета при регистрации.
///
/// PR-C (RFC #010): явное предупреждение «сброс в альфе недоступен» +
/// БЛОКИРУЮЩЕЕ подтверждение «ID и секрет сохранены в надёжном месте».
/// Пока чекбокс не стоит, продолжить регистрацию нельзя: без ID/секрета
/// вход в аккаунт невосстановим (сброса в альфе нет — инцидент #235).
class SaveUserCredentialsPage extends StatefulWidget {
  static const routeName = '/save_credentials';
  final Repository repository;
  final User user;
  const SaveUserCredentialsPage(this.repository, this.user, {super.key});

  @override
  State<StatefulWidget> createState() => _SaveUserCredentialsPageState();
}

class _SaveUserCredentialsPageState extends State<SaveUserCredentialsPage> {
  /// Подтверждение сохранения кредов — единственный путь продолжить.
  bool _confirmedSaved = false;

  @override
  Widget build(BuildContext context) {
    final n = Navigator.of(context);
    final l = AppLocalizations.of(context);
    final user = widget.user;
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    return Material(
      type: MaterialType.transparency,
      // Material-предок для ListTile/CheckboxListTile: в проде страницу
      // строит showModalBottomSheet (даёт Material), при прямом пуше как
      // маршрут его нет — страница самодостаточна.
      child: SafeArea(
        child: SingleChildScrollView(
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
            // Явное предупреждение (PR-C): сброс в альфе недоступен.
            Text(
              l.saveCredentialsAlphaWarning,
              style: TextStyle(
                color: palette.textSecondary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            // Блокирующее подтверждение: кнопка «Продолжить» активна только
            // с ним.
            CheckboxListTile(
              key: UiKeys.saveCredentialsConfirmCheckbox,
              value: _confirmedSaved,
              onChanged: (value) =>
                  setState(() => _confirmedSaved = value == true),
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
              title: Text(
                l.saveCredentialsConfirmSaved,
                style: TextStyle(color: palette.textPrimary, fontSize: 14),
              ),
            ),
            const SizedBox(height: 8),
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
                    onPressed: _confirmedSaved
                        ? () async {
                            // Поведение прежней кнопки «Сохранить»:
                            // попытка шеринга через Telegram, затем продолжение.
                            await _shareViaTelegram(user);
                            if (context.mounted) n.pop(true);
                          }
                        : null,
                    child: Text(l.loginSaveCredentialsTitle,
                        textAlign: TextAlign.center, softWrap: true),
                  ),
                ),
                IconButton(
                  key: UiKeys.saveCredentialsContinueButton,
                  onPressed:
                      _confirmedSaved ? () => n.pop(true) : null,
                  icon: const Icon(Icons.arrow_forward))
              ],
            ),
          ],
          ),
        ),
      ),
    );
  }

  Future<void> _shareViaTelegram(User user) async {
    final String text = '^\n\n${AppLocalizations.of(context).saveCredentialsShareText(user.name, DateTime.now())}';
    final String telegramUrl = 'tg://msg?text=${Uri.encodeComponent(user.id)}';
    final String webTelegramUrl = 'https://t.me/share/url?url=${Uri.encodeComponent(user.id)}&text=${Uri.encodeComponent(text)}';
    if (await canLaunchUrl(Uri.parse(telegramUrl))) {
      await launchUrl(Uri.parse(telegramUrl));
    } else if (await canLaunchUrl(Uri.parse(webTelegramUrl))) {
      await launchUrl(Uri.parse(webTelegramUrl));
    }
  }
}
