import 'package:flutter/material.dart';

/// Pannello dell'app (16.12.2026), al posto di showModalBottomSheet.
///
/// - Telefono: pannello dal basso, con il contenuto sopra la barra di sistema in basso
///   (barra di navigazione Android, indicatore Home dell'iPhone). Con la tastiera aperta il
///   margine è già 0 (MediaQuery.padding toglie la tastiera), quindi non si somma.
/// - Tablet (lato corto almeno [tabletShortestSide]): finestra al centro dello schermo,
///   larga al massimo [tabletMaxWidth]. Dal basso, sul Galaxy Tab in orizzontale, il pannello
///   finiva sotto la barra delle app ed era scomodo da raggiungere. La finestra si sposta da
///   sola sopra la tastiera: il margine per la tastiera che i pannelli aggiungono in fondo
///   viene tolto, per non contarla due volte.
Future<T?> showAppSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  Color? backgroundColor,
  ShapeBorder? shape,
}) {
  if (MediaQuery.sizeOf(context).shortestSide >= tabletShortestSide) {
    return showDialog<T>(
      context: context,
      builder: (dialogContext) => Dialog(
        backgroundColor: backgroundColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        insetPadding: const EdgeInsets.all(24),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: tabletMaxWidth),
          child: MediaQuery.removeViewInsets(
            context: dialogContext,
            removeBottom: true,
            child: Builder(builder: builder),
          ),
        ),
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    backgroundColor: backgroundColor,
    shape: shape,
    builder: (sheetContext) => SafeArea(top: false, child: builder(sheetContext)),
  );
}

/// Tastiera aperta subito solo sul telefono. Sul tablet in orizzontale la tastiera copre
/// metà schermo e i pulsanti della finestra (Annulla / Conferma) finivano sotto: lì la
/// tastiera si apre toccando il campo (16.12.2026).
bool sheetAutofocus(BuildContext context) => MediaQuery.sizeOf(context).shortestSide < tabletShortestSide;

const tabletShortestSide = 600.0;
const tabletMaxWidth = 560.0;
