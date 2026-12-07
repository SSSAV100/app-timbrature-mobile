import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:intl/intl.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Notifiche locali della timbratura Inizia/Termina (07.12.2026): a ogni
/// Inizia un promemoria ogni 30 minuti (per al massimo 12 ore, e non oltre la
/// chiusura automatica) e un avviso all'ora della chiusura automatica.
/// Si cancellano al Termina / Fine pausa. Programmazione inesatta su Android
/// (nessun permesso per gli allarmi esatti): possono arrivare con qualche
/// minuto di ritardo.
class NotificationService {
  NotificationService._();

  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false;

  /// Una sola timbratura aperta alla volta: gli id 7000..7024 sono i suoi
  /// (7000 = chiusura automatica, 7001.. = promemoria).
  static const _baseId = 7000;
  static const _reminders = 24; // 12 ore ogni 30 minuti

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      'timbratura',
      'Timbratura',
      channelDescription: 'Promemoria della timbratura aperta',
      importance: Importance.high,
      priority: Priority.high,
    ),
    iOS: DarwinNotificationDetails(),
  );

  /// All'avvio dell'app. Non chiede permessi: li chiede [requestPermission].
  static Future<void> init() async {
    try {
      tzdata.initializeTimeZones();
      try {
        final local = await FlutterTimezone.getLocalTimezone();
        tz.setLocalLocation(tz.getLocation(local.identifier));
      } catch (_) {
        tz.setLocalLocation(tz.getLocation('Europe/Zurich'));
      }
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
        ),
      );
      _ready = true;
    } catch (e) {
      developer.log('Notifiche non inizializzate', name: 'NotificationService', error: e);
    }
  }

  /// True se l'app può mostrare notifiche (null = non si sa).
  static Future<bool> isGranted() async {
    if (!_ready) return false;
    try {
      if (Platform.isIOS) {
        final options = await _plugin
            .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()
            ?.checkPermissions();
        return options?.isEnabled ?? false;
      }
      return await _plugin
              .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
              ?.areNotificationsEnabled() ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Chiede il permesso (iOS, Android 13+). Se negato per sempre il sistema
  /// non mostra più la richiesta: resta l'impostazione del telefono.
  static Future<bool> requestPermission() async {
    if (!_ready) return false;
    try {
      if (Platform.isIOS) {
        return await _plugin
                .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()
                ?.requestPermissions(alert: true, badge: true, sound: true) ??
            false;
      }
      return await _plugin
              .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
              ?.requestNotificationsPermission() ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Programma promemoria e avviso di chiusura per la timbratura iniziata a
  /// [start], che si chiude da sola a [autoClose].
  static Future<void> scheduleForOpenPunch({
    required bool isPause,
    required DateTime start,
    required DateTime autoClose,
  }) async {
    if (!_ready) return;
    await cancelOpenPunch();
    final now = DateTime.now();
    final startText = DateFormat('HH:mm').format(start);
    try {
      for (var i = 1; i <= _reminders; i++) {
        final at = start.add(Duration(minutes: 30 * i));
        if (!at.isBefore(autoClose)) break;
        if (!at.isAfter(now)) continue;
        await _schedule(
          _baseId + i,
          at,
          isPause ? 'Pausa ancora aperta' : 'Timbratura ancora aperta',
          isPause
              ? 'Pausa iniziata alle $startText: ricordati Fine pausa.'
              : 'Hai iniziato alle $startText: ricordati di premere Termina.',
        );
      }
      if (autoClose.isAfter(now)) {
        final closeText = DateFormat('HH:mm').format(autoClose);
        await _schedule(
          _baseId,
          autoClose,
          isPause ? 'Pausa chiusa' : 'Timbratura chiusa',
          isPause
              ? 'Pausa chiusa automaticamente alle $closeText.'
              : 'Timbratura chiusa automaticamente alle $closeText. Le ore vanno in approvazione: avvisa il tuo responsabile.',
        );
      }
    } catch (e) {
      developer.log('Notifiche non programmate', name: 'NotificationService', error: e);
    }
  }

  static Future<void> _schedule(int id, DateTime at, String title, String body) => _plugin.zonedSchedule(
        id: id,
        scheduledDate: tz.TZDateTime.from(at, tz.local),
        notificationDetails: _details,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        title: title,
        body: body,
      );

  /// Al Termina / Fine pausa (e alla chiusura automatica fatta dall'app).
  static Future<void> cancelOpenPunch() async {
    if (!_ready) return;
    try {
      for (var i = 0; i <= _reminders; i++) {
        await _plugin.cancel(id: _baseId + i);
      }
    } catch (_) {}
  }
}
