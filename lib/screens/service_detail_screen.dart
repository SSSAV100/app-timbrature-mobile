import 'dart:io';

import 'package:flutter/material.dart';
import '../widgets/app_sheet.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../core/day_parts.dart';
import '../core/service_markup.dart';
import '../core/gps_guard.dart';
import '../core/local_files.dart';
import '../core/theme.dart';
import '../core/work_time.dart';
import '../models/clock_punch.dart';
import '../models/service_action.dart';
import '../models/service_assignment.dart';
import '../models/timesheet_entry.dart' show SyncStatus;
import '../services/clock_service.dart';
import '../services/local_db_service.dart';
import '../services/location_service.dart';
import '../services/service_documents.dart';
import '../services/sync_service.dart';
import '../widgets/big_button.dart';
import '../widgets/clock_card.dart';
import '../widgets/material_sheet.dart';
import '../widgets/sync_status_dot.dart';
import 'service_finish_screen.dart';
import 'service_list_screen.dart' show ServiceStateChip;

/// Dettaglio di un intervento: dati di cliente e ordine, azioni del tecnico
/// (inizia, ore, materiale, termina, da riprogrammare) e l'elenco di quanto
/// fatto dall'app su questo intervento, con lo stato di invio a BC.
/// Tutte le azioni vanno prima nella coda locale (funzionano offline).
/// Azione da avviare all'apertura del dettaglio: il Termina della home su una timbratura di
/// intervento chiede se l'intervento è finito o da riprogrammare (11.12.2026).
enum ServiceCloseAction { finish, reschedule }

class ServiceDetailScreen extends StatefulWidget {
  final ServiceAssignment assignment;
  final ServiceCloseAction? then;
  const ServiceDetailScreen({super.key, required this.assignment, this.then});

  @override
  State<ServiceDetailScreen> createState() => _ServiceDetailScreenState();
}

class _ServiceDetailScreenState extends State<ServiceDetailScreen> {
  static const _uuid = Uuid();
  List<ServiceAction> _actions = [];

  /// Timbratura Inizia/Termina aperta su questo intervento (se c'è).
  ClockPunch? _openPunch;

  ServiceAssignment get _a => widget.assignment;

  /// Documenti dell'ufficio su questo ordine (16.12.2026): id scaricati sul telefono e
  /// quello che si sta aprendo.
  List<ServiceDocument> _docs = [];
  Set<int> _docsOnPhone = {};
  int? _openingDoc;

  @override
  void initState() {
    super.initState();
    _loadDocuments();
    ClockService.changes.addListener(_loadActions);
    _loadActions().then((_) {
      if (!mounted) return;
      switch (widget.then) {
        case ServiceCloseAction.finish:
          _finish();
        case ServiceCloseAction.reschedule:
          _reschedule();
        case null:
          break;
      }
    });
  }

  @override
  void dispose() {
    ClockService.changes.removeListener(_loadActions);
    super.dispose();
  }

  Future<void> _loadDocuments() async {
    try {
      final docs = await ServiceDocuments.instance.forOrder(_a.orderNo, refresh: true);
      final onPhone = <int>{
        for (final d in docs)
          if (await ServiceDocuments.instance.isDownloaded(d)) d.id
      };
      if (mounted) {
        setState(() {
          _docs = docs;
          _docsOnPhone = onPhone;
        });
      }
      // Scarica subito gli altri, così si aprono anche senza rete.
      for (final d in docs.where((d) => !onPhone.contains(d.id))) {
        try {
          await ServiceDocuments.instance.ensure(d);
          if (mounted) setState(() => _docsOnPhone = {..._docsOnPhone, d.id});
        } catch (_) {}
      }
    } catch (_) {
      // Senza rete e senza copia: nessun documento da mostrare.
    }
  }

