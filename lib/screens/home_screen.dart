import 'dart:async';
import 'dart:developer' as developer;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/config.dart';
import '../core/day_parts.dart';
import '../core/gps_guard.dart';
import '../core/local_files.dart';
import '../core/theme.dart';
import '../models/app_user.dart';
import '../models/service_action.dart';
import '../models/service_assignment.dart';
import '../services/auth_service.dart';
import '../services/bc_api_service.dart';
import '../services/clock_service.dart';
import '../services/team_service.dart';
import '../services/local_db_service.dart';
import '../services/notification_service.dart';
import '../services/permission_service.dart';
import '../services/sync_service.dart';
import '../widgets/clock_card.dart';
import '../widgets/module_tile.dart';
import '../widgets/tablet_frame.dart';
import 'approvals_screen.dart';
import 'ferie_assenze_screen.dart';
import 'login_screen.dart';
import 'note_spese_screen.dart';
import 'project_report_screen.dart';
import 'ore_progetti_screen.dart';
import 'permissions_screen.dart';
import '../services/service_documents.dart';
import '../services/service_reminders.dart';
import '../services/update_service.dart';
import '../widgets/update_banner.dart';
import 'service_detail_screen.dart';
import 'service_list_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;

  /// Stato della lettura dei cantieri: offline o errore di BC.
  String? _loadError;

  /// Errore nella lettura del profilo (GET /me): senza profilo mancano nome,
  /// Approvazioni e Interventi, quindi va detto invece di mostrare solo "...".
  String? _userError;

  AppUser? _currentUser;

  // Intestazione e riepilogo del giorno.
  String _companyName = '';
  Uint8List? _companyLogo;
  double _hoursToday = 0;
  int? _servicesToday;
  double? _vacationHours;
  ServiceAssignment? _nextService;

  /// Interventi iniziati e non terminati (né finiti né riprogrammati), senza timbratura aperta.
  List<ServiceAssignment> _unfinished = [];
  bool _nextServiceLoaded = false;
  int? _pendingApprovalsCount;

  /// Permessi del telefono (posizione, fotocamera), per l'avviso in home.
  PermissionsState? _permissions;

  static bool _notificationsAsked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Timbratura Inizia/Termina: le ore di oggi cambiano a ogni Inizia/Termina.
    ClockService.changes.addListener(_loadTodaySummary);
    NotificationService.pendingService.addListener(_openPendingService);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openPendingService());
    _checkPermissions(atStartup: true);
    _loadProjects();
    _loadCurrentUser();
    _loadBranding();
    _loadTodaySummary();
    _loadVacation();
    UpdateService.check(force: true);

    // Ogni volta che la connessione torna disponibile, invia quanto
    // registrato offline (vedi SyncService).
    _connectivitySub = Connectivity().onConnectivityChanged.listen((result) {
      if (!result.contains(ConnectivityResult.none)) {
        SyncService.instance.syncAll();
      }
    });
    SyncService.instance.syncAll();
  }

  /// Tocco su un promemoria "Inizia": apre l'intervento (dagli interventi in memoria,
  /// anche senza rete).
  Future<void> _openPendingService() async {
    final key = NotificationService.pendingService.value;
    if (key == null || !mounted) return;
    NotificationService.pendingService.value = null;
    try {
      final list = await BcApiService.instance.fetchServiceAssignments();
      final a = list.where((x) => NotificationService.serviceKey(x.orderNo, x.itemLineNo) == key).firstOrNull;
      if (a == null || !mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ServiceDetailScreen(assignment: a)));
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkPermissions();
      UpdateService.check();
    }
  }

  /// Con "GPS obbligatorio": all'avvio, se manca qualcosa, la schermata
  /// Permessi (una volta per avvio); sempre l'avviso in home.
  Future<void> _checkPermissions({bool atStartup = false}) async {
    final state = await PermissionService.check();
    if (!mounted) return;
    setState(() => _permissions = state);
    final missing = (GpsGuard.required && !state.allOk) ||
        (ClockService.enabled && !state.notificationsGranted) ||
        (AppUser.current?.hasServiceModule == true && !state.exactAlarmsGranted);
    if (atStartup && missing && !PermissionsScreen.shownThisSession) {
      PermissionsScreen.shownThisSession = true;
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const PermissionsScreen(atStartup: true)),
      );
      if (mounted) _checkPermissions();
    }
  }

  /// Tablet in orizzontale: la home può usare tutta la larghezza (TabletFrame).
  Route<dynamic>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    TabletFrame.setWideRoute(_route);
  }

  @override
  void dispose() {
    TabletFrame.clearWideRoute(_route);
    WidgetsBinding.instance.removeObserver(this);
    ClockService.changes.removeListener(_loadTodaySummary);
    NotificationService.pendingService.removeListener(_openPendingService);
    _connectivitySub?.cancel();
    super.dispose();
  }

  /// Legge l'utente corrente e i suoi ruoli da Business Central. Se l'utente
  /// ha un ruolo di approvatore, legge anche il numero di richieste in
  /// sospeso, per mostrare il badge sulla piastrella Approvazioni. Se la
  /// richiesta fallisce (es. offline al primo avvio), la piastrella
  /// Approvazioni resta semplicemente nascosta: non è un errore bloccante,
  /// e i ruoli vengono ricontrollati ad ogni apertura dell'app.
  Future<void> _signOut() async {
    await SyncService.instance.syncAll();
    final unsent = await LocalDbService.instance.listUnsent();
    if (!mounted) return;
    if (unsent.isNotEmpty) {
      // Avviso con l'elenco (e l'errore di BC) e "Esci comunque" con seconda conferma
      // (09.12.2026): una registrazione rifiutata da BC non deve bloccare per sempre l'uscita.
      final leave = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Dati non ancora inviati'),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(
              shrinkWrap: true,
              children: [
                Text(
                  unsent.length == 1
                      ? 'Questa registrazione non è ancora arrivata in Business Central:'
                      : 'Queste ${unsent.length} registrazioni non sono ancora arrivate in Business Central:',
                ),
                const SizedBox(height: 12),
                for (final item in unsent)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(item.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                        Text(
                          item.error ?? 'In attesa di rete',
                          style: TextStyle(color: item.error != null ? Theme.of(ctx).colorScheme.error : null),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 4),
                const Text(
                  'Collegati alla rete e attendi l\'invio, oppure correggi o elimina quelle in errore. '
                  'Se esci adesso andranno perse.',
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              style: TextButton.styleFrom(foregroundColor: Theme.of(ctx).colorScheme.error),
              child: const Text('Esci comunque'),
            ),
            FilledButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Resta')),
          ],
        ),
      );
      if (leave != true || !mounted) return;
      final sure = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Perdere i dati?'),
          content: Text(
            unsent.length == 1
                ? 'La registrazione non inviata verrà cancellata dal telefono e non arriverà mai in Business Central.'
                : 'Le ${unsent.length} registrazioni non inviate verranno cancellate dal telefono e non arriveranno mai in Business Central.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Annulla')),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
              child: const Text('Esci e perdi i dati'),
            ),
          ],
        ),
      );
      if (sure != true || !mounted) return;
      await _finishSignOut();
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Uscire?'),
        content: const Text('Per rientrare servirà di nuovo il login.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Esci')),
        ],
      ),
    );
    if (confirm != true) return;
    await _finishSignOut();
  }

  Future<void> _finishSignOut() async {
    await AuthService.instance.signOut();
    await NotificationService.cancelOpenPunch();
    await NotificationService.scheduleServiceReminders(const []);
    await LocalDbService.instance.clearAll();
    await LocalFiles.clearCache();
    TeamService.reset();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (_) => false,
    );
  }

  Future<void> _loadCurrentUser() async {
    try {
      final user = await BcApiService.instance.fetchCurrentUser();
      DayRules.current = DayRules.parse(user.dayRules) ?? const DayRules();
      AppUser.current = user;
      final gpsWasRequired = GpsGuard.required;
      await GpsGuard.update(user.gpsRequired);
      // Timbratura Inizia/Termina (Setup di BC): copia locale per l'offline.
      await ClockService.update(user.clockMode, user.clockRules);
      // Squadra (07.12.2026): caposquadra e colleghi, copia locale per l'offline.
      await TeamService.update(user.canClockForOthers, user.employeeId);
      if (TeamService.isLeader) TeamService.refreshMembers().then((_) => ClockService.changes.value++);
      // Collega: timbrature aperte dal caposquadra (anche nomi dei capisquadra).
      if (user.clockMode) {
        if (TeamService.members.isEmpty) TeamService.refreshMembers();
        ClockService.refreshFromLeader();
      }
      // Notifiche dei promemoria: chieste una volta per avvio.
      if (user.clockMode && !_notificationsAsked) {
        _notificationsAsked = true;
        if (!await NotificationService.isGranted()) await NotificationService.requestPermission();
      }
      // Primo login o opzione appena accesa in BC: controlla subito i permessi.
      if (!mounted) return;
      if (user.gpsRequired && !gpsWasRequired) _checkPermissions(atStartup: true);
      setState(() {
        _currentUser = user;
        _userError = null;
      });
      _loadTodaySummary();
      if (user.showsApprovals) {
        final results = await Future.wait([
          BcApiService.instance.fetchPendingApprovals().then((l) => l.length).catchError((_) => 0),
          BcApiService.instance.fetchVacationApprovals().then((l) => l.length).catchError((_) => 0),
        ]);
        setState(() => _pendingApprovalsCount = results[0] + results[1]);
      }
    } catch (e, stackTrace) {
      developer.log('fetchCurrentUser fallita', name: 'HomeScreen', error: e, stackTrace: stackTrace);
      // Senza profilo le piastrelle Approvazioni e Interventi restano nascoste.
      if (mounted) {
        setState(() => _userError = e is BcApiException
            ? 'Profilo non letto da Business Central: $e'
            : 'Profilo non disponibile: verifica la connessione o rifai il login.');
      }
    }
  }

  Future<void> _loadBranding() async {
    try {
      final branding = await BcApiService.instance.fetchCompanyBranding();
      // Colore del cliente (o predefinito se la Setup non lo ha): ridisegna il tema.
      AppColors.applyCompanyColor(branding.color);
      if (mounted) {
        setState(() {
          _companyName = branding.name;
          _companyLogo = branding.logo;
        });
      }
    } catch (e) {
      developer.log('fetchCompanyBranding fallita', name: 'HomeScreen', error: e);
    }
  }

  /// Ore inserite oggi (dal telefono) e interventi di oggi ancora da chiudere.
  Future<void> _loadVacation() async {
    try {
      final hours = await BcApiService.instance.fetchVacationBalanceHours();
      if (mounted) setState(() => _vacationHours = hours);
    } catch (_) {
      // Senza rete il riquadro mostra "–".
    }
  }

  Future<void> _loadTodaySummary() async {
    // Totale della giornata: ore di progetto più ore stipendio Service.
    final entries = await LocalDbService.instance.getTimeEntriesForDate(DateTime.now());
    final serviceHours = await LocalDbService.instance.getServiceSalaryHoursForDate(DateTime.now());
    // Timbratura Inizia/Termina: ore timbrate oggi (l'aperta fino ad ora).
    final clockHours = await ClockService.workedHours(DateTime.now());
    if (mounted) {
      setState(() => _hoursToday = entries.fold(serviceHours + clockHours, (sum, e) => sum + e.hoursWorked));
    }
    if (_currentUser?.hasServiceModule != true) return;
    try {
      final now = DateTime.now();
      final assignments = await BcApiService.instance.fetchServiceAssignments();
      unawaited(ServiceReminders.update(assignments));
      // Documenti dell'ufficio degli interventi di oggi e domani: scaricati subito, così il
      // montatore li apre anche senza rete (16.12.2026).
      final dayAfter = DateTime(now.year, now.month, now.day + 2);
      ServiceDocuments.instance.prefetch({
        for (final a in assignments)
          if (a.allocationDate.isBefore(dayAfter)) a.orderNo,
      });
      // Da fare = né terminati né riprogrammati (11.12.2026), con lo stato anche delle azioni
      // non ancora inviate.
      final open = <ServiceAssignment>[];
      final unfinished = <ServiceAssignment>[];
      final punch = await ClockService.openPunch();
      final endOfToday = DateTime(now.year, now.month, now.day + 1);
      for (final a in assignments) {
        final actions = await LocalDbService.instance.getServiceActionsFor(a.orderNo, a.itemLineNo);
        final state = ServiceAction.effectiveState(a.state, actions, day: a.allocationDate);
        if (state != ServiceState.finished && state != ServiceState.reschedule) open.add(a);
        // Iniziato e lasciato lì (es. Termina della timbratura chiuso alle 22:59): da chiudere.
        final clockedOn = punch != null && punch.target.orderNo == a.orderNo && punch.target.itemLineNo == a.itemLineNo;
        if (state == ServiceState.inProgress &&
            a.allocationDate.isBefore(endOfToday) &&
            !clockedOn &&
            !unfinished.any((u) => u.orderNo == a.orderNo && u.itemLineNo == a.itemLineNo)) {
          unfinished.add(a);
        }
      }
      final today = open.where((a) =>
          a.allocationDate.year == now.year && a.allocationDate.month == now.month && a.allocationDate.day == now.day);
      // Prossimo intervento: il primo da fare da oggi in avanti, per giorno e ora pianificata.
      final startOfToday = DateTime(now.year, now.month, now.day);
      final upcoming = open.where((a) => !a.allocationDate.isBefore(startOfToday)).toList()
        ..sort((a, b) {
          final byDate = a.allocationDate.compareTo(b.allocationDate);
          if (byDate != 0) return byDate;
          return (a.startingTime ?? '99:99').compareTo(b.startingTime ?? '99:99');
        });
      if (mounted) {
        setState(() {
          _servicesToday = today.length;
          _nextService = upcoming.isEmpty ? null : upcoming.first;
          _unfinished = unfinished;
          _nextServiceLoaded = true;
        });
      }
    } catch (_) {
      // Riepilogo facoltativo: senza dati resta nascosto.
    }
  }

  /// Aggiorna la copia locale dei cantieri (per lavorare offline in Ore su
  /// progetti e Note spese) e segnala se BC non è raggiungibile.
  Future<void> _loadProjects() async {
    try {
      await BcApiService.instance.fetchAssignedProjects();
      final fromCache = BcApiService.instance.projectsFromCache;
      if (mounted) {
        setState(
            () => _loadError = fromCache ? 'Offline: quanto registrato viene inviato al ritorno della rete.' : null);
      }
    } catch (e, stackTrace) {
      developer.log('fetchAssignedProjects fallita', name: 'HomeScreen', error: e, stackTrace: stackTrace);
      if (mounted) {
        // Errore restituito da BC: lo si mostra per intero, altrimenti non si
        // distingue da un problema di rete.
        setState(() => _loadError = e is BcApiException
            ? 'Impossibile aggiornare l\'elenco cantieri. $e'
            : 'Impossibile aggiornare l\'elenco cantieri (verifica la connessione).');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // Niente barra in alto: Esci sta nell'intestazione blu.
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.dark,
        child: SafeArea(
          bottom: false,
          child: RefreshIndicator(
            onRefresh: () async {
              await Future.wait([_loadProjects(), _loadCurrentUser(), _loadBranding(), _loadVacation()]);
              await _loadTodaySummary();
            },
            child: LayoutBuilder(builder: (context, constraints) {
              final day = [
                _buildHeader(),
                const SizedBox(height: 12),
                // Nuova versione Android sul server di login (0.23.0).
                const UpdateBanner(),
                _buildTodaySummary(),
                if (_userError != null) ...[
                  const SizedBox(height: 8),
                  Text(_userError!, style: const TextStyle(fontSize: 11, color: Colors.orange)),
                ],
                if (_loadError != null) ...[
                  const SizedBox(height: 8),
                  Text(_loadError!, style: const TextStyle(fontSize: 11, color: Colors.orange)),
                ],
              ];
              final clock = [
                // Timbratura Inizia/Termina (Setup di BC, me.clockMode).
                if (ClockService.enabled) const ClockCard(),
                if (GpsGuard.required && _permissions != null && !_permissions!.locationOk) ...[
                  if (ClockService.enabled) const SizedBox(height: 12),
                  _buildLocationWarning(),
                ],
              ];
              final modules = [
                const Text('Cosa vuoi fare?',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
                const SizedBox(height: 12),
                _buildModules(),
              ];
              const padding = EdgeInsets.fromLTRB(20, 8, 20, 24);
              // Tablet in orizzontale (16.12.2026): a sinistra la giornata (intestazione,
              // prossimo intervento, ore e ferie), a destra timbratura e moduli, così non si
              // scorre. Su telefono e in verticale una colonna, come prima.
              if (constraints.maxWidth >= TabletFrame.wideMinWidth) {
                return ListView(padding: padding, children: [
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: day)),
                    const SizedBox(width: 24),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        ...clock,
                        if (clock.isNotEmpty) const SizedBox(height: 20),
                        ...modules,
                      ]),
                    ),
                  ]),
                ]);
              }
              return ListView(padding: padding, children: [
                ...day,
                if (clock.isNotEmpty) ...[const SizedBox(height: 12), ...clock],
                const SizedBox(height: 24),
                ...modules,
              ]);
            }),
          ),
        ),
      ),
    );
  }

  Widget _buildModules() {
    // Chi in BC "Non timbra" (Burdino, ufficio) non ha il modulo progetti: niente Ore progetti
    // né Bollettino (0.24.0). Finché `me` non è letto restano visibili, come prima.
    final projects = _currentUser?.hasProjectsModule ?? true;
    return _buildTileGrid([
      if (projects)
        ModuleTile(
          icon: Icons.work_outline_rounded,
          color: AppColors.primary,
          label: 'Ore progetti',
          subtitle: 'Registra le ore di lavoro',
          onTap: () => _open(const OreProgettiScreen()),
        ),
      if (projects)
        ModuleTile(
          icon: Icons.assignment_outlined,
          color: const Color(0xFF0B7A9C),
          label: 'Bollettino a regia',
          subtitle: 'Materiale e manodopera',
          onTap: () => _open(const ProjectReportsScreen()),
        ),
      // Sezione Service: interventi assegnati dalla Dispatch Board,
      // solo per chi ha il modulo (flag "Tecnico Service" in BC).
      if (_currentUser?.hasServiceModule == true)
        ModuleTile(
          icon: Icons.build_outlined,
          color: const Color(0xFF0E8C78),
          label: 'Interventi',
          subtitle:
              _servicesToday == null || _servicesToday == 0 ? 'Assistenza clienti' : '$_servicesToday da fare oggi',
          onTap: () => _open(const ServiceListScreen()),
        ),
      ModuleTile(
        icon: Icons.beach_access_outlined,
        color: const Color(0xFFD9692E),
        label: 'Ferie e assenze',
        subtitle: 'Ferie, malattia, formazione',
        onTap: () => _open(const FerieAssenzeScreen()),
      ),
      if (_currentUser?.hasExpensesModule == true)
        ModuleTile(
          icon: Icons.receipt_long_outlined,
          color: const Color(0xFF6A52E0),
          label: 'Note spese',
          subtitle: 'Spese con ricevuta',
          onTap: () => _open(const NoteSpeseScreen()),
        ),
      if (_currentUser?.showsApprovals == true)
        ModuleTile(
          icon: Icons.fact_check_outlined,
          color: const Color(0xFFC98A0A),
          label: 'Approvazioni',
          subtitle: (_pendingApprovalsCount ?? 0) == 0 ? 'Nessuna in attesa' : '${_pendingApprovalsCount!} in attesa',
          badgeCount: _pendingApprovalsCount,
          onTap: () => _open(const ApprovalsScreen()),
        ),
    ]);
  }

  /// Piastrelle a due per riga, tutte della stessa misura.
  Widget _buildTileGrid(List<Widget> tiles) {
    const height = 100.0;
    const gap = 12.0;
    final rows = <Widget>[];
    for (var i = 0; i < tiles.length; i += 2) {
      if (rows.isNotEmpty) rows.add(const SizedBox(height: gap));
      rows.add(SizedBox(
        height: height,
        child: Row(children: [
          Expanded(child: tiles[i]),
          const SizedBox(width: gap),
          // Ultima piastrella sola: stessa misura delle altre, spazio vuoto
          // accanto (scelta di Michele, 22.11.2026).
          Expanded(child: i + 1 < tiles.length ? tiles[i + 1] : const SizedBox()),
        ]),
      ));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
  }

  /// Apre un modulo e, al ritorno, aggiorna riepilogo e approvazioni.
  void _open(Widget screen) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen)).then((_) {
      _loadTodaySummary();
      _loadCurrentUser();
      _loadVacation();
    });
  }

  Widget _buildHeader() {
    final today = DateFormat('EEEE d MMMM', 'it_IT').format(DateTime.now());
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [AppColors.primary, AppColors.primaryDark],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // Logo di Informazioni società (BC), su fondo bianco perché
              // i loghi sono pensati per sfondo chiaro.
              Container(
                height: 48,
                constraints: const BoxConstraints(minWidth: 48, maxWidth: 140),
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                child: _companyLogo != null
                    ? Image.memory(_companyLogo!, fit: BoxFit.contain)
                    : Center(
                        child: Text(
                          _initials(_companyName.isEmpty ? AppConfig.instance.companyName : _companyName),
                          style: TextStyle(color: AppColors.primary, fontWeight: FontWeight.w700),
                        ),
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  _companyName.isEmpty ? AppConfig.instance.companyName : _companyName,
                  style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                onPressed: _signOut,
                tooltip: 'Esci',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.logout_rounded, color: Colors.white.withValues(alpha: 0.9), size: 22),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            'Ciao, ${_currentUser?.fullName ?? '...'}',
            style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 2),
          Text(
            today[0].toUpperCase() + today.substring(1),
            style: TextStyle(color: Colors.white.withValues(alpha: 0.85), fontSize: 13),
          ),
        ],
      ),
    );
  }

  /// Posizione non disponibile con il GPS obbligatorio: non si può timbrare.
  Widget _buildLocationWarning() {
    return Material(
      color: Colors.orange.shade50,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () async {
          await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PermissionsScreen()));
          _checkPermissions();
        },
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Icon(Icons.location_off_outlined, color: Colors.orange.shade800),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Posizione non attiva: non puoi timbrare. Tocca per sistemare.',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Colors.orange.shade900),
                ),
              ),
              Icon(Icons.chevron_right, color: Colors.orange.shade800),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTodaySummary() {
    final isTechnician = _currentUser?.hasServiceModule == true;
    return Column(
      children: [
        // Tecnici: il prossimo intervento in grande, in cima (richiesta del
        // cliente, 26.11.2026), con il numero di interventi di oggi.
        if (isTechnician) ...[
          for (final a in _unfinished) ...[
            _buildUnfinishedTile(a),
            const SizedBox(height: 10),
          ],
          _buildNextServiceCard(),
          const SizedBox(height: 10),
        ],
        Row(children: [
          Expanded(
            child: _SummaryCard(
              icon: Icons.schedule,
              label: 'Ore inserite oggi',
              value: '${_formatHours(_hoursToday)} h',
              onTap: () => _open(const OreProgettiScreen()),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _SummaryCard(
              icon: Icons.beach_access_outlined,
              label: 'Ferie residue',
              value: _vacationHours == null ? '–' : '${_formatHours(_vacationHours!)} h',
              onTap: () => _open(const FerieAssenzeScreen()),
            ),
          ),
        ]),
      ],
    );
  }

  /// Prossimo intervento in evidenza (richiesta del cliente): orario grande,
  /// cliente, descrizione e indirizzo con Naviga; "da fare oggi" apre l'elenco.
  /// Avviso: intervento iniziato e non terminato né riprogrammato (11.12.2026).
  Widget _buildUnfinishedTile(ServiceAssignment a) {
    return Material(
      color: Colors.orange.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _open(ServiceDetailScreen(assignment: a)),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.orange.withValues(alpha: 0.6)),
          ),
          child: Row(children: [
            const Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 28),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Intervento ${a.orderNo} iniziato e non terminato',
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                Text('${a.customerName} · aprilo e premi Termina o Termina e riprogramma',
                    style: const TextStyle(fontSize: 13, color: AppColors.textSecondary)),
              ]),
            ),
            const Icon(Icons.chevron_right),
          ]),
        ),
      ),
    );
  }

  Widget _buildNextServiceCard() {
    const accent = Color(0xFF0E8C78);
    final next = _nextService;
    final todayCount = _servicesToday ?? 0;
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => _open(next == null ? const ServiceListScreen() : ServiceDetailScreen(assignment: next)),
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: accent.withValues(alpha: 0.35), width: 1.2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(color: accent.withValues(alpha: 0.14), shape: BoxShape.circle),
                    child: const Icon(Icons.build_outlined, size: 18, color: accent),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text('Prossimo intervento',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: accent)),
                  ),
                  InkWell(
                    onTap: () => _open(const ServiceListScreen()),
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                      child: Text(
                        '$todayCount da fare oggi ›',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: accent),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (next == null)
                Text(
                  _nextServiceLoaded ? 'Nessun intervento in programma.' : 'Caricamento…',
                  style: const TextStyle(fontSize: 15, color: AppColors.textSecondary),
                )
              else ...[
                Text(
                  _nextServiceWhenLong(next),
                  style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: AppColors.textPrimary),
                ),
                const SizedBox(height: 2),
                Text(
                  next.customerName.isEmpty ? next.orderNo : next.customerName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                ),
                if (next.orderDescription.isNotEmpty)
                  Text(next.orderDescription,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14, color: AppColors.textPrimary)),
                if (next.fullAddress.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      const Icon(Icons.place_outlined, size: 16, color: AppColors.textSecondary),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(next.fullAddress,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13, color: AppColors.textSecondary)),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: () => launchUrl(
                            Uri.parse('https://maps.apple.com/?q=${Uri.encodeComponent(next.fullAddress)}'),
                            mode: LaunchMode.externalApplication),
                        icon: const Icon(Icons.navigation_outlined, size: 16),
                        label: const Text('Naviga'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: accent,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// "Oggi 09:30–12:00", "Domani 08:00", "Gio 26.11 14:00".
  String _nextServiceWhenLong(ServiceAssignment a) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(a.allocationDate.year, a.allocationDate.month, a.allocationDate.day);
    final diff = day.difference(today).inDays;
    String dayLabel;
    if (diff <= 0) {
      dayLabel = 'Oggi';
    } else if (diff == 1) {
      dayLabel = 'Domani';
    } else {
      final l = DateFormat('EEE d.MM', 'it_IT').format(day);
      dayLabel = l[0].toUpperCase() + l.substring(1);
    }
    final time = a.plannedTimeRange;
    return time == null ? dayLabel : '$dayLabel $time';
  }

  String _formatHours(double hours) =>
      hours.toStringAsFixed(hours == hours.roundToDouble() ? 0 : (hours * 10 == (hours * 10).roundToDouble() ? 1 : 2));

  String _initials(String? fullName) {
    if (fullName == null || fullName.trim().isEmpty) return '?';
    final parts = fullName.trim().split(RegExp(r'\s+'));
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts.first.substring(0, 1) + parts.last.substring(0, 1)).toUpperCase();
  }
}

class _SummaryCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final VoidCallback onTap;

  const _SummaryCard({required this.icon, required this.label, required this.value, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.accentBg,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            Icon(icon, color: AppColors.primary, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  Text(label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, color: AppColors.textSecondary)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
