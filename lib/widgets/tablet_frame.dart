import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// Tablet (11.12.2026): sopra [maxWidth] l'app sta in una colonna centrata larga come un
/// telefono grande, con margini ai lati; sotto, come prima. Vale per qualsiasi tablet
/// (conta solo la larghezza, in verticale o in orizzontale) e per tutte le schermate,
/// perché avvolge il Navigator: barre, finestre, pannelli dal basso e avvisi restano nella
/// colonna. MediaQuery viene ristretto alla colonna, così chi calcola le misure sullo
/// schermo (pannelli, firma) vede la larghezza giusta.
///
/// Tablet in orizzontale (16.12.2026): quando in cima c'è la home (registrata con
/// [setWideRoute]) la colonna si allarga fino a [wideMaxWidth] e la home si mette su due
/// colonne. Tutte le altre schermate restano nella colonna stretta. Il Navigator deve avere
/// [observer] tra i navigatorObservers per sapere quale pagina è in cima.
class TabletFrame extends StatelessWidget {
  final Widget child;
  static const maxWidth = 720.0;
  static const wideMaxWidth = 1280.0;

  /// Sotto questa larghezza disponibile la home resta su una colonna.
  static const wideMinWidth = 1000.0;

  static final observer = _TopPageObserver();
  static final _wide = ValueNotifier<bool>(false);
  static Route<dynamic>? _wideRoute;

  const TabletFrame({super.key, required this.child});

  /// La pagina (route) che può usare tutta la larghezza: la home.
  static void setWideRoute(Route<dynamic>? route) {
    if (_wideRoute == route) return;
    _wideRoute = route;
    _refresh();
  }

  static void clearWideRoute(Route<dynamic>? route) {
    if (_wideRoute == route) setWideRoute(null);
  }

  static void _refresh() {
    void apply() => _wide.value = _wideRoute != null && observer.top == _wideRoute;
    // Le notifiche arrivano anche durante il build del Navigator (push, sostituzioni):
    // in quel caso si aggiorna dopo il frame, per non ridisegnare un antenato in pieno build.
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      apply();
    } else {
      SchedulerBinding.instance.addPostFrameCallback((_) => apply());
      SchedulerBinding.instance.scheduleFrame();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: _wide,
      builder: (context, wideRoute, _) => LayoutBuilder(builder: (context, constraints) {
        final landscape = constraints.maxWidth > constraints.maxHeight;
        final wide = wideRoute && landscape && constraints.maxWidth - 48 >= wideMinWidth;
        final width = wide ? math.min(constraints.maxWidth - 48, wideMaxWidth) : maxWidth;
        if (constraints.maxWidth <= width) return child;
        final mq = MediaQuery.of(context);
        return ColoredBox(
          color: const Color(0xFFE3E6EA),
          child: Center(
            child: Container(
              width: width,
              decoration: const BoxDecoration(
                boxShadow: [BoxShadow(color: Color(0x22000000), blurRadius: 16)],
              ),
              child: MediaQuery(
                data: mq.copyWith(
                  size: Size(width, mq.size.height),
                  padding: mq.padding.copyWith(left: 0, right: 0),
                  viewPadding: mq.viewPadding.copyWith(left: 0, right: 0),
                ),
                child: ClipRect(child: child),
              ),
            ),
          ),
        );
      }),
    );
  }
}

/// Tiene la pagina (PageRoute) in cima al Navigator; finestre e pannelli dal basso non
/// contano, così la home resta larga anche con un pannello aperto sopra.
class _TopPageObserver extends NavigatorObserver {
  final _pages = <Route<dynamic>>[];

  Route<dynamic>? get top => _pages.isEmpty ? null : _pages.last;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute) {
      _pages.add(route);
      TabletFrame._refresh();
    }
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_pages.remove(route)) TabletFrame._refresh();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_pages.remove(route)) TabletFrame._refresh();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _pages.indexOf(oldRoute);
    if (newRoute is PageRoute) {
      if (index >= 0) {
        _pages[index] = newRoute;
      } else {
        _pages.add(newRoute);
      }
    } else if (index >= 0) {
      _pages.removeAt(index);
    }
    TabletFrame._refresh();
  }
}