  Future<void> _openDocument(ServiceDocument d) async {
    setState(() => _openingDoc = d.id);
    try {
      final error = await ServiceDocuments.instance.open(d);
      if (mounted) setState(() => _docsOnPhone = {..._docsOnPhone, d.id});
      if (error != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Documento non ancora scaricato: serve la connessione per aprirlo la prima volta.'),
        ));
      }
    } finally {
      if (mounted) setState(() => _openingDoc = null);
    }
  }

  Widget _buildDocuments() {
    IconData iconFor(ServiceDocument d) => d.isPdf
        ? Icons.picture_as_pdf_outlined
        : d.isImage
            ? Icons.image_outlined
            : Icons.insert_drive_file_outlined;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Documenti dell\'ufficio (${_docs.length})',
            style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
        const SizedBox(height: 8),
        for (final d in _docs)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              leading: Icon(iconFor(d), color: AppColors.primary),
              title: Text(d.fileName, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                _docsOnPhone.contains(d.id) ? 'Sul telefono, si apre anche senza rete' : 'Da scaricare',
                style: const TextStyle(fontSize: 12),
              ),
              trailing: _openingDoc == d.id
                  ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : const Icon(Icons.open_in_new),
              onTap: _openingDoc == null ? () => _openDocument(d) : null,
            ),
          ),
      ],
    );
  }

  Future<void> _loadActions() async {
    final actions = await LocalDbService.instance.getServiceActionsFor(_a.orderNo, _a.itemLineNo);
    final open = await ClockService.openPunch();
    final onThis = open != null &&
        open.source == ClockSource.service &&
        open.target.orderNo == _a.orderNo &&
        open.target.itemLineNo == _a.itemLineNo;
    if (mounted) {
      setState(() {
        _actions = actions;
        _openPunch = onThis ? open : null;
      });
    }
  }

  /// Stato mostrato: quello di BC, aggiornato dall'ultimo evento fatto
  /// dall'app (anche se non ancora inviato), così il tecnico vede subito
  /// l'effetto dei pulsanti anche offline.
  ServiceState get _state => ServiceAction.effectiveState(_a.state, _actions, day: _a.allocationDate);

  Future<void> _queue(ServiceActionKind kind, Map<String, dynamic> payload, {String? filePath, GpsFix? gps}) async {
    // Inizia / Termina e riprogramma: un punto GPS (già rilevato se [gps]).
    // Con "GPS obbligatorio" senza permessi l'azione non parte.
    if (kind == ServiceActionKind.event) {
      final fix = gps ?? await GpsGuard.captureForPunch(context);
      if (fix == null) return;
      payload = {...payload, ...fix.toBcJson()};
    }
    await LocalDbService.instance.saveServiceAction(ServiceAction(
      localId: _uuid.v4(),
      createdAt: DateTime.now(),
      kind: kind,
      orderNo: _a.orderNo,
      itemLineNo: _a.itemLineNo,
      payload: {'orderNo': _a.orderNo, 'itemLineNo': _a.itemLineNo, ...payload},
      filePath: filePath,
    ));
    await _loadActions();
    SyncService.instance.syncAll().then((_) => _loadActions());
  }

  /// Inizia dal pulsante: il tecnico conferma o corregge l'ora di inizio.
  /// BC tiene il momento del tocco ("Primo Inizia") e usa l'ora corretta
  /// come inizio valido (26.11.2026).
  Future<void> _startWithTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.now(),
      helpText: 'Ora di inizio intervento',
      confirmText: 'Inizia',
      builder: (context, child) =>
          MediaQuery(data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true), child: child!),
    );
    if (picked == null) return;
    await _start(effective: picked);
  }

  /// Inizia con la timbratura Inizia/Termina (07.12.2026): niente scelta
  /// dell'ora, parte una timbratura Service su questo intervento (mattino o
  /// pomeriggio in automatico) e, se l'intervento non è già in corso, l'evento
  /// "start" come sempre. Lo stesso punto GPS per tutte e due.
  Future<void> _startClock() async {
    final fix = await GpsGuard.captureForPunch(context);
    if (fix == null || !mounted) return;
    final started = await ClockActions.startService(context, _a, fix);
    if (!started) return;
    if (_state == ServiceState.toDo || _state == ServiceState.reschedule) {
      final now = DateTime.now();
      await _queue(
        ServiceActionKind.event,
        {
          'eventType': 'start',
          'occurredAt': now.toUtc().toIso8601String(),
          'effectiveDate': DateFormat('yyyy-MM-dd').format(now),
          'effectiveTime': DateFormat('HH:mm:00').format(now),
        },
        gps: fix,
      );
    } else {
      await _loadActions();
    }
  }

  Future<void> _start({TimeOfDay? effective}) {
    final now = DateTime.now();
    final time = effective ?? TimeOfDay.fromDateTime(now);
    return _queue(ServiceActionKind.event, {
      'eventType': 'start',
      'occurredAt': now.toUtc().toIso8601String(),
      'effectiveDate': DateFormat('yyyy-MM-dd').format(now),
      'effectiveTime': '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}:00',
    });
  }

  /// Inizia automatico: ore, materiale e chiusura su un intervento non
  /// ancora iniziato mettono prima in coda l'inizio, così BC ha comunque
  /// l'ora di inizio e lo stato "In corso".
  Future<void> _ensureStarted() async {
    if (_state == ServiceState.toDo || _state == ServiceState.reschedule) await _start();
  }

  Future<void> _reschedule() async {
    final result = await showAppSheet<_RescheduleResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => _RescheduleSheet(orderNo: _a.orderNo),
    );
    if (result == null || !mounted) return;
    // GPS prima delle foto: con "GPS obbligatorio" senza posizione non parte niente.
    final fix = await GpsGuard.captureForPunch(context);
    if (fix == null) return;
    // Foto (11.12.2026): allegati dell'ordine, come quelle del Termina intervento;
    // in coda prima dell'evento, così l'ufficio le trova quando vede la riprogrammazione.
    final stamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
    for (var i = 0; i < result.photoPaths.length; i++) {
      await _queue(ServiceActionKind.attachment, {'fileName': 'riprogramma_foto_${i + 1}_$stamp.jpg'},
          filePath: result.photoPaths[i]);
    }
    // Con la timbratura, Termina e riprogramma chiude anche la timbratura aperta su questo
    // intervento (come il Termina), prima dell'evento (11.12.2026).
    final open = _openPunch;
    if (open != null) await ClockService.end(open, fix: fix);
    final photos = result.photoPaths.length;
    await _queue(ServiceActionKind.event, {
      'eventType': 'reschedule',
      'occurredAt': DateTime.now().toUtc().toIso8601String(),
      'note': photos == 0 ? result.note : '${result.note} ($photos ${photos == 1 ? 'foto allegata' : 'foto allegate'})',
    }, gps: fix);
  }

  Future<void> _addHours() async {
    final payload = await showAppSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => const _HoursSheet(),
    );
    if (payload == null) return;
    await _ensureStarted();
    await _queue(ServiceActionKind.hours, payload);
  }

  Future<void> _addMaterial() async {
    final payload = await showAppSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => const MaterialSheet(),
    );
    if (payload == null) return;
    await _ensureStarted();
    await _queue(ServiceActionKind.material, payload);
  }

  Future<void> _finish() async {
    await _ensureStarted();
    if (!mounted) return;
    final done = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => ServiceFinishScreen(assignment: _a, actions: _actions)),
    );
    if (done == true) {
      await _loadActions();
      SyncService.instance.syncAll().then((_) => _loadActions());
    }
  }

  Future<void> _delete(ServiceAction action) async {
    await LocalDbService.instance.deleteServiceAction(action.localId);
    await _loadActions();
  }

  Future<void> _openMaps() async {
    final query = Uri.encodeComponent(_a.fullAddress);
    await launchUrl(Uri.parse('https://maps.apple.com/?q=$query'), mode: LaunchMode.externalApplication);
  }

  Future<void> _call() async {
    await launchUrl(Uri.parse('tel:${_a.phone.replaceAll(' ', '')}'));
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    // Riprogrammato = chiuso per questo appuntamento: il nuovo lo pianifica l'ufficio e arriva
    // come intervento da fare (11.12.2026).
    final rescheduled = state == ServiceState.reschedule;
    final isFinished = state == ServiceState.finished || rescheduled;
    final clockMode = ClockService.enabled;

    return Scaffold(
      appBar: AppBar(title: Text(_a.orderNo)),
      body: RefreshIndicator(
        onRefresh: () async {
          await SyncService.instance.syncAll();
          await _loadActions();
        },
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(_a.customerName, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                ),
                ServiceStateChip(state: state),
              ],
            ),
            // Stato cambiato dall'app ma non ancora confermato da BC (coda non
            // inviata, o errore: vedi le righe sotto "Registrato dall'app").
            if (state != _a.state)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text('In attesa di conferma da Business Central',
                    style: TextStyle(fontSize: 11, color: Colors.orange)),
              ),
            // Note dell'ufficio per il tecnico, in evidenza (26.11.2026).
            if (_a.technicianNotes.isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.danger.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.danger, width: 1.2),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.warning_amber_rounded, color: AppColors.danger, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(_a.technicianNotes,
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.danger)),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 8),
            if (_a.fullAddress.isNotEmpty)
              _InfoRow(icon: Icons.place_outlined, text: _a.fullAddress, onTap: _openMaps),
            if (_a.contactName.isNotEmpty) _InfoRow(icon: Icons.person_outline, text: _a.contactName),
            if (_a.phone.isNotEmpty) _InfoRow(icon: Icons.phone_outlined, text: _a.phone, onTap: _call),
            if (_a.email.isNotEmpty)
              _InfoRow(
                icon: Icons.mail_outline,
                text: _a.email,
                onTap: () => launchUrl(Uri.parse('mailto:${_a.email}')),
              ),
            _InfoRow(
              icon: Icons.event_outlined,
              text: [
                DateFormat('EEE dd.MM.yyyy', 'it_IT').format(_a.allocationDate),
                if (_a.plannedTimeRange != null) 'ore ${_a.plannedTimeRange}',
                if (_a.allocatedHours > 0) '${_a.allocatedHours.toStringAsFixed(1)} h previste',
                if (_a.zoneCode.isNotEmpty) 'zona ${_a.zoneCode}',
              ].join(' · '),
            ),
            const SizedBox(height: 12),
            if (_a.orderDescription.isNotEmpty)
              Text(_a.orderDescription, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
            if (_a.itemDescription.isNotEmpty)
              Text(_a.itemDescription, style: const TextStyle(fontSize: 13, color: AppColors.textSecondary)),
            if (_a.workDescription.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(_a.workDescription, style: const TextStyle(fontSize: 13)),
            ],
            const SizedBox(height: 20),
            // Timbratura Inizia/Termina: segmento aperto su questo intervento.
            if (clockMode && _openPunch != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    Icon(Icons.timer, size: 18, color: AppColors.primary),
                    const SizedBox(width: 6),
                    Text(
                      '${_openPunch!.partLabel} in corso dalle ${DateFormat('HH:mm').format(_openPunch!.startAt)}',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.primary),
                    ),
                  ],
                ),
              ),
            if (rescheduled)
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.danger.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.danger.withValues(alpha: 0.4)),
                ),
                child: Row(children: [
                  Icon(Icons.event_repeat, color: AppColors.danger),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text('Riprogrammato: l\'ufficio pianificherà un nuovo appuntamento, '
                        'che troverai tra gli interventi da fare.'),
                  ),
                ]),
              ),
            // Inizia / Termina grandi (richiesta del cliente, 11.12.2026), Ore e Materiale sotto.
            if (clockMode && !isFinished && _openPunch == null)
              BigButton(onPressed: _startClock, icon: Icons.play_arrow, label: 'Inizia')
            else if (!clockMode && state == ServiceState.toDo)
              BigButton(onPressed: _startWithTime, icon: Icons.play_arrow, label: 'Inizia'),
            if (!isFinished) ...[
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: BigButton(
                    onPressed: _finish,
                    icon: Icons.check_circle_outline,
                    label: 'Termina',
                    color: AppColors.success,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: BigButton(
                    onPressed: _reschedule,
                    icon: Icons.event_repeat,
                    label: 'Termina e riprogramma',
                    color: AppColors.danger,
                  ),
                ),
              ]),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                // Con la timbratura le ore vengono da Inizia/Termina.
                if (!clockMode)
                  OutlinedButton.icon(onPressed: _addHours, icon: const Icon(Icons.schedule), label: const Text('Ore')),
                OutlinedButton.icon(
                    onPressed: _addMaterial, icon: const Icon(Icons.inventory_2_outlined), label: const Text('Materiale')),
              ],
            ),
            const SizedBox(height: 24),
            if (_docs.isNotEmpty) ...[
              _buildDocuments(),
              const SizedBox(height: 16),
            ],
            if (_actions.isNotEmpty) ...[
              const Text('Registrato dall\'app', style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
              const SizedBox(height: 8),
              for (final action in _actions) _ActionTile(action: action, onDelete: () => _delete(action)),
            ],
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String text;
  final VoidCallback? onTap;
  const _InfoRow({required this.icon, required this.text, this.onTap});

  @override
  Widget build(BuildContext context) {
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Icon(icon, size: 16, color: onTap != null ? AppColors.primary : AppColors.textSecondary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text,
                style: TextStyle(fontSize: 13, color: onTap != null ? AppColors.primary : AppColors.textPrimary)),
          ),
        ],
      ),
    );
    return onTap == null ? row : InkWell(onTap: onTap, child: row);
  }
}

