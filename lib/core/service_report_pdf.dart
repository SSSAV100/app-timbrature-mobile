import 'dart:io';
import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/service_action.dart';
import '../models/service_assignment.dart';
import '../models/app_user.dart';
import 'report_pdf.dart';
import 'service_markup.dart';

/// Rapporto di intervento Service firmato dal cliente: condiviso subito col
/// cliente e allegato all'ordine di assistenza in BC (serviceAttachments).
/// Ore e materiali sono quelli inseriti dall'app su questo intervento.
class ServiceReportPdf {
  ServiceReportPdf._();

  static Future<File> generate({
    required ServiceAssignment assignment,
    required List<ServiceAction> actions,
    required String workDone,
    required String clientName,
    Uint8List? signaturePng,
    String terms = '',
    // Bollettino su offerta (11.12.2026): frase con l'offerta, manodopera extra scritta a
    // mano; niente ore, trasferta né firma, il materiale è tutto extra.
    String? quoteText,
    List<Map<String, dynamic>> extraLabor = const [],
  }) async {
    final quote = quoteText != null;
    final c = await ReportCompany.load();
    final technician = AppUser.current?.fullName ?? '';
    final doc = pw.Document();
    final dateFormat = DateFormat('dd.MM.yyyy');
    final today = dateFormat.format(DateTime.now());
    final hours = actions.where((a) => a.kind == ServiceActionKind.hours).toList();
    final materials = actions.where((a) => a.kind == ServiceActionKind.material).toList();
    final a = assignment;

    String day(Object? iso) {
      final d = DateTime.tryParse('${iso ?? ''}');
      return d == null ? '' : dateFormat.format(d);
    }

    String time(Object? t) => t is String && t.length >= 5 ? t.substring(0, 5) : '';

    // Ore indicate con la maggiorazione (come in BC); sugli ordini con offerta non si stampano.
    final hourRows = <List<String>>[];
    var totalHours = 0.0;
    for (final h in hours) {
      final value = ServiceMarkup.apply((h.payload['hoursService'] as num? ?? 0).toDouble());
      totalHours += value;
      final from = time(h.payload['startTime']);
      final to = time(h.payload['endTime']);
      hourRows.add([
        day(h.payload['date']),
        'Ore ${technician.isEmpty ? 'tecnico' : technician}${from.isEmpty ? '' : ' ($from-$to)'}',
        ReportPdf.hours(value),
        'h',
      ]);
    }
    final travel = !quote && a.travelFeeAmount > 0;
    if (travel) {
      hourRows.add([
        '',
        '${a.travelFeeDescription.isEmpty ? 'Trasferta zona ${a.zoneCode}' : a.travelFeeDescription}'
            ' · CHF ${a.travelFeeAmount.toStringAsFixed(2)}',
        '1',
        'forfait',
      ]);
    }
    final toDo = [a.orderDescription, a.workDescription].where((t) => t.trim().isNotEmpty).join('\n');

    doc.addPage(
      pw.MultiPage(
        pageTheme: ReportPdf.pageTheme(),
        header: (context) => ReportPdf.header(c, quote ? 'Bollettino di intervento' : 'Rapporto di intervento', a.orderNo),
        footer: (context) => ReportPdf.footer(context, c),
        build: (context) => [
          ReportPdf.boxes([
            ReportPdf.infoBox(c, 'Intervento', [
              ('Ordine', a.orderNo),
              ('Data', today),
              ('Pianificato',
                  '${dateFormat.format(a.allocationDate)}${a.plannedTimeRange == null ? '' : ' ${a.plannedTimeRange!.replaceAll('–', '-')}'}'),
              ('Tecnico', technician),
              ('Vs. rif.', a.yourReference),
              if (quote) ('Offerta', a.quoteNo),
            ]),
            ReportPdf.infoBox(c, 'Cliente', [
              ('', a.billToName.isEmpty ? a.customerName : a.billToName),
              ('', a.billToAddress),
              ('', a.billToCity),
            ]),
            ReportPdf.infoBox(c, 'Ubicazione intervento', [
              ('', a.customerName),
              ('', a.address),
              ('', '${a.postCode} ${a.city}'.trim()),
              ('Contatto', a.contactName),
              ('Telefono', a.phone),
              ('Oggetto', a.itemDescription),
            ]),
          ]),
          if (toDo.isNotEmpty) ReportPdf.textSection(c, 'Lavoro da eseguire', toDo),
          ReportPdf.textSection(c, 'Lavoro eseguito', workDone),
          if (quote) ...[
            pw.SizedBox(height: 10),
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.all(6),
              decoration: pw.BoxDecoration(border: pw.Border.all(color: c.color, width: 0.8)),
              child: pw.Text(quoteText, style: const pw.TextStyle(fontWeight: pw.FontWeight.bold)),
            ),
          ],
          if (!quote && hourRows.isNotEmpty)
            ReportPdf.table(c, 'Prestazioni', ['Data', 'Descrizione', 'Quantità', 'UM'], hourRows,
                flex: [1.3, 5, 1.2, 0.9],
                numeric: {2},
                total: hours.isEmpty ? null : ['', 'Totale ore', ReportPdf.hours(totalHours), 'h']),
          if (materials.isNotEmpty)
            ReportPdf.table(
                c,
                quote ? 'Materiale extra' : 'Materiale',
                ['Materiale', 'Quantità'],
                [for (final m in materials) [ReportPdf.materialText(m.payload), ReportPdf.qty(m.payload['quantity'] as num?)]],
                flex: [6.3, 1.2],
                numeric: {1}),
          if (quote && extraLabor.isNotEmpty)
            ReportPdf.table(
                c,
                'Manodopera extra',
                ['Nome', 'Ore'],
                [for (final l in extraLabor) ['${l['workerName']}', ReportPdf.hours((l['hours'] as num).toDouble())]],
                flex: [6.3, 1.2],
                numeric: {1},
                total: [
                  'Totale',
                  ReportPdf.hours(extraLabor.fold(0.0, (s, l) => s + (l['hours'] as num).toDouble())),
                ]),
          if (!quote && terms.isNotEmpty) ...[
            pw.SizedBox(height: 12),
            pw.Text(terms, style: const pw.TextStyle(fontSize: 8, color: ReportPdf.muted)),
          ],
          if (!quote && signaturePng != null)
            ReportPdf.signature(c, png: signaturePng, clientName: clientName, date: today, technician: technician),
        ],
      ),
    );

    final dir = await getApplicationDocumentsDirectory();
    final file = File(
        p.join(dir.path, 'bollettini',
            '${quote ? 'bollettino' : 'rapporto'}_${assignment.orderNo}_${DateTime.now().millisecondsSinceEpoch}.pdf'));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(await doc.save(), flush: true);
    return file;
  }
}
