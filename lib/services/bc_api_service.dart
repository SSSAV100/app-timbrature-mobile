import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;

import '../core/local_files.dart';
import '../models/app_user.dart';
import '../models/approval_decision.dart';
import '../models/approval_item.dart';
import '../models/assenza_request.dart';
import '../models/clock_punch.dart';
import '../models/nota_spesa.dart';
import '../models/project.dart';
import '../models/service_action.dart';
import '../models/service_assignment.dart';
import '../models/time_entry.dart';
import '../models/timesheet_entry.dart';
import '../models/resource_note.dart';
import 'auth_service.dart';

/// Client HTTP verso le API personalizzate di Business Central.
///
/// L'app non passa mai da un middleware: chiama direttamente le API AL
/// esposte da Business Central (vedi specifica funzionale, sezione 12).
/// Gli endpoint esatti (nomi risorsa, campi) vanno allineati con lo
/// sviluppo AL prima del primo utilizzo reale — vedi README.md, sezione
/// "API attese da Business Central", per il contratto atteso da questo file.
class BcApiService {
  BcApiService._internal();
  static final BcApiService instance = BcApiService._internal();

  Future<Map<String, String>> _authHeaders() async {
    final token = await AuthService.instance.getValidAccessToken();
    if (token == null) {
      throw BcApiException('Sessione scaduta, effettuare nuovamente il login.');
    }
    return {
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
    };
  }

  /// Recupera tutte le commesse aperte (visibili a tutti i dipendenti) con
  /// le relative attività di tipo Registrazione.
  /// Le attività si leggono con una seconda chiamata a /assignedJobTasks
  /// (la sotto-pagina AL, esposta anche come endpoint a sé) e si abbinano
  /// qui per projectId: più semplice e prevedibile di `$expand=tasks`, che
  /// su questa pagina BC rifiutava (26.09.2026).
  Future<List<Project>> fetchAssignedProjects() async {
    try {
      final merged = await _fetchProjectsWithTasks();
      // Copia locale per lavorare offline (timbrature e ore in cantiere
      // senza rete): l'ultimo elenco letto da BC.
      await LocalFiles.writeCache(_projectsCacheFile, jsonEncode(merged));
      projectsFromCache = false;
      return merged.map(Project.fromJson).toList();
    } on BcApiException catch (e) {
      // Errore restituito da BC (400/500): va mostrato, non nascosto dalla
      // cache. Senza statusCode (sessione non rinnovabile offline) si usa
      // invece la copia locale, come per la rete assente.
      if (e.statusCode != null) rethrow;
      return _cachedProjectsOrThrow(e);
    } catch (e) {
      return _cachedProjectsOrThrow(e);
    }
  }

