import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

import '../models/approval_decision.dart';
import '../models/assenza_request.dart';
import '../models/clock_punch.dart';
import '../models/nota_spesa.dart';
import '../models/service_action.dart';
import '../models/time_entry.dart';
import '../models/timesheet_entry.dart';
import 'notification_service.dart';

/// Database locale (SQLite) usato esclusivamente come coda temporanea per
/// tutto ciò che viene registrato offline (timbrature, righe ore,
/// bollettini, ferie/assenze, note spese), in attesa di sincronizzazione
/// con Business Central. Non è un'anagrafica: BC resta l'unica fonte di
/// verità (vedi specifica funzionale, sezione 3.2).
class LocalDbService {
  LocalDbService._internal();
  static final LocalDbService instance = LocalDbService._internal();

  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    _db = await _initDb();
    return _db!;
  }

  Future<Database> _initDb() async {
    final path = join(await getDatabasesPath(), 'timbrature_offline.db');
    return openDatabase(
      path,
      version: 15,
      onCreate: (db, version) async {
        await _createPunchesTable(db);
        await _createTimeEntriesTable(db);
        await _createBollettiniTable(db);
        await _createAssenzeTable(db);
        await _createNoteSpeseTable(db);
        await _createApprovalDecisionsTable(db);
        await _createServiceActionsTable(db);
        await _createClockTables(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await _createTimeEntriesTable(db);
        }
        if (oldVersion < 3) {
          await _createBollettiniTable(db);
        }
        if (oldVersion < 4) {
          await _createAssenzeTable(db);
          await _createNoteSpeseTable(db);
        }
        if (oldVersion < 5) {
          await _createApprovalDecisionsTable(db);
        }
        if (oldVersion < 6) {
          // Aggiunge la distinzione ore stipendio / ore fatturabili al
          // progetto (solo per i progetti Service, vedi TimeEntry).
          await db.execute('ALTER TABLE pending_time_entries ADD COLUMN hours_billable REAL');
        }
        if (oldVersion < 7) {
          // Attività della commessa sulla nota spesa (SwissSalary la
          // richiede quando c'è la commessa).
          await db.execute('ALTER TABLE pending_note_spese ADD COLUMN task_id TEXT');
        }
        if (oldVersion < 8) {
          await _createServiceActionsTable(db);
        }
        if (oldVersion < 9) {
          // Punto GPS al salvataggio della riga ore.
          await db.execute('ALTER TABLE pending_time_entries ADD COLUMN latitude REAL');
          await db.execute('ALTER TABLE pending_time_entries ADD COLUMN longitude REAL');
        }
        if (oldVersion < 10) {
          // Orari Dalle-Alle (commissione paritetica).
          await db.execute('ALTER TABLE pending_time_entries ADD COLUMN start_time TEXT');
          await db.execute('ALTER TABLE pending_time_entries ADD COLUMN end_time TEXT');
        }
        if (oldVersion < 11) {
          // Mattino / pomeriggio scelto dal dipendente (26.11.2026).
          await db.execute('ALTER TABLE pending_time_entries ADD COLUMN day_part TEXT');
        }
        if (oldVersion < 12) {
          // Ferie con approvazione: responsabile scelto (26.11.2026).
          await db.execute('ALTER TABLE pending_assenze ADD COLUMN approver_resource_no TEXT');
          await db.execute('ALTER TABLE pending_assenze ADD COLUMN approver_name TEXT');
        }
        if (oldVersion < 13) {
          // GPS obbligatorio: precisione ed esito del punto (07.12.2026).
          await db.execute('ALTER TABLE pending_time_entries ADD COLUMN gps_accuracy REAL');
          await db.execute('ALTER TABLE pending_time_entries ADD COLUMN gps_status TEXT');
        }
        if (oldVersion < 14) {
          // Timbratura Inizia/Termina (07.12.2026).
          await _createClockTables(db);
        }
        if (oldVersion == 14) {
          // Squadra (07.12.2026; prima della 14 le colonne le crea già
          // _createClockTables): timbrature dei membri sul telefono del
          // caposquadra e timbrature aperte dal caposquadra sul telefono del collega.
          for (final column in ['member_no', 'external_resource_no', 'member_name', 'team_id', 'leader_no']) {
            await db.execute('ALTER TABLE clock_punches ADD COLUMN $column TEXT');
          }
        }
      },
    );
  }

  Future<void> _createPunchesTable(Database db) async {
    await db.execute('''
      CREATE TABLE pending_punches (
        local_id TEXT PRIMARY KEY,
        employee_id TEXT,
        project_id TEXT NOT NULL,
        type TEXT NOT NULL,
        timestamp TEXT NOT NULL,
        latitude REAL,
        longitude REAL,
        status TEXT NOT NULL,
        error_message TEXT
      )
    ''');
  }

  Future<void> _createTimeEntriesTable(Database db) async {
    await db.execute('''
      CREATE TABLE pending_time_entries (
        local_id TEXT PRIMARY KEY,
        project_id TEXT NOT NULL,
        task_id TEXT,
        date TEXT NOT NULL,
        hours REAL NOT NULL,
        hours_billable REAL,
        note TEXT,
        start_time TEXT,
        end_time TEXT,
        day_part TEXT,
        latitude REAL,
        longitude REAL,
        gps_accuracy REAL,
        gps_status TEXT,
        status TEXT NOT NULL,
        error_message TEXT
      )
    ''');
  }

  Future<void> _createBollettiniTable(Database db) async {
    await db.execute('''
      CREATE TABLE pending_bollettini (
        local_id TEXT PRIMARY KEY,
        project_id TEXT NOT NULL,
        client_contact_name TEXT NOT NULL,
        start_time TEXT NOT NULL,
        end_time TEXT NOT NULL,
        description TEXT NOT NULL,
        materials_json TEXT NOT NULL,
        photo_paths_json TEXT NOT NULL,
        client_signature_path TEXT NOT NULL,
        technician_signature_path TEXT,
        status TEXT NOT NULL,
        error_message TEXT
      )
    ''');
  }

  Future<void> _createAssenzeTable(Database db) async {
    await db.execute('''
      CREATE TABLE pending_assenze (
        local_id TEXT PRIMARY KEY,
        type TEXT NOT NULL,
        start_date TEXT NOT NULL,
        end_date TEXT NOT NULL,
        hours_per_day REAL NOT NULL,
        note TEXT,
        incident_description TEXT,
        incident_location TEXT,
        attachment_path TEXT,
        approver_resource_no TEXT,
        approver_name TEXT,
        status TEXT NOT NULL,
        error_message TEXT
      )
    ''');
  }

  /// Coda unica delle azioni sugli interventi Service (vedi ServiceAction).
  Future<void> _createServiceActionsTable(Database db) async {
    await db.execute('''
      CREATE TABLE pending_service_actions (
        local_id TEXT PRIMARY KEY,
        created_at TEXT NOT NULL,
        kind TEXT NOT NULL,
        order_no TEXT NOT NULL,
        item_line_no INTEGER NOT NULL,
        payload_json TEXT NOT NULL,
        file_path TEXT,
        status TEXT NOT NULL,
        error_message TEXT
      )
    ''');
  }

  /// Timbratura Inizia/Termina (07.12.2026): i segmenti timbrati (stato
  /// locale, anche già inviati) e la coda degli eventi Inizia/Termina per BC.
  Future<void> _createClockTables(Database db) async {
    await db.execute('''
      CREATE TABLE clock_punches (
        punch_id TEXT PRIMARY KEY,
        source TEXT NOT NULL,
        day_part TEXT,
        project_id TEXT,
        task_id TEXT,
        order_no TEXT,
        item_line_no INTEGER,
        label TEXT,
        date TEXT NOT NULL,
        start_time TEXT NOT NULL,
        end_time TEXT,
        status TEXT NOT NULL,
        member_no TEXT,
        external_resource_no TEXT,
        member_name TEXT,
        team_id TEXT,
        leader_no TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE pending_clock_events (
        local_id TEXT PRIMARY KEY,
        created_at TEXT NOT NULL,
        punch_id TEXT NOT NULL,
        payload_json TEXT NOT NULL,
        status TEXT NOT NULL,
        error_message TEXT
      )
    ''');
  }

  // --- Timbratura Inizia/Termina ---

  Future<void> saveClockPunch(ClockPunch punch) async {
    final db = await database;
    await db.insert('clock_punches', punch.toDbMap(), conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Timbrature aperte (normalmente al massimo una), le più vecchie prima.
  Future<List<ClockPunch>> getOpenClockPunches() async {
    final db = await database;
    final rows = await db.query('clock_punches',
        where: 'status = ?', whereArgs: [ClockStatus.open.name], orderBy: 'date, start_time');
    return rows.map(ClockPunch.fromDbMap).toList();
  }

  /// Timbrature iniziate nel giorno indicato, in ordine di inizio.
  Future<List<ClockPunch>> getClockPunchesForDate(DateTime date) async {
    final db = await database;
    final rows = await db.query('clock_punches',
        where: 'date = ?', whereArgs: [_dateOnly(date)], orderBy: 'start_time');
    return rows.map(ClockPunch.fromDbMap).toList();
  }

  Future<ClockPunch?> getClockPunch(String punchId) async {
    final db = await database;
    final rows = await db.query('clock_punches', where: 'punch_id = ?', whereArgs: [punchId]);
    return rows.isEmpty ? null : ClockPunch.fromDbMap(rows.first);
  }

  Future<void> deleteClockPunch(String punchId) async {
    final db = await database;
    await db.delete('clock_punches', where: 'punch_id = ?', whereArgs: [punchId]);
    await db.delete('pending_clock_events', where: 'punch_id = ?', whereArgs: [punchId]);
  }

  Future<void> saveClockEvent(ClockEvent event) async {
    final db = await database;
    await db.insert('pending_clock_events', event.toDbMap(), conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Da inviare (in attesa e falliti), nell'ordine in cui sono stati creati.
  Future<List<ClockEvent>> getPendingClockEvents() async {
    final db = await database;
    final rows = await db.query(
      'pending_clock_events',
      where: 'status IN (?, ?)',
      whereArgs: [SyncStatus.pending.name, SyncStatus.failed.name],
      orderBy: 'created_at ASC',
    );
    return rows.map(ClockEvent.fromDbMap).toList();
  }

  /// Eventi di una timbratura (inviati o in coda), per lo stato di invio.
  Future<List<ClockEvent>> getClockEventsFor(String punchId) async {
    final db = await database;
    final rows = await db.query('pending_clock_events',
        where: 'punch_id = ?', whereArgs: [punchId], orderBy: 'created_at ASC');
    return rows.map(ClockEvent.fromDbMap).toList();
  }

  Future<void> markClockEventSynced(String localId) async {
    final db = await database;
    await db.update('pending_clock_events', {'status': SyncStatus.synced.name, 'error_message': null},
        where: 'local_id = ?', whereArgs: [localId]);
  }

  Future<void> markClockEventFailed(String localId, String errorMessage) async {
    final db = await database;
    await db.update('pending_clock_events', {'status': SyncStatus.failed.name, 'error_message': errorMessage},
        where: 'local_id = ?', whereArgs: [localId]);
  }

  // --- Azioni sugli interventi Service ---

  /// Tutte le azioni dei tipi indicati (inviate o in coda).
  Future<List<ServiceAction>> getServiceActionsByKinds(List<ServiceActionKind> kinds) async {
    final db = await database;
    final rows = await db.query(
      'pending_service_actions',
      where: 'kind IN (${List.filled(kinds.length, '?').join(',')})',
      whereArgs: kinds.map((k) => k.name).toList(),
      orderBy: 'created_at',
    );
    return rows.map(ServiceAction.fromDbMap).toList();
  }

  /// Azioni dei tipi indicati con la data [day] ("yyyy-MM-dd") nel payload,
  /// inviate o in coda, in ordine di inserimento (ore Service e pause pranzo
  /// della giornata, vedi DayPlan).
  Future<List<ServiceAction>> getServiceActionsOfKinds(List<ServiceActionKind> kinds, String day) async {
    final db = await database;
    final rows = await db.query(
      'pending_service_actions',
      where: 'kind IN (${List.filled(kinds.length, '?').join(',')})',
      whereArgs: kinds.map((k) => k.name).toList(),
      orderBy: 'created_at',
    );
    return rows.map(ServiceAction.fromDbMap).where((a) => a.payload['date'] == day).toList();
  }

  /// Ore stipendio Service con la data indicata (inviate o in coda), per il
  /// riepilogo "Ore inserite oggi" della home.
  Future<double> getServiceSalaryHoursForDate(DateTime date) async {
    final db = await database;
    final rows =
        await db.query('pending_service_actions', where: 'kind = ?', whereArgs: [ServiceActionKind.hours.name]);
    final day =
        '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    var total = 0.0;
    for (final row in rows) {
      final action = ServiceAction.fromDbMap(row);
      if (action.payload['date'] == day) total += (action.payload['hoursSalary'] as num? ?? 0).toDouble();
    }
    return total;
  }

  Future<void> saveServiceAction(ServiceAction action) async {
    final db = await database;
    await db.insert('pending_service_actions', action.toDbMap(), conflictAlgorithm: ConflictAlgorithm.replace);
    // Inizia, Termina o riprogramma: niente più promemoria "Inizia" (18.12.2026).
    if (action.kind == ServiceActionKind.event) {
      await NotificationService.cancelServiceReminders(action.orderNo, action.itemLineNo);
    }
  }

  /// Da inviare (in attesa e fallite), nell'ordine in cui sono state fatte.
  Future<List<ServiceAction>> getPendingServiceActions() async {
    final db = await database;
    final rows = await db.query(
      'pending_service_actions',
      where: 'status IN (?, ?)',
      whereArgs: [SyncStatus.pending.name, SyncStatus.failed.name],
      orderBy: 'created_at ASC',
    );
    return rows.map(ServiceAction.fromDbMap).toList();
  }

  /// Tutte le azioni fatte dall'app su un intervento, le più recenti prima.
  Future<List<ServiceAction>> getServiceActionsFor(String orderNo, int itemLineNo) async {
    final db = await database;
    final rows = await db.query(
      'pending_service_actions',
      where: 'order_no = ? AND item_line_no = ?',
      whereArgs: [orderNo, itemLineNo],
      orderBy: 'created_at DESC',
    );
    return rows.map(ServiceAction.fromDbMap).toList();
  }

  Future<void> markServiceActionSynced(String localId) async {
    final db = await database;
    await db.update('pending_service_actions', {'status': SyncStatus.synced.name, 'error_message': null},
        where: 'local_id = ?', whereArgs: [localId]);
  }

  Future<void> markServiceActionFailed(String localId, String errorMessage) async {
    final db = await database;
    await db.update('pending_service_actions', {'status': SyncStatus.failed.name, 'error_message': errorMessage},
        where: 'local_id = ?', whereArgs: [localId]);
  }

  Future<void> deleteServiceAction(String localId) async {
    final db = await database;
    await db.delete('pending_service_actions', where: 'local_id = ?', whereArgs: [localId]);
  }

  Future<void> _createNoteSpeseTable(Database db) async {
    await db.execute('''
      CREATE TABLE pending_note_spese (
        local_id TEXT PRIMARY KEY,
        date TEXT NOT NULL,
        category TEXT NOT NULL,
        amount_chf REAL NOT NULL,
        description TEXT,
        project_id TEXT,
        task_id TEXT,
        receipt_path TEXT NOT NULL,
        status TEXT NOT NULL,
        error_message TEXT
      )
    ''');
  }

  Future<void> _createApprovalDecisionsTable(Database db) async {
    await db.execute('''
      CREATE TABLE pending_approval_decisions (
        local_id TEXT PRIMARY KEY,
        approval_item_id TEXT NOT NULL,
        decision TEXT NOT NULL,
        note TEXT,
        status TEXT NOT NULL,
        error_message TEXT
      )
    ''');
  }

  // --- Timbrature ---

  Future<void> savePunch(TimesheetPunch punch) async {
    final db = await database;
    await db.insert(
      'pending_punches',
      punch.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<TimesheetPunch>> getPendingPunches() async {
    final db = await database;
    // In attesa e fallite: le fallite si ritentano a ogni sincronizzazione.
    final rows = await db.query(
      'pending_punches',
      where: 'status IN (?, ?)',
      whereArgs: [SyncStatus.pending.name, SyncStatus.failed.name],
      orderBy: 'timestamp ASC',
    );
    return rows.map(TimesheetPunch.fromDbMap).toList();
  }

  /// Tutte le timbrature registrate in locale per una data specifica
  /// (indipendentemente dal loro stato di sincronizzazione): serve per
  /// calcolare le ore lavorate della giornata anche prima che le
  /// timbrature siano state confermate da Business Central.
  Future<List<TimesheetPunch>> getPunchesForDate(DateTime date) async {
    final db = await database;
    final prefix = _dateOnly(date);
    final rows = await db.query(
      'pending_punches',
      where: 'timestamp LIKE ?',
      whereArgs: ['$prefix%'],
      orderBy: 'timestamp ASC',
    );
    return rows.map(TimesheetPunch.fromDbMap).toList();
  }

  Future<List<TimesheetPunch>> getTodayPunches() => getPunchesForDate(DateTime.now());

  Future<void> markSynced(String localId) async {
    final db = await database;
    await db.update(
      'pending_punches',
      {'status': SyncStatus.synced.name, 'error_message': null},
      where: 'local_id = ?',
      whereArgs: [localId],
    );
  }

  Future<void> markFailed(String localId, String errorMessage) async {
    final db = await database;
    await db.update(
      'pending_punches',
      {'status': SyncStatus.failed.name, 'error_message': errorMessage},
      where: 'local_id = ?',
      whereArgs: [localId],
    );
  }

  // --- Righe ore su progetti/task ---

  Future<void> saveTimeEntry(TimeEntry entry) async {
    final db = await database;
    await db.insert(
      'pending_time_entries',
      entry.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteTimeEntry(String localId) async {
    final db = await database;
    await db.delete(
      'pending_time_entries',
      where: 'local_id = ?',
      whereArgs: [localId],
    );
  }

  /// Righe da inviare: in attesa e fallite (ritentate a ogni sincronizzazione,
  /// l'errore dell'ultimo tentativo resta visibile sulla riga).
  Future<List<TimeEntry>> getPendingTimeEntries() async {
    final db = await database;
    final rows = await db.query(
      'pending_time_entries',
      where: 'status IN (?, ?)',
      whereArgs: [SyncStatus.pending.name, SyncStatus.failed.name],
    );
    return rows.map(TimeEntry.fromDbMap).toList();
  }

  /// Tutte le righe ore inserite (in qualunque stato) per una data
  /// specifica, usate per mostrare all'utente cosa ha già ripartito oggi.
  Future<List<TimeEntry>> getTimeEntriesForDate(DateTime date) async {
    final db = await database;
    final rows = await db.query(
      'pending_time_entries',
      where: 'date = ?',
      whereArgs: [_dateOnly(date)],
    );
    return rows.map(TimeEntry.fromDbMap).toList();
  }

  Future<void> markTimeEntrySynced(String localId) async {
    final db = await database;
    await db.update(
      'pending_time_entries',
      {'status': SyncStatus.synced.name, 'error_message': null},
      where: 'local_id = ?',
      whereArgs: [localId],
    );
  }

  Future<void> markTimeEntryFailed(String localId, String errorMessage) async {
    final db = await database;
    await db.update(
      'pending_time_entries',
      {'status': SyncStatus.failed.name, 'error_message': errorMessage},
      where: 'local_id = ?',
      whereArgs: [localId],
    );
  }

  // --- Ferie e assenze ---

  Future<void> saveAssenza(AssenzaRequest assenza) async {
    final db = await database;
    await db.insert(
      'pending_assenze',
      assenza.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<AssenzaRequest>> getPendingAssenze() async {
    final db = await database;
    // In attesa e fallite: le fallite si ritentano a ogni sincronizzazione.
    final rows = await db.query(
      'pending_assenze',
      where: 'status IN (?, ?)',
      whereArgs: [SyncStatus.pending.name, SyncStatus.failed.name],
    );
    return rows.map(AssenzaRequest.fromDbMap).toList();
  }

  Future<List<AssenzaRequest>> getAllAssenze() async {
    final db = await database;
    final rows = await db.query('pending_assenze', orderBy: 'start_date DESC');
    return rows.map(AssenzaRequest.fromDbMap).toList();
  }

  Future<void> markAssenzaSynced(String localId) async {
    final db = await database;
    await db.update(
      'pending_assenze',
      {'status': SyncStatus.synced.name, 'error_message': null},
      where: 'local_id = ?',
      whereArgs: [localId],
    );
  }

  Future<void> markAssenzaFailed(String localId, String errorMessage) async {
    final db = await database;
    await db.update(
      'pending_assenze',
      {'status': SyncStatus.failed.name, 'error_message': errorMessage},
      where: 'local_id = ?',
      whereArgs: [localId],
    );
  }

  // --- Note spese ---

  Future<void> saveNotaSpesa(NotaSpesa nota) async {
    final db = await database;
    await db.insert(
      'pending_note_spese',
      nota.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<NotaSpesa>> getPendingNoteSpese() async {
    final db = await database;
    // In attesa e fallite: le fallite si ritentano a ogni sincronizzazione.
    final rows = await db.query(
      'pending_note_spese',
      where: 'status IN (?, ?)',
      whereArgs: [SyncStatus.pending.name, SyncStatus.failed.name],
    );
    return rows.map(NotaSpesa.fromDbMap).toList();
  }

  Future<List<NotaSpesa>> getAllNoteSpese() async {
    final db = await database;
    final rows = await db.query('pending_note_spese', orderBy: 'date DESC');
    return rows.map(NotaSpesa.fromDbMap).toList();
  }

  Future<void> markNotaSpesaSynced(String localId) async {
    final db = await database;
    await db.update(
      'pending_note_spese',
      {'status': SyncStatus.synced.name, 'error_message': null},
      where: 'local_id = ?',
      whereArgs: [localId],
    );
  }

  Future<void> markNotaSpesaFailed(String localId, String errorMessage) async {
    final db = await database;
    await db.update(
      'pending_note_spese',
      {'status': SyncStatus.failed.name, 'error_message': errorMessage},
      where: 'local_id = ?',
      whereArgs: [localId],
    );
  }

  // --- Decisioni di approvazione ---

  Future<void> saveApprovalDecision(ApprovalDecision decision) async {
    final db = await database;
    await db.insert(
      'pending_approval_decisions',
      decision.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<ApprovalDecision>> getPendingApprovalDecisions() async {
    final db = await database;
    final rows = await db.query(
      'pending_approval_decisions',
      where: 'status = ?',
      whereArgs: [SyncStatus.pending.name],
    );
    return rows.map(ApprovalDecision.fromDbMap).toList();
  }

  Future<void> markApprovalDecisionSynced(String localId) async {
    final db = await database;
    await db.update(
      'pending_approval_decisions',
      {'status': SyncStatus.synced.name, 'error_message': null},
      where: 'local_id = ?',
      whereArgs: [localId],
    );
  }

  Future<void> markApprovalDecisionFailed(String localId, String errorMessage) async {
    final db = await database;
    await db.update(
      'pending_approval_decisions',
      {'status': SyncStatus.failed.name, 'error_message': errorMessage},
      where: 'local_id = ?',
      whereArgs: [localId],
    );
  }

  String _dateOnly(DateTime d) => d.toIso8601String().substring(0, 10);

  static const _allTables = [
    'pending_punches',
    'pending_time_entries',
    'pending_bollettini',
    'pending_assenze',
    'pending_service_actions',
    'pending_note_spese',
    'pending_approval_decisions',
    'clock_punches',
    'pending_clock_events',
  ];

  /// Dati salvati sul telefono e non ancora arrivati in BC (in attesa o in
  /// errore): finché ce ne sono non si può uscire, altrimenti andrebbero persi.
  Future<int> countUnsent() async {
    final results = await Future.wait([
      getPendingPunches(),
      getPendingTimeEntries(),
      getPendingAssenze(),
      getPendingServiceActions(),
      getPendingNoteSpese(),
      getPendingApprovalDecisions(),
      getPendingClockEvents(),
    ]);
    return results.fold<int>(0, (sum, list) => sum + list.length);
  }

  /// Elenco leggibile di ciò che non è ancora arrivato in BC, con l'errore di BC se
  /// rifiutato: mostrato all'uscita, così l'utente sa cosa perderebbe (09.12.2026).
  Future<List<UnsentItem>> listUnsent() async {
    String d(DateTime t) => '${t.day.toString().padLeft(2, '0')}.${t.month.toString().padLeft(2, '0')}.${t.year}';
    String? err(SyncStatus s, String? e) => s == SyncStatus.failed ? (e ?? 'Errore di invio') : null;
    final items = <UnsentItem>[];
    for (final e in await getPendingClockEvents()) {
      final punch = await getClockPunch(e.punchId);
      final action = e.isStart ? 'Inizia' : 'Termina';
      final who = punch?.memberName != null ? '${punch!.memberName}: ' : '';
      final date = DateTime.tryParse(e.payload['date'] as String? ?? '');
      final time = (e.payload['punchTime'] as String? ?? '');
      final when = [if (date != null) d(date), if (time.length >= 5) time.substring(0, 5)].join(' ');
      items.add(UnsentItem('Timbratura $action $who${punch?.target.label ?? ''} $when'.trim(), err(e.status, e.errorMessage)));
    }
    for (final e in await getPendingTimeEntries()) {
      items.add(UnsentItem('Ore progetto ${d(e.date)} ${e.startTime ?? ''}-${e.endTime ?? ''} (${e.hoursWorked} h)',
          err(e.status, e.errorMessage)));
    }
    for (final e in await getPendingPunches()) {
      items.add(UnsentItem('Timbratura ${d(e.timestamp)}', err(e.status, e.errorMessage)));
    }
    for (final e in await getPendingAssenze()) {
      items.add(UnsentItem('Assenza (${e.type.label}) dal ${d(e.startDate)} al ${d(e.endDate)}', err(e.status, e.errorMessage)));
    }
    for (final e in await getPendingServiceActions()) {
      items.add(UnsentItem('Intervento ${e.orderNo} (${e.kind.name}) del ${d(e.createdAt)}', err(e.status, e.errorMessage)));
    }
    for (final e in await getPendingNoteSpese()) {
      items.add(UnsentItem('Nota spese ${d(e.date)} (${e.amountChf} CHF)', err(e.status, e.errorMessage)));
    }
    for (final e in await getPendingApprovalDecisions()) {
      items.add(UnsentItem('Decisione di approvazione (${e.decision.name})', err(e.status, e.errorMessage)));
    }
    return items;
  }

  /// All'uscita: lo storico locale è del dipendente che esce, non deve
  /// vederlo chi entra dopo sullo stesso telefono.
  Future<void> clearAll() async {
    final db = await database;
    for (final table in _allTables) {
      await db.delete(table);
    }
  }
}

/// Una registrazione non ancora in BC, per l'avviso all'uscita. [error] = messaggio di BC
/// se è stata rifiutata, null se è solo in attesa di rete.
class UnsentItem {
  final String title;
  final String? error;
  const UnsentItem(this.title, this.error);
}
