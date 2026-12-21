import 'package:flutter/material.dart';
import '../widgets/app_sheet.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../core/day_parts.dart';
import '../core/gps_guard.dart';
import '../core/theme.dart';
import '../core/work_time.dart';
import '../models/project.dart';
import '../models/project_task.dart';
import '../models/time_entry.dart';
import '../models/timesheet_entry.dart' show SyncStatus;
import '../services/bc_api_service.dart';
import '../services/clock_service.dart';
import '../services/local_db_service.dart';
import '../services/sync_service.dart';
import '../widgets/clock_card.dart';
import '../widgets/time_entry_tile.dart';
import '../widgets/project_picker.dart';

class OreProgettiScreen extends StatefulWidget {
  const OreProgettiScreen({super.key});

  @override
  State<OreProgettiScreen> createState() => _OreProgettiScreenState();
}

class _OreProgettiScreenState extends State<OreProgettiScreen> {
  DateTime _selectedDate = DateTime.now();
  List<Project> _projects = [];
  List<TimeEntry> _entries = [];
  DaySlot? _lunch; // pausa pranzo del giorno (inserita da questo telefono)
  double _clockHours = 0; // ore timbrate con Inizia/Termina nel giorno

  /// Voci ore che hanno già un bollettino (inviato o in coda).
  bool _isLoading = true;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _loadEverything();
    // Ritenta subito le righe rimaste in coda o fallite.
    SyncService.instance.syncAll().then((_) => mounted ? _loadEverything() : null);
  }

  Future<void> _loadEverything() async {
    setState(() {
      _isLoading = true;
      _loadError = null;
    });

    try {
      final results = await Future.wait([
        BcApiService.instance.fetchAssignedProjects(),
        LocalDbService.instance.getTimeEntriesForDate(_selectedDate),
      ]);

      setState(() {
        _projects = results[0] as List<Project>;
        _entries = results[1] as List<TimeEntry>;
      });
      await _loadLunch();
      final clockHours = await ClockService.workedHours(_selectedDate);
      if (mounted) setState(() => _clockHours = clockHours);
    } catch (_) {
      setState(() {
        _loadError = 'Impossibile aggiornare i dati (verifica la connessione).';
      });
    } finally {
      setState(() => _isLoading = false);
    }
  }

  double get _totalEnteredHours =>
      _entries.fold(_clockHours, (sum, e) => sum + e.hoursWorked);


  Future<void> _changeDate(int deltaDays) async {
    setState(() => _selectedDate = _selectedDate.add(Duration(days: deltaDays)));
    await _loadEverything();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime.now().subtract(const Duration(days: 90)),
      lastDate: DateTime.now(),
    );
    if (picked == null) return;
    setState(() => _selectedDate = picked);
    await _loadEverything();
  }

  Future<void> _openAddEntrySheet() async {
    if (_projects.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nessun progetto disponibile: aggiorna e riprova.')),
      );
      return;
    }

    final result = await showAppSheet<TimeEntry>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _AddTimeEntrySheet(
        projects: _projects,
        date: _selectedDate,
      ),
    );

    if (result == null) return;

    // Un punto GPS al salvataggio. Con "GPS obbligatorio" senza permessi non si salva.
    if (!mounted) return;
    final fix = await GpsGuard.captureForPunch(context);
    if (fix == null) return;
    await LocalDbService.instance.saveTimeEntry(result.withGps(fix));
    await _loadEverything();
    SyncService.instance.syncAll().then((_) => mounted ? _loadEverything() : null);
  }

  Future<void> _loadLunch() async {
    final plan = await DayPlan.load(_selectedDate);
    if (mounted) setState(() => _lunch = plan.lunch);
  }

  Future<void> _editLunch() async {
    if (await LunchBreakSheet.open(context, _selectedDate)) await _loadLunch();
  }

  Future<void> _deleteEntry(TimeEntry entry) async {
    await LocalDbService.instance.deleteTimeEntry(entry.localId);
    await _loadEverything();
  }

  @override
  Widget build(BuildContext context) {
    final isToday = _isSameDay(_selectedDate, DateTime.now());
    // Timbratura Inizia/Termina (Setup di BC): niente inserimento a mano.
    final clockMode = ClockService.enabled;
    final dateLabel = isToday
        ? 'Oggi, ${DateFormat('d MMMM', 'it_IT').format(_selectedDate)}'
        : DateFormat('EEEE d MMMM', 'it_IT').format(_selectedDate);

    return Scaffold(
      appBar: AppBar(title: const Text('Ore su progetti')),
      body: RefreshIndicator(
        onRefresh: _loadEverything,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 100),
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  icon: const Icon(Icons.chevron_left),
                  onPressed: () => _changeDate(-1),
                ),
                Expanded(
                  child: InkWell(
                    onTap: _pickDate,
                    child: Center(
                      child: Text(
                        dateLabel,
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.chevron_right),
                  onPressed: isToday ? null : () => _changeDate(1),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _buildSummaryCard(),
            const SizedBox(height: 10),
            if (clockMode) ...[
              _buildClockInfo(),
              const SizedBox(height: 10),
              const Text('Timbrature', style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
              const SizedBox(height: 6),
              ClockPunchList(date: _selectedDate),
              // Righe ore = ore inserite a mano (Dalle-Alle, app precedenti): con la timbratura la
              // lista è vuota e "Nessuna ora" faceva pensare che le timbrature non fossero salvate
              // (17.12.2026). Si mostra solo se ce ne sono.
              if (_entries.isNotEmpty) ...[
                const SizedBox(height: 8),
                const Text('Righe ore', style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
              ],
            ] else
              _buildLunchRow(),
            const SizedBox(height: 16),
            if (_loadError != null) ...[
              Text(_loadError!, style: const TextStyle(fontSize: 12, color: Colors.orange)),
              const SizedBox(height: 8),
            ],
            if (_isLoading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_entries.isEmpty && clockMode)
              const SizedBox.shrink()
            else if (_entries.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Text(
                  'Nessuna ora ripartita per questo giorno.',
                  style: Theme.of(context).textTheme.bodySmall,
                  textAlign: TextAlign.center,
                ),
              )
            else
              ..._entries.map(
                (entry) => TimeEntryTile(
                  entry: entry,
                  project: _projectFor(entry.projectId),
                  onDelete: () => _deleteEntry(entry),
                ),
              ),
          ],
        ),
      ),
      floatingActionButton: clockMode
          ? null
          : FloatingActionButton.extended(
              onPressed: _openAddEntrySheet,
              icon: const Icon(Icons.add),
              label: const Text('Aggiungi ore'),
            ),
    );
  }

  Project? _projectFor(String id) {
    for (final p in _projects) {
      if (p.id == id) return p;
    }
    return null;
  }

  Widget _buildSummaryCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.accentBg,
        borderRadius: BorderRadius.circular(14),
      ),
      // Timbrature tolte su richiesta del cliente (14.11.2026): niente più
      // confronto ore timbrate / ore inserite, solo il totale del giorno.
      child: Row(
        children: [
          Expanded(
            child: Text('Ore inserite nel giorno', style: TextStyle(fontSize: 12, color: AppColors.primaryDark)),
          ),
          Text(
            '${_totalEnteredHours.toStringAsFixed(2)} h',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  Widget _buildClockInfo() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border, width: 0.6),
      ),
      child: const Row(
        children: [
          Icon(Icons.timer_outlined, size: 20, color: AppColors.textSecondary),
          SizedBox(width: 10),
          Expanded(
            child: Text('Le ore si registrano con Inizia/Termina dalla home.',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
          ),
        ],
      ),
    );
  }

  /// Pausa pranzo del giorno: obbligatoria con ore sia di mattino sia di
  /// pomeriggio, registrata in BC (registro "Ore mattino/pomeriggio").
  Widget _buildLunchRow() {
    final lunch = _lunch;
    return InkWell(
      onTap: _editLunch,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.border, width: 0.6),
        ),
        child: Row(
          children: [
            const Icon(Icons.restaurant_outlined, size: 20, color: AppColors.textSecondary),
            const SizedBox(width: 10),
            const Expanded(child: Text('Pausa pranzo', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500))),
            Text(
              lunch == null ? 'Aggiungi' : '${WorkTime.format(lunch.start)}–${WorkTime.format(lunch.end)}',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: lunch == null ? AppColors.primary : AppColors.textPrimary,
              ),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.chevron_right, size: 18, color: AppColors.textSecondary),
          ],
        ),
      ),
    );
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;
}

