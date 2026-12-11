import 'dart:io';
import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/project.dart';
import '../models/app_user.dart';
import 'report_pdf.dart';

/// PDF del bollettino a regia (richiesta del cliente, 26.11.2026): commessa,
/// WBS, giorno, descrizione intervento, materiale, manodopera e firma del
/// cliente. Condiviso subito, allegato alla commessa e mandato da BC al
/// Capo Cantiere.
class ProjectReportPdf {
  ProjectReportPdf._();

  static Future<File> generate({
    required Project project,
    required String taskLabel,
    required DateTime date,
    required List<Map<String, dynamic>> materials,
    required List<Map<String, dynamic>> labor,
    required String workDone,
    required String clientName,
    required Uint8List signaturePng,
  }) async {
    final c = await ReportCompany.load();
    final worker = AppUser.current?.fullName ?? '';
    final doc = pw.Document();
    final laborTotal = labor.fold(0.0, (sum, l) => sum + ((l['hours'] as num?)?.toDouble() ?? 0));
    final day = DateFormat('dd.MM.yyyy').format(date);

    doc.addPage(
      pw.MultiPage(
        pageTheme: ReportPdf.pageTheme(),
        header: (context) => ReportPdf.header(c, 'Bollettino a regia', project.id),
        footer: (context) => ReportPdf.footer(context, c),
        build: (context) => [
          ReportPdf.boxes([
            ReportPdf.infoBox(c, 'Bollettino', [
              ('Data', day),
              ('Compilato da', worker),
            ]),
            ReportPdf.infoBox(c, 'Commessa', [
              ('Nr.', project.id),
              ('', project.description),
              ('WBS', taskLabel),
            ]),
          ]),
          ReportPdf.textSection(c, 'Descrizione intervento', workDone),
          if (materials.isNotEmpty)
            ReportPdf.table(
                c,
                'Materiale',
                ['Materiale', 'Quantità'],
                [for (final m in materials) [ReportPdf.materialText(m), ReportPdf.qty(m['quantity'] as num?)]],
                flex: [6.3, 1.2],
                numeric: {1}),
          if (labor.isNotEmpty)
            ReportPdf.table(
                c,
                'Manodopera',
                ['Nome', 'Ore'],
                [for (final l in labor) ['${l['workerName']}', ReportPdf.hours((l['hours'] as num).toDouble())]],
                flex: [6.3, 1.2],
                numeric: {1},
                total: ['Totale', ReportPdf.hours(laborTotal)]),
          ReportPdf.signature(c, png: signaturePng, clientName: clientName, date: day, technician: worker, technicianLabel: 'Operaio'),
        ],
      ),
    );

    final dir = await getApplicationDocumentsDirectory();
    final file = File(p.join(dir.path, 'bollettini',
        'bollettino_${project.id}_${DateFormat('yyyyMMdd').format(date)}_${DateTime.now().millisecondsSinceEpoch}.pdf'));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(await doc.save(), flush: true);
    return file;
  }
}
