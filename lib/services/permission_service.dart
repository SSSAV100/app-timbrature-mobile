import 'dart:io';

import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart' as ph;

import 'notification_service.dart';

/// Stato dei permessi che servono all'app (07.12.2026): posizione precisa con
/// GPS acceso (per timbrare, se "GPS obbligatorio" nella Setup di BC) e
/// fotocamera (foto di interventi, bollettini, ricevute).
class PermissionsState {
  final bool locationServiceOn;
  final bool locationGranted;
  final bool locationPrecise;
  final bool locationDeniedForever;
  final bool cameraGranted;
  final bool cameraDeniedForever;

  /// Notifiche (promemoria della timbratura Inizia/Termina, 07.12.2026).
  final bool notificationsGranted;

  /// Android: "Sveglie e promemoria" (allarmi esatti), per i promemoria Inizia degli
  /// interventi puntuali (18.12.2026). Sempre true su iOS.
  final bool exactAlarmsGranted;

  const PermissionsState({
    required this.locationServiceOn,
    required this.locationGranted,
    required this.locationPrecise,
    required this.locationDeniedForever,
    required this.cameraGranted,
    required this.cameraDeniedForever,
    required this.notificationsGranted,
    this.exactAlarmsGranted = true,
  });

  /// Si può timbrare con il GPS obbligatorio.
  bool get locationOk => locationServiceOn && locationGranted && locationPrecise;

  bool get allOk => locationOk && cameraGranted;
}

class PermissionService {
  PermissionService._();

  static Future<PermissionsState> check() async {
    final serviceOn = await _safe(Geolocator.isLocationServiceEnabled, false);
    final permission = await _safe(Geolocator.checkPermission, LocationPermission.denied);
    final granted = permission == LocationPermission.whileInUse || permission == LocationPermission.always;
    // Posizione approssimativa (iOS 14+, Android 12+): non basta per verificare il cantiere.
    var precise = true;
    if (granted) {
      final accuracy = await _safe(Geolocator.getLocationAccuracy, LocationAccuracyStatus.precise);
      precise = accuracy != LocationAccuracyStatus.reduced;
    }
    final camera = await _cameraStatus();
    return PermissionsState(
      locationServiceOn: serviceOn,
      locationGranted: granted,
      locationPrecise: precise,
      locationDeniedForever: permission == LocationPermission.deniedForever,
      cameraGranted: camera.isGranted || camera.isLimited,
      cameraDeniedForever: camera.isPermanentlyDenied || camera.isRestricted,
      notificationsGranted: await NotificationService.isGranted(),
      exactAlarmsGranted: await NotificationService.canScheduleExact(),
    );
  }

  /// Chiede la posizione; se il sistema non la richiede più (negata per
  /// sempre) apre le impostazioni dell'app.
  static Future<void> requestLocation() async {
    if (!await _safe(Geolocator.isLocationServiceEnabled, false)) {
      await Geolocator.openLocationSettings();
      return;
    }
    final permission = await _safe(Geolocator.checkPermission, LocationPermission.denied);
    if (permission == LocationPermission.deniedForever) {
      await Geolocator.openAppSettings();
      return;
    }
    if (permission == LocationPermission.denied) {
      await _safe(Geolocator.requestPermission, LocationPermission.denied);
      return;
    }
    // Concessa ma approssimativa: la posizione precisa si attiva dalle impostazioni.
    await Geolocator.openAppSettings();
  }

  /// Chiede le notifiche; se il sistema non le chiede più apre le impostazioni.
  static Future<void> requestNotifications() async {
    if (await NotificationService.requestPermission()) return;
    if (!await NotificationService.isGranted()) await ph.openAppSettings();
  }

  static Future<void> requestCamera() async {
    final status = await _cameraStatus();
    if (status.isPermanentlyDenied || status.isRestricted) {
      await ph.openAppSettings();
      return;
    }
    await ph.Permission.camera.request();
  }

  /// Su Android l'app usa la fotocamera di sistema (intent di image_picker), che
  /// non richiede permessi: la consideriamo sempre disponibile.
  static Future<ph.PermissionStatus> _cameraStatus() async {
    if (Platform.isAndroid) return ph.PermissionStatus.granted;
    try {
      return await ph.Permission.camera.status;
    } catch (_) {
      return ph.PermissionStatus.denied;
    }
  }

  static Future<T> _safe<T>(Future<T> Function() f, T fallback) async {
    try {
      return await f();
    } catch (_) {
      return fallback;
    }
  }
}