/// Foglio modale per l'inserimento di una nuova riga ore.
class _AddTimeEntrySheet extends StatefulWidget {
  final List<Project> projects;
  final DateTime date;

  const _AddTimeEntrySheet({required this.projects, required this.date});

  @override
  State<_AddTimeEntrySheet> createState() => _AddTimeEntrySheetState();
}

class _AddTimeEntrySheetState extends State<_AddTimeEntrySheet> {
  // Errori mostrati dentro il pannello: uno SnackBar finirebbe dietro il
  // bottom sheet, invisibile.
  String? _error;
  void _showError(String message) => setState(() => _error = message);

  final _uuid = const Uuid();
  TimeOfDay? _start;
  TimeOfDay? _end;
  late DayPart _part = DayRules.current.suggestedPart(widget.date);
  // Mostra "Inserisci pausa pranzo" quando manca solo quella.
  bool _lunchMissing = false;
  final _noteController = TextEditingController();

  Project? _selectedProject;
  ProjectTask? _selectedTask;

  @override
  void initState() {
    super.initState();
    // Proposto l'ultimo progetto usato su questo telefono (0.24.0), non il primo dell'elenco.
    RecentProjects.mostRecent(widget.projects).then((p) {
      if (mounted && p != null && _selectedProject == null) setState(() => _selectProject(p));
    });
  }

