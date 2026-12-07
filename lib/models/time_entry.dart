import '../services/location_service.dart' show GpsFix, GpsStatus;
import 'timesheet_entry.dart' show SyncStatus;

/// Una riga di ripartizione ore: quante ore, su quale progetto e task, in
/// che giorno, con un'eventuale nota testuale. Vedi specifica funzionale,
/// sezione 6.
///
/// [hoursWorked] è le ore da caricare sullo stipendio del dipendente,
/// sempre valorizzato. [hoursBillable] è le ore da caricare sul
/// progetto/fatturare al cliente: per i progetti **Standard**
/// (Cantieri/Acquedotti) coincide sempre con [hoursWorked] (un dipendente
/// che segna 3 ore lavora 3 ore tanto sul progetto quanto sullo
/// stipendio); per i progetti **Service** è un valore distinto che
/// l'operaio inserisce esplicitamente, perché le ore fatturate al cliente
/// e le ore pagate al dipendente possono legittimamente differire.
///
/// Salvata sempre prima in locale (stesso pattern di TimesheetPunch): non
/// va persa nemmeno se inserita offline in cantiere.
class TimeEntry {
  final String localId;
  final String projectId;
  final String? taskId;
  final DateTime date; // solo la data (senza ora) del giorno lavorativo
  final double hoursWorked;
  final double? hoursBillable; // null per i progetti Standard: coincide con hoursWorked
  final String? startTime; // "HH:mm", orario Dalle (commissione paritetica)
  final String? endTime; // "HH:mm", orario Alle
  final String? dayPart; // "mattino" / "pomeriggio" (26.11.2026); null = righe precedenti
  final double? latitude; // punto GPS al salvataggio, se disponibile
  final double? longitude;
  final double? gpsAccuracy; // metri
  final String? gpsStatus; // ok / noFix / mocked (07.12.2026); null = nessun dato
  final String? note;
  SyncStatus status;
  String? errorMessage;

  TimeEntry({
    required this.localId,
    required this.projectId,
    required this.date,
    required this.hoursWorked,
    this.taskId,
    this.hoursBillable,
    this.note,
    this.startTime,
    this.endTime,
    this.dayPart,
    this.latitude,
    this.longitude,
    this.gpsAccuracy,
    this.gpsStatus,
    this.status = SyncStatus.pending,
    this.errorMessage,
  });

  /// Ore effettive da caricare sul progetto/fatturare al cliente: per i
  /// progetti Standard coincidono sempre con le ore stipendio.
  double get effectiveBillableHours => hoursBillable ?? hoursWorked;

  /// True se le due quantità differiscono (possibile solo per i progetti
  /// Service): usato dalla UI per mostrare entrambi i valori invece di uno solo.
  bool get hasDistinctBillableHours =>
      hoursBillable != null && hoursBillable != hoursWorked;

  /// Copia con il punto GPS del salvataggio.
  TimeEntry withGps(GpsFix fix) => TimeEntry(
        localId: localId,
        projectId: projectId,
        taskId: taskId,
        date: date,
        hoursWorked: hoursWorked,
        hoursBillable: hoursBillable,
        note: note,
        startTime: startTime,
        endTime: endTime,
        dayPart: dayPart,
        latitude: fix.latitude,
        longitude: fix.longitude,
        gpsAccuracy: fix.accuracy,
        gpsStatus: fix.status == GpsStatus.none ? null : fix.status.name,
        status: status,
        errorMessage: errorMessage,
      );

  /// Payload inviato all'API AL di Business Central.
  Map<String, dynamic> toBcJson() {
    return {
      'projectId': projectId,
      if (taskId != null) 'taskId': taskId,
      'date': _dateOnly(date),
      'hoursWorked': hoursWorked,
      'hoursBillable': effectiveBillableHours,
      if (note != null && note!.isNotEmpty) 'note': note,
      if (startTime != null) 'startTime': '$startTime:00',
      if (endTime != null) 'endTime': '$endTime:00',
      if (dayPart != null) 'dayPart': dayPart,
      if (latitude != null) 'latitude': latitude,
      if (longitude != null) 'longitude': longitude,
      if (gpsAccuracy != null) 'gpsAccuracy': gpsAccuracy!.roundToDouble(),
      if (gpsStatus != null) 'gpsStatus': gpsStatus,
    };
  }

  Map<String, dynamic> toDbMap() {
    return {
      'local_id': localId,
      'project_id': projectId,
      'task_id': taskId,
      'date': _dateOnly(date),
      'hours': hoursWorked,
      'hours_billable': hoursBillable,
      'note': note,
      'start_time': startTime,
      'end_time': endTime,
      'day_part': dayPart,
      'latitude': latitude,
      'longitude': longitude,
      'gps_accuracy': gpsAccuracy,
      'gps_status': gpsStatus,
      'status': status.name,
      'error_message': errorMessage,
    };
  }

  factory TimeEntry.fromDbMap(Map<String, dynamic> map) {
    return TimeEntry(
      localId: map['local_id'] as String,
      projectId: map['project_id'] as String,
      taskId: map['task_id'] as String?,
      date: DateTime.parse(map['date'] as String),
      hoursWorked: (map['hours'] as num).toDouble(),
      hoursBillable: (map['hours_billable'] as num?)?.toDouble(),
      note: map['note'] as String?,
      startTime: map['start_time'] as String?,
      endTime: map['end_time'] as String?,
      dayPart: map['day_part'] as String?,
      latitude: (map['latitude'] as num?)?.toDouble(),
      longitude: (map['longitude'] as num?)?.toDouble(),
      gpsAccuracy: (map['gps_accuracy'] as num?)?.toDouble(),
      gpsStatus: map['gps_status'] as String?,
      status: SyncStatus.values.byName(map['status'] as String),
      errorMessage: map['error_message'] as String?,
    );
  }

  static String _dateOnly(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

