import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/config.dart';
import 'auth_service.dart';

/// Una versione più recente pubblicata sul server di login.
class AppUpdate {
  const AppUpdate({required this.version, required this.build, required this.required, this.notes = ''});

  final String version;
  final int build;

  /// La versione installata è sotto la minima: l'avviso diventa rosso (l'app non si blocca).
  final bool required;
  final String notes;
}

/// Aggiornamenti dell'app Android (18.12.2026, 0.23.0): l'APK non è su Play Store, quindi il
/// server di login dice qual è l'ultima versione (GET /api/app/latest) e dà un link di 15 minuti
/// per scaricarla (GET /api/app/download), solo con il pass dell'app (login utente e password).
/// iPhone: aggiorna TestFlight. Login Microsoft: niente server, niente controllo.
class UpdateService {
  UpdateService._();

  static final available = ValueNotifier<AppUpdate?>(null);
  static DateTime? _lastCheck;

  static bool get _applies =>
      !kIsWeb && Platform.isAndroid && AuthService.instance.isPasswordMode && AppConfig.instance.loginServerUrl.isNotEmpty;

  /// All'avvio e al ritorno nell'app, al massimo ogni 30 minuti. Mai un errore visibile.
  static Future<void> check({bool force = false}) async {
    if (!_applies) return;
    final now = DateTime.now();
    if (!force && _lastCheck != null && now.difference(_lastCheck!) < const Duration(minutes: 30)) return;
    _lastCheck = now;
    try {
      final response = await http
          .get(Uri.parse('${AppConfig.instance.loginServerUrl}/app/latest'), headers: await _headers())
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) return;
      final json = jsonDecode(response.body) as Map<String, dynamic>;
      final build = (json['build'] as num?)?.toInt() ?? 0;
      final minBuild = (json['minBuild'] as num?)?.toInt() ?? 0;
      final current = int.tryParse((await PackageInfo.fromPlatform()).buildNumber) ?? 0;
      available.value = build > current
          ? AppUpdate(
              version: json['version'] as String? ?? '',
              build: build,
              required: current < minBuild,
              notes: json['notes'] as String? ?? '',
            )
          : null;
    } catch (e) {
      developer.log('Controllo aggiornamenti non riuscito', name: 'UpdateService', error: e);
    }
  }

  /// Chiede il link di download e lo apre nel browser: il telefono scarica l'APK e propone
  /// l'installazione sopra l'app attuale (stessa firma, dati e accesso restano).
  static Future<String?> download() async {
    try {
      final response = await http
          .get(Uri.parse('${AppConfig.instance.loginServerUrl}/app/download'), headers: await _headers())
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) return 'Download non disponibile, riprova più tardi.';
      final url = (jsonDecode(response.body) as Map<String, dynamic>)['url'] as String?;
      if (url == null) return 'Download non disponibile, riprova più tardi.';
      final ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      return ok ? null : 'Impossibile aprire il download.';
    } catch (_) {
      return 'Nessuna connessione: riprova appena c\'è rete.';
    }
  }

  static Future<Map<String, String>> _headers() async {
    final token = await AuthService.instance.getValidAccessToken();
    return {if (token != null) 'Authorization': 'Bearer $token'};
  }
}
