import 'dart:async';

import 'package:flutter/material.dart';
import 'app_sheet.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../core/day_parts.dart';
import '../core/gps_guard.dart';
import '../core/theme.dart';
import '../models/app_user.dart';
import '../models/clock_punch.dart';
import '../models/project.dart';
import '../models/project_task.dart';
import '../models/service_action.dart';
import '../models/service_assignment.dart';
import '../models/timesheet_entry.dart' show SyncStatus;
import '../screens/service_detail_screen.dart';
import '../services/bc_api_service.dart';
import '../services/clock_service.dart';
import '../services/local_db_service.dart';
import '../services/location_service.dart';
import '../services/team_service.dart';
import 'big_button.dart';
import 'sync_status_dot.dart';

final _hm = DateFormat('HH:mm');

/// Azioni della timbratura Inizia/Termina con i controlli e i messaggi per
/// l'utente (GPS, pausa pranzo, chiusure automatiche). Usate dalla home e
/// dal dettaglio intervento.
class ClockActions {
  ClockActions._();

  /// Chiude le timbrature scadute e, se ce ne sono, lo dice all'utente.
  static Future<void> runAutoClose(BuildContext context) async {
    final closed = await ClockService.autoCloseExpired();
    if (closed.isEmpty || !context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Timbratura chiusa automaticamente'),
        content: Text(closed.map(ClockService.autoClosedText).join('\n\n')),
        actions: [TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('OK'))],
      ),
    );
  }

  static void _snack(BuildContext context, String text) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// Inizia mattino / pomeriggio dalla home: scelta di commessa o intervento.
  /// Collega con una timbratura aperta dal caposquadra: niente Inizia
  /// (niente sovrapposizioni). True = bloccato, con il messaggio.
  static Future<bool> _blocked(BuildContext context) async {
    final reason = await ClockService.blockedByLeader();
    if (reason == null) return false;
    if (context.mounted) _snack(context, reason);
    return true;
  }

  static Future<void> startWork(BuildContext context, DayPart part) async {
    await runAutoClose(context);
    if (!context.mounted || await _blocked(context) || !context.mounted) return;
    final now = DateTime.now();
    if (part == DayPart.mattino && !now.isBefore(ClockService.morningCloseOn(now))) {
      _snack(context, 'Il mattino si chiude alle ${_hm.format(ClockService.morningCloseOn(now))}: inizia il pomeriggio.');
      return;
    }
    // Dopo la pausa pranzo, o senza mattino dopo l'inizio del pomeriggio, è pomeriggio (11.12.2026).
    if (part == DayPart.mattino && await ClockService.morningOver(now)) {
      if (context.mounted) _snack(context, 'A quest\'ora inizia il pomeriggio.');
      return;
    }
    if (part == DayPart.pomeriggio) {
      final error = await ClockService.checkAfternoonStart(now);
      if (error != null) {
        if (context.mounted) _snack(context, error);
        return;
      }
    }
    if (!context.mounted) return;
    final choice = await ClockTargetSheet.open(context, part);
    if (choice == null || !context.mounted) return;
    final fix = await GpsGuard.captureForPunch(context);
    if (fix == null) return;
    final at = DateTime.now();
    if (choice.assignment != null) await queueServiceStart(choice.assignment!, fix, at);
    await ClockService.start(target: choice.target, dayPart: part, fix: fix, at: at);
  }

  /// Inizia dal dettaglio intervento: parte della giornata automatica.
  /// [fix] già rilevato dal chiamante. False se non si può iniziare.
  static Future<bool> startService(BuildContext context, ServiceAssignment a, GpsFix fix) async {
    await runAutoClose(context);
    if (!context.mounted || await _blocked(context)) return false;
    final now = DateTime.now();
    final open = await ClockService.openPunch();
    if (open != null && open.isPause) {
      if (context.mounted) _snack(context, 'Prima chiudi la pausa con Fine pausa.');
      return false;
    }
    final part = await ClockService.automaticPart(now);
    if (part == DayPart.pomeriggio) {
      final error = await ClockService.checkAfternoonStart(now);
      if (error != null) {
        if (context.mounted) _snack(context, error);
        return false;
      }
    }
    await ClockService.start(target: serviceTarget(a), dayPart: part, fix: fix, at: now);
    return true;
  }

  static ClockTarget serviceTarget(ServiceAssignment a) => ClockTarget(
        source: ClockSource.service,
        orderNo: a.orderNo,
        itemLineNo: a.itemLineNo,
        label: [a.orderNo, if (a.customerName.isNotEmpty) a.customerName].join(' · '),
      );

  /// L'evento "start" dell'intervento (serviceEvents), come il pulsante
  /// Inizia di sempre, se l'intervento non è già in corso.
  static Future<void> queueServiceStart(ServiceAssignment a, GpsFix fix, DateTime at) async {
    final actions = await LocalDbService.instance.getServiceActionsFor(a.orderNo, a.itemLineNo);
    final state = ServiceAction.effectiveState(a.state, actions, day: a.allocationDate);
    if (state != ServiceState.toDo && state != ServiceState.reschedule) return;
    await LocalDbService.instance.saveServiceAction(ServiceAction(
      localId: const Uuid().v4(),
      createdAt: at,
      kind: ServiceActionKind.event,
      orderNo: a.orderNo,
      itemLineNo: a.itemLineNo,
      payload: {
        'orderNo': a.orderNo,
        'itemLineNo': a.itemLineNo,
        'eventType': 'start',
        'occurredAt': at.toUtc().toIso8601String(),
        'effectiveDate': DateFormat('yyyy-MM-dd').format(at),
        'effectiveTime': DateFormat('HH:mm:00').format(at),
        ...fix.toBcJson(),
      },
    ));
  }

  /// Inizia pausa: chiude il lavoro aperto allo stesso momento.
  static Future<void> startPause(BuildContext context) async {
    await runAutoClose(context);
    if (!context.mounted || await _blocked(context) || !context.mounted) return;
    // Una sola pausa al giorno: in BC una nuova pausa sostituisce la prima (11.12.2026).
    // Senza mattino la pausa non serve.
    final pauseBlocked = await ClockService.pauseBlockedReason(DateTime.now());
    if (pauseBlocked != null) {
      if (context.mounted) _snack(context, pauseBlocked);
      return;
    }
    if (!context.mounted) return;
    final fix = await GpsGuard.captureForPunch(context);
    if (fix == null) return;
    await ClockService.start(target: ClockTarget.pause, dayPart: null, fix: fix);
  }

  /// Termina / Fine pausa della timbratura aperta.
  static Future<void> endOpen(BuildContext context) async {
    await runAutoClose(context);
    final open = await ClockService.openPunch();
    if (open == null || !context.mounted) return;
    // Su un intervento il Termina chiude anche l'intervento: finito (rapporto e firma) o da
    // riprogrammare, come nel dettaglio (11.12.2026). Non per il collega che termina la
    // timbratura aperta dal caposquadra: l'intervento lo chiude il caposquadra.
    if (open.source == ClockSource.service && !open.fromLeader && open.target.orderNo != null) {
      await _closeService(context, open);
      return;
    }
    final fix = await GpsGuard.captureForPunch(context);
    if (fix == null) return;
    await ClockService.end(open, fix: fix);
  }

  static Future<void> _closeService(BuildContext context, ClockPunch open) async {
    final choice = await showAppSheet<ServiceCloseAction>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Com\'è andato l\'intervento?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              if (open.target.label.isNotEmpty)
                Text(open.target.label, style: const TextStyle(fontSize: 13, color: AppColors.textSecondary)),
              const SizedBox(height: 16),
              BigButton(
                onPressed: () => Navigator.of(sheetContext).pop(ServiceCloseAction.finish),
                icon: Icons.check_circle_outline,
                label: 'Intervento finito',
                color: AppColors.success,
              ),
              const SizedBox(height: 10),
              BigButton(
                onPressed: () => Navigator.of(sheetContext).pop(ServiceCloseAction.reschedule),
                icon: Icons.event_repeat,
                label: 'Termina e riprogramma',
                color: AppColors.danger,
              ),
              const SizedBox(height: 6),
              TextButton(onPressed: () => Navigator.of(sheetContext).pop(), child: const Text('Annulla')),
            ],
          ),
        ),
      ),
    );
    if (choice == null || !context.mounted) return;
    // L'appuntamento dell'intervento (anche offline, dall'ultimo elenco letto): prima quello di oggi.
    ServiceAssignment? assignment;
    try {
      final all = (await BcApiService.instance.fetchServiceAssignments())
          .where((a) => a.orderNo == open.target.orderNo && a.itemLineNo == open.target.itemLineNo)
          .toList();
      final day = DateTime(open.startAt.year, open.startAt.month, open.startAt.day);
      assignment = all.where((a) => a.allocationDate == day).firstOrNull ?? all.firstOrNull;
    } catch (_) {}
    if (!context.mounted) return;
    if (assignment == null) {
      _snack(context, 'Intervento non trovato: aprilo da Interventi e chiudilo da lì.');
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ServiceDetailScreen(assignment: assignment!, then: choice),
    ));
  }

  /// Squadra: "Termina ora" di un solo membro.
  static Future<void> endMember(BuildContext context, ClockPunch punch) async {
    final fix = await GpsGuard.captureForPunch(context);
    if (fix == null) return;
    await ClockService.endMember(punch, fix: fix);
  }

  /// Squadra: scelta dei membri. Se cambia qualcuno mentre si lavora, chi
  /// entra inizia ora e chi esce termina ora (con il punto GPS).
  static Future<void> editTeam(BuildContext context) async {
    final current = await TeamService.todayTeam();
    if (!context.mounted) return;
    final team = await TeamPickerSheet.open(context, current);
    if (team == null || !context.mounted) return;
    final open = await ClockService.openPunch();
    final running = await ClockService.openMemberPunches();
    final keys = team.map((m) => m.key).toSet();
    final punchesChange = running.any((p) => !keys.contains(p.personKey)) ||
        (open != null && team.any((m) => !running.any((p) => p.personKey == m.key)));
    GpsFix? fix;
    if (punchesChange) {
      if (!context.mounted) return;
      fix = await GpsGuard.captureForPunch(context);
      if (fix == null) return;
    }
    await ClockService.changeTeam(team, fix: fix);
  }
}

