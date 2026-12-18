import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../core/local_files.dart';
import '../models/app_user.dart';
import 'bc_api_service.dart';
import 'clock_service.dart';

/// Collega o esterno che il caposquadra può timbrare (GET /teamMembers).
class TeamMember {
  /// Interni: numero dipendente SwissSalary; esterni: numero risorsa BC.
  final String memberNo;
  final bool external;
  final String name;
  final String resourceNo;

  const TeamMember({required this.memberNo, required this.external, required this.name, this.resourceNo = ''});

  /// Come ClockPunch.personKey.
  String get key => external ? 'E:$memberNo' : 'I:$memberNo';

  String get displayName => name.isEmpty ? memberNo : name;

  factory TeamMember.fromJson(Map<String, dynamic> json) => TeamMember(
        memberNo: json['memberNo'] as String? ?? '',
        external: json['external'] as bool? ?? false,
        name: json['name'] as String? ?? '',
        resourceNo: json['resourceNo'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {'memberNo': memberNo, 'external': external, 'name': name, 'resourceNo': resourceNo};
}

/// Squadra (richiesta del cliente, 07.12.2026, `me.canClockForOthers`): il
/// caposquadra timbra Inizia/Termina anche per colleghi ed esterni. La
/// squadra scelta vale per la giornata e la riprende l'Inizia successivo.
class TeamService {
  TeamService._();

  static const _leaderCache = 'team_leader.txt';
  static const _membersCache = 'team_members.json';
  static const _todayCache = 'team_today.json';

  /// `me.canClockForOthers` (o la copia locale: vale anche offline).
  static bool canClockForOthers = false;

  /// Numero dipendente di chi usa il telefono (`me.employeeId`), per
  /// toglierlo dall'elenco dei colleghi.
  static String ownNo = '';

  /// Ultimo elenco letto da BC (o dalla copia locale).
  static List<TeamMember> members = [];

  /// Caposquadra con la timbratura Inizia/Termina attiva.
  // La squadra vale solo sugli interventi (richiesta del cliente, 18.12.2026): senza il
  // modulo Service niente squadra. Utente non ancora letto = come prima.
  static bool get isLeader =>
      canClockForOthers && ClockService.enabled && AppUser.current?.hasServiceModule != false;

  /// Aumenta a ogni cambio della squadra di oggi.
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  static Future<void> loadCached() async {
    try {
      final parts = ((await LocalFiles.readCache(_leaderCache)) ?? '').split('|');
      canClockForOthers = parts.first == '1';
      ownNo = parts.length > 1 ? parts[1] : '';
      final cached = await LocalFiles.readCache(_membersCache);
      if (cached != null) {
        members = (jsonDecode(cached) as List<dynamic>)
            .cast<Map<String, dynamic>>()
            .map(TeamMember.fromJson)
            .toList();
      }
    } catch (_) {}
  }

  /// All'uscita: niente squadra per chi entra dopo sullo stesso telefono.
  static void reset() {
    canClockForOthers = false;
    ownNo = '';
    members = [];
  }

  static Future<void> update(bool value, String employeeNo) async {
    canClockForOthers = value;
    ownNo = employeeNo;
    try {
      await LocalFiles.writeCache(_leaderCache, '${value ? '1' : '0'}|$employeeNo');
    } catch (_) {}
  }

  /// Rilegge l'elenco da BC; senza rete resta la copia locale. Chi usa il
  /// telefono non c'è mai.
  static Future<List<TeamMember>> refreshMembers() async {
    try {
      final rows = await BcApiService.instance.fetchTeamMembers();
      members = rows.map(TeamMember.fromJson).toList();
      await LocalFiles.writeCache(_membersCache, jsonEncode(members.map((m) => m.toJson()).toList()));
    } catch (_) {
      if (members.isEmpty) await loadCached();
    }
    return selectable;
  }

  static List<TeamMember> get selectable =>
      members.where((m) => m.external || ownNo.isEmpty || m.memberNo != ownNo).toList();

  /// Nome di un collega (numero dipendente) dalla copia locale, altrimenti il numero.
  static String nameFor(String no, {bool external = false}) =>
      members.where((m) => m.memberNo == no && m.external == external).firstOrNull?.displayName ?? no;

  static String _today() => DateFormat('yyyy-MM-dd').format(DateTime.now());

  /// Squadra scelta oggi (vuota se non ancora scelta o di un altro giorno).
  static Future<List<TeamMember>> todayTeam() async {
    try {
      final cached = await LocalFiles.readCache(_todayCache);
      if (cached == null) return [];
      final json = jsonDecode(cached) as Map<String, dynamic>;
      if (json['date'] != _today()) return [];
      return (json['members'] as List<dynamic>).cast<Map<String, dynamic>>().map(TeamMember.fromJson).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveTodayTeam(List<TeamMember> team) async {
    try {
      await LocalFiles.writeCache(
          _todayCache, jsonEncode({'date': _today(), 'members': team.map((m) => m.toJson()).toList()}));
    } catch (_) {}
    changes.value++;
  }

  /// Toglie un membro dalla squadra di oggi (Termina ora).
  static Future<void> removeFromToday(String key) async {
    final team = await todayTeam();
    await saveTodayTeam(team.where((m) => m.key != key).toList());
  }
}
