import 'package:flutter/material.dart';

import 'app_sheet.dart';

import '../core/theme.dart';

/// Manodopera scritta a mano (nome + ore), solo documentazione: bollettino a regia
/// e bollettino su offerta del Service.
class LaborSheet extends StatefulWidget {
  /// [title]: es. "Manodopera" o "Manodopera extra".
  final String title;
  const LaborSheet({super.key, this.title = 'Manodopera'});

  @override
  State<LaborSheet> createState() => _LaborSheetState();
}

class _LaborSheetState extends State<LaborSheet> {
  final _nameController = TextEditingController();
  final _hoursController = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    _hoursController.dispose();
    super.dispose();
  }

  void _save() {
    final name = _nameController.text.trim();
    final hours = double.tryParse(_hoursController.text.replaceAll(',', '.'));
    if (name.isEmpty) return setState(() => _error = 'Scrivi il nome dell\'operaio.');
    if (hours == null || hours <= 0 || hours > 24) return setState(() => _error = 'Inserisci le ore (es. 4 o 7,5).');
    Navigator.of(context).pop(<String, dynamic>{
      'workerName': name.length > 100 ? name.substring(0, 100) : name,
      'hours': hours,
    });
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(left: 20, right: 20, top: 20, bottom: MediaQuery.of(context).viewInsets.bottom + 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 16),
          TextField(
            controller: _nameController,
            autofocus: sheetAutofocus(context),
            maxLength: 100,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Operaio (nome e cognome)', counterText: ''),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _hoursController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Ore'),
          ),
          const SizedBox(height: 20),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(_error!, style: TextStyle(fontSize: 13, color: AppColors.danger)),
            ),
          SizedBox(width: double.infinity, child: ElevatedButton(onPressed: _save, child: const Text('Aggiungi'))),
        ],
      ),
    );
  }
}
