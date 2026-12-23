import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/day_parts.dart';
import '../core/theme.dart';
import '../models/resource_note.dart';
import '../models/service_action.dart';
import '../models/service_assignment.dart';
import '../services/bc_api_service.dart';
import '../services/clock_service.dart';
import '../services/local_db_service.dart';
import '../services/service_reminders.dart';
import '../services/sync_service.dart';
import 'service_detail_screen.dart';

/// Sezione Service: interventi assegnati al tecnico dall'ufficio (Dispatch
/// Board di BC), raggruppati per giorno. Offline mostra l'ultimo elenco letto.
class ServiceListScreen extends StatefulWidget {
  const ServiceListScreen({super.key});

  @override
  State<ServiceListScreen> createState() => _ServiceListScreenState();
}

class _ServiceListScreenState extends State<ServiceListScreen> {
  List<ServiceAssignment> _assignments = [];
  // Note del pianificatore (0.25.0): blocchi gialli tra gli interventi, non si aprono.
  List<ResourceNote> _notes = [];

  /// Azioni fatte dall'app per intervento (chiave ordine/riga), per mostrare
  /// lo stesso stato del dettaglio anche prima che arrivino in BC.
  Map<String, List<ServiceAction>> _actionsByKey = {};
  bool _isLoading = true;
  String? _message;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _message = null;
    });
    // Prima si inviano le azioni in coda, così lo stato letto è aggiornato.
    await SyncService.instance.syncAll();
    try {
      final results = await Future.wait([
        BcApiService.instance.fetchServiceAssignments(),
        BcApiService.instance.fetchResourceNotes(),
      ]);
      final assignments = results[0] as List<ServiceAssignment>;
      final notes = results[1] as List<ResourceNote>;
      ServiceReminders.update(assignments);
      assignments.sort((a, b) {
        final byDate = a.allocationDate.compareTo(b.allocationDate);
        if (byDate != 0) return byDate;
        // Nello stesso giorno, per ora pianificata (quelli senza ora in fondo).
        final byTime = (a.startingTime ?? '99:99').compareTo(b.startingTime ?? '99:99');
        return byTime != 0 ? byTime : a.orderNo.compareTo(b.orderNo);
      });
      final actionsByKey = <String, List<ServiceAction>>{};
      for (final a in assignments) {
        actionsByKey['${a.orderNo}/${a.itemLineNo}'] =
            await LocalDbService.instance.getServiceActionsFor(a.orderNo, a.itemLineNo);
      }
      setState(() {
        _assignments = assignments;
        _notes = notes;
        _actionsByKey = actionsByKey;
        if (BcApiService.instance.serviceFromCache) {
          _message = 'Offline: elenco interventi dell\'ultimo aggiornamento.';
        }
      });
    } catch (e) {
      setState(() => _message = e is BcApiException
          ? 'Impossibile caricare gli interventi. $e'
          : 'Impossibile caricare gli interventi (verifica la connessione).');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _open(ServiceAssignment assignment) async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => ServiceDetailScreen(assignment: assignment)),
    );
    _load();
  }

  @override
  Widget build(BuildContext context) {
    // Interventi e note insieme, per giorno; nel giorno prima le note senza orario, poi tutto
    // per ora (gli interventi senza ora in fondo).
    final byDay = <DateTime, List<Object>>{};
    for (final a in _assignments) {
      final day = DateTime(a.allocationDate.year, a.allocationDate.month, a.allocationDate.day);
      byDay.putIfAbsent(day, () => []).add(a);
    }
    for (final n in _notes) {
      byDay.putIfAbsent(DateTime(n.date.year, n.date.month, n.date.day), () => []).add(n);
    }
    String sortKey(Object item) => switch (item) {
          ResourceNote n => n.startTime ?? '00:00',
          ServiceAssignment a => a.startingTime ?? '99:99',
          _ => '99:99',
        };
    for (final items in byDay.values) {
      items.sort((x, y) => sortKey(x).compareTo(sortKey(y)));
    }
    final days = byDay.keys.toList()..sort();

    return Scaffold(
      appBar: AppBar(title: const Text('Interventi')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
          children: [
            // Pausa pranzo anche per chi fa solo Service (26.11.2026); con la
            // timbratura Inizia/Termina la pausa si timbra dalla home.
            if (!ClockService.enabled) ...[
              LunchBreakRow(date: DateTime.now()),
              const SizedBox(height: 12),
            ],
            if (_message != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(_message!, style: const TextStyle(fontSize: 12, color: Colors.orange)),
              ),
            if (_isLoading && _assignments.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_assignments.isEmpty && _notes.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(
                  child: Text('Nessun intervento assegnato.', style: TextStyle(color: AppColors.textSecondary)),
                ),
              ),
            for (final day in days) ...[
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 6),
                child: Text(
                  _dayLabel(day),
                  style: const TextStyle(fontSize: 12, color: AppColors.textSecondary, fontWeight: FontWeight.w600),
                ),
              ),
              for (final item in byDay[day]!)
                if (item is ResourceNote)
                  _NoteTile(note: item)
                else if (item is ServiceAssignment)
                  _AssignmentTile(
                    assignment: item,
                    state: ServiceAction.effectiveState(
                        item.state, _actionsByKey['${item.orderNo}/${item.itemLineNo}'] ?? const [],
                        day: item.allocationDate),
                    onTap: () => _open(item),
                  ),
            ],
          ],
        ),
      ),
    );
  }

  String _dayLabel(DateTime day) {
    final today = DateTime.now();
    final todayDate = DateTime(today.year, today.month, today.day);
    final diff = day.difference(todayDate).inDays;
    final label = DateFormat('EEE dd.MM', 'it_IT').format(day);
    if (diff == 0) return 'Oggi · $label';
    if (diff == 1) return 'Domani · $label';
    if (diff == -1) return 'Ieri · $label';
    return label;
  }
}