/// Riquadro "Timbratura" della home (con `me.clockMode`): Inizia mattino /
/// pomeriggio / pausa, la timbratura in corso con Termina, l'avviso delle
/// chiusure automatiche di oggi. Controlla le scadenze all'apertura, al
/// ritorno nell'app e ogni minuto.
class ClockCard extends StatefulWidget {
  const ClockCard({super.key});

  @override
  State<ClockCard> createState() => _ClockCardState();
}

class _ClockCardState extends State<ClockCard> with WidgetsBindingObserver {
  ClockPunch? _open;
  List<ClockPunch> _today = [];

  /// Squadra (caposquadra): membri scelti oggi e loro timbrature aperte.
  List<TeamMember> _team = [];
  List<ClockPunch> _memberOpen = [];

  /// Chiusure automatiche di oggi dei membri della squadra.
  List<ClockPunch> _memberAutoClosed = [];
  bool _morningOver = false;
  bool _pauseBlocked = false;
  Timer? _timer;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ClockService.changes.addListener(_load);
    TeamService.changes.addListener(_load);
    WidgetsBinding.instance.addPostFrameCallback((_) => _check(refresh: true));
    _timer = Timer.periodic(const Duration(minutes: 1), (_) {
      // Solo con la home in primo piano.
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) _check();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ClockService.changes.removeListener(_load);
    TeamService.changes.removeListener(_load);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check(refresh: true);
  }

