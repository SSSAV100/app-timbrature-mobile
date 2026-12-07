import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'app.dart';
import 'core/config.dart';
import 'core/gps_guard.dart';
import 'core/local_files.dart';
import 'core/theme.dart';
import 'services/auth_service.dart';
import 'services/clock_service.dart';
import 'services/team_service.dart';
import 'services/notification_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Carica la configurazione (assets/client_config.json) e applica il colore
  // predefinito; poi, se c'è, quello del cliente salvato dall'ultimo login
  // (companyBranding), PRIMA di costruire qualunque widget.
  final config = await AppConfig.load();
  AppColors.setDefaultBrandColor(config.primaryColorHex);
  AppColors.applyCompanyColor(await LocalFiles.cachedBrandColor());
  // GPS obbligatorio (Setup di BC): ultimo valore noto, vale anche offline.
  await GpsGuard.loadCached();
  // Timbratura Inizia/Termina (Setup di BC): ultimo valore noto e regole.
  await ClockService.loadCached();
  // Squadra: caposquadra sì/no e colleghi, ultimi valori noti.
  await TeamService.loadCached();
  // Notifiche locali dei promemoria (non chiede permessi qui).
  await NotificationService.init();

  // Necessario perché ore_progetti_screen.dart formatta le date in
  // italiano (es. "lunedì 17 settembre"); senza questa riga, DateFormat
  // con locale 'it_IT' lancia un'eccezione a runtime.
  await initializeDateFormatting('it_IT');

  // Tipo di login (Microsoft o nome utente) prima di qualunque chiamata API.
  await AuthService.instance.init();

  runApp(const TimbratureApp());
}
