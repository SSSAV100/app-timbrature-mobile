import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'config.dart';

/// Salva dei byte (es. una firma catturata su schermo, o una foto scelta
/// dalla galleria) in una cartella permanente dell'app, così da non
/// perderli se il sistema operativo ripulisce le cartelle temporanee/cache
/// prima che il bollettino sia stato sincronizzato con Business Central.
class LocalFiles {
  LocalFiles._();

  static Future<String> saveBytes(Uint8List bytes, String suggestedName) async {
    final dir = await getApplicationDocumentsDirectory();
    final bollettiniDir = Directory(p.join(dir.path, 'bollettini'));
    if (!await bollettiniDir.exists()) {
      await bollettiniDir.create(recursive: true);
    }
    final path = p.join(bollettiniDir.path, suggestedName);
    final file = File(path);
    await file.writeAsBytes(bytes, flush: true);
    return path;
  }

  /// Copia un file (es. una foto scelta da fotocamera/galleria, che
  /// image_picker restituisce spesso in una cartella temporanea) nella
  /// cartella permanente dell'app.
  static Future<String> copyToPermanentStorage(String sourcePath, String suggestedName) async {
    final bytes = await File(sourcePath).readAsBytes();
    return saveBytes(bytes, suggestedName);
  }

  static Future<Uint8List> readBytes(String path) => File(path).readAsBytes();

  /// Copia locale di dati letti da BC (es. elenco commesse), per usarli
  /// anche senza rete. Restituisce null se non è mai stata salvata.
  static Future<String?> readCache(String name) async {
    final file = await _cacheFile(name);
    if (!await file.exists()) return null;
    return file.readAsString();
  }

  static Future<void> writeCache(String name, String content) async {
    final file = await _cacheFile(name);
    await file.writeAsString(content, flush: true);
  }

  /// Copia locale di nome e logo della società: resta anche dopo l'uscita,
  /// perché la pagina di login la mostra (non sono dati del dipendente).
  static const brandingCacheName = 'company_branding.json';

  /// Nome della società da BC (copia locale di companyBranding), per
  /// intestare i PDF; se manca, il nome dell'app.
  static Future<String> companyName() async {
    try {
      final cached = await readCache(brandingCacheName);
      if (cached != null) {
        final rows = jsonDecode(cached) as List;
        final name = rows.isEmpty ? '' : (rows.first as Map)['name'] as String? ?? '';
        if (name.isNotEmpty) return name;
      }
    } catch (_) {}
    return AppConfig.instance.companyName;
  }

  /// Colore aziendale (#RRGGBB) dalla copia locale di companyBranding; null se manca.
  static Future<String?> cachedBrandColor() async {
    try {
      final cached = await readCache(brandingCacheName);
      if (cached == null) return null;
      final rows = jsonDecode(cached) as List;
      return rows.isEmpty ? null : (rows.first as Map)['primaryColor'] as String?;
    } catch (_) {
      return null;
    }
  }

  /// All'uscita: via le copie locali dei dati letti da BC, tranne il logo.
  static Future<void> clearCache() async {
    final dir = await getApplicationDocumentsDirectory();
    final cacheDir = Directory(p.join(dir.path, 'cache'));
    if (!await cacheDir.exists()) return;
    await for (final entity in cacheDir.list()) {
      if (p.basename(entity.path) != brandingCacheName) await entity.delete(recursive: true);
    }
  }

  static Future<File> _cacheFile(String name) async {
    final dir = await getApplicationDocumentsDirectory();
    final cacheDir = Directory(p.join(dir.path, 'cache'));
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    return File(p.join(cacheDir.path, name));
  }
}
