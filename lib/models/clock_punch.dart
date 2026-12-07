import 'dart:convert';

import 'package:intl/intl.dart';

import '../core/day_parts.dart';
import 'timesheet_entry.dart' show SyncStatus;

/// Timbratura Inizia/Termina (07.12.2026, `me.clockMode`): cosa si timbra.
enum ClockSource {
  progetti('Progetto'),
  service('Intervento'),
  pausa('Pausa');

  final String label;
  const ClockSource(this.label);
}

/// Stato locale di una timbratura.
enum ClockStatus { open, closed, autoClosed }

/// Commessa/attività o intervento su cui si lavora (vuoto per la pausa).
class ClockTarget {
  final ClockSource source;
  final String? projectId;
  final String? taskId;
  final String? orderNo;
  final int? itemLineNo;

  /// Testo per l'utente: "Commessa · attività" o "Ordine · cliente".
  final String label;

  const ClockTarget({
    required this.source,
    this.projectId,
    this.taskId,
    this.orderNo,
    this.itemLineNo,
    this.label = '',
  });

  static const pause = ClockTarget(source: ClockSource.pausa, label: 'Pausa');

  bool sameAs(ClockTarget other) =>
      source == other.source &&
      projectId == other.projectId &&
      taskId == other.taskId &&
      orderNo == other.orderNo &&
      itemLineNo == other.itemLineNo;
}

/// Un segmento timbrato: da Inizia a Termina (o alla chiusura automatica).
/// Salvato prima sul telefono; gli eventi verso BC vanno in [ClockEvent].
class ClockPunch {
  /// Uuid generato dall'app all'Inizia, lo stesso per il Termina.
  final String punchId;
  final ClockTarget target;

  /// Mattino / pomeriggio; null per la pausa.
  final DayPart? dayPart;
  final DateTime startAt;
  DateTime? endAt;
  ClockStatus status;

  /// Squadra (07.12.2026), sul telefono del caposquadra: timbratura di un
  /// collega (numero dipendente SwissSalary) o di un esterno (risorsa BC).
  /// Tutti e due null = timbratura di chi usa il telefono.
  final String? memberNo;
  final String? externalResourceNo;

  /// Nome del collega / esterno, per l'app.
  final String? memberName;

  /// Guid comune alle timbrature della squadra iniziate insieme.
  final String? teamId;

  /// Sul telefono del collega: timbratura aperta dal caposquadra (numero
  /// dipendente), letta da BC. Si può solo terminare.
  final String? leaderNo;

  ClockPunch({
    required this.punchId,
    required this.target,
    required this.dayPart,
    required this.startAt,
    this.endAt,
    this.status = ClockStatus.open,
    this.memberNo,
    this.externalResourceNo,
    this.memberName,
    this.teamId,
    this.leaderNo,
  });

  ClockSource get source => target.source;
  bool get isOpen => status == ClockStatus.open;
  bool get isPause => source == ClockSource.pausa;

  /// Timbratura di chi usa il telefono (non di un membro della squadra).
  bool get isMine => memberNo == null && externalResourceNo == null;

  /// Timbratura di un membro della squadra (sul telefono del caposquadra).
  bool get isMember => !isMine;
  bool get isExternal => externalResourceNo != null;

  /// Aperta dal caposquadra per chi usa il telefono.
  bool get fromLeader => leaderNo != null;

  /// Chiave della persona: "" per sé, "E:<risorsa>" per un esterno,
  /// "I:<dipendente>" per un collega.
  String get personKey => externalResourceNo != null
      ? 'E:$externalResourceNo'
      : memberNo != null
          ? 'I:$memberNo'
          : '';

  /// Ore del segmento (fino ad [until] se ancora aperto), al centesimo.
  double hours([DateTime? until]) {
    final end = endAt ?? until ?? DateTime.now();
    final minutes = end.difference(startAt).inMinutes;
    if (minutes <= 0) return 0;
    return (minutes / 60 * 100).round() / 100;
  }

  /// "Mattino", "Pomeriggio" o "Pausa".
  String get partLabel => isPause ? 'Pausa' : (dayPart?.label ?? '');

  static final _day = DateFormat('yyyy-MM-dd');
  static final _time = DateFormat('HH:mm:ss');

  Map<String, dynamic> toDbMap() => {
        'punch_id': punchId,
        'source': source.name,
        'day_part': dayPart?.name,
        'project_id': target.projectId,
        'task_id': target.taskId,
        'order_no': target.orderNo,
        'item_line_no': target.itemLineNo,
        'label': target.label,
        'date': _day.format(startAt),
        'start_time': _time.format(startAt),
        'end_time': endAt == null ? null : _time.format(endAt!),
        'status': status.name,
        'member_no': memberNo,
        'external_resource_no': externalResourceNo,
        'member_name': memberName,
        'team_id': teamId,
        'leader_no': leaderNo,
      };

  factory ClockPunch.fromDbMap(Map<String, dynamic> map) {
    final date = map['date'] as String;
    final start = DateTime.parse('${date}T${map['start_time']}');
    final endTime = map['end_time'] as String?;
    return ClockPunch(
      punchId: map['punch_id'] as String,
      target: ClockTarget(
        source: ClockSource.values.byName(map['source'] as String),
        projectId: map['project_id'] as String?,
        taskId: map['task_id'] as String?,
        orderNo: map['order_no'] as String?,
        itemLineNo: (map['item_line_no'] as num?)?.toInt(),
        label: map['label'] as String? ?? '',
      ),
      dayPart: DayPart.fromName(map['day_part'] as String?),
      startAt: start,
      endAt: endTime == null ? null : DateTime.parse('${date}T$endTime'),
      status: ClockStatus.values.byName(map['status'] as String),
      memberNo: map['member_no'] as String?,
      externalResourceNo: map['external_resource_no'] as String?,
      memberName: map['member_name'] as String?,
      teamId: map['team_id'] as String?,
      leaderNo: map['leader_no'] as String?,
    );
  }
}

/// Evento Inizia o Termina in coda verso BC (POST /clockPunches), inviato
/// nell'ordine in cui è stato creato, prima di tutte le altre code.
class ClockEvent {
  final String localId;
  final DateTime createdAt;
  final String punchId;

  /// Corpo JSON della chiamata.
  final Map<String, dynamic> payload;
  SyncStatus status;
  String? errorMessage;

  ClockEvent({
    required this.localId,
    required this.createdAt,
    required this.punchId,
    required this.payload,
    this.status = SyncStatus.pending,
    this.errorMessage,
  });

  bool get isStart => payload['punchAction'] == 'start';

  Map<String, dynamic> toDbMap() => {
        'local_id': localId,
        'created_at': createdAt.toIso8601String(),
        'punch_id': punchId,
        'payload_json': jsonEncode(payload),
        'status': status.name,
        'error_message': errorMessage,
      };

  factory ClockEvent.fromDbMap(Map<String, dynamic> map) => ClockEvent(
        localId: map['local_id'] as String,
        createdAt: DateTime.parse(map['created_at'] as String),
        punchId: map['punch_id'] as String,
        payload: jsonDecode(map['payload_json'] as String) as Map<String, dynamic>,
        status: SyncStatus.values.byName(map['status'] as String),
        errorMessage: map['error_message'] as String?,
      );
}
