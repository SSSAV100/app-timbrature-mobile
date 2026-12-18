import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../core/day_parts.dart';
import '../core/local_files.dart';
import '../core/work_time.dart';
import '../models/clock_punch.dart';
import 'local_db_service.dart';
import 'location_service.dart';
import 'notification_service.dart';
import 'bc_api_service.dart';
import 'sync_service.dart';
import 'team_service.dart';

/// Regole della timbratura (`me.clockRules`, "12:30|17:30|1").
class ClockRules {
  /// Chiusura automatica del mattino.
  final TimeOfDay morningClose;

  /// Chiusura automatica del pomeriggio (23:59 se iniziato dopo).
  final TimeOfDay afternoonClose;

  /// Ore minime di pausa pranzo: la pausa si chiude da sola dopo queste ore.
  final double lunchMinHours;

  const ClockRules({
    this.morningClose = const TimeOfDay(hour: 12, minute: 30),
    this.afternoonClose = const TimeOfDay(hour: 17, minute: 30),
    this.lunchMinHours = 1,
  });

  static ClockRules parse(String? raw) {
    final parts = (raw ?? '').split('|');
    if (parts.length != 3) return const ClockRules();
    final morning = WorkTime.parse(parts[0].trim());
    final afternoon = WorkTime.parse(parts[1].trim());
    final lunch = double.tryParse(parts[2].trim().replaceAll(',', '.'));
    if (morning == null || afternoon == null || lunch == null) return const ClockRules();
    return ClockRules(morningClose: morning, afternoonClose: afternoon, lunchMinHours: lunch);
  }
}

/// Timbratura Inizia/Termina (richiesta del cliente, 07.12.2026, `me.clockMode`):
/// mattino, pausa e pomeriggio si timbrano con Inizia e Termina invece di
/// scrivere il Dalle-Alle. Tutto si salva prima sul telefono (clock_punches)
/// e gli eventi vanno in coda verso BC (POST /clockPunches, vedi SyncService).
/// Una sola timbratura aperta alla volta.
class ClockService {
  ClockService._();

  static const _modeCache = 'clock_mode.txt';
  static const _rulesCache = 'clock_rules.txt';
  static const _uuid = Uuid();

  /// Opzione della Setup di BC (o della copia locale: vale anche offline).
  static bool enabled = false;
  static ClockRules rules = const ClockRules();

  /// Aumenta a ogni cambio delle timbrature: home e schermate si aggiornano.
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  static Future<void> loadCached() async {
    try {
      enabled = (await LocalFiles.readCache(_modeCache)) == '1';
      rules = ClockRules.parse(await LocalFiles.readCache(_rulesCache));
    } catch (_) {}
  }

  static Future<void> update(bool clockMode, String? clockRules) async {
    enabled = clockMode;
    rules = ClockRules.parse(clockRules);
    try {
      await LocalFiles.writeCache(_modeCache, clockMode ? '1' : '0');
      await LocalFiles.writeCache(_rulesCache, clockRules ?? '');
    } catch (_) {}
    changes.value++;
  }

  static DateTime _at(DateTime day, TimeOfDay t) => DateTime(day.year, day.month, day.day, t.hour, t.minute);

  /// Chiusura automatica del mattino nel giorno di [now].
  static DateTime morningCloseOn(DateTime now) => _at(now, rules.morningClose);

  /// Ora oltre la quale la timbratura si chiude da sola: mattino → chiusura
  /// del mattino; pomeriggio → chiusura del pomeriggio (23:59 se iniziato
  /// dopo); pausa → inizio + ore minime di pausa. Mai oltre le 23:59 del
  /// giorno di inizio, mai prima dell'inizio.
  static DateTime limitFor(ClockPunch p) {
    final endOfDay = DateTime(p.startAt.year, p.startAt.month, p.startAt.day, 23, 59);
    DateTime limit;
    if (p.isPause) {
      limit = p.startAt.add(Duration(minutes: (rules.lunchMinHours * 60).round()));
    } else if (p.dayPart == DayPart.mattino) {
      limit = _at(p.startAt, rules.morningClose);
    } else {
      final afternoon = _at(p.startAt, rules.afternoonClose);
      limit = p.startAt.isBefore(afternoon) ? afternoon : endOfDay;
    }
    if (limit.isAfter(endOfDay)) limit = endOfDay;
    if (limit.isBefore(p.startAt)) limit = p.startAt;
    return limit;
  }

  /// Timbratura aperta di chi usa il telefono (non dei membri della squadra).
  static Future<ClockPunch?> openPunch() async {
    final open = (await LocalDbService.instance.getOpenClockPunches()).where((p) => p.isMine).toList();
    return open.isEmpty ? null : open.last;
  }

  /// Squadra: timbrature aperte dei membri sul telefono del caposquadra.
  static Future<List<ClockPunch>> openMemberPunches() async =>
      (await LocalDbService.instance.getOpenClockPunches()).where((p) => p.isMember).toList();

  /// Timbrature di chi usa il telefono nel giorno (ore, controlli della giornata).
  static Future<List<ClockPunch>> punchesFor(DateTime day) async =>
      (await LocalDbService.instance.getClockPunchesForDate(day)).where((p) => p.isMine).toList();

  /// Tutte le timbrature del giorno, comprese quelle dei membri della squadra.
  static Future<List<ClockPunch>> allPunchesFor(DateTime day) => LocalDbService.instance.getClockPunchesForDate(day);

  /// Motivo per cui non si può iniziare (timbratura aperta dal caposquadra), null = si può.
  static Future<String?> blockedByLeader() async {
    final open = await openPunch();
    if (open == null || !open.fromLeader) return null;
    return 'Il caposquadra ${TeamService.nameFor(open.leaderNo!)} ha aperto una timbratura per te: '
        'premi Termina prima di iniziare un altro lavoro.';
  }

  /// Ore di lavoro timbrate nel giorno (le aperte fino ad ora), per la home.
  static Future<double> workedHours(DateTime day) async {
    final punches = await punchesFor(day);
    return punches.where((p) => !p.isPause).fold<double>(0, (sum, p) => sum + p.hours());
  }

  /// C'è lavoro del mattino oggi (timbrato o inserito a mano).
  static Future<bool> _hasMorningWork(DateTime day, List<ClockPunch> punches) async {
    if (punches.any((p) => !p.isPause && p.dayPart == DayPart.mattino)) return true;
    final plan = await DayPlan.load(day);
    return plan.slots.any((s) => s.part == DayPart.mattino);
  }

  static Future<bool> _hasPause(DateTime day, List<ClockPunch> punches) async {
    if (punches.any((p) => p.isPause)) return true;
    return (await DayPlan.load(day)).lunch != null;
  }


  /// Motivo per cui il pomeriggio non può iniziare (null = si può).
  static Future<String?> checkAfternoonStart(DateTime now) async {
    final punches = await punchesFor(now);
    if (await _hasMorningWork(now, punches) && !await _hasPause(now, punches)) {
      return 'Prima timbra la pausa pranzo.';
    }
    return null;
  }

  /// Parte della giornata per un Inizia senza scelta (dal dettaglio
  /// intervento): mattino prima della chiusura del mattino e se la pausa
  /// non c'è ancora stata, altrimenti pomeriggio.
  static Future<DayPart> automaticPart(DateTime now) async {
    final punches = await punchesFor(now);
    final over = await morningOver(now) ||
        punches.any((p) => p.dayPart == DayPart.mattino && p.status == ClockStatus.autoClosed);
    return over ? DayPart.pomeriggio : DayPart.mattino;
  }

  /// La pausa pranzo sta tra mattino e pomeriggio: senza lavoro di mattino oggi non serve
  /// (11.12.2026). Null = si può iniziare, altrimenti il motivo.
  static Future<String?> pauseBlockedReason(DateTime now) async {
    final punches = await punchesFor(now);
    if (await _hasPause(now, punches)) return 'La pausa pranzo di oggi è già timbrata.';
    if (!await _hasMorningWork(now, punches)) return 'Senza ore di mattino la pausa pranzo non serve.';
    // Non prima dell'inizio della finestra della pausa della Setup (12:00): BC la manderebbe
    // in approvazione come "Da verificare" (17.12.2026).
    final earliest = DayRules.current.lunchEarliestStart;
    if (now.isBefore(_at(now, earliest))) {
      return 'La pausa pranzo si può iniziare dalle ${earliest.hour.toString().padLeft(2, '0')}:'
          '${earliest.minute.toString().padLeft(2, '0')}.';
    }
    return null;
  }

  /// Non si può più iniziare il mattino: chiusura del mattino passata, pausa pranzo già fatta,
  /// oppure (11.12.2026) nessun lavoro di mattino e già l'ora di inizio del pomeriggio della
  /// Setup (13:00): chi comincia la giornata alle 14:00 lavora di pomeriggio. Chi ha iniziato
  /// il mattino resta nel mattino (conta l'Inizia).
  static Future<bool> morningOver(DateTime now) async {
    final punches = await punchesFor(now);
    if (!now.isBefore(morningCloseOn(now))) return true;
    if (await _hasPause(now, punches)) return true;
    return !now.isBefore(_at(now, DayRules.current.afternoonEarliestStart)) && !await _hasMorningWork(now, punches);
  }

  /// Ultimo bersaglio di lavoro timbrato oggi (per preselezionarlo).
  static Future<ClockTarget?> lastWorkTarget(DateTime now) async {
    final punches = (await punchesFor(now)).where((p) => !p.isPause).toList();
    return punches.isEmpty ? null : punches.last.target;
  }

  // Orari di creazione strettamente crescenti: la coda si invia in ordine.
  static DateTime _lastQueued = DateTime.fromMillisecondsSinceEpoch(0);
  static DateTime _nextQueueTime() {
    final now = DateTime.now();
    _lastQueued = now.isAfter(_lastQueued) ? now : _lastQueued.add(const Duration(milliseconds: 1));
    return _lastQueued;
  }

  static Map<String, dynamic> _payload(
    ClockPunch p,
    String action,
    DateTime at, {
    GpsFix? fix,
    double? hoursService,
    bool autoClosed = false,
    String? note,
  }) {
    final t = p.target;
    return {
      'punchId': p.punchId,
      'punchAction': action,
      'source': p.source.name,
      'dayPart': p.dayPart?.name ?? 'none',
      if (t.source == ClockSource.progetti) ...{
        'projectId': t.projectId,
        if (t.taskId != null) 'taskId': t.taskId,
      },
      if (t.source == ClockSource.service) ...{
        'orderNo': t.orderNo,
        'itemLineNo': t.itemLineNo,
      },
      'date': DateFormat('yyyy-MM-dd').format(at),
      'punchTime': DateFormat('HH:mm:ss').format(at),
      'occurredAt': at.toUtc().toIso8601String(),
      if (note != null && note.isNotEmpty) 'note': note,
      if (hoursService != null && hoursService > 0) 'hoursService': hoursService,
      ...?fix?.toBcJson(),
      if (autoClosed) 'autoClosed': true,
      // Squadra: per chi è la timbratura (niente = per chi chiama).
      if (p.memberNo != null) 'memberNo': p.memberNo,
      if (p.externalResourceNo != null) 'externalResourceNo': p.externalResourceNo,
      if (p.teamId != null) 'teamId': p.teamId,
    };
  }

  static Future<void> _queue(ClockPunch p, Map<String, dynamic> payload) =>
      LocalDbService.instance.saveClockEvent(ClockEvent(
        localId: _uuid.v4(),
        createdAt: _nextQueueTime(),
        punchId: p.punchId,
        payload: payload,
      ));

  /// Inizia: chiude prima l'eventuale timbratura aperta allo stesso momento,
  /// poi apre la nuova e programma le notifiche. Restituisce la timbratura.
  /// Caposquadra: lo stesso per ogni membro della squadra di oggi (gli
  /// esterni non timbrano la pausa: il loro lavoro si chiude e basta).
  static Future<ClockPunch> start({
    required ClockTarget target,
    required DayPart? dayPart,
    required GpsFix fix,
    DateTime? at,
  }) async {
    final now = at ?? DateTime.now();
    final leader = TeamService.isLeader;
    // La squadra timbra solo sugli interventi (richiesta del cliente, 18.12.2026): su un
    // progetto timbra solo il caposquadra. La pausa vale per la squadra solo se in quel
    // momento la squadra stava lavorando (cioè su un intervento).
    final membersWorking = leader && (await openMemberPunches()).isNotEmpty;
    final teamWork = target.source == ClockSource.service || (target.source == ClockSource.pausa && membersWorking);
    final open = await openPunch();
    if (open != null) await _close(open, now, fix: fix, sync: false);
    final team = leader && teamWork ? await TeamService.todayTeam() : const <TeamMember>[];
    final punch = ClockPunch(
      punchId: _uuid.v4(),
      target: target,
      dayPart: target.source == ClockSource.pausa ? null : dayPart,
      startAt: now,
      teamId: team.isEmpty ? null : _uuid.v4(),
    );
    await LocalDbService.instance.saveClockPunch(punch);
    await _queue(punch, _payload(punch, 'start', now, fix: fix));
    if (target.source == ClockSource.service && target.orderNo != null) {
      await NotificationService.cancelServiceReminders(target.orderNo!, target.itemLineNo ?? 0);
    }
    await NotificationService.scheduleForOpenPunch(
      isPause: punch.isPause,
      start: now,
      autoClose: limitFor(punch),
    );
    if (leader) {
      for (final m in await openMemberPunches()) {
        await _close(m, now, fix: fix, sync: false);
      }
      for (final member in team) {
        await _startMember(member, punch, now, fix);
      }
    }
    changes.value++;
    SyncService.instance.syncAll();
    return punch;
  }

  /// Timbratura di un membro sullo stesso lavoro (o pausa) di [leaderPunch].
  /// Niente per un esterno in pausa.
  static Future<void> _startMember(TeamMember member, ClockPunch leaderPunch, DateTime at, GpsFix fix) async {
    if (member.external && leaderPunch.isPause) return;
    final punch = ClockPunch(
      punchId: _uuid.v4(),
      target: leaderPunch.target,
      dayPart: leaderPunch.dayPart,
      startAt: at,
      memberNo: member.external ? null : member.memberNo,
      externalResourceNo: member.external ? member.memberNo : null,
      memberName: member.displayName,
      teamId: leaderPunch.teamId ?? _uuid.v4(),
    );
    await LocalDbService.instance.saveClockPunch(punch);
    await _queue(punch, _payload(punch, 'start', at, fix: fix));
  }

  /// Caposquadra: cambia la squadra di oggi. Chi entra mentre il
  /// caposquadra lavora (o è in pausa) inizia ora sullo stesso lavoro; chi
  /// esce termina ora.
  static Future<void> changeTeam(List<TeamMember> team, {GpsFix? fix}) async {
    await TeamService.saveTodayTeam(team);
    final now = DateTime.now();
    final keys = team.map((m) => m.key).toSet();
    var touched = false;
    for (final p in await openMemberPunches()) {
      if (!keys.contains(p.personKey)) {
        await _close(p, now, fix: fix, sync: false);
        touched = true;
      }
    }
    final open = await openPunch();
    // Chi entra in squadra mentre si lavora inizia solo se è un intervento (18.12.2026).
    if (open != null && !open.fromLeader && open.source == ClockSource.service) {
      final running = (await openMemberPunches()).map((p) => p.personKey).toSet();
      for (final m in team) {
        if (running.contains(m.key)) continue;
        await _startMember(m, open, now, fix ?? GpsFix.none);
        touched = true;
      }
    }
    changes.value++;
    if (touched) SyncService.instance.syncAll();
  }

  /// "Termina ora" di un membro: solo lui, che esce dalla squadra di oggi.
  static Future<void> endMember(ClockPunch punch, {required GpsFix fix}) async {
    await TeamService.removeFromToday(punch.personKey);
    await _close(punch, DateTime.now(), fix: fix);
  }

  /// Termina / Fine pausa. [hoursService]: ore da fatturare indicate dal
  /// tecnico per questo segmento (solo Service; null o 0 = durata).
  /// Caposquadra: termina anche le timbrature aperte dei membri, senza ore
  /// da fatturare (BC usa le loro ore timbrate).
  static Future<void> end(ClockPunch punch, {required GpsFix fix, DateTime? at, double? hoursService}) async {
    final now = at ?? DateTime.now();
    if (punch.isMine && !punch.fromLeader && TeamService.isLeader) {
      await _close(punch, now, fix: fix, hoursService: hoursService, sync: false);
      for (final m in await openMemberPunches()) {
        await _close(m, now, fix: fix, sync: false);
      }
      SyncService.instance.syncAll();
      return;
    }
    await _close(punch, now, fix: fix, hoursService: hoursService);
  }

  static Future<void> _close(
    ClockPunch punch,
    DateTime at, {
    GpsFix? fix,
    double? hoursService,
    bool autoClosed = false,
    bool sync = true,
  }) async {
    punch.endAt = at.isBefore(punch.startAt) ? punch.startAt : at;
    punch.status = autoClosed ? ClockStatus.autoClosed : ClockStatus.closed;
    await LocalDbService.instance.saveClockPunch(punch);
    await _queue(
        punch, _payload(punch, 'end', punch.endAt!, fix: fix, hoursService: hoursService, autoClosed: autoClosed));
    // Le notifiche sono solo per la timbratura di chi usa il telefono.
    if (punch.isMine) await NotificationService.cancelOpenPunch();
    changes.value++;
    if (sync) SyncService.instance.syncAll();
  }

  /// Chiusura automatica sul telefono: ogni timbratura aperta oltre il suo
  /// limite (o di un giorno precedente) si chiude all'ora limite e va in coda
  /// un Termina con autoClosed. BC fa lo stesso ogni 15 minuti: se arrivano
  /// tutti e due va bene. Vale anche per le timbrature dei membri della
  /// squadra e per quelle aperte dal caposquadra, ognuna con il suo limite.
  /// Restituisce le timbrature chiuse ora.
  static Future<List<ClockPunch>> autoCloseExpired() async {
    final now = DateTime.now();
    final closed = <ClockPunch>[];
    for (final p in await LocalDbService.instance.getOpenClockPunches()) {
      final limit = limitFor(p);
      final previousDay = DateFormat('yyyy-MM-dd').format(p.startAt) != DateFormat('yyyy-MM-dd').format(now);
      if (now.isAfter(limit) || previousDay) {
        await _close(p, limit, autoClosed: true, sync: false);
        closed.add(p);
      }
    }
    if (closed.isNotEmpty) SyncService.instance.syncAll();
    return closed;
  }

  /// Toglie una timbratura non ancora arrivata in BC (es. rifiutata).
  static Future<void> delete(ClockPunch punch) async {
    if (punch.isOpen && punch.isMine) await NotificationService.cancelOpenPunch();
    await LocalDbService.instance.deleteClockPunch(punch.punchId);
    changes.value++;
  }

  /// Testo dell'avviso per una timbratura chiusa automaticamente.
  static String autoClosedText(ClockPunch p) {
    final time = DateFormat('HH:mm').format(p.endAt ?? limitFor(p));
    final who = p.isMember ? '${p.memberName ?? p.memberNo ?? p.externalResourceNo}: ' : '';
    if (p.isPause) return '${who}Pausa chiusa automaticamente alle $time.';
    final part = p.dayPart == DayPart.mattino ? 'del mattino' : 'del pomeriggio';
    if (p.isMember) return '${who}timbratura $part chiusa automaticamente alle $time: le ore vanno in approvazione.';
    return 'Timbratura $part chiusa automaticamente alle $time: le ore vanno in approvazione, avvisa il tuo responsabile.';
  }

  // --- Squadra: timbrature aperte dal caposquadra (telefono del collega) ---

  static bool _refreshing = false;

  /// Legge da BC le timbrature del dipendente: quelle aperte dal caposquadra
  /// e non ancora sul telefono si salvano qui (si possono solo terminare);
  /// quelle già qui e chiuse in BC (dal caposquadra o in automatico) si
  /// chiudono anche qui, senza nuovo Termina. Senza rete non fa niente.
  static Future<void> refreshFromLeader() async {
    if (!enabled || _refreshing) return;
    _refreshing = true;
    try {
      final now = DateTime.now();
      final since = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 1));
      final List<Map<String, dynamic>> rows;
      try {
        rows = await BcApiService.instance.fetchClockPunches(since: since);
      } catch (_) {
        return;
      }
      var changed = false;
      final byId = <String, Map<String, dynamic>>{
        for (final r in rows)
          if ((r['punchId'] as String? ?? '').isNotEmpty) (r['punchId'] as String).toLowerCase(): r,
      };

      // Già sul telefono, aperte qui ma chiuse in BC.
      for (final local in await LocalDbService.instance.getOpenClockPunches()) {
        if (!local.fromLeader) continue;
        final row = byId[local.punchId.toLowerCase()];
        final status = row?['status'] as String?;
        if (row == null || status == null || status == 'open') continue;
        local.status = status == 'autoClosed' ? ClockStatus.autoClosed : ClockStatus.closed;
        final end = _parseTime(local.startAt, row['endTime'] as String?);
        local.endAt = end == null || end.isBefore(local.startAt) ? now : end;
        await LocalDbService.instance.saveClockPunch(local);
        await NotificationService.cancelOpenPunch();
        changed = true;
      }

      // Nuove, aperte dal caposquadra.
      for (final row in rows) {
        final leader = (row['teamLeaderNo'] as String? ?? '').trim();
        final punchId = row['punchId'] as String? ?? '';
        if (leader.isEmpty || punchId.isEmpty || row['status'] != 'open') continue;
        if ((row['externalResourceNo'] as String? ?? '').isNotEmpty) continue;
        if (await LocalDbService.instance.getClockPunch(punchId) != null) continue;
        final punch = _fromBcRow(row, leader);
        if (punch == null) continue;
        // Una timbratura mia ancora aperta: BC l'ha chiusa all'Inizia del caposquadra.
        final mine = await openPunch();
        if (mine != null && !mine.fromLeader && mine.startAt.isBefore(punch.startAt)) {
          await _close(mine, punch.startAt, sync: false);
        }
        await LocalDbService.instance.saveClockPunch(punch);
        await NotificationService.scheduleForOpenPunch(
          isPause: punch.isPause,
          start: punch.startAt,
          autoClose: limitFor(punch),
        );
        changed = true;
      }
      if (changed) changes.value++;
    } finally {
      _refreshing = false;
    }
  }

  static ClockPunch? _fromBcRow(Map<String, dynamic> row, String leader) {
    final date = DateTime.tryParse(row['date'] as String? ?? '');
    if (date == null) return null;
    final start = _parseTime(date, row['startTime'] as String?);
    if (start == null) return null;
    final ClockSource source;
    try {
      source = ClockSource.values.byName(row['source'] as String? ?? '');
    } catch (_) {
      return null;
    }
    final projectId = (row['projectId'] as String? ?? '').trim();
    final taskId = (row['taskId'] as String? ?? '').trim();
    final orderNo = (row['orderNo'] as String? ?? '').trim();
    final itemLineNo = (row['itemLineNo'] as num?)?.toInt();
    final label = switch (source) {
      ClockSource.progetti => [projectId, taskId].where((e) => e.isNotEmpty).join(' · '),
      ClockSource.service => 'Ordine $orderNo',
      ClockSource.pausa => 'Pausa',
    };
    final teamId = (row['teamId'] as String? ?? '').trim();
    return ClockPunch(
      punchId: row['punchId'] as String,
      target: ClockTarget(
        source: source,
        projectId: projectId.isEmpty ? null : projectId,
        taskId: taskId.isEmpty ? null : taskId,
        orderNo: orderNo.isEmpty ? null : orderNo,
        itemLineNo: itemLineNo,
        label: label,
      ),
      dayPart: source == ClockSource.pausa ? null : DayPart.fromName(row['dayPart'] as String?),
      startAt: start,
      teamId: teamId.isEmpty || teamId == '00000000-0000-0000-0000-000000000000' ? null : teamId,
      leaderNo: leader,
    );
  }

  /// "07:30:00" / "07:30:00.000" sul giorno [day]; null se manca o è 00:00:00 vuoto.
  static DateTime? _parseTime(DateTime day, String? raw) {
    final m = RegExp(r'^(\d{1,2}):(\d{2})(?::(\d{2}))?').firstMatch(raw ?? '');
    if (m == null) return null;
    return DateTime(day.year, day.month, day.day, int.parse(m.group(1)!), int.parse(m.group(2)!),
        int.parse(m.group(3) ?? '0'));
  }
}
