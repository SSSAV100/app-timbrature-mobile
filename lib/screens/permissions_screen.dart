import 'dart:io';

import 'package:flutter/material.dart';

import '../core/gps_guard.dart';
import '../core/theme.dart';
import '../models/app_user.dart';
import '../services/notification_service.dart';
import '../services/clock_service.dart';
import '../services/permission_service.dart';

/// Permessi dell'app (07.12.2026): posizione (obbligatoria per timbrare se
/// "GPS obbligatorio" è attivo nella Setup di BC), fotocamera (foto di
/// interventi e bollettini, mai obbligatorie) e, con la timbratura
/// Inizia/Termina, notifiche. Si aggiorna da sola quando si
/// torna dalle impostazioni del telefono.
class PermissionsScreen extends StatefulWidget {
  /// Mostrata all'avvio: pulsante "Continua" invece della freccia indietro.
  final bool atStartup;

  const PermissionsScreen({super.key, this.atStartup = false});

  /// Una sola volta per avvio dell'app.
  static bool shownThisSession = false;

  @override
  State<PermissionsScreen> createState() => _PermissionsScreenState();
}

class _PermissionsScreenState extends State<PermissionsScreen> with WidgetsBindingObserver {
  PermissionsState? _state;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final s = await PermissionService.check();
    if (mounted) setState(() => _state = s);
  }

  @override
  Widget build(BuildContext context) {
    final s = _state;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Permessi'),
        automaticallyImplyLeading: !widget.atStartup,
      ),
      body: s == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                const Text(
                  'Per funzionare l\'app ha bisogno di questi permessi.',
                  style: TextStyle(fontSize: 15, color: AppColors.textPrimary),
                ),
                const SizedBox(height: 16),
                _PermissionCard(
                  icon: Icons.location_on_outlined,
                  title: 'Posizione',
                  why: GpsGuard.required
                      ? 'Obbligatoria per timbrare. Viene letta solo quando timbri, mai in sottofondo.'
                      : 'Registra dove ti trovi quando timbri. Viene letta solo in quel momento.',
                  ok: s.locationOk,
                  statusText: s.locationOk ? 'Attiva e precisa' : GpsGuard.missingLocationText(s),
                  buttonText: !s.locationServiceOn
                      ? 'Accendi il GPS'
                      : (s.locationDeniedForever || (s.locationGranted && !s.locationPrecise))
                          ? 'Apri impostazioni'
                          : 'Consenti',
                  onPressed: () async {
                    await PermissionService.requestLocation();
                    await _refresh();
                  },
                ),
                const SizedBox(height: 12),
                _PermissionCard(
                  icon: Icons.photo_camera_outlined,
                  title: 'Fotocamera',
                  why: 'Per le foto di interventi, bollettini e ricevute.',
                  ok: s.cameraGranted,
                  statusText: s.cameraGranted ? 'Consentita' : 'Non consentita',
                  buttonText: s.cameraDeniedForever ? 'Apri impostazioni' : 'Consenti',
                  onPressed: () async {
                    await PermissionService.requestCamera();
                    await _refresh();
                  },
                ),
                // Timbratura Inizia/Termina: promemoria se resta aperta.
                if (ClockService.enabled) ...[
                  const SizedBox(height: 12),
                  _PermissionCard(
                    icon: Icons.notifications_outlined,
                    title: 'Notifiche',
                    why: 'Ti ricordano la timbratura ancora aperta e ti avvisano della chiusura automatica.',
                    ok: s.notificationsGranted,
                    statusText: s.notificationsGranted ? 'Consentite' : 'Non consentite',
                    buttonText: 'Consenti',
                    onPressed: () async {
                      await PermissionService.requestNotifications();
                      await _refresh();
                    },
                  ),
                ],
                // Promemoria Inizia degli interventi puntuali (Android, 18.12.2026).
                if (Platform.isAndroid && AppUser.current?.hasServiceModule == true) ...[
                  const SizedBox(height: 12),
                  _PermissionCard(
                    icon: Icons.alarm_outlined,
                    title: 'Sveglie e promemoria',
                    why: 'Ti ricorda di premere Inizia, all\'orario giusto, quando un intervento doveva già iniziare.',
                    ok: s.exactAlarmsGranted,
                    statusText: s.exactAlarmsGranted ? 'Consentite' : 'Non consentite',
                    buttonText: 'Consenti',
                    onPressed: () async {
                      await NotificationService.requestExact();
                      await _refresh();
                    },
                  ),
                ],
                if (GpsGuard.required && !s.locationOk) ...[
                  const SizedBox(height: 16),
                  Text(
                    'Senza posizione puoi consultare l\'app, ma non timbrare.',
                    style: TextStyle(fontSize: 13, color: AppColors.danger, fontWeight: FontWeight.w600),
                  ),
                ],
                if (widget.atStartup) ...[
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Continua'),
                  ),
                ],
              ],
            ),
    );
  }
}

class _PermissionCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String why;
  final bool ok;
  final String statusText;
  final String buttonText;
  final VoidCallback onPressed;

  const _PermissionCard({
    required this.icon,
    required this.title,
    required this.why,
    required this.ok,
    required this.statusText,
    required this.buttonText,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ok ? AppColors.border : Colors.orange.shade300),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: AppColors.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              ),
              Icon(
                ok ? Icons.check_circle : Icons.error_outline,
                color: ok ? AppColors.success : Colors.orange.shade800,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(why, style: const TextStyle(fontSize: 13, color: AppColors.textSecondary)),
          const SizedBox(height: 8),
          Text(
            statusText,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: ok ? AppColors.success : Colors.orange.shade800,
            ),
          ),
          if (!ok) ...[
            const SizedBox(height: 10),
            OutlinedButton(onPressed: onPressed, child: Text(buttonText)),
          ],
        ],
      ),
    );
  }
}
