import 'dart:io';

import 'package:flutter/material.dart';
import '../widgets/app_sheet.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../core/local_files.dart';
import '../core/theme.dart';
import '../models/app_user.dart';
import '../models/assenza_request.dart';
import '../services/bc_api_service.dart';
import '../services/local_db_service.dart';
import '../services/sync_service.dart';

class AssenzaFormScreen extends StatefulWidget {
  const AssenzaFormScreen({super.key});

  @override
  State<AssenzaFormScreen> createState() => _AssenzaFormScreenState();
}

class _AssenzaFormScreenState extends State<AssenzaFormScreen> {
  final _uuid = const Uuid();
  final _hoursController = TextEditingController(text: '8');
  final _noteController = TextEditingController();
  final _incidentDescriptionController = TextEditingController();
  final _incidentLocationController = TextEditingController();
  final ImagePicker _imagePicker = ImagePicker();

  AssenzaType _type = AssenzaType.ferie;
  // Ultimo tipo scelto nel gruppo Formazione e militare.
  AssenzaType _trainingType = AssenzaType.scuolaCorsiInteraziendali;
  DateTimeRange _dateRange = DateTimeRange(start: DateTime.now(), end: DateTime.now());
  String? _attachmentPath;
  bool _isSubmitting = false;
  // Ferie: responsabile scelto come primo approvatore (il secondo è in BC).
  List<VacationApprover> _approvers = [];
  VacationApprover? _approver;
  String? _approversError;

  @override
  void initState() {
    super.initState();
    BcApiService.instance.fetchVacationApprovers().then((list) {
      if (mounted) setState(() => _approvers = list);
    }).catchError((Object e) {
      if (mounted) setState(() => _approversError = 'Responsabili non disponibili: verifica la connessione.');
    });
  }

  bool get _apprentice => AppUser.current?.apprentice ?? false;

  /// Primo giorno di ferie chiedibile: da BC (`me`), altrimenti oggi più 2
  /// giorni lavorativi (lun-ven). BC rifà comunque il controllo.
  DateTime get _firstVacationDate {
    final fromBc = AppUser.current?.firstVacationDate;
    if (fromBc != null) return DateTime(fromBc.year, fromBc.month, fromBc.day);
    var day = DateTime.now();
    day = DateTime(day.year, day.month, day.day);
    var counted = 0;
    while (counted < 2) {
      day = day.add(const Duration(days: 1));
      if (day.weekday <= 5) counted++;
    }
    return day;
  }

  @override
  void dispose() {
    _hoursController.dispose();
    _noteController.dispose();
    _incidentDescriptionController.dispose();
    _incidentLocationController.dispose();
    super.dispose();
  }

