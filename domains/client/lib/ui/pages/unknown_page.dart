import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import 'package:kinnee/repository/repository.dart';
import '../theme/app_theme.dart';



class UnknownPage extends StatelessWidget {
  static const routeName = '/unknownpage';
  const UnknownPage(
    this.repository,
    {
      super.key,
      this.title,
    }
  );
  final String? title;
  final Repository repository;

  @override
  Widget build(BuildContext context) {
    return UnknownView(title: title, repository: repository);
  }
}

class UnknownView extends StatelessWidget {
  const UnknownView({
    super.key,
    this.title,
    required this.repository
  });

  final String? title;
  final Repository repository;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(title ?? l.unknownPageTitle),
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          l.unknownPageText,
          style: TextStyle(
            color: TimelinePalette.of(Theme.of(context).brightness)
                .textSecondary,
            fontSize: 14,
          ),
        ),
      ),
    );
  }
}