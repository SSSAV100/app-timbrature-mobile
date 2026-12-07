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
import 'sync_service.dart';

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

  static Future<ClockPunch?> openPunch() async {
    final open = await LocalDbService.instance.getOpenClockPunches();
    return open.isEmpty ? null : open.last;
  }

  static Future<List<ClockPunch>> punchesFor(DateTime day) => LocalDbService.instance.getClockPunchesForDate(day);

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
    final morningOver = !now.isBefore(morningCloseOn(now)) ||
        punches.any((p) => p.dayPart == DayPart.mattino && p.status == ClockStatus.autoClosed) ||
        await _hasPause(now, punches);
    return morningOver ? DayPart.pomeriggio : DayPart.mattino;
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
  static Future<ClockPunch> start({
    required ClockTarget target,
    required DayPart? dayPart,
    required GpsFix fix,
    DateTime? at,
  }) async {
    final now = at ?? DateTime.now();
    final open = await openPunch();
    if (open != null) await _close(open, now, fix: fix, sync: false);
    final punch = ClockPunch(
      punchId: _uuid.v4(),
      target: target,
      dayPart: target.source == ClockSource.pausa ? null : dayPart,
      startAt: now,
    );
    await LocalDbService.instance.saveClockPunch(punch);
    await _queue(punch, _payload(punch, 'start', now, fix: fix));
    await NotificationService.scheduleForOpenPunch(
      isPause: punch.isPause,
      start: now,
      autoClose: limitFor(punch),
    );
    changes.value++;
    SyncService.instance.syncAll();
    return punch;
  }

  /// Termina / Fine pausa. [hoursService]: ore da fatturare indicate dal
  /// tecnico per questo segmento (solo Service; null o 0 = durata).
  static Future<void> end(ClockPunch punch, {required GpsFix fix, DateTime? at, double? hoursService}) =>
      _close(punch, at ?? DateTime.now(), fix: fix, hoursService: hoursService);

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
    await NotificationService.cancelOpenPunch();
    changes.value++;
    if (sync) SyncService.instance.syncAll();
  }

  /// Chiusura automatica sul telefono: ogni timbratura aperta oltre il suo
  /// limite (o di un giorno precedente) si chiude all'ora limite e va in coda
  /// un Termina con autoClosed. BC fa lo stesso ogni 15 minuti: se arrivano
  /// tutti e due va bene. Restituisce le timbrature chiuse ora.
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
    if (punch.isOpen) await NotificationService.cancelOpenPunch();
    await LocalDbService.instance.deleteClockPunch(punch.punchId);
    changes.value++;
  }

  /// Testo dell'avviso per una timbratura chiusa automaticamente.
  static String autoClosedText(ClockPunch p) {
    final time = DateFormat('HH:mm').format(p.endAt ?? limitFor(p));
    if (p.isPause) return 'Pausa chiusa automaticamente alle $time.';
    final part = p.dayPart == DayPart.mattino ? 'del mattino' : 'del pomeriggio';
    return 'Timbratura $part chiusa automaticamente alle $time: le ore vanno in approvazione, avvisa il tuo responsabile.';
  }
}