  Future<void> _pickDateRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime.now().subtract(const Duration(days: 30)),
      lastDate: DateTime.now().add(const Duration(days: 365)),
      initialDateRange: _dateRange,
    );
    if (picked == null) return;
    setState(() => _dateRange = picked);
  }

  Future<void> _pickAttachment() async {
    final source = await showAppSheet<ImageSource>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: const Text('Fotografa il documento'),
              onTap: () => Navigator.of(context).pop(ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Scegli dalla galleria'),
              onTap: () => Navigator.of(context).pop(ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null) return;

    final picked = await _imagePicker.pickImage(source: source, imageQuality: 85);
    if (picked == null) return;

    final permanentPath = await LocalFiles.copyToPermanentStorage(picked.path, '${_uuid.v4()}.jpg');
    setState(() => _attachmentPath = permanentPath);
  }

  bool get _requiresAttachment =>
      AssenzaRequest.attachmentRequired(_type, _dateRange.start, _dateRange.end, apprentice: _apprentice);

  // Malattia corta: il certificato si può allegare anche se non obbligatorio.
  // Formazione e militare: attestato o convocazione facoltativi (0.24.0).
  bool get _showAttachment => _type == AssenzaType.malattia || _type == AssenzaType.infortunio || _type.isTraining;

  Future<void> _submit() async {
    final hours = double.tryParse(_hoursController.text.replaceAll(',', '.'));
    if (hours == null || hours <= 0) {
      _showError('Inserisci un numero di ore valido.');
      return;
    }
    if (_requiresAttachment && _attachmentPath == null) {
      _showError(
        _type == AssenzaType.malattia
            ? 'Allega il certificato medico prima di inviare.'
            : 'Allega il referto/dichiarazione prima di inviare.',
      );
      return;
    }
    if (_type == AssenzaType.ferie) {
      if (_approver == null) {
        _showError('Scegli il responsabile che approva le ferie.');
        return;
      }
      if (_dateRange.start.isBefore(_firstVacationDate)) {
        _showError('Le ferie vanno chieste con almeno 2 giorni lavorativi di preavviso: '
            'il primo giorno possibile è ${DateFormat('EEEE dd.MM', 'it_IT').format(_firstVacationDate)}.');
        return;
      }
    }
    if (_type == AssenzaType.infortunio && _incidentDescriptionController.text.trim().isEmpty) {
      _showError('Descrivi brevemente l\'accaduto.');
      return;
    }

    setState(() => _isSubmitting = true);

    try {
      final assenza = AssenzaRequest(
        localId: _uuid.v4(),
        type: _type,
        startDate: _dateRange.start,
        endDate: _dateRange.end,
        hoursPerDay: hours,
        note: _noteController.text.trim().isEmpty ? null : _noteController.text.trim(),
        incidentDescription: _type == AssenzaType.infortunio ? _incidentDescriptionController.text.trim() : null,
        incidentLocation: _type == AssenzaType.infortunio && _incidentLocationController.text.trim().isNotEmpty
            ? _incidentLocationController.text.trim()
            : null,
        attachmentPath: _showAttachment ? _attachmentPath : null,
        approverResourceNo: _type == AssenzaType.ferie ? _approver?.id : null,
        approverName: _type == AssenzaType.ferie ? _approver?.name : null,
      );

      await LocalDbService.instance.saveAssenza(assenza);
      SyncService.instance.syncAll();

      if (!mounted) return;
      Navigator.of(context).pop(true);
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Widget _typeTile(IconData icon, String label, bool selected, AssenzaType Function() type) {
    final color = selected ? AppColors.primary : AppColors.textSecondary;
    return InkWell(
      onTap: () => setState(() => _type = type()),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        height: 64,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: selected ? AppColors.accentBg : AppColors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? AppColors.primary : AppColors.border, width: selected ? 2 : 1),
        ),
        child: Row(children: [
          Icon(icon, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, fontWeight: selected ? FontWeight.w600 : FontWeight.w500, color: color)),
          ),
        ]),
      ),
    );
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final dateFormat = DateFormat('dd.MM.yyyy');

    return Scaffold(
      appBar: AppBar(title: const Text('Nuova richiesta')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
        children: [
          // Quattro mattonelle (0.24.0): con "Formazione e militare" il tipo si sceglie sotto.
          Row(children: [
            Expanded(
                child: _typeTile(
                    Icons.beach_access_outlined, 'Ferie', _type == AssenzaType.ferie, () => AssenzaType.ferie)),
            const SizedBox(width: 8),
            Expanded(
                child: _typeTile(Icons.medical_services_outlined, 'Malattia', _type == AssenzaType.malattia,
                    () => AssenzaType.malattia)),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
                child: _typeTile(Icons.warning_amber_outlined, 'Infortunio', _type == AssenzaType.infortunio,
                    () => AssenzaType.infortunio)),
            const SizedBox(width: 8),
            Expanded(
                child:
                    _typeTile(Icons.school_outlined, 'Formazione e militare', _type.isTraining, () => _trainingType)),
          ]),
          const SizedBox(height: 16),
          if (_type.isTraining) ...[
            DropdownButtonFormField<AssenzaType>(
              initialValue: _type,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Tipo'),
              items: const [
                AssenzaType.scuolaCorsiInteraziendali,
                AssenzaType.corsiFormazione,
                AssenzaType.militare,
              ].map((t) => DropdownMenuItem(value: t, child: Text(t.label))).toList(),
              onChanged: (t) => setState(() {
                if (t != null) _type = _trainingType = t;
              }),
            ),
            const SizedBox(height: 12),
          ],

          InkWell(
            onTap: _pickDateRange,
            child: InputDecorator(
              decoration: const InputDecoration(labelText: 'Periodo'),
              child: Text(
                '${dateFormat.format(_dateRange.start)} - ${dateFormat.format(_dateRange.end)}',
              ),
            ),
          ),
          const SizedBox(height: 12),

          if (_type == AssenzaType.ferie) ...[
            if (_approversError != null)
              Text(_approversError!, style: TextStyle(fontSize: 12, color: AppColors.danger))
            else
              DropdownButtonFormField<VacationApprover>(
                initialValue: _approver,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Responsabile che approva',
                  helperText: 'Riceve la richiesta per primo',
                ),
                items: _approvers
                    .map((a) => DropdownMenuItem(value: a, child: Text(a.name, overflow: TextOverflow.ellipsis)))
                    .toList(),
                onChanged: (a) => setState(() => _approver = a),
              ),
            const SizedBox(height: 4),
            Text(
              'Preavviso di 2 giorni lavorativi: dal ${DateFormat('EEEE dd.MM', 'it_IT').format(_firstVacationDate)}.',
              style: const TextStyle(fontSize: 11, color: AppColors.textSecondary),
            ),
            const SizedBox(height: 12),
          ],

          TextField(
            controller: _hoursController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Ore per giorno',
              helperText: '8 per giornata intera, 4 per mezza giornata, ecc.',
            ),
          ),
          const SizedBox(height: 12),

          if (_type == AssenzaType.infortunio) ...[
            TextField(
              controller: _incidentDescriptionController,
              decoration: const InputDecoration(labelText: 'Descrizione dell\'accaduto'),
              maxLines: 3,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _incidentLocationController,
              decoration: const InputDecoration(labelText: 'Luogo/cantiere (opzionale)'),
            ),
            const SizedBox(height: 12),
          ],

          TextField(
            controller: _noteController,
            decoration: const InputDecoration(labelText: 'Nota (opzionale)'),
            maxLines: 2,
          ),

          if (_showAttachment) ...[
            const SizedBox(height: 20),
            Text(
              switch (_type) {
                AssenzaType.malattia =>
                  'Certificato medico (${_requiresAttachment ? 'obbligatorio' : 'facoltativo: obbligatorio da 3 giorni'})',
                AssenzaType.infortunio => 'Referto/dichiarazione per l\'assicuratore (obbligatorio)',
                _ => 'Attestato o convocazione (facoltativo)',
              },
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
            ),
            const SizedBox(height: 8),
            InkWell(
              onTap: _pickAttachment,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                height: 100,
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.border),
                ),
                child: _attachmentPath == null
                    ? const Center(
                        child: Text('Tocca per allegare', style: TextStyle(color: AppColors.textSecondary)),
                      )
                    : Stack(
                        alignment: Alignment.center,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: Image.file(File(_attachmentPath!), height: 96, fit: BoxFit.cover),
                          ),
                          const Positioned(
                            top: 6,
                            right: 6,
                            child: Icon(Icons.check_circle, color: AppColors.success, size: 20),
                          ),
                        ],
                      ),
              ),
            ),
          ],

          const SizedBox(height: 28),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _isSubmitting ? null : _submit,
              child: _isSubmitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Text('Invia richiesta'),
            ),
          ),
        ],
      ),
    );
  }
}