  /// Rete assente o token non rinnovabile offline: ultimo elenco salvato.
  Future<List<Project>> _cachedProjectsOrThrow(Object error) async {
    final cached = await LocalFiles.readCache(_projectsCacheFile);
    if (cached == null) throw error;
    projectsFromCache = true;
    return (jsonDecode(cached) as List<dynamic>).map((e) => Project.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// True se l'ultimo [fetchAssignedProjects] ha restituito la copia locale
  /// perché BC non era raggiungibile.
  bool projectsFromCache = false;
  static const _projectsCacheFile = 'assigned_projects.json';

  Future<List<Map<String, dynamic>>> _fetchProjectsWithTasks() async {
    final headers = await _authHeaders();
    final base = AuthService.instance.apiBaseUrl;

    final responses = await Future.wait([
      http.get(Uri.parse('$base/assignedProjects'), headers: headers),
      http.get(Uri.parse('$base/assignedJobTasks'), headers: headers),
    ]);
    for (final response in responses) {
      _throwIfNotOk(response);
    }

    final tasksByProject = <String, List<Map<String, dynamic>>>{};
    for (final e in _values(responses[1])) {
      final projectId = e['projectId'] as String? ?? '';
      tasksByProject.putIfAbsent(projectId, () => []).add(e);
    }

    return _values(responses[0]).map((e) {
      final projectId = e['id'] as String? ?? '';
      return {...e, 'tasks': tasksByProject[projectId] ?? const []};
    }).toList();
  }

  // --- Service ---

  /// Interventi assegnati al tecnico (Dispatch Board). Con BC non
  /// raggiungibile restituisce l'ultimo elenco letto ([serviceFromCache]).
  /// Note del pianificatore sulla risorsa del tecnico (0.25.0). Mai bloccante: senza l'API
  /// (BC precedente alla 1.0.0.62, server non aggiornato) nessuna nota; senza rete l'ultima copia.
  Future<List<ResourceNote>> fetchResourceNotes() async {
    const cacheFile = 'resource_notes.json';
    try {
      final headers = await _authHeaders();
      final response = await http.get(Uri.parse('${AuthService.instance.apiBaseUrl}/resourceNotes'), headers: headers);
      if (response.statusCode == 404) return const [];
      _throwIfNotOk(response);
      final rows = _values(response);
      await LocalFiles.writeCache(cacheFile, jsonEncode(rows));
      return rows.map(ResourceNote.fromJson).toList();
    } catch (_) {
      try {
        final cached = await LocalFiles.readCache(cacheFile);
        if (cached == null) return const [];
        return (jsonDecode(cached) as List<dynamic>)
            .map((e) => ResourceNote.fromJson(e as Map<String, dynamic>))
            .toList();
      } catch (_) {
        return const [];
      }
    }
  }

  Future<List<ServiceAssignment>> fetchServiceAssignments() async {
    final rows = await _getWithCache('serviceAssignments', 'service_assignments.json');
    return rows.map(ServiceAssignment.fromJson).toList();
  }

  /// Documenti per il montatore (16.12.2026): allegati dell'ufficio sugli ordini assegnati,
  /// senza il contenuto. Senza rete: l'ultimo elenco letto.
  Future<List<Map<String, dynamic>>> fetchServiceDocuments() async {
    try {
      final headers = await _authHeaders();
      final response =
          await http.get(Uri.parse('${AuthService.instance.apiBaseUrl}/serviceDocuments'), headers: headers);
      _throwIfNotOk(response);
      final rows = _values(response);
      await LocalFiles.writeCache('service_documents.json', jsonEncode(rows));
      return rows;
    } catch (e) {
      if (e is BcApiException && e.statusCode != null && e.statusCode != 404) rethrow;
      final cached = await LocalFiles.readCache('service_documents.json');
      if (cached == null) {
        // 404: BC senza la 1.0.0.56 (o server non aggiornato): nessun documento.
        if (e is BcApiException && e.statusCode == 404) return const [];
        rethrow;
      }
      return (jsonDecode(cached) as List<dynamic>).cast<Map<String, dynamic>>();
    }
  }

  /// Contenuto di un documento (byte del file).
  Future<Uint8List> fetchServiceDocumentContent(int id) async {
    final headers = await _authHeaders();
    final response = await http.get(
      Uri.parse('${AuthService.instance.apiBaseUrl}/serviceDocuments?\$filter=${Uri.encodeComponent('id eq $id')}'),
      headers: headers,
    );
    _throwIfNotOk(response);
    final rows = _values(response);
    final content = rows.isEmpty ? '' : rows.first['contentBase64'] as String? ?? '';
    if (content.isEmpty) throw BcApiException('Documento non disponibile.');
    return base64Decode(content);
  }

  Future<List<WorkType>> fetchWorkTypes() async {
    final rows = await _getWithCache('workTypes', 'work_types.json');
    return rows.map(WorkType.fromJson).toList();
  }

  Future<List<MaterialItem>> fetchMaterialItems() async {
    final rows = await _getWithCache('materialItems', 'material_items.json');
    return rows.map(MaterialItem.fromJson).toList();
  }

  /// Nome e logo della società (Informazioni società in BC) per la home,
  /// con copia locale per l'offline. Logo null se non caricato in BC.
  /// Nome, logo e colore aziendale (#RRGGBB, vuoto = predefinito) della società.
  Future<({String name, Uint8List? logo, String color})> fetchCompanyBranding() async {
    final rows = await _getWithCache('companyBranding', LocalFiles.brandingCacheName);
    if (rows.isEmpty) return (name: '', logo: null, color: '');
    final logoBase64 = rows.first['logoBase64'] as String? ?? '';
    return (
      name: rows.first['name'] as String? ?? '',
      logo: logoBase64.isEmpty ? null : base64Decode(logoBase64),
      color: rows.first['primaryColor'] as String? ?? '',
    );
  }

  /// True se l'ultima lettura Service ha usato la copia locale.
  bool serviceFromCache = false;

  Future<List<Map<String, dynamic>>> _getWithCache(String entitySet, String cacheFile) async {
    try {
      final headers = await _authHeaders();
      final response = await http.get(Uri.parse('${AuthService.instance.apiBaseUrl}/$entitySet'), headers: headers);
      _throwIfNotOk(response);
      final rows = _values(response);
      await LocalFiles.writeCache(cacheFile, jsonEncode(rows));
      serviceFromCache = false;
      return rows;
    } catch (e) {
      // Errore restituito da BC: va mostrato. Rete assente o sessione non
      // rinnovabile offline: ultima copia salvata.
      if (e is BcApiException && e.statusCode != null) rethrow;
      final cached = await LocalFiles.readCache(cacheFile);
      if (cached == null) rethrow;
      serviceFromCache = true;
      return (jsonDecode(cached) as List<dynamic>).cast<Map<String, dynamic>>();
    }
  }

  /// Invia un'azione della coda Service all'endpoint corrispondente.
  Future<void> submitServiceAction(ServiceAction action) async {
    final headers = await _authHeaders();
    final entitySet = switch (action.kind) {
      ServiceActionKind.event => 'serviceEvents',
      ServiceActionKind.hours => 'serviceHours',
      ServiceActionKind.material => 'serviceMaterials',
      ServiceActionKind.attachment => 'serviceAttachments',
      ServiceActionKind.projectReport => 'projectReports',
      ServiceActionKind.projectMaterial => 'projectReportMaterials',
      ServiceActionKind.projectAttachment => 'projectAttachments',
      ServiceActionKind.lunchBreak => 'lunchBreaks',
      ServiceActionKind.projectLabor => 'projectReportLabor',
    };
    // BC rifiuta i campi che non conosce: via quelli solo per l'app ("_…") e
    // itemLineNo per gli allegati (sono dell'ordine, non della riga).
    final body = <String, dynamic>{...action.payload}..removeWhere((key, _) => key.startsWith('_'));
    if (action.kind == ServiceActionKind.attachment) body.remove('itemLineNo');
    final isFile = action.kind == ServiceActionKind.attachment || action.kind == ServiceActionKind.projectAttachment;
    if (isFile && action.filePath != null) {
      body['fileBase64'] = base64Encode(await LocalFiles.readBytes(action.filePath!));
    }
    final response = await http.post(
      Uri.parse('${AuthService.instance.apiBaseUrl}/$entitySet'),
      headers: headers,
      body: jsonEncode(body),
    );
    _throwIfNotOk(response);
  }

  /// Timbratura Inizia/Termina (07.12.2026): POST {customApiBaseUrl}/clockPunches.
  /// BC è idempotente sul punchId per l'inizio; al termine crea la riga ore,
  /// le ore Service o la pausa pranzo.
  Future<void> submitClockEvent(ClockEvent event) async {
    final headers = await _authHeaders();
    final response = await http.post(
      Uri.parse('${AuthService.instance.apiBaseUrl}/clockPunches'),
      headers: headers,
      body: jsonEncode(event.payload),
    );
    _throwIfNotOk(response);
  }

  /// Squadra (07.12.2026): colleghi ed esterni che il caposquadra può
  /// timbrare (GET /teamMembers). La copia locale la tiene TeamService.
  Future<List<Map<String, dynamic>>> fetchTeamMembers() async {
    final headers = await _authHeaders();
    final response = await http.get(Uri.parse('${AuthService.instance.apiBaseUrl}/teamMembers'), headers: headers);
    _throwIfNotOk(response);
    return _values(response);
  }

  /// Timbrature del dipendente in BC (GET /clockPunches; BC o il server di
  /// login filtrano sul dipendente). [since]: solo da quel giorno (con il
  /// server il filtro lo mette il server e arrivano tutte).
  Future<List<Map<String, dynamic>>> fetchClockPunches({DateTime? since}) async {
    final headers = await _authHeaders();
    var url = '${AuthService.instance.apiBaseUrl}/clockPunches';
    if (since != null) url += '?\$filter=${Uri.encodeComponent('date ge ${_dateOnly(since)}')}';
    final response = await http.get(Uri.parse(url), headers: headers);
    _throwIfNotOk(response);
    return _values(response);
  }

  List<Map<String, dynamic>> _values(http.Response response) {
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return (body['value'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
  }

  /// Invia una singola timbratura a Business Central.
  /// Endpoint atteso: POST {customApiBaseUrl}/timePunches
  /// Lancia [BcApiException] in caso di errore di rete o risposta non 2xx:
  /// il chiamante (SyncService) decide se ritentare più tardi.
  Future<void> submitPunch(TimesheetPunch punch) async {
    final headers = await _authHeaders();
    final uri = Uri.parse('${AuthService.instance.apiBaseUrl}/timePunches');

    final response = await http.post(
      uri,
      headers: headers,
      body: jsonEncode(punch.toBcJson()),
    );
    _throwIfNotOk(response);
  }

  /// Invia una singola riga di ripartizione ore a Business Central.
  /// Endpoint atteso: POST {customApiBaseUrl}/timeEntries
  /// Business Central, una volta approvata la riga (vedi specifica
  /// funzionale sezione 10), si occupa internamente di propagarla sia al
  /// modulo Progetti sia a SwissSalary: l'app non parla mai direttamente
  /// con SwissSalary.
  Future<void> submitTimeEntry(TimeEntry entry) async {
    final headers = await _authHeaders();
    final uri = Uri.parse('${AuthService.instance.apiBaseUrl}/timeEntries');

    final response = await http.post(
      uri,
      headers: headers,
      body: jsonEncode(entry.toBcJson()),
    );
    _throwIfNotOk(response);
  }

  /// Legge il saldo ferie/permessi residuo dell'utente, espresso in ore
  /// (vedi specifica funzionale, sezione 8: tutto è gestito in ore, non in
  /// giorni). Endpoint atteso: GET {customApiBaseUrl}/vacationBalances
  /// Come tutte le altre API GET di questo progetto, la risposta segue la
  /// convenzione standard delle API page di Business Central: un oggetto
  /// "value" contenente un array (qui con un solo elemento, il saldo
  /// dell'utente corrente).
  Future<double> fetchVacationBalanceHours() async {
    final headers = await _authHeaders();
    final uri = Uri.parse('${AuthService.instance.apiBaseUrl}/vacationBalances');

    final response = await http.get(uri, headers: headers);
    _throwIfNotOk(response);

    final body = jsonDecode(response.body) as Map<String, dynamic>;
    final items = body['value'] as List<dynamic>? ?? [];
    if (items.isEmpty) return 0;
    final first = items.first as Map<String, dynamic>;
    return (first['balanceHours'] as num? ?? 0).toDouble();
  }

  /// Invia una richiesta di ferie o una segnalazione di assenza (malattia,
  /// infortunio) a Business Central. Endpoint atteso:
  /// POST {customApiBaseUrl}/absenceRequests
  /// Nessun flusso di approvazione è gestito da questa versione dell'app:
  /// la richiesta viene semplicemente raccolta e inviata.
  Future<void> submitAssenza(AssenzaRequest assenza) async {
    final headers = await _authHeaders();
    final uri = Uri.parse('${AuthService.instance.apiBaseUrl}/absenceRequests');

    String? attachmentBase64;
    String? attachmentFileName;
    if (assenza.attachmentPath != null) {
      attachmentBase64 = base64Encode(await LocalFiles.readBytes(assenza.attachmentPath!));
      attachmentFileName = assenza.attachmentPath!.split('/').last;
    }

    final payload = {
      'type': assenza.type.name,
      'startDate': _dateOnly(assenza.startDate),
      'endDate': _dateOnly(assenza.endDate),
      'hoursPerDay': assenza.hoursPerDay,
      if (assenza.note != null && assenza.note!.isNotEmpty) 'note': assenza.note,
      if (assenza.incidentDescription != null) 'incidentDescription': assenza.incidentDescription,
      if (assenza.incidentLocation != null) 'incidentLocation': assenza.incidentLocation,
      if (attachmentBase64 != null) 'attachmentBase64': attachmentBase64,
      if (attachmentFileName != null) 'attachmentFileName': attachmentFileName,
      if (assenza.approverResourceNo != null) 'approverResourceNo': assenza.approverResourceNo,
      'appRequestId': assenza.localId,
    };

    final response = await http.post(uri, headers: headers, body: jsonEncode(payload));
    _throwIfNotOk(response);
  }

  /// Invia una nota spesa a Business Central. Endpoint atteso:
  /// POST {customApiBaseUrl}/expenseReports
  Future<void> submitNotaSpesa(NotaSpesa nota) async {
    final headers = await _authHeaders();
    final uri = Uri.parse('${AuthService.instance.apiBaseUrl}/expenseReports');

    final receiptBase64 = base64Encode(await LocalFiles.readBytes(nota.receiptPath));

    final payload = {
      'date': _dateOnly(nota.date),
      'category': nota.category.name,
      'amountChf': nota.amountChf,
      if (nota.description != null && nota.description!.isNotEmpty) 'description': nota.description,
      if (nota.projectId != null) 'projectId': nota.projectId,
      if (nota.taskId != null) 'taskId': nota.taskId,
      'receiptBase64': receiptBase64,
      'receiptFileName': nota.receiptPath.split('/').last,
    };

    final response = await http.post(uri, headers: headers, body: jsonEncode(payload));
    _throwIfNotOk(response);
  }

  String _dateOnly(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Legge l'utente corrente e i suoi ruoli (dipendente, responsabile di
  /// cantiere, responsabile progetti). Endpoint atteso:
  /// GET {customApiBaseUrl}/me
  /// I ruoli decidono cosa mostrare in app (es. la piastrella
  /// Approvazioni): non sono mai calcolati o memorizzati lato app, solo
  /// letti da BC ad ogni avvio.
  Future<AppUser> fetchCurrentUser() async {
    final headers = await _authHeaders();
    final uri = Uri.parse('${AuthService.instance.apiBaseUrl}/me');

    final response = await http.get(uri, headers: headers);
    _throwIfNotOk(response);

    final body = jsonDecode(response.body) as Map<String, dynamic>;
    final items = body['value'] as List<dynamic>? ?? [];
    if (items.isEmpty) {
      throw BcApiException('Utente non trovato in Business Central.');
    }
    return AppUser.fromJson(items.first as Map<String, dynamic>);
  }

  /// Legge le richieste in attesa dell'approvazione dell'utente corrente
  /// (straordinario Cantieri/Acquedotti e/o lato Progetti delle ore
  /// Service, a seconda dei ruoli dell'utente — vedi specifica funzionale).
  /// Endpoint atteso: GET {customApiBaseUrl}/pendingApprovals
  /// Letta sempre live: una lista di approvazioni non aggiornata sarebbe
  /// più dannosa che utile, quindi non viene messa in coda offline.
  Future<List<ApprovalItem>> fetchPendingApprovals() async {
    final headers = await _authHeaders();
    final uri = Uri.parse('${AuthService.instance.apiBaseUrl}/pendingApprovals');

    final response = await http.get(uri, headers: headers);
    _throwIfNotOk(response);

    final body = jsonDecode(response.body) as Map<String, dynamic>;
    final items = body['value'] as List<dynamic>? ?? [];
    return items.map((e) => ApprovalItem.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// Invia la decisione (approvato/respinto) di un responsabile su un
  /// elemento in sospeso. Endpoint atteso:
  /// PATCH {customApiBaseUrl}/approvalDecisions({id})
  /// (le API di Business Central non instradano un percorso custom come
  /// POST .../pendingApprovals/{id}/decision: un'azione bound OData usa
  /// sempre la forma entitySet(key)/NomeAzione, quindi lato AL è stato
  /// esposto come aggiornamento diretto di una risorsa dedicata
  /// "approvalDecisions" — vedi SS.ApprovalDecisionApi.Page.al).
  /// `{id}` è la chiave OData "Entry No." (Integer), quindi va **senza**
  /// apici nell'URL (l'apice singolo è la convenzione OData solo per
  /// chiavi di tipo testo/Code, non per chiavi numeriche).
  /// Richiede anche l'header `If-Match`, obbligatorio per il controllo di
  /// concorrenza ottimistica delle API OData di BC su PATCH/DELETE: si usa
  /// '*' per non dover prima leggere l'ETag del record (va bene qui,
  /// dato che ogni richiesta ha un solo possibile approvatore alla volta).
  Future<void> submitApprovalDecision(ApprovalDecision decision) async {
    final headers = await _authHeaders();
    headers['If-Match'] = '*';
    final uri = Uri.parse(
      '${AuthService.instance.apiBaseUrl}/approvalDecisions(${decision.approvalItemId})',
    );

    final response = await http.patch(uri, headers: headers, body: jsonEncode(decision.toBcJson()));
    _throwIfNotOk(response);
  }

  /// Responsabili tra cui scegliere chi approva le ferie (copia locale per
  /// l'offline).
  Future<List<VacationApprover>> fetchVacationApprovers() async {
    final rows = await _getWithCache('vacationApprovers', 'vacation_approvers.json');
    return rows
        .map((r) => VacationApprover(r['id'] as String? ?? '', r['name'] as String? ?? ''))
        .where((a) => a.id.isNotEmpty)
        .toList();
  }

  /// Stato in BC delle richieste del dipendente, per id della richiesta nell'app.
  Future<Map<String, VacationStatus>> fetchAbsenceStatuses() async {
    final headers = await _authHeaders();
    final response = await http.get(Uri.parse('${AuthService.instance.apiBaseUrl}/absenceStatuses'), headers: headers);
    _throwIfNotOk(response);
    final rows = (jsonDecode(response.body)['value'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    return {
      for (final r in rows)
        if ((r['appRequestId'] as String? ?? '').isNotEmpty)
          r['appRequestId'] as String: VacationStatus(
            r['approvalStatus'] as String? ?? 'none',
            r['decisionComment'] as String? ?? '',
          ),
    };
  }

  /// Ferie in attesa dell'utente corrente (primo o secondo approvatore).
  Future<List<VacationApprovalItem>> fetchVacationApprovals() async {
    final headers = await _authHeaders();
    final response =
        await http.get(Uri.parse('${AuthService.instance.apiBaseUrl}/vacationApprovals'), headers: headers);
    _throwIfNotOk(response);
    final rows = (jsonDecode(response.body)['value'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    return rows.map(VacationApprovalItem.fromJson).toList();
  }

  /// Approva o rifiuta delle ferie (commento obbligatorio per rifiutare).
  Future<void> submitVacationDecision(int id, {required bool approved, String comment = ''}) async {
    final headers = await _authHeaders();
    headers['If-Match'] = '*';
    final response = await http.patch(
      Uri.parse('${AuthService.instance.apiBaseUrl}/vacationDecisions($id)'),
      headers: headers,
      body: jsonEncode({'decision': approved ? 'approved' : 'rejected', 'comment': comment}),
    );
    _throwIfNotOk(response);
  }

  void _throwIfNotOk(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw BcApiException(
        'Errore Business Central: ${_readableError(response)}',
        statusCode: response.statusCode,
      );
    }
  }

  /// Solo il testo dell'errore (09.12.2026): BC risponde {"error":{"code","message"}} con in
  /// coda "CorrelationId: …"; il server di login {"error":"…"}. Altrimenti il corpo, accorciato.
  static String _readableError(http.Response response) {
    String? text;
    try {
      final error = (jsonDecode(response.body) as Map<String, dynamic>)['error'];
      text = error is Map ? error['message'] as String? : error as String?;
    } catch (_) {
      text = null;
    }
    text = (text ?? response.body).replaceAll(RegExp(r'\s*CorrelationId:.*$', dotAll: true), '').trim();
    if (text.isEmpty) return 'codice ${response.statusCode}';
    return text.length > 300 ? '${text.substring(0, 300)}…' : text;
  }
}

class BcApiException implements Exception {
  final String message;

  /// Codice HTTP della risposta di BC; null se l'errore è dell'app (es.
  /// sessione scaduta e token non rinnovabile senza rete).
  final int? statusCode;
  BcApiException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

class VacationApprover {
  final String id; // Nr. risorsa
  final String name;
  const VacationApprover(this.id, this.name);
}

/// Stato di approvazione in BC: none, pendingFirst, pendingSecond, approved, rejected.
class VacationStatus {
  final String approval;
  final String comment;
  const VacationStatus(this.approval, this.comment);

  bool get isPending => approval == 'pendingFirst' || approval == 'pendingSecond';
  bool get isApproved => approval == 'approved';
  bool get isRejected => approval == 'rejected';
}

class VacationApprovalItem {
  final int id;
  final String employeeName;
  final DateTime startDate;
  final DateTime endDate;
  final double hoursPerDay;
  final String note;
  final int level;

  const VacationApprovalItem({
    required this.id,
    required this.employeeName,
    required this.startDate,
    required this.endDate,
    required this.hoursPerDay,
    required this.note,
    required this.level,
  });

  factory VacationApprovalItem.fromJson(Map<String, dynamic> j) => VacationApprovalItem(
        id: (j['id'] as num).toInt(),
        employeeName: j['employeeName'] as String? ?? '',
        startDate: DateTime.parse(j['startDate'] as String),
        endDate: DateTime.parse(j['endDate'] as String),
        hoursPerDay: (j['hoursPerDay'] as num? ?? 0).toDouble(),
        note: j['note'] as String? ?? '',
        level: (j['level'] as num? ?? 1).toInt(),
      );
}
