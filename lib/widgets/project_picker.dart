import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/local_files.dart';
import '../core/theme.dart';
import '../models/project.dart';
import 'app_sheet.dart';

/// Scelta del progetto con ricerca (richiesta del cliente, 21.12.2026, 0.24.0): con centinaia
/// di commesse aperte l'elenco a tendina non bastava. Il campo apre un pannello con la ricerca
/// per numero o descrizione (tutte le parole scritte, in qualsiasi ordine) e, a ricerca vuota,
/// gli ultimi progetti usati su questo telefono.
class ProjectPickerField extends StatelessWidget {
  final List<Project> projects;
  final Project? value;
  final String label;
  final ValueChanged<Project> onChanged;
  final String? errorText;

  const ProjectPickerField({
    super.key,
    required this.projects,
    required this.value,
    required this.onChanged,
    this.label = 'Progetto/cantiere',
    this.errorText,
  });

  @override
  Widget build(BuildContext context) {
    final selected = value;
    return InkWell(
      onTap: () async {
        final picked = await pickProject(context, projects);
        if (picked != null) onChanged(picked);
      },
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          errorText: errorText,
          suffixIcon: const Icon(Icons.search),
        ),
        isEmpty: selected == null,
        child: selected == null
            ? null
            : Text('${selected.id} · ${selected.description}', maxLines: 2, overflow: TextOverflow.ellipsis),
      ),
    );
  }
}

/// Apre la ricerca e restituisce il progetto scelto (null = annullato). Il progetto scelto
/// diventa il primo degli ultimi usati.
Future<Project?> pickProject(BuildContext context, List<Project> projects) async {
  final recentIds = await RecentProjects.load();
  if (!context.mounted) return null;
  final picked = await showAppSheet<Project>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _ProjectSearchSheet(projects: projects, recentIds: recentIds),
  );
  if (picked != null) await RecentProjects.add(picked.id);
  return picked;
}

/// Ultimi progetti scelti su questo telefono (copia locale, tolta all'uscita come le altre).
class RecentProjects {
  static const _cacheName = 'recent_projects.json';
  static const max = 5;

  static Future<List<String>> load() async {
    try {
      final raw = await LocalFiles.readCache(_cacheName);
      if (raw == null) return [];
      return (jsonDecode(raw) as List).cast<String>();
    } catch (_) {
      return [];
    }
  }

  static Future<void> add(String projectId) async {
    final ids = await load();
    ids
      ..remove(projectId)
      ..insert(0, projectId);
    try {
      await LocalFiles.writeCache(_cacheName, jsonEncode(ids.take(max).toList()));
    } catch (_) {}
  }

  /// Il più recente tra quelli ancora nell'elenco, per proporlo nei moduli.
  static Future<Project?> mostRecent(List<Project> projects) async {
    for (final id in await load()) {
      for (final p in projects) {
        if (p.id == id) return p;
      }
    }
    return null;
  }
}

class _ProjectSearchSheet extends StatefulWidget {
  final List<Project> projects;
  final List<String> recentIds;

  const _ProjectSearchSheet({required this.projects, required this.recentIds});

  @override
  State<_ProjectSearchSheet> createState() => _ProjectSearchSheetState();
}

class _ProjectSearchSheetState extends State<_ProjectSearchSheet> {
  final _controller = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  List<Project> get _recent => [
        for (final id in widget.recentIds)
          ...widget.projects.where((p) => p.id == id).take(1),
      ];

  List<Project> get _matches {
    final words = _query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return widget.projects;
    return widget.projects.where((p) {
      final text = '${p.id} ${p.description}'.toLowerCase();
      return words.every(text.contains);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final searching = _query.trim().isNotEmpty;
    final recent = searching ? const <Project>[] : _recent;
    final matches = _matches;

    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: SizedBox(
        height: (media.size.height - media.viewInsets.bottom) * 0.85,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
              child: TextField(
                controller: _controller,
                autofocus: sheetAutofocus(context),
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  labelText: 'Cerca progetto',
                  hintText: 'Numero o descrizione',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear),
                          onPressed: () => setState(() {
                            _controller.clear();
                            _query = '';
                          }),
                        ),
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
            Expanded(
              child: ListView(
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  if (recent.isNotEmpty) ...[
                    _header('Ultimi usati'),
                    for (final p in recent) _tile(p, recentIcon: true),
                    _header('Tutti i progetti'),
                  ],
                  if (matches.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(20),
                      child: Text('Nessun progetto trovato.', style: TextStyle(color: AppColors.textSecondary)),
                    )
                  else
                    for (final p in matches) _tile(p),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Align(
                alignment: Alignment.centerRight,
                child: TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Annulla')),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
        child: Text(text,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.textSecondary)),
      );

  Widget _tile(Project p, {bool recentIcon = false}) => ListTile(
        dense: true,
        leading: Icon(recentIcon ? Icons.history : Icons.work_outline, size: 20),
        title: Text(p.description, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text(p.id),
        onTap: () => Navigator.of(context).pop(p),
      );
}