class _ActionTile extends StatelessWidget {
  final ServiceAction action;
  final VoidCallback onDelete;
  const _ActionTile({required this.action, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border, width: 0.6),
      ),
      child: Row(
        children: [
          SyncStatusDot(status: action.status),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(action.summary, style: const TextStyle(fontSize: 13)),
                Text(DateFormat('dd.MM HH:mm').format(action.createdAt),
                    style: const TextStyle(fontSize: 11, color: AppColors.textSecondary)),
                if (action.status == SyncStatus.failed && action.errorMessage != null)
                  Text(action.errorMessage!,
                      style: TextStyle(fontSize: 11, color: AppColors.danger),
                      maxLines: 6,
                      overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
          // Solo ciò che non è ancora in BC si può togliere.
          if (action.status != SyncStatus.synced)
            IconButton(
              icon: const Icon(Icons.close, size: 18, color: AppColors.textSecondary),
              onPressed: onDelete,
            ),
        ],
      ),
    );
  }
}

/// Ore di intervento divise come le vuole l'ufficio: ore Service (riga
/// dell'ordine, da fatturare) e ore stipendio (SwissSalary).
class _HoursSheet extends StatefulWidget {
  const _HoursSheet();

  @override
  State<_HoursSheet> createState() => _HoursSheetState();
}

