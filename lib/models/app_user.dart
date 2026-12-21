/// L'utente autenticato, con i ruoli assegnati in Business Central.
///
/// Ogni dipendente ha sempre almeno il ruolo "dipendente"; può in aggiunta
/// avere "responsabileCantiere" (approva lo straordinario sulle commesse di
/// cui è capo cantiere). I ruoli vengono letti da BC ad ogni login, non
/// sono mai decisi lato app.
class AppUser {
  final String employeeId;
  final String fullName;
  final Set<String> roles;

  /// Sezioni dell'app da mostrare ("progetti", "service"), decise in BC
  /// (flag "Tecnico Service" sulla scheda dipendente).
  final Set<String> modules;

  /// Limiti della giornata dalla Setup (null = valori predefiniti).
  final String? dayRules;

  /// Apprendista oggi (malattia: certificato dal primo giorno).
  final bool apprentice;

  /// Ferie: primo giorno chiedibile (preavviso in giorni lavorativi).
  final DateTime? firstVacationDate;

  /// Service: maggiorazione ore da fatturare ("10|5") e testo prima della firma.
  final String? serviceMarkup;
  final String? serviceReportTerms;

  /// Bollettino su offerta: frase con %1 = numero dell'offerta.
  final String? serviceQuoteText;

  /// Profilo app dalla scheda dipendente: operaioProgetti,
  /// operaioProgettiService, tecnico, admin; vuoto = come prima.
  final String profile;

  /// "GPS obbligatorio per timbrare" dalla Setup (07.12.2026).
  final bool gpsRequired;

  /// Timbratura Inizia/Termina invece del Dalle-Alle (Setup, 07.12.2026).
  final bool clockMode;

  /// "12:30|17:30|1": chiusura automatica del mattino | del pomeriggio |
  /// ore minime di pausa pranzo (null = valori predefiniti).
  final String? clockRules;

  /// Squadra (07.12.2026): può timbrare per colleghi ed esterni (Setup
  /// "Squadre" attiva e caposquadra).
  final bool canClockForOthers;

  /// Ultimo profilo letto da BC (home), per i controlli delle altre schermate.
  static AppUser? current;

  const AppUser({
    required this.employeeId,
    required this.fullName,
    required this.roles,
    this.modules = const {'progetti'},
    this.dayRules,
    this.apprentice = false,
    this.firstVacationDate,
    this.serviceMarkup,
    this.serviceReportTerms,
    this.serviceQuoteText,
    this.profile = '',
    this.gpsRequired = false,
    this.clockMode = false,
    this.clockRules,
    this.canClockForOthers = false,
  });

  bool get hasServiceModule => modules.contains('service');

  /// Ore progetti e Bollettino a regia: senza per chi in BC "Non timbra" (0.24.0).
  bool get hasProjectsModule => modules.contains('progetti');

  /// Note spese nell'app: solo se attivo nella Setup di BC ("spese").
  bool get hasExpensesModule => modules.contains('spese');

  bool get isResponsabileCantiere => roles.contains('responsabileCantiere');

  /// Approva le ferie (primo o secondo approvatore).
  bool get isVacationApprover => roles.contains('approvatoreFerie');

  /// True se l'utente ha almeno un ruolo che dà accesso alla schermata
  /// Approvazioni nell'app.
  bool get isAdmin => roles.contains('admin');

  bool get canApprove => isResponsabileCantiere || isVacationApprover || isAdmin;

  /// Mattonella Approvazioni (richiesta del cliente, 26.11.2026): tecnico
  /// (capo cantiere) e admin sempre, operaio progetti mai, operaio progetti e
  /// Service (o profilo vuoto) solo se è approvatore.
  bool get showsApprovals => switch (profile) {
        'tecnico' || 'admin' => true,
        'operaioProgetti' => false,
        _ => canApprove,
      };

  factory AppUser.fromJson(Map<String, dynamic> json) {
    // "roles" arriva da BC come stringa con valori separati da virgola
    // (es. "dipendente,responsabileCantiere"), non come array JSON: una
    // pagina API di Business Central non può restituire un array di
    // stringhe scalari (solo array di entità annidate), quindi lato AL è
    // stato esposto così — vedi SS.CurrentUserApi.Page.al.
    final rawRoles = (json['roles'] as String? ?? '')
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet();
    final rawModules = (json['modules'] as String? ?? 'progetti')
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet();
    return AppUser(
      employeeId: json['employeeId'] as String? ?? '',
      fullName: json['fullName'] as String? ?? '',
      roles: rawRoles,
      modules: rawModules,
      dayRules: json['dayRules'] as String?,
      apprentice: json['apprentice'] as bool? ?? false,
      firstVacationDate: DateTime.tryParse(json['firstVacationDate'] as String? ?? ''),
      serviceMarkup: json['serviceMarkup'] as String?,
      serviceReportTerms: json['serviceReportTerms'] as String?,
      serviceQuoteText: json['serviceQuoteText'] as String?,
      profile: json['profile'] as String? ?? '',
      gpsRequired: json['gpsRequired'] as bool? ?? false,
      clockMode: json['clockMode'] as bool? ?? false,
      clockRules: json['clockRules'] as String?,
      canClockForOthers: json['canClockForOthers'] as bool? ?? false,
    );
  }
}