  // Con una sola attività registrabile la si preseleziona.
  void _selectProject(Project? project) {
    _selectedProject = project;
    final tasks = project?.tasks ?? const [];
    _selectedTask = tasks.length == 1 ? tasks.first : null;
  }

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _addLunch() async {
    if (await LunchBreakSheet.open(context, widget.date)) {
      setState(() {
        _lunchMissing = false;
        _error = null;
      });
    }
  }

  Future<void> _save() async {
    // L'attività è obbligatoria: la registrazione sul registro commesse di
    // BC richiede il "Job Task No.".
    if (_selectedProject == null) {
      _showError('Scegli il progetto.');
      return;
    }
    if (_selectedTask == null) {
      _showError((_selectedProject?.tasks ?? const []).isEmpty
              ? 'Questo progetto non ha attività su cui registrare ore: contatta l\'ufficio.'
              : 'Seleziona l\'attività del progetto.');
      return;
    }

    // Orari Dalle-Alle (commissione paritetica): le ore si ricavano da qui.
    final hoursWorked = WorkTime.hoursBetween(_start, _end);
    if (_selectedProject == null || hoursWorked == null) {
      _showError('Indica l\'orario Dalle e Alle (la fine dopo l\'inizio).');
      return;
    }
    // Mattino / pausa / pomeriggio: limiti, sovrapposizioni e pausa pranzo
    // su tutta la giornata (progetti e Service).
    final plan = await DayPlan.load(widget.date);
    var lunchMissing = false;
    final dayError = plan.check(_part, _start!, _end!, onLunchMissing: () => lunchMissing = true);
    if (dayError != null) {
      setState(() => _lunchMissing = lunchMissing);
      _showError(dayError);
      return;
    }
    if (!mounted) return;

    final entry = TimeEntry(
      localId: _uuid.v4(),
      projectId: _selectedProject!.id,
      taskId: _selectedTask?.id,
      date: widget.date,
      hoursWorked: hoursWorked,
      startTime: WorkTime.format(_start!),
      endTime: WorkTime.format(_end!),
      dayPart: _part.name,
      note: _noteController.text.trim().isEmpty ? null : _noteController.text.trim(),
      status: SyncStatus.pending,
    );

    Navigator.of(context).pop(entry);
  }

  @override
  Widget build(BuildContext context) {
    final tasks = _selectedProject?.tasks ?? const [];

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Nuova riga ore', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 16),
            ProjectPickerField(
              projects: widget.projects,
              value: _selectedProject,
              onChanged: (p) => setState(() {
                _selectProject(p);
                _error = null;
              }),
            ),
            const SizedBox(height: 12),
            // Key legata al progetto: cambiando progetto il campo si
            // ricrea e riparte dall'attività preselezionata (o vuoto).
            DropdownButtonFormField<ProjectTask>(
              key: ValueKey(_selectedProject?.id),
              initialValue: _selectedTask,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: 'Attività',
                errorText: tasks.isEmpty ? 'Nessuna attività registrabile su questo progetto' : null,
              ),
              items: tasks
                  .map((t) => DropdownMenuItem(
                        value: t,
                        child: Text('${t.id} · ${t.description}', overflow: TextOverflow.ellipsis),
                      ))
                  .toList(),
              onChanged: (t) => setState(() => _selectedTask = t),
            ),
            const SizedBox(height: 12),
            DayPartSelector(value: _part, onChanged: (p) => setState(() => _part = p)),
            const SizedBox(height: 12),
            TimeRangeFields(
              start: _start,
              end: _end,
              onStartChanged: (t) => setState(() => _start = t),
              onEndChanged: (t) => setState(() => _end = t),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _noteController,
              decoration: const InputDecoration(labelText: 'Nota (opzionale)'),
              maxLines: 2,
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
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _save,
                child: const Text('Aggiungi'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