  /// [refresh]: rilegge anche da BC le timbrature aperte dal caposquadra
  /// (apertura della home e ritorno nell'app).
  Future<void> _check({bool refresh = false}) async {
    if (!mounted) return;
    // In parallelo: se arriva qualcosa, ClockService.changes ricarica la scheda.
    if (refresh) ClockService.refreshFromLeader();
    await ClockActions.runAutoClose(context);
    await _load();
  }

  Future<void> _load() async {
    final now = DateTime.now();
    final open = await ClockService.openPunch();
    final today = await ClockService.punchesFor(now);
    final leader = TeamService.isLeader;
    final team = leader ? await TeamService.todayTeam() : <TeamMember>[];
    final memberOpen = await ClockService.openMemberPunches();
    final morningOver = await ClockService.morningOver(now);
    final pauseBlocked = await ClockService.pauseBlockedReason(now) != null;
    final memberAutoClosed = (await ClockService.allPunchesFor(now))
        .where((p) => p.isMember && p.status == ClockStatus.autoClosed)
        .toList();
    if (mounted) {
      setState(() {
        _open = open;
        _today = today;
        _team = team;
        _memberOpen = memberOpen;
        _memberAutoClosed = memberAutoClosed;
        _morningOver = morningOver;
        _pauseBlocked = pauseBlocked;
      });
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final open = _open;
    final morningClose = ClockService.morningCloseOn(now);
    final autoClosed = _today.where((p) => p.status == ClockStatus.autoClosed).toList();

    final Widget body;
    if (open != null && open.fromLeader) {
      // Collega: timbratura aperta dal caposquadra, si può solo terminare.
      final target = open.isPause ? 'pausa' : (open.target.label.isEmpty ? open.source.label : open.target.label);
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${open.partLabel} in corso dalle ${_hm.format(open.startAt)}',
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          ),
          Text(
            'Timbratura aperta dal caposquadra ${TeamService.nameFor(open.leaderNo!)} su $target',
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 10),
          BigButton(
            onPressed: _busy ? null : () => _run(() => ClockActions.endOpen(context)),
            icon: Icons.stop_circle_outlined,
            label: 'Termina',
            color: AppColors.danger,
          ),
        ],
      );
    } else if (open == null) {
      // Mattino finito: chiusura del mattino passata, pausa pranzo già fatta o, senza mattino,
      // già l'ora di inizio del pomeriggio (ClockService.morningOver, calcolato in _load).
      final morningOver = _morningOver || !now.isBefore(morningClose) || _today.any((p) => p.isPause);
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _today.isEmpty ? 'Nessuna timbratura aperta.' : 'Nessuna timbratura aperta. Oggi: ${_summary()}',
            style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: BigButton(
                onPressed: _busy || morningOver
                    ? null
                    : () => _run(() => ClockActions.startWork(context, DayPart.mattino)),
                icon: Icons.wb_sunny_outlined,
                label: 'Inizia mattino',
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: BigButton(
                onPressed: _busy ? null : () => _run(() => ClockActions.startWork(context, DayPart.pomeriggio)),
                icon: Icons.wb_twilight,
                label: 'Inizia pomeriggio',
              ),
            ),
          ]),
          const SizedBox(height: 10),
          BigButton(
            onPressed: _busy || _pauseBlocked ? null : () => _run(() => ClockActions.startPause(context)),
            icon: Icons.restaurant_outlined,
            label: 'Inizia pausa',
            secondary: true,
          ),
        ],
      );
    } else if (open.isPause) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Pausa dalle ${_hm.format(open.startAt)}',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          BigButton(
            onPressed: _busy ? null : () => _run(() => ClockActions.endOpen(context)),
            icon: Icons.stop_circle_outlined,
            label: 'Fine pausa',
          ),
        ],
      );
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${open.partLabel} in corso dalle ${_hm.format(open.startAt)}',
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          ),
          if (open.target.label.isNotEmpty)
            Text(open.target.label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: AppColors.textSecondary)),
          const SizedBox(height: 10),
          BigButton(
            onPressed: _busy ? null : () => _run(() => ClockActions.endOpen(context)),
            icon: Icons.stop_circle_outlined,
            label: 'Termina',
            color: AppColors.danger,
          ),
          const SizedBox(height: 10),
          BigButton(
            onPressed: _busy || _pauseBlocked ? null : () => _run(() => ClockActions.startPause(context)),
            icon: Icons.restaurant_outlined,
            label: 'Inizia pausa',
            secondary: true,
          ),
        ],
      );
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.primary.withValues(alpha: 0.35), width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Icon(open == null ? Icons.timer_outlined : Icons.timer, size: 20, color: AppColors.primary),
            const SizedBox(width: 8),
            Text('Timbratura',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.primary)),
          ]),
          const SizedBox(height: 8),
          body,
          // Squadra solo sugli interventi (18.12.2026): nascosta mentre si lavora su un progetto
          // (o in pausa senza la squadra); visibile prima di iniziare, per sceglierla.
          if (_memberOpen.isNotEmpty ||
              (TeamService.isLeader && (open == null || open.source == ClockSource.service))) ...[
            const SizedBox(height: 12),
            _buildTeam(),
          ],
          for (final p in [...autoClosed, ..._memberAutoClosed]) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.orange.shade50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.orange.shade300),
              ),
              child: Text(
                ClockService.autoClosedText(p),
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.orange.shade900),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Squadra: chi c'è oggi, Modifica, e le timbrature aperte dei membri
  /// con "Termina ora".
  Widget _buildTeam() {
    final names = _team.map((m) => m.displayName).join(', ');
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            const Icon(Icons.groups_outlined, size: 18, color: AppColors.textSecondary),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                _open == null
                    ? (_team.isEmpty ? 'Squadra per gli interventi: solo tu' : 'Squadra per gli interventi: $names')
                    : (_team.isEmpty ? 'Squadra: solo tu' : 'Squadra: $names'),
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
            if (TeamService.isLeader)
              TextButton(
                onPressed: _busy ? null : () => _run(() => ClockActions.editTeam(context)),
                child: const Text('Squadra'),
              ),
          ]),
          for (final p in _memberOpen)
            Row(children: [
              const SizedBox(width: 24),
              Expanded(
                child: Text(
                  '${p.memberName ?? p.memberNo ?? p.externalResourceNo}'
                  '${p.isExternal ? ' (esterno)' : ''} · ${p.partLabel.toLowerCase()} dalle ${_hm.format(p.startAt)}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                ),
              ),
              TextButton(
                onPressed: _busy ? null : () => _run(() => ClockActions.endMember(context, p)),
                style: TextButton.styleFrom(foregroundColor: AppColors.danger),
                child: const Text('Termina ora'),
              ),
            ]),
          if (TeamService.isLeader && _team.any((m) => m.external))
            const Padding(
              padding: EdgeInsets.only(left: 24, top: 2),
              child: Text('Gli esterni non timbrano la pausa: all\'Inizia pausa il loro lavoro si chiude.',
                  style: TextStyle(fontSize: 11, color: AppColors.textSecondary)),
            ),
        ],
      ),
    );
  }

  /// "Mattino 07:00–12:00, Pausa 12:00–13:00".
  String _summary() => _today
      .where((p) => p.endAt != null)
      .map((p) => '${p.partLabel} ${_hm.format(p.startAt)}–${_hm.format(p.endAt!)}')
      .join(', ');
}

