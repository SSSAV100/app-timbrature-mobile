import '../models/app_user.dart';
import '../models/service_action.dart';
import '../models/service_assignment.dart';
import 'clock_service.dart';
import 'local_db_service.dart';
import 'notification_service.dart';

/// Promemoria "Inizia" degli interventi (richiesta del cliente, 18.12.2026): perché i
/// tecnici non dimentichino di premere Inizia. Per ogni intervento di oggi e domani con
/// un'ora di inizio pianificata dall'ufficio e ancora da fare, una notifica 5 e una 15
/// minuti dopo quell'ora. Si riprogrammano a ogni lettura degli interventi (home, elenco
/// interventi) e si cancellano all'Inizia, al Termina o al riprogramma. Solo nell'app,
/// sempre attivi per chi ha il modulo Service.
class ServiceReminders {
  ServiceReminders._();

  static Future<void> update(List<ServiceAssignment> assignments) async {
    if (AppUser.current?.hasServiceModule != true) {
      await NotificationService.scheduleServiceReminders(const []);
      return;
    }
    final now = DateTime.now();
    final until = DateTime(now.year, now.month, now.day + 2);
    final open = await ClockService.openPunch();
    final items = <ServiceReminder>[];
    for (final a in assignments) {
      final start = plannedStart(a);
      if (start == null) continue;
      if (!start.add(const Duration(minutes: 15)).isAfter(now) || !start.isBefore(until)) continue;
      // Già in corso sulla timbratura (anche aperta dal caposquadra).
      if (open != null && open.target.orderNo == a.orderNo && open.target.itemLineNo == a.itemLineNo) continue;
      final actions = await LocalDbService.instance.getServiceActionsFor(a.orderNo, a.itemLineNo);
      if (ServiceAction.effectiveState(a.state, actions, day: a.allocationDate) != ServiceState.toDo) continue;
      final who = a.customerName.isEmpty ? '' : ' – ${a.customerName}';
      items.add(ServiceReminder(
        orderNo: a.orderNo,
        itemLineNo: a.itemLineNo,
        plannedStart: start,
        label: '${a.orderNo}$who',
      ));
    }
    await NotificationService.scheduleServiceReminders(items);
  }

  /// Giorno dell'appuntamento + ora di inizio pianificata ("HH:mm"); null senza ora.
  static DateTime? plannedStart(ServiceAssignment a) {
    final t = a.startingTime;
    if (t == null || t.length < 5) return null;
    final h = int.tryParse(t.substring(0, 2));
    final m = int.tryParse(t.substring(3, 5));
    if (h == null || m == null) return null;
    final d = a.allocationDate;
    return DateTime(d.year, d.month, d.day, h, m);
  }
}
