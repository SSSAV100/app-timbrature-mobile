import 'package:connectivity_plus/connectivity_plus.dart';

import '../models/service_action.dart';
import 'bc_api_service.dart';
import 'clock_service.dart';
import 'local_db_service.dart';

/// Coordina l'invio a Business Central di tutto ciò che viene registrato
/// offline (timbrature e righe ore), non appena la connessione torna
/// disponibile.
class SyncService {
  SyncService._internal();
  static final SyncService instance = SyncService._internal();

  bool _isSyncing = false;

  /// Sincronizza sia le timbrature sia le righe ore in coda. Da chiamare
  /// all'avvio dell'app e ogni volta che la connessione torna disponibile
  /// (vedi listener in home_screen.dart).
  Future<void> syncAll() async {
    if (_isSyncing) return;
    _isSyncing = true;

    try {
      final connectivity = await Connectivity().checkConnectivity();
      final isOnline = !connectivity.contains(ConnectivityResult.none);
      if (!isOnline) return;

      // Timbrature Inizia/Termina prima di tutto: al Termina BC crea le ore,
      // che devono esserci prima della chiusura dell'intervento.
      await _syncPendingClockEvents();
      // Squadra: timbrature aperte (o chiuse) dal caposquadra per questo dipendente.
      await ClockService.refreshFromLeader();
      await _syncPendingPunches();
      // Pause pranzo prima delle ore: BC rifiuta le ore del pomeriggio se
      // c'è già il mattino e manca la pausa.
      await _syncPendingServiceActions(lunchOnly: true);
      await _syncPendingTimeEntries();
      await _syncPendingAssenze();
      await _syncPendingNoteSpese();
      await _syncPendingApprovalDecisions();
      await _syncPendingServiceActions();
    } finally {
      _isSyncing = false;
    }
  }

  /// Eventi Inizia/Termina nell'ordine in cui sono stati fatti. Se uno
  /// fallisce, gli eventi successivi della stessa timbratura aspettano il
  /// prossimo giro (il Termina non parte prima del suo Inizia).
  Future<void> _syncPendingClockEvents() async {
    final pending = await LocalDbService.instance.getPendingClockEvents();
    final blocked = <String>{};
    for (final event in pending) {
      if (blocked.contains(event.punchId)) continue;
      try {
        await BcApiService.instance.submitClockEvent(event);
        await LocalDbService.instance.markClockEventSynced(event.localId);
      } catch (e) {
        await LocalDbService.instance.markClockEventFailed(event.localId, e.toString());
        blocked.add(event.punchId);
      }
    }
  }

  Future<void> _syncPendingPunches() async {
    final pending = await LocalDbService.instance.getPendingPunches();
    for (final punch in pending) {
      try {
        await BcApiService.instance.submitPunch(punch);
        await LocalDbService.instance.markSynced(punch.localId);
      } catch (e) {
        await LocalDbService.instance.markFailed(punch.localId, e.toString());
        // Si prosegue con le altre timbrature in coda anche se una fallisce.
      }
    }
  }

  Future<void> _syncPendingTimeEntries() async {
    final pending = await LocalDbService.instance.getPendingTimeEntries();
    for (final entry in pending) {
      try {
        await BcApiService.instance.submitTimeEntry(entry);
        await LocalDbService.instance.markTimeEntrySynced(entry.localId);
      } catch (e) {
        await LocalDbService.instance.markTimeEntryFailed(entry.localId, e.toString());
        // Si prosegue con le altre righe in coda anche se una fallisce.
      }
    }
  }

  Future<void> _syncPendingAssenze() async {
    final pending = await LocalDbService.instance.getPendingAssenze();
    for (final assenza in pending) {
      try {
        await BcApiService.instance.submitAssenza(assenza);
        await LocalDbService.instance.markAssenzaSynced(assenza.localId);
      } catch (e) {
        await LocalDbService.instance.markAssenzaFailed(assenza.localId, e.toString());
        // Si prosegue con le altre richieste in coda anche se una fallisce.
      }
    }
  }

  Future<void> _syncPendingNoteSpese() async {
    final pending = await LocalDbService.instance.getPendingNoteSpese();
    for (final nota in pending) {
      try {
        await BcApiService.instance.submitNotaSpesa(nota);
        await LocalDbService.instance.markNotaSpesaSynced(nota.localId);
      } catch (e) {
        await LocalDbService.instance.markNotaSpesaFailed(nota.localId, e.toString());
        // Si prosegue con le altre note spese in coda anche se una fallisce.
      }
    }
  }

  /// Azioni sugli interventi, nell'ordine in cui sono state fatte. Se una
  /// fallisce, le successive dello stesso intervento aspettano il prossimo
  /// giro (es. la chiusura non parte prima delle ore rimaste indietro).
  Future<void> _syncPendingServiceActions({bool lunchOnly = false}) async {
    final pending = await LocalDbService.instance.getPendingServiceActions();
    final blocked = <String>{};
    for (final action in pending) {
      if (lunchOnly && action.kind != ServiceActionKind.lunchBreak) continue;
      final key = '${action.orderNo}/${action.itemLineNo}';
      if (blocked.contains(key)) continue;
      try {
        await BcApiService.instance.submitServiceAction(action);
        await LocalDbService.instance.markServiceActionSynced(action.localId);
      } catch (e) {
        await LocalDbService.instance.markServiceActionFailed(action.localId, e.toString());
        blocked.add(key);
      }
    }
  }

  Future<void> _syncPendingApprovalDecisions() async {
    final pending = await LocalDbService.instance.getPendingApprovalDecisions();
    for (final decision in pending) {
      try {
        await BcApiService.instance.submitApprovalDecision(decision);
        await LocalDbService.instance.markApprovalDecisionSynced(decision.localId);
      } catch (e) {
        await LocalDbService.instance.markApprovalDecisionFailed(decision.localId, e.toString());
        // Si prosegue con le altre decisioni in coda anche se una fallisce.
      }
    }
  }
}
