import 'package:flutter/material.dart';

import '../screens/permissions_screen.dart';
import '../services/location_service.dart';
import '../services/permission_service.dart';
import 'local_files.dart';
import 'theme.dart';

/// "GPS obbligatorio per timbrare" (Setup App Timbrature in BC, `me.gpsRequired`,
/// 07.12.2026): senza posizione precisa consentita e GPS acceso non si timbra.
/// Il valore resta sul telefono, così vale anche offline.
class GpsGuard {
  GpsGuard._();

  static const _cacheName = 'gps_required.txt';

  /// Ultimo valore letto da BC (o dalla copia locale).
  static bool required = false;

  static Future<void> loadCached() async {
    try {
      required = (await LocalFiles.readCache(_cacheName)) == '1';
    } catch (_) {}
  }

  static Future<void> update(bool value) async {
    required = value;
    try {
      await LocalFiles.writeCache(_cacheName, value ? '1' : '0');
    } catch (_) {}
  }

  /// Punto GPS per una timbratura (riga ore, Inizia, Termina…).
  /// Con il GPS obbligatorio: se mancano i permessi lo spiega e restituisce
  /// null (la timbratura NON va fatta); altrimenti aspetta il punto fino a 20
  /// secondi (oltre 1,5 s mostra "Salvo la timbratura…"). Senza obbligo: come prima, punto
  /// facoltativo e mai bloccante.
  static Future<GpsFix?> captureForPunch(BuildContext context) async {
    if (!required) return LocationService.capture(required: false);

    final state = await PermissionService.check();
    if (!context.mounted) return null;
    if (!state.locationOk) {
      final open = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Serve la posizione'),
          content: Text(
            'Per timbrare l\'app deve registrare dove ti trovi.\n\n${missingLocationText(state)}',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Sistema')),
          ],
        ),
      );
      if (open == true && context.mounted) {
        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PermissionsScreen()));
      }
      return null;
    }

    // Attesa del punto (fino a 20 s), senza poter chiudere a metà. La finestra compare solo
    // se il punto non arriva entro 1,5 s, con un testo neutro (richiesta di Michele,
    // 16.12.2026: "Rilevo la posizione…" a ogni timbratura disturbava).
    var dialogShown = false;
    var done = false;
    Future<void>.delayed(const Duration(milliseconds: 1500), () {
      if (done || !context.mounted) return;
      dialogShown = true;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const PopScope(
          canPop: false,
          child: AlertDialog(
            content: Row(
              children: [
                SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)),
                SizedBox(width: 16),
                Expanded(child: Text('Salvo la timbratura…')),
              ],
            ),
          ),
        ),
      );
    });
    final fix = await LocationService.capture(required: true);
    done = true;
    if (dialogShown && context.mounted) Navigator.of(context, rootNavigator: true).pop();

    if (context.mounted && fix.status != GpsStatus.ok) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        backgroundColor: fix.status == GpsStatus.mocked ? AppColors.danger : Colors.orange.shade800,
        content: Text(fix.status == GpsStatus.mocked
            ? 'Il telefono segnala una posizione simulata: la timbratura viene registrata e segnalata.'
            : 'Posizione non trovata: timbratura registrata "senza posizione".'),
      ));
    }
    return fix;
  }

  /// Cosa manca per la posizione, in parole semplici.
  static String missingLocationText(PermissionsState s) {
    if (!s.locationServiceOn) return 'Il GPS (Localizzazione) del telefono è spento: accendilo.';
    if (!s.locationGranted) return 'L\'app non ha il permesso di usare la posizione.';
    if (!s.locationPrecise) return 'La posizione è approssimativa: attiva "Posizione esatta" nelle impostazioni dell\'app.';
    return '';
  }
}
