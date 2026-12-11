import 'package:flutter/material.dart';

/// Tablet (11.12.2026): sopra [maxWidth] l'app sta in una colonna centrata larga come un
/// telefono grande, con margini ai lati; sotto, come prima. Vale per qualsiasi tablet
/// (conta solo la larghezza, in verticale o in orizzontale) e per tutte le schermate,
/// perché avvolge il Navigator: barre, finestre, pannelli dal basso e avvisi restano nella
/// colonna. MediaQuery viene ristretto alla colonna, così chi calcola le misure sullo
/// schermo (pannelli, firma) vede la larghezza giusta.
class TabletFrame extends StatelessWidget {
  final Widget child;
  static const maxWidth = 720.0;

  const TabletFrame({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth <= maxWidth) return child;
      final mq = MediaQuery.of(context);
      return ColoredBox(
        color: const Color(0xFFE3E6EA),
        child: Center(
          child: Container(
            width: maxWidth,
            decoration: const BoxDecoration(
              boxShadow: [BoxShadow(color: Color(0x22000000), blurRadius: 16)],
            ),
            child: MediaQuery(
              data: mq.copyWith(
                size: Size(maxWidth, mq.size.height),
                padding: mq.padding.copyWith(left: 0, right: 0),
                viewPadding: mq.viewPadding.copyWith(left: 0, right: 0),
              ),
              child: ClipRect(child: child),
            ),
          ),
        ),
      );
    });
  }
}
