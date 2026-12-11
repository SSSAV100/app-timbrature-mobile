import 'dart:convert';
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'config.dart';
import 'local_files.dart';

/// Dati della società per i bollettini PDF, dalla copia locale di companyBranding
/// (Informazioni società + Setup App Timbrature). Valgono anche offline.
class ReportCompany {
  final String name;
  final String address;
  final String postCodeCity;
  final String phone;
  final String email;
  final String homePage;
  final String vatNo;
  final String footer;
  final Uint8List? logo;
  final PdfColor color;

  const ReportCompany({
    required this.name,
    this.address = '',
    this.postCodeCity = '',
    this.phone = '',
    this.email = '',
    this.homePage = '',
    this.vatNo = '',
    this.footer = '',
    this.logo,
    required this.color,
  });

  static Future<ReportCompany> load() async {
    Map row = const {};
    try {
      final cached = await LocalFiles.readCache(LocalFiles.brandingCacheName);
      if (cached != null) {
        final rows = jsonDecode(cached) as List;
        if (rows.isNotEmpty) row = rows.first as Map;
      }
    } catch (_) {}
    String s(String key) => (row[key] as String? ?? '').trim();
    Uint8List? logo;
    try {
      if (s('logoBase64').isNotEmpty) logo = base64Decode(s('logoBase64'));
    } catch (_) {}
    return ReportCompany(
      name: s('name').isEmpty ? AppConfig.instance.companyName : s('name'),
      address: s('address'),
      postCodeCity: '${s('postCode')} ${s('city')}'.trim(),
      phone: s('phone'),
      email: s('email'),
      homePage: s('homePage'),
      vatNo: s('vatNo'),
      footer: s('reportFooter'),
      logo: logo,
      color: _color(s('primaryColor')),
    );
  }

  static PdfColor _color(String hex) {
    final h = hex.replaceAll('#', '');
    if (h.length == 6 && int.tryParse(h, radix: 16) != null) return PdfColor.fromHex('#$h');
    return PdfColor.fromHex('#1080E8');
  }
}

/// Stile comune dei bollettini dell'app (rapporto Service, bollettino su offerta,
/// bollettino a regia), 11.12.2026: contenuto del bollettino di lavoro del vecchio NAV
/// del cliente, aspetto delle sue nuove fatture (logo a destra, dati società a sinistra,
/// fascia del titolo e intestazioni delle tabelle nel colore aziendale, righe alternate,
/// riquadri grigi, piè di pagina con slogan e sito).
class ReportPdf {
  ReportPdf._();

  static const grey = PdfColor.fromInt(0xFFEFEFEF);
  static const border = PdfColor.fromInt(0xFFD9D9D9);
  static const muted = PdfColor.fromInt(0xFF808080);

  static pw.ThemeData theme() => pw.ThemeData.withFont(
        base: pw.Font.helvetica(),
        bold: pw.Font.helveticaBold(),
        italic: pw.Font.helveticaOblique(),
        boldItalic: pw.Font.helveticaBoldOblique(),
      ).copyWith(defaultTextStyle: const pw.TextStyle(fontSize: 9));

  static pw.PageTheme pageTheme() => pw.PageTheme(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(42, 28, 42, 28),
        theme: theme(),
      );

