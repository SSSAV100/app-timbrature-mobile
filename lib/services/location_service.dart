import 'package:geolocator/geolocator.dart';

/// Esito del punto GPS di una timbratura, come lo salva BC (enum "SS Gps Status").
enum GpsStatus {
  /// Posizione rilevata.
  ok,

  /// GPS attivo e permesso dato, ma nessun punto entro il tempo massimo
  /// (cantiere interrato, capannone): la timbratura passa comunque.
  noFix,

  /// Android segnala una posizione simulata (app di "fake GPS").
  mocked,

  /// Nessun dato: GPS non obbligatorio e non disponibile (permesso negato, spento).
  none,
}

/// Un punto GPS al momento della timbratura, con precisione ed esito.
class GpsFix {
  final double? latitude;
  final double? longitude;
  final double? accuracy; // metri
  final GpsStatus status;

  const GpsFix({this.latitude, this.longitude, this.accuracy, required this.status});

  static const none = GpsFix(status: GpsStatus.none);

  /// Campi per le API di BC (timeEntries, serviceEvents, timePunches).
  Map<String, dynamic> toBcJson() => {
        if (latitude != null) 'latitude': latitude,
        if (longitude != null) 'longitude': longitude,
        if (accuracy != null) 'gpsAccuracy': accuracy!.roundToDouble(),
        if (status != GpsStatus.none) 'gpsStatus': status.name,
      };
}

/// Cattura un singolo punto GPS a ogni timbratura: salvataggio di una riga
/// ore e Inizia / Termina / Termina e riprogramma di un intervento Service.
///
/// Importante: questo NON è un tracciamento continuo della posizione.
/// Si chiede il permesso "quando in uso" (non "sempre") e si legge un solo
/// punto, mai in background (nLPD / art. 26 OLL 3).
/// Con "GPS obbligatorio" nella Setup di BC i permessi li controlla prima
/// `GpsGuard`; qui si legge solo il punto.
class LocationService {
  LocationService._();

  /// Tempo massimo per un punto quando il GPS è obbligatorio (07.12.2026):
  /// oltre, la timbratura passa con "Senza posizione".
  static const requiredTimeout = Duration(seconds: 20);

  /// Tempo massimo quando il GPS è facoltativo: non si fa aspettare l'operaio.
  static const optionalTimeout = Duration(seconds: 6);

  /// Legge il punto corrente. Non lancia mai eccezioni.
  /// Permesso negato o GPS spento → [GpsFix.none]; timeout → noFix.
  static Future<GpsFix> capture({required bool required}) async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        return required ? const GpsFix(status: GpsStatus.noFix) : GpsFix.none;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied && !required) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
        return required ? const GpsFix(status: GpsStatus.noFix) : GpsFix.none;
      }
      final position = await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: required ? requiredTimeout : optionalTimeout,
        ),
      );
      return GpsFix(
        latitude: position.latitude,
        longitude: position.longitude,
        accuracy: position.accuracy,
        status: position.isMocked ? GpsStatus.mocked : GpsStatus.ok,
      );
    } catch (_) {
      // Timeout o errore della piattaforma: meglio una timbratura senza
      // coordinate che nessuna timbratura.
      return required ? const GpsFix(status: GpsStatus.noFix) : GpsFix.none;
    }
  }
}
