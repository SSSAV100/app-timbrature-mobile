/// Tipologia di elemento da approvare, come da specifica sui due flussi:
/// - [oreCantiereStraordinario]: ore Standard/Cantieri-Acquedotti che
///   superano l'orario contrattuale giornaliero (approvate automaticamente
///   da Business Central se pari all'orario contrattuale; instradate qui
///   solo quando lo superano).
/// - [chiusuraAutomatica]: timbratura Inizia/Termina chiusa automaticamente
///   o fuori dalle regole della giornata, da verificare (07.12.2026).
enum ApprovalType { oreCantiereStraordinario, chiusuraAutomatica }

/// Un elemento in attesa dell'approvazione dell'utente corrente. Letto
/// live da Business Central (non c'è motivo di tenerne una copia offline:
/// una lista di approvazioni obsoleta sarebbe più dannosa che utile).
class ApprovalItem {
  final String id; // identificativo del record lato Business Central
  final ApprovalType type;
  final String employeeName;
  final String projectDescription;
  final DateTime date;
  final double hours;
  final String? note;

  /// Orari Dalle-Alle della riga ore ("HH:mm"), se ci sono.
  final String? startTime;
  final String? endTime;

  /// Perché va verificata (chiusura automatica, regola della giornata non
  /// rispettata); vuoto = straordinario normale.
  final String verifyReason;

  const ApprovalItem({
    required this.id,
    required this.type,
    required this.employeeName,
    required this.projectDescription,
    required this.date,
    required this.hours,
    this.note,
    this.startTime,
    this.endTime,
    this.verifyReason = '',
  });

  /// "07:00–12:30", se BC ha mandato gli orari.
  String? get timeRange => startTime == null || endTime == null ? null : '$startTime–$endTime';

  String get typeLabel => switch (type) {
        ApprovalType.chiusuraAutomatica => 'Timbratura da verificare',
        ApprovalType.oreCantiereStraordinario => 'Straordinario',
      };

  // BC restituisce "00:00:00" per un'ora vuota.
  static String? _time(String? raw) {
    if (raw == null || raw.length < 5 || raw.startsWith('00:00:00')) return null;
    return raw.substring(0, 5);
  }

  factory ApprovalItem.fromJson(Map<String, dynamic> json) {
    return ApprovalItem(
      // json['id'] è l'Entry No. (Integer) della pagina AL: un cast rigido
      // a String romperebbe il parsing se BC lo serializza come numero
      // JSON. toString() funziona sia con un numero sia con una stringa.
      id: json['id']?.toString() ?? '',
      type: json['type'] == 'chiusuraAutomatica'
          ? ApprovalType.chiusuraAutomatica
          : ApprovalType.oreCantiereStraordinario,
      employeeName: json['employeeName'] as String? ?? '',
      projectDescription: json['projectDescription'] as String? ?? '',
      date: DateTime.parse(json['date'] as String),
      hours: (json['hours'] as num? ?? 0).toDouble(),
      note: json['note'] as String?,
      startTime: _time(json['startTime'] as String?),
      endTime: _time(json['endTime'] as String?),
      verifyReason: (json['verifyReason'] as String? ?? '').trim(),
    );
  }
}