/// Squadra: scelta dei colleghi e, a parte, degli esterni.
class TeamPickerSheet extends StatefulWidget {
  final List<TeamMember> selected;
  const TeamPickerSheet({super.key, required this.selected});

  static Future<List<TeamMember>?> open(BuildContext context, List<TeamMember> selected) =>
      showAppSheet<List<TeamMember>>(
        context: context,
        isScrollControlled: true,
        backgroundColor: AppColors.surface,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
        builder: (_) => TeamPickerSheet(selected: selected),
      );

  @override
  State<TeamPickerSheet> createState() => _TeamPickerSheetState();
}

class _TeamPickerSheetState extends State<TeamPickerSheet> {
  bool _loading = true;
  List<TeamMember> _all = [];
  late final Set<String> _keys = widget.selected.map((m) => m.key).toSet();

  @override
  void initState() {
    super.initState();
    _all = TeamService.selectable;
    _loading = _all.isEmpty;
    TeamService.refreshMembers().then((list) {
      if (mounted) {
        setState(() {
          _all = list;
          _loading = false;
        });
      }
    });
  }

  Widget _tile(TeamMember m) => CheckboxListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        value: _keys.contains(m.key),
        title: Text(m.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(m.memberNo, style: const TextStyle(fontSize: 11)),
        onChanged: (v) => setState(() => v == true ? _keys.add(m.key) : _keys.remove(m.key)),
      );

