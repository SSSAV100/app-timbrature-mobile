import 'package:flutter/material.dart';

/// Pulsanti grandi per Inizia / Termina (richiesta del cliente, 11.12.2026): con la
/// timbratura sono i tocchi più importanti della giornata, anche con i guanti.
/// [secondary] = pulsante con il bordo, un po' più basso (es. Inizia pausa).
class BigButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final Color? color;
  final bool secondary;

  const BigButton({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.color,
    this.secondary = false,
  });

  /// Con i caratteri di sistema molto grandi (impostazioni del telefono) i pulsanti, già a
  /// 18 punti, crescono al massimo di [maxTextScale]: oltre, "Inizia pomeriggio" veniva
  /// tagliato ("Inizia pomer…") sul Galaxy Z Flip (16.12.2026). Il testo va a capo su due righe.
  static const maxTextScale = 1.15;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    return MediaQuery(
      data: mq.copyWith(textScaler: mq.textScaler.clamp(maxScaleFactor: maxTextScale)),
      child: Builder(builder: _build),
    );
  }

  Widget _build(BuildContext context) {
    final text = Text(
      label,
      textAlign: TextAlign.center,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: secondary ? 16 : 18, fontWeight: FontWeight.w700, height: 1.15),
    );
    final iconWidget = Icon(icon, size: secondary ? 22 : 28);
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));
    const padding = EdgeInsets.symmetric(horizontal: 12, vertical: 10);
    if (secondary) {
      return OutlinedButton.icon(
        onPressed: onPressed,
        icon: iconWidget,
        label: text,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(56),
          padding: padding,
          shape: shape,
          foregroundColor: color,
          side: BorderSide(color: (color ?? Theme.of(context).colorScheme.primary).withValues(alpha: 0.6), width: 1.5),
        ),
      );
    }
    return FilledButton.icon(
      onPressed: onPressed,
      icon: iconWidget,
      label: text,
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(72),
        padding: padding,
        shape: shape,
        backgroundColor: color,
      ),
    );
  }
}
