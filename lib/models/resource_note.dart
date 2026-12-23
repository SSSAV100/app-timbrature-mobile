/// Nota del pianificatore sul tecnico (richiesta del cliente, 23.12.2026, app 0.25.0, BC 1.0.0.62):
/// per esempio "Corso sicurezza" o "Ritiro furgone", inserita dall'ufficio nel calendario risorse.
/// Si vede nell'elenco Interventi come blocco giallo, non si apre.
class ResourceNote {
  final int id;
  final DateTime date;
  final String? startTime; // HH:mm, null = nota sul giorno senza orario
  final String? endTime;
  final String text;
  final String createdBy;

  const ResourceNote({
    required this.id,
    required this.date,
    this.startTime,
    this.endTime,
    required this.text,
    this.createdBy = '',
  });

  String? get timeRange {
    if (startTime == null) return null;
    return endTime == null ? startTime : '$startTime–$endTime';
  }

  factory ResourceNote.fromJson(Map<String, dynamic> json) => ResourceNote(
        id: (json['id'] as num?)?.toInt() ?? 0,
        date: DateTime.tryParse(json['date'] as String? ?? '') ?? DateTime.now(),
        startTime: _parseTime(json['startTime'] as String?),
        endTime: _parseTime(json['endTime'] as String?),
        text: json['text'] as String? ?? '',
        createdBy: json['createdBy'] as String? ?? '',
      );

  // BC restituisce "00:00:00" per un'ora vuota.
  static String? _parseTime(String? raw) {
    if (raw == null || raw.length < 5 || raw.startsWith('00:00:00')) return null;
    return raw.substring(0, 5);
  }
}