  @override
  Widget build(BuildContext context) {
    final internals = _all.where((m) => !m.external).toList();
    final externals = _all.where((m) => m.external).toList();
    // Anche chi era stato scelto ma non c'è più nell'elenco (copia locale vecchia).
    final known = _all.map((m) => m.key).toSet();
    final missing = widget.selected.where((m) => !known.contains(m.key)).toList();
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.8),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Squadra di oggi', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              const Text(
                'Solo per gli interventi: Inizia, Termina e pausa valgono per tutta la squadra. Sui progetti '
                'timbri solo tu. Chi aggiungi mentre lavori su un intervento inizia ora.',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
              const SizedBox(height: 8),
              Flexible(
                child: _loading
                    ? const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
                    : ListView(
                        shrinkWrap: true,
                        children: [
                          if (internals.isEmpty && externals.isEmpty)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 12),
                              child: Text('Nessun collega disponibile: verifica la connessione.',
                                  style: TextStyle(fontSize: 13, color: Colors.orange)),
                            ),
                          if (internals.isNotEmpty) ...[
                            const Text('Colleghi', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                            for (final m in internals) _tile(m),
                          ],
                          if (externals.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            const Text('Esterni', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                            for (final m in externals) _tile(m),
                          ],
                          for (final m in missing) _tile(m),
                        ],
                      ),
              ),
              const SizedBox(height: 8),
              ElevatedButton.icon(
                onPressed: () {
                  final all = [..._all, ...missing];
                  Navigator.of(context).pop(all.where((m) => _keys.contains(m.key)).toList());
                },
                icon: const Icon(Icons.check),
                label: Text(_keys.isEmpty ? 'Solo io' : 'Conferma (${_keys.length})'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Scelta fatta nel pannello Inizia: commessa/attività o intervento.
class ClockTargetChoice {
  final ClockTarget target;
  final ServiceAssignment? assignment;
  const ClockTargetChoice(this.target, [this.assignment]);
}

/// Pannello "Su cosa lavori?" dell'Inizia: Progetto (commessa + attività) o,
/// con il modulo Service, Intervento di oggi. Preseleziona l'ultimo usato oggi.
class ClockTargetSheet extends StatefulWidget {
  final DayPart part;
  const ClockTargetSheet({super.key, required this.part});

  static Future<ClockTargetChoice?> open(BuildContext context, DayPart part) => showAppSheet<ClockTargetChoice>(
        context: context,
        isScrollControlled: true,
        backgroundColor: AppColors.surface,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
        builder: (_) => ClockTargetSheet(part: part),
      );

  @override
  State<ClockTargetSheet> createState() => _ClockTargetSheetState();
}

class _ClockTargetSheetState extends State<ClockTargetSheet> {
  bool _loading = true;
  String? _error;
  ClockSource _source = ClockSource.progetti;
  List<Project> _projects = [];
  List<ServiceAssignment> _assignments = [];
  Project? _project;
  ProjectTask? _task;
  ServiceAssignment? _assignment;

  bool get _hasService => AppUser.current?.hasServiceModule == true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final last = await ClockService.lastWorkTarget(DateTime.now());
    try {
      _projects = await BcApiService.instance.fetchAssignedProjects();
    } catch (_) {
      _projects = [];
    }
    if (_hasService) {
      try {
        final now = DateTime.now();
        _assignments = (await BcApiService.instance.fetchServiceAssignments())
            .where((a) =>
                a.allocationDate.year == now.year &&
                a.allocationDate.month == now.month &&
                a.allocationDate.day == now.day &&
                a.state != ServiceState.finished)
            .toList();
      } catch (_) {
        _assignments = [];
      }
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (last?.source == ClockSource.service && _hasService) {
        _source = ClockSource.service;
        _assignment = _assignments
            .where((a) => a.orderNo == last!.orderNo && a.itemLineNo == last.itemLineNo)
            .firstOrNull;
      }
      final lastProject = last?.source == ClockSource.progetti
          ? _projects.where((p) => p.id == last!.projectId).firstOrNull
          : null;
      _selectProject(lastProject ?? _projects.firstOrNull);
      if (lastProject != null) {
        _task = lastProject.tasks.where((t) => t.id == last!.taskId).firstOrNull ?? _task;
      }
    });
  }

  // Con una sola attività registrabile la si preseleziona.
  void _selectProject(Project? project) {
    _project = project;
    final tasks = project?.tasks ?? const [];
    _task = tasks.length == 1 ? tasks.first : null;
  }

  void _confirm() {
    if (_source == ClockSource.service) {
      final a = _assignment;
      if (a == null) {
        setState(() => _error = 'Scegli l\'intervento.');
        return;
      }
      Navigator.of(context).pop(ClockTargetChoice(ClockActions.serviceTarget(a), a));
      return;
    }
    if (_project == null) {
      setState(() => _error = 'Scegli il progetto.');
      return;
    }
    if (_task == null) {
      setState(() => _error = _project!.tasks.isEmpty
          ? 'Questo progetto non ha attività su cui registrare ore: contatta l\'ufficio.'
          : 'Seleziona l\'attività del progetto.');
      return;
    }
    Navigator.of(context).pop(ClockTargetChoice(ClockTarget(
      source: ClockSource.progetti,
      projectId: _project!.id,
      taskId: _task!.id,
      label: '${_project!.description} · ${_task!.id} ${_task!.description}',
    )));
  }

  @override
  Widget build(BuildContext context) {
    final tasks = _project?.tasks ?? const <ProjectTask>[];
    return Padding(
      padding: EdgeInsets.only(left: 20, right: 20, top: 20, bottom: MediaQuery.of(context).viewInsets.bottom + 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Inizia ${widget.part.label.toLowerCase()}',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            const Text('Su cosa lavori?', style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
            const SizedBox(height: 12),
            if (_loading)
              const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
            else ...[
              if (_hasService) ...[
                SegmentedButton<ClockSource>(
                  segments: const [
                    ButtonSegment(value: ClockSource.progetti, label: Text('Progetto'), icon: Icon(Icons.work_outline)),
                    ButtonSegment(
                        value: ClockSource.service, label: Text('Intervento'), icon: Icon(Icons.build_outlined)),
                  ],
                  selected: {_source},
                  onSelectionChanged: (s) => setState(() {
                    _source = s.first;
                    _error = null;
                  }),
                ),
                const SizedBox(height: 12),
              ],
              if (_source == ClockSource.progetti) ...[
                if (_projects.isEmpty)
                  const Text('Nessun progetto disponibile: aggiorna la home e riprova.',
                      style: TextStyle(fontSize: 13, color: Colors.orange))
                else ...[
                  DropdownButtonFormField<Project>(
                    initialValue: _project,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Progetto/cantiere'),
                    items: _projects
                        .map((p) => DropdownMenuItem(
                            value: p, child: Text(p.description, overflow: TextOverflow.ellipsis)))
                        .toList(),
                    onChanged: (p) => setState(() {
                      _selectProject(p);
                      _error = null;
                    }),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<ProjectTask>(
                    key: ValueKey(_project?.id),
                    initialValue: _task,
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
                    onChanged: (t) => setState(() {
                      _task = t;
                      _error = null;
                    }),
                  ),
                ],
              ] else ...[
                if (_assignments.isEmpty)
                  const Text('Nessun intervento da fare oggi.', style: TextStyle(fontSize: 13, color: Colors.orange))
                else
                  for (final a in _assignments)
                    Card(
                      margin: const EdgeInsets.only(bottom: 6),
                      color: identical(a, _assignment) ? AppColors.accentBg : null,
                      child: ListTile(
                        dense: true,
                        leading: Icon(
                          identical(a, _assignment) ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                          color: AppColors.primary,
                        ),
                        title: Text(a.customerName.isEmpty ? a.orderNo : a.customerName,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          [a.orderNo, if (a.plannedTimeRange != null) a.plannedTimeRange!, a.orderDescription]
                              .where((e) => e.isNotEmpty)
                              .join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => setState(() {
                          _assignment = a;
                          _error = null;
                        }),
                      ),
                    ),
              ],
              const SizedBox(height: 16),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(_error!, style: TextStyle(fontSize: 13, color: AppColors.danger)),
                ),
              ElevatedButton.icon(
                onPressed: _confirm,
                icon: const Icon(Icons.play_arrow),
                label: const Text('Inizia'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Timbrature di un giorno con lo stato di invio a BC (Ore progetti).
class ClockPunchList extends StatefulWidget {
  final DateTime date;
  const ClockPunchList({super.key, required this.date});

  @override
  State<ClockPunchList> createState() => _ClockPunchListState();
}

class _ClockPunchListState extends State<ClockPunchList> {
  List<(ClockPunch, List<ClockEvent>)> _rows = [];

  @override
  void initState() {
    super.initState();
    ClockService.changes.addListener(_load);
    _load();
  }

  @override
  void didUpdateWidget(ClockPunchList old) {
    super.didUpdateWidget(old);
    if (old.date != widget.date) _load();
  }

  @override
  void dispose() {
    ClockService.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    // Anche le timbrature dei membri della squadra (caposquadra), per vederne l'invio.
    final punches = await ClockService.allPunchesFor(widget.date);
    final rows = <(ClockPunch, List<ClockEvent>)>[];
    for (final p in punches) {
      rows.add((p, await LocalDbService.instance.getClockEventsFor(p.punchId)));
    }
    if (mounted) setState(() => _rows = rows);
  }

  @override
  Widget build(BuildContext context) {
    if (_rows.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Text('Nessuna timbratura in questo giorno.', style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
      );
    }
    return Column(
      children: [
        for (final (punch, events) in _rows) _tile(punch, events),
      ],
    );
  }

  Widget _tile(ClockPunch p, List<ClockEvent> events) {
    final failed = events.where((e) => e.status == SyncStatus.failed).firstOrNull;
    final status = failed != null
        ? SyncStatus.failed
        : events.isNotEmpty && events.every((e) => e.status == SyncStatus.synced)
            ? SyncStatus.synced
            : SyncStatus.pending;
    final nothingSent = events.every((e) => e.status != SyncStatus.synced);
    final range = p.endAt == null
        ? 'dalle ${_hm.format(p.startAt)}, in corso'
        : '${_hm.format(p.startAt)}–${_hm.format(p.endAt!)} · ${p.hours().toStringAsFixed(2)} h';
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.status == ClockStatus.autoClosed ? Colors.orange.shade300 : AppColors.border),
      ),
      child: Row(
        children: [
          SyncStatusDot(status: status),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (p.isMember)
                  Text('${p.memberName ?? p.memberNo ?? p.externalResourceNo}${p.isExternal ? ' (esterno)' : ''}',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.primary)),
                if (p.fromLeader)
                  Text('Aperta dal caposquadra ${TeamService.nameFor(p.leaderNo!)}',
                      style: const TextStyle(fontSize: 11, color: AppColors.textSecondary)),
                Text('${p.partLabel} $range', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
                if (!p.isPause && p.target.label.isNotEmpty)
                  Text(p.target.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                if (p.status == ClockStatus.autoClosed)
                  Text('Chiusa automaticamente: va in approvazione',
                      style: TextStyle(fontSize: 11, color: Colors.orange.shade900)),
                if (failed?.errorMessage != null)
                  Text(failed!.errorMessage!,
                      maxLines: 6,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: AppColors.danger)),
              ],
            ),
          ),
          // Solo ciò che non è ancora arrivato in BC si può togliere.
          if (nothingSent && failed != null)
            IconButton(
              icon: const Icon(Icons.close, size: 18, color: AppColors.textSecondary),
              onPressed: () async {
                await ClockService.delete(p);
                await _load();
              },
            ),
        ],
      ),
    );
  }
}