/// Nota del pianificatore: blocco giallo, come nel calendario risorse di BC. Non si apre.
class _NoteTile extends StatelessWidget {
  final ResourceNote note;
  const _NoteTile({required this.note});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF4C2),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE8C547), width: 0.8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.sticky_note_2_outlined, size: 20, color: Color(0xFF8A6D00)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  [note.timeRange ?? 'Tutto il giorno', 'Nota dell\'ufficio'].join('  ·  '),
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF8A6D00)),
                ),
                const SizedBox(height: 2),
                Text(note.text, style: const TextStyle(fontSize: 14, color: AppColors.textPrimary)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AssignmentTile extends StatelessWidget {
  final ServiceAssignment assignment;
  final ServiceState state;
  final VoidCallback onTap;

  const _AssignmentTile({required this.assignment, required this.state, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.border, width: 0.6),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          [
                            if (assignment.plannedTimeRange != null) assignment.plannedTimeRange!,
                            assignment.customerName.isEmpty ? assignment.orderNo : assignment.customerName,
                          ].join('  ·  '),
                          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                        ),
                      ),
                      // Note dell'ufficio per il tecnico: da leggere nel dettaglio.
                      if (assignment.technicianNotes.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Icon(Icons.warning_amber_rounded, size: 18, color: AppColors.danger),
                      ],
                    ],
                  ),
                  if (assignment.orderDescription.isNotEmpty)
                    Text(assignment.orderDescription, style: const TextStyle(fontSize: 13)),
                  Text(
                    [
                      assignment.city,
                      if (assignment.zoneCode.isNotEmpty) 'zona ${assignment.zoneCode}',
                      assignment.orderNo
                    ].where((e) => e.isNotEmpty).join(' · '),
                    style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            ServiceStateChip(state: state),
          ],
        ),
      ),
    );
  }
}

/// Etichetta colorata dello stato di un intervento.
class ServiceStateChip extends StatelessWidget {
  final ServiceState state;
  const ServiceStateChip({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (state) {
      ServiceState.toDo => ('Da fare', AppColors.primary),
      ServiceState.inProgress => ('In corso', Colors.orange),
      ServiceState.finished => ('Terminato', AppColors.success),
      ServiceState.reschedule => ('Da riprogrammare', AppColors.danger),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(label, style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w600)),
    );
  }
}