  /// Dati società a sinistra, logo a destra, poi la fascia colorata con titolo e numero.
  static pw.Widget header(ReportCompany c, String title, String number) {
    final contacts = [
      if (c.phone.isNotEmpty) 'Tel. ${c.phone}',
      if (c.email.isNotEmpty) c.email,
    ].join('  ·  ');
    return pw.Column(children: [
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(c.name, style: const pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
                if (c.address.isNotEmpty) pw.Text(c.address),
                if (c.postCodeCity.isNotEmpty) pw.Text(c.postCodeCity),
                if (contacts.isNotEmpty) pw.Text(contacts),
                if (c.vatNo.isNotEmpty) pw.Text('IVA ${c.vatNo}', style: const pw.TextStyle(color: muted)),
              ],
            ),
          ),
          if (c.logo != null)
            pw.Container(
              width: 170,
              height: 64,
              alignment: pw.Alignment.topRight,
              child: pw.Image(pw.MemoryImage(c.logo!), fit: pw.BoxFit.contain),
            ),
        ],
      ),
      pw.SizedBox(height: 12),
      pw.Container(
        color: c.color,
        padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        child: pw.Row(children: [
          pw.Expanded(
            child: pw.Text(title.toUpperCase(),
                style: const pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: PdfColors.white)),
          ),
          pw.Text(number, style: const pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: PdfColors.white)),
        ]),
      ),
      pw.SizedBox(height: 10),
    ]);
  }

  /// Slogan a sinistra e sito a destra (come il bollettino NAV del cliente), numero di pagina.
  static pw.Widget footer(pw.Context context, ReportCompany c) => pw.Column(children: [
        pw.Divider(color: border, height: 12),
        pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
          pw.Expanded(child: pw.Text(c.footer, style: const pw.TextStyle(fontSize: 8.5))),
          if (c.homePage.isNotEmpty)
            pw.Text(c.homePage.replaceFirst(RegExp(r'^https?://'), ''),
                style: pw.TextStyle(fontWeight: pw.FontWeight.bold, color: c.color, fontSize: 9.5)),
        ]),
        pw.SizedBox(height: 3),
        pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text('Pagina ${context.pageNumber} / ${context.pagesCount}',
              style: const pw.TextStyle(fontSize: 7, color: muted)),
        ),
      ]);

  /// Riquadro con titolo colorato e righe etichetta/valore (le righe vuote non si stampano).
  static pw.Widget infoBox(ReportCompany c, String title, List<(String, String)> rows) => pw.Container(
        decoration: pw.BoxDecoration(border: pw.Border.all(color: border, width: 0.5)),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Container(
              color: grey,
              padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              child: pw.Text(title.toUpperCase(),
                  style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold, color: c.color)),
            ),
            pw.Padding(
              padding: const pw.EdgeInsets.fromLTRB(6, 4, 6, 6),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  for (final (label, value) in rows.where((r) => r.$2.trim().isNotEmpty))
                    label.isEmpty
                        ? pw.Text(value)
                        : pw.Padding(
                            padding: const pw.EdgeInsets.only(bottom: 1.5),
                            child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                              pw.SizedBox(width: 62, child: pw.Text(label, style: const pw.TextStyle(color: muted))),
                              pw.Expanded(child: pw.Text(value)),
                            ]),
                          ),
                ],
              ),
            ),
          ],
        ),
      );

  /// Riquadri affiancati della stessa altezza.
  static pw.Widget boxes(List<pw.Widget> children) => pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) pw.SizedBox(width: 8),
            pw.Expanded(child: children[i]),
          ],
        ],
      );

  /// Titolo di sezione e testo su fondo grigio.
  static pw.Widget textSection(ReportCompany c, String title, String text) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.SizedBox(height: 10),
          sectionTitle(c, title),
          pw.Container(
            color: grey,
            padding: const pw.EdgeInsets.all(6),
            child: pw.Text(text.trim().isEmpty ? '-' : text.trim()),
          ),
        ],
      );

  static pw.Widget sectionTitle(ReportCompany c, String title) => pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 3),
        child: pw.Text(title.toUpperCase(),
            style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: c.color)),
      );

  /// Tabella con intestazione colorata e righe alternate. [numeric] = colonne allineate a destra;
  /// [total] = riga finale in grassetto.
  static pw.Widget table(
    ReportCompany c,
    String title,
    List<String> headers,
    List<List<String>> rows, {
    required List<double> flex,
    Set<int> numeric = const {},
    List<String>? total,
  }) {
    pw.Widget cell(String text, int col, {bool head = false, bool bold = false}) => pw.Padding(
          padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 3),
          child: pw.Text(text,
              textAlign: numeric.contains(col) ? pw.TextAlign.right : pw.TextAlign.left,
              style: pw.TextStyle(
                fontWeight: head || bold ? pw.FontWeight.bold : pw.FontWeight.normal,
                color: head ? PdfColors.white : PdfColors.black,
              )),
        );
    return pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
      pw.SizedBox(height: 10),
      sectionTitle(c, title),
      pw.Table(
        border: const pw.TableBorder(horizontalInside: pw.BorderSide(color: border, width: 0.5),
            bottom: pw.BorderSide(color: border, width: 0.5)),
        columnWidths: {for (var i = 0; i < flex.length; i++) i: pw.FlexColumnWidth(flex[i])},
        children: [
          pw.TableRow(
            decoration: pw.BoxDecoration(color: c.color),
            repeat: true,
            children: [for (var i = 0; i < headers.length; i++) cell(headers[i], i, head: true)],
          ),
          for (var r = 0; r < rows.length; r++)
            pw.TableRow(
              decoration: pw.BoxDecoration(color: r.isOdd ? grey : PdfColors.white),
              children: [for (var i = 0; i < rows[r].length; i++) cell(rows[r][i], i)],
            ),
          if (total != null)
            pw.TableRow(children: [for (var i = 0; i < total.length; i++) cell(total[i], i, bold: true)]),
        ],
      ),
    ]);
  }

  /// Firma del cliente (immagine) con nome e data, accanto al nome del tecnico.
  static pw.Widget signature(ReportCompany c,
          {required Uint8List png,
          required String clientName,
          required String date,
          String technician = '',
          String technicianLabel = 'Tecnico'}) =>
      pw.Padding(
        padding: const pw.EdgeInsets.only(top: 14),
        child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
          pw.Expanded(
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text(technicianLabel, style: const pw.TextStyle(color: muted)),
              pw.SizedBox(height: 4),
              pw.Text(technician.isEmpty ? '-' : technician),
            ]),
          ),
          pw.SizedBox(width: 16),
          pw.Expanded(
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text('Firma del cliente', style: const pw.TextStyle(color: muted)),
              pw.Container(
                height: 70,
                alignment: pw.Alignment.bottomLeft,
                child: pw.Image(pw.MemoryImage(png), height: 66),
              ),
              pw.Container(height: 0.5, color: muted),
              pw.SizedBox(height: 2),
              pw.Text([if (clientName.isNotEmpty) clientName, date].join('  ·  '),
                  style: const pw.TextStyle(color: muted, fontSize: 8)),
            ]),
          ),
        ]),
      );

  static String hours(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

  static String qty(num? v) {
    final d = (v ?? 0).toDouble();
    return d == d.roundToDouble() ? d.toStringAsFixed(0) : '$d';
  }

  /// Testo di una riga materiale (testo libero, o articolo per le app vecchie).
  static String materialText(Map<String, dynamic> m) =>
      (m['description'] as String?) ?? '${m['itemNo'] ?? ''} ${m['_itemDescription'] ?? ''}'.trim();
}
