import 'package:material_ui/material_ui.dart';

import 'l10n/app_strings.dart';
import 'screens/home_shell.dart';
import 'services/app_controller.dart';
import 'theme/app_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = AppController();
  await controller.initialize();
  runApp(HandheldEmulatorApp(controller: controller));
}

class HandheldEmulatorApp extends StatelessWidget {
  const HandheldEmulatorApp({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final s = controller.strings;
        return MaterialApp(
          title: s.t('app_name'),
          debugShowCheckedModeBanner: false,
          themeMode: controller.settings.themeMode,
          theme: AppTheme.lightTheme(),
          darkTheme: AppTheme.darkTheme(),
          locale: controller.settings.language.locale,
          supportedLocales: AppLanguage.values.map((e) => e.locale).toList(),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: HomeShell(controller: controller),
        );
      },
    );
  }
}
