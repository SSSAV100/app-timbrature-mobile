import 'package:flutter/material.dart';

import 'core/config.dart';
import 'core/theme.dart';
import 'screens/home_screen.dart';
import 'screens/login_screen.dart';
import 'services/auth_service.dart';
import 'widgets/tablet_frame.dart';

class TimbratureApp extends StatelessWidget {
  const TimbratureApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Si ridisegna quando arriva il colore aziendale del cliente da BC.
    return ValueListenableBuilder<int>(
      valueListenable: AppColors.revision,
      builder: (context, _, __) => MaterialApp(
        title: AppConfig.instance.appDisplayName,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        home: const _StartupGate(),
        navigatorObservers: [TabletFrame.observer],
        // Tutte le schermate stanno sopra la barra di sistema in basso (16.12.2026): con
        // Android 15 l'app va da bordo a bordo e sul Galaxy Tab l'ultimo pulsante delle
        // pagine (es. "Termina e salva bollettino") finiva sotto la barra delle app.
        builder: (context, child) => TabletFrame(
          child: ColoredBox(
            color: AppTheme.light.scaffoldBackgroundColor,
            child: SafeArea(top: false, left: false, right: false, child: child ?? const SizedBox()),
          ),
        ),
      ),
    );
  }
}

/// Decide se mostrare la schermata di login o direttamente la Home,
/// in base alla presenza di una sessione già valida (token salvato in modo
/// sicuro sul dispositivo).
class _StartupGate extends StatelessWidget {
  const _StartupGate();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: AuthService.instance.isSignedIn,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        return (snapshot.data ?? false) ? const HomeScreen() : const LoginScreen();
      },
    );
  }
}
