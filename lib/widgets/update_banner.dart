import 'package:flutter/material.dart';

import '../services/update_service.dart';

/// Avviso "Nuova versione disponibile" nella home (Android, login utente e password).
/// Arancione; rosso se la versione installata è sotto la minima. Non blocca mai l'app.
class UpdateBanner extends StatefulWidget {
  const UpdateBanner({super.key});

  @override
  State<UpdateBanner> createState() => _UpdateBannerState();
}

class _UpdateBannerState extends State<UpdateBanner> {
  bool _busy = false;
  String? _error;

  Future<void> _download() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await UpdateService.download();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppUpdate?>(
      valueListenable: UpdateService.available,
      builder: (context, update, _) {
        if (update == null) return const SizedBox.shrink();
        final color = update.required ? Colors.red.shade700 : Colors.orange.shade800;
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: color.withValues(alpha: 0.6)),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(Icons.system_update_outlined, color: color, size: 28),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(
                      update.required
                          ? 'Aggiorna SolTime per continuare'
                          : 'Nuova versione di SolTime (${update.version})',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: color),
                    ),
                    if (update.notes.isNotEmpty) Text(update.notes, style: const TextStyle(fontSize: 13)),
                  ]),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _busy ? null : _download,
                  style: FilledButton.styleFrom(backgroundColor: color),
                  child: _busy
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Text('Aggiorna'),
                ),
              ]),
              const SizedBox(height: 6),
              Text(
                'Il telefono scarica il file: aprilo e premi Aggiorna/Installa. I tuoi dati restano.',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(_error!, style: TextStyle(fontSize: 13, color: Colors.red.shade700)),
                ),
            ]),
          ),
        );
      },
    );
  }
}