class _HoursSheetState extends State<_HoursSheet> {
  // Errori mostrati dentro il pannello: uno SnackBar finirebbe dietro il
  // bottom sheet, invisibile.
  String? _error;
  void _showError(String message) => setState(() => _error = message);

  final _serviceController = TextEditingController();
  TimeOfDay? _start;
  TimeOfDay? _end;
  // Le ore Service seguono la durata finché il tecnico non le cambia.
  bool _serviceEdited = false;
  final _noteController = TextEditingController();
  DateTime _date = DateTime.now();
  late DayPart _part = DayRules.current.suggestedPart(_date);
  bool _lunchMissing = false;


  @override
  void dispose() {
    _serviceController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  double? _parse(TextEditingController c) =>
      c.text.trim().isEmpty ? 0 : double.tryParse(c.text.replaceAll(',', '.'));

  void _syncServiceHours() {
    final hours = WorkTime.hoursBetween(_start, _end);
    if (!_serviceEdited && hours != null) _serviceController.text = hours.toString();
  }

  Future<void> _addLunch() async {
    if (await LunchBreakSheet.open(context, _date)) {
      setState(() {
        _lunchMissing = false;
        _error = null;
      });
    }
  }

  Future<void> _save() async {
    final service = _parse(_serviceController);
    // Ore stipendio = tempo lavorato Dalle-Alle (commissione paritetica).
    final salary = WorkTime.hoursBetween(_start, _end);
    if (salary == null) {
      _showError('Indica l\'orario Dalle e Alle (la fine dopo l\'inizio).');
      return;
    }
    if (service == null || service < 0) {
      _showError('Le ore Service devono essere un numero (0 se non si fatturano).');
      return;
    }
    // Mattino / pausa / pomeriggio su tutta la giornata (progetti e Service).
    final plan = await DayPlan.load(_date);
    var lunchMissing = false;
    final dayError = plan.check(_part, _start!, _end!, onLunchMissing: () => lunchMissing = true);
    if (dayError != null) {
      setState(() => _lunchMissing = lunchMissing);
      _showError(dayError);
      return;
    }
    if (!mounted) return;
    Navigator.of(context).pop(<String, dynamic>{
      'date': DateFormat('yyyy-MM-dd').format(_date),
      'hoursService': service,
      'hoursSalary': salary,
      'startTime': WorkTime.toBc(_start!),
      'endTime': WorkTime.toBc(_end!),
      'dayPart': _part.name,
      if (_noteController.text.trim().isNotEmpty) 'note': _noteController.text.trim(),
    });
  }


  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime.now().subtract(const Duration(days: 30)),
      lastDate: DateTime.now(),
    );
    if (picked != null) setState(() => _date = picked);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(left: 20, right: 20, top: 20, bottom: MediaQuery.of(context).viewInsets.bottom + 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Ore intervento', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 16),
            InkWell(
              onTap: _pickDate,
              child: InputDecorator(
                decoration: const InputDecoration(labelText: 'Data'),
                child: Text(DateFormat('dd.MM.yyyy').format(_date)),
              ),
            ),
            const SizedBox(height: 12),
            const SizedBox(height: 12),
            DayPartSelector(value: _part, onChanged: (p) => setState(() => _part = p)),
            const SizedBox(height: 12),
            TimeRangeFields(
              start: _start,
              end: _end,
              onStartChanged: (t) => setState(() {
                _start = t;
                _syncServiceHours();
              }),
              onEndChanged: (t) => setState(() {
                _end = t;
                _syncServiceHours();
              }),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _serviceController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Ore Service',
                helperText: 'Da fatturare al cliente',
              ),
              onChanged: (_) => setState(() => _serviceEdited = true),
            ),
            if ((double.tryParse(_serviceController.text.replaceAll(',', '.')) ?? 0) > 0)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  ServiceMarkup.describe(double.parse(_serviceController.text.replaceAll(',', '.'))),
                  style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                ),
              ),
            const SizedBox(height: 12),
            const SizedBox(height: 12),
            TextField(
              controller: _noteController,
              decoration: const InputDecoration(labelText: 'Nota (opzionale)'),
            ),
            const SizedBox(height: 20),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_error!, style: TextStyle(fontSize: 13, color: AppColors.danger)),
              ),
            if (_lunchMissing)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: OutlinedButton.icon(
                  onPressed: _addLunch,
                  icon: const Icon(Icons.restaurant_outlined),
                  label: const Text('Inserisci pausa pranzo'),
                ),
              ),
            SizedBox(width: double.infinity, child: ElevatedButton(onPressed: _save, child: const Text('Aggiungi'))),
          ],
        ),
      ),
    );
  }
}

