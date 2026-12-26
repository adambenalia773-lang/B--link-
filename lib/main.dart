import 'dart:async';
import 'dart:ui' show PlatformDispatcher;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'diag.dart';
import 'screens/mode_select.dart';
import 'screens/onboarding.dart';
import 'settings.dart';
import 'strings.dart';
import 'theme.dart';

void main() {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    FlutterError.onError = (d) {
      Diag.log('FlutterError: ${d.exceptionAsString()}');
      FlutterError.presentError(d);
    };
    PlatformDispatcher.instance.onError = (e, s) {
      Diag.log('Uncaught: $e');
      return true;
    };
    Diag.log('app start');
    await AppSettings.instance.load();
    final lang = AppSettings.instance.language;
    if (lang != null) appLocale.value = Locale(lang);
    runApp(const BLinkApp());
  }, (e, s) => Diag.log('Zone error: $e\n$s'));
}

class BLinkApp extends StatelessWidget {
  const BLinkApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Locale>(
      valueListenable: appLocale,
      builder: (_, locale, __) => MaterialApp(
        title: 'B-Link',
        debugShowCheckedModeBanner: false,
        locale: locale,
        supportedLocales: const [Locale('ar'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: buildTheme(),
        home: AppSettings.instance.language == null ? const WelcomeScreen() : const ModeSelectScreen(),
      ),
    );
  }
}
