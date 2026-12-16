import 'dart:io';

import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'bc_api_service.dart';

/// Documento dell'ufficio su un ordine di assistenza (foto, scheda tecnica, schema…).
class ServiceDocument {
  final int id;
  final String orderNo;
  final String fileName;
  final String extension;
  final DateTime? attachedAt;

  const ServiceDocument({
    required this.id,
    required this.orderNo,
    required this.fileName,
    required this.extension,
    this.attachedAt,
  });

  factory ServiceDocument.fromJson(Map<String, dynamic> json) => ServiceDocument(
        id: (json['id'] as num?)?.toInt() ?? 0,
        orderNo: json['orderNo'] as String? ?? '',
        fileName: json['fileName'] as String? ?? '',
        extension: (json['fileExtension'] as String? ?? '').toLowerCase(),
        attachedAt: DateTime.tryParse(json['attachedAt'] as String? ?? ''),
      );

  bool get isImage => const {'jpg', 'jpeg', 'png', 'gif', 'heic', 'webp', 'bmp'}.contains(extension);
  bool get isPdf => extension == 'pdf';
}

/// Documenti per il montatore (richiesta del cliente, 16.12.2026).
///
/// L'ufficio allega i file all'ordine in BC (riquadro Allegati); l'app li elenca nel
/// dettaglio dell'intervento e li apre con il visualizzatore del telefono. I file si
/// scaricano in anticipo per gli interventi di oggi e domani ([prefetch]), così si aprono
/// anche senza rete (cantine, cantieri). Stanno in cache/documents: l'Esci li cancella
/// (LocalFiles.clearCache), e quelli non più assegnati vengono tolti a ogni elenco nuovo.
class ServiceDocuments {
  ServiceDocuments._();
  static final instance = ServiceDocuments._();

  List<ServiceDocument>? _all;
  Future<List<ServiceDocument>>? _loading;

  /// Tutti i documenti degli interventi assegnati (dall'ultima lettura, o da BC).
  Future<List<ServiceDocument>> all({bool refresh = false}) {
    if (!refresh && _all != null) return Future.value(_all);
    return _loading ??= () async {
      try {
        final rows = await BcApiService.instance.fetchServiceDocuments();
        _all = rows.map(ServiceDocument.fromJson).where((d) => d.id != 0).toList();
        await _removeStale(_all!);
        return _all!;
      } finally {
        _loading = null;
      }
    }();
  }

  Future<List<ServiceDocument>> forOrder(String orderNo, {bool refresh = false}) async =>
      (await all(refresh: refresh)).where((d) => d.orderNo == orderNo).toList();

  Future<Directory> _dir() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(base.path, 'cache', 'documents'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> _file(ServiceDocument d) async {
    final safe = d.fileName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    return File(p.join((await _dir()).path, '${d.id}_$safe'));
  }

  Future<bool> isDownloaded(ServiceDocument d) async => (await _file(d)).exists();

  /// Il file sul telefono, scaricato da BC se non c'è ancora.
  Future<File> ensure(ServiceDocument d) async {
    final file = await _file(d);
    if (await file.exists() && await file.length() > 0) return file;
    final bytes = await BcApiService.instance.fetchServiceDocumentContent(d.id);
    final tmp = File('${file.path}.part');
    await tmp.writeAsBytes(bytes, flush: true);
    return tmp.rename(file.path);
  }

  /// Apre il documento con l'app del telefono (PDF, immagini…). Null = aperto; altrimenti
  /// il motivo, da mostrare.
  Future<String?> open(ServiceDocument d) async {
    final file = await ensure(d);
    final result = await OpenFilex.open(file.path);
    if (result.type == ResultType.done) return null;
    if (result.type == ResultType.noAppToOpen) {
      return 'Sul telefono non c\'è un\'app per aprire i file .${d.extension}.';
    }
    return result.message;
  }

  /// Scarica in anticipo i documenti degli ordini indicati (oggi e domani), senza errori:
  /// senza rete riprova al prossimo elenco.
  Future<void> prefetch(Set<String> orderNos) async {
    if (orderNos.isEmpty) return;
    try {
      final docs = (await all(refresh: true)).where((d) => orderNos.contains(d.orderNo));
      for (final d in docs) {
        if (await isDownloaded(d)) continue;
        try {
          await ensure(d);
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// Toglie dal telefono i documenti che non sono più negli interventi assegnati.
  Future<void> _removeStale(List<ServiceDocument> current) async {
    try {
      final keep = <String>{for (final d in current) p.basename((await _file(d)).path)};
      await for (final entity in (await _dir()).list()) {
        if (entity is File && !keep.contains(p.basename(entity.path))) await entity.delete();
      }
    } catch (_) {}
  }
}