class _RescheduleResult {
  final String note;
  final List<String> photoPaths;
  const _RescheduleResult(this.note, this.photoPaths);
}

/// Termina e riprogramma: motivo obbligatorio e foto facoltative (11.12.2026).
class _RescheduleSheet extends StatefulWidget {
  final String orderNo;
  const _RescheduleSheet({required this.orderNo});

  @override
  State<_RescheduleSheet> createState() => _RescheduleSheetState();
}

class _RescheduleSheetState extends State<_RescheduleSheet> {
  final _controller = TextEditingController();
  final _picker = ImagePicker();
  final _photos = <String>[];
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _addPhoto(ImageSource source) async {
    final picked = await _picker.pickImage(source: source, imageQuality: 80, maxWidth: 1920);
    if (picked == null) return;
    final path = await LocalFiles.copyToPermanentStorage(
        picked.path, 'riprogramma_${widget.orderNo}_${DateTime.now().millisecondsSinceEpoch}.jpg');
    if (mounted) setState(() => _photos.add(path));
  }

  void _confirm() {
    final note = _controller.text.trim();
    if (note.isEmpty) {
      setState(() => _error = 'Indica il motivo: l\'ufficio lo vede per riprogrammare.');
      return;
    }
    Navigator.pop(context, _RescheduleResult(note, List.of(_photos)));
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, MediaQuery.of(context).viewInsets.bottom + 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Termina e riprogramma', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              autofocus: sheetAutofocus(context),
              maxLines: 3,
              decoration: InputDecoration(
                labelText: 'Motivo (es. manca un pezzo, cliente assente)',
                errorText: _error,
              ),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _addPhoto(ImageSource.camera),
                  icon: const Icon(Icons.photo_camera_outlined, size: 18),
                  label: const Text('Scatta foto'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _addPhoto(ImageSource.gallery),
                  icon: const Icon(Icons.photo_library_outlined, size: 18),
                  label: const Text('Galleria'),
                ),
              ),
            ]),
            if (_photos.isNotEmpty) ...[
              const SizedBox(height: 10),
              SizedBox(
                height: 80,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _photos.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (_, i) => Stack(children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.file(File(_photos[i]), width: 80, height: 80, fit: BoxFit.cover),
                    ),
                    Positioned(
                      top: 0,
                      right: 0,
                      child: GestureDetector(
                        onTap: () => setState(() => _photos.removeAt(i)),
                        child: Container(
                          decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                          padding: const EdgeInsets.all(2),
                          child: const Icon(Icons.close, size: 16, color: Colors.white),
                        ),
                      ),
                    ),
                  ]),
                ),
              ),
            ],
            const SizedBox(height: 16),
            Row(children: [
              Expanded(
                child: TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annulla')),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton(
                  onPressed: _confirm,
                  style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
                  child: const Text('Conferma'),
                ),
              ),
            ]),
          ],
        ),
      ),
    );
  }
}
