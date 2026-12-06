import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/models.dart';
import '../../services/chapter_service.dart';
import '../../services/library_store.dart';
import '../../services/manual_import.dart';
import '../widgets.dart';

/// Settings › Manual Library Import: search a title, tap it, type the chapter you're on, repeat.
/// Chapters are matched in the background, so adding never waits on a chapter list.
class ManualImportPage extends StatefulWidget {
  const ManualImportPage({super.key});
  @override
  State<ManualImportPage> createState() => _ManualImportPageState();
}

class _Added {
  _Added(this.id, this.chapter, {required this.wasSaved});
  final String id;
  double chapter;

  /// Already in the library before this import: Undo then only cancels the pending match.
  final bool wasSaved;
}

class _ManualImportPageState extends State<ManualImportPage> {
  final store = LibraryStore.instance;
  final importer = ManualImport.instance;
  final _query = TextEditingController();
  final _queryFocus = FocusNode();
  final List<SearchResult> _results = [];
  final List<_Added> _added = [];
  bool _searching = false;
  int _answered = 0, _total = 0, _generation = 0;

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    _queryFocus.dispose();
    super.dispose();
  }

  Timer? _debounce;

  /// Searches shortly after the last keystroke, so results appear as you type.
  void _typed(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () {
      if (mounted && _query.text.trim().length >= 2) _search();
    });
  }

  void _search() {
    final q = _query.text.trim();
    if (q.isEmpty) return;
    final gen = ++_generation;
    final sources = store.settings.enabledOrder;
    setState(() {
      _results.clear();
      _answered = 0;
      _total = sources.length;
      _searching = sources.isNotEmpty;
    });
    for (final id in sources) {
      ChapterService.searchOne(id, q).then((r) {
        if (gen != _generation || !mounted) return;
        setState(() {
          for (final m in r.$2) {
            ChapterService.add(m, _results);
          }
          if (++_answered >= _total) _searching = false;
        });
      });
    }
  }

  static double? _parse(String text) {
    final d = double.tryParse(text.trim().replaceAll(',', '.'));
    return d == null || d < 0 || d.isNaN || d.isInfinite ? null : d;
  }

  /// Small number pad dialog: type the chapter, press return. Null if cancelled.
  Future<double?> _askChapter(String title, {double? initial}) {
    final field = TextEditingController(text: initial == null ? '' : ChapterKey.format(initial));
    return showDialog<double>(
      context: context,
      builder: (context) {
        String? error;
        return StatefulBuilder(
          builder: (context, setLocal) {
            void submit() {
              final v = _parse(field.text);
              if (v == null) {
                setLocal(() => error = 'Type a chapter number, like 45');
                return;
              }
              Navigator.pop(context, v);
            }

            return AlertDialog(
              title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
              content: TextField(
                controller: field,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: "Chapter you're on",
                  hintText: 'e.g. 45',
                  errorText: error,
                ),
                onSubmitted: (_) => submit(),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
                FilledButton(onPressed: submit, child: Text(initial == null ? 'Add' : 'Save')),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _pick(SearchResult r) async {
    final existing = store.series.values.where((s) => r.links.any((l) => s.link(l.source)?.ref == l.ref)).firstOrNull;
    final chapter = await _askChapter(r.title);
    if (chapter == null || !mounted) return;
    final s = store.manualImport(r.links, chapter);
    importer.enqueue(s.id);
    setState(() {
      _added.removeWhere((a) => a.id == s.id);
      _added.insert(0, _Added(s.id, chapter, wasSaved: existing?.inLibrary == true));
      // Ready for the next title straight away.
      _generation++;
      _results.clear();
      _searching = false;
      _query.clear();
    });
    _queryFocus.requestFocus();
  }

  Future<void> _edit(_Added a) async {
    final s = store.series[a.id];
    if (s == null) return;
    final chapter = await _askChapter(s.title, initial: a.chapter);
    if (chapter == null || !mounted) return;
    store.manualImport(s.links, chapter);
    importer.enqueue(a.id);
    setState(() => a.chapter = chapter);
  }

  void _undo(_Added a) {
    if (a.wasSaved) {
      store.mutate(a.id, (s) => s.importChapter = null);
    } else {
      store.remove(a.id);
    }
    importer.states.remove(a.id);
    setState(() => _added.remove(a));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final note = TextStyle(fontSize: 12, color: cs.outline);
    return Scaffold(
      appBar: AppBar(title: const Text('Manual Library Import')),
      body: ListenableBuilder(
        listenable: Listenable.merge([importer, store]),
        builder: (context, _) => CustomScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "Search a title, tap it, and type the chapter you're on. Earlier chapters are marked read, "
                      'the title goes to Reading, and Continue reading starts at that chapter.',
                      style: note,
                    ),
                    const SizedBox(height: 10),
                    SearchBar(
                      controller: _query,
                      focusNode: _queryFocus,
                      autoFocus: true,
                      hintText: 'Title',
                      leading: const Icon(Icons.search),
                      onChanged: _typed,
                      onSubmitted: (_) => _search(),
                      textInputAction: TextInputAction.search,
                    ),
                    if (_searching) ...[
                      const SizedBox(height: 8),
                      Text('$_answered of $_total sites answered', style: note),
                      const SizedBox(height: 4),
                      LinearProgressIndicator(value: _total == 0 ? null : _answered / _total),
                    ],
                  ],
                ),
              ),
            ),
            SliverList.builder(itemCount: _results.length, itemBuilder: (context, i) => _resultTile(_results[i], cs)),
            if (_added.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
                  child: Text('Added (${_added.length})', style: TextStyle(fontWeight: FontWeight.w600, color: cs.primary)),
                ),
              ),
            SliverList.builder(itemCount: _added.length, itemBuilder: (context, i) => _addedTile(_added[i], cs, note)),
            const SliverToBoxAdapter(child: SizedBox(height: 40)),
          ],
        ),
      ),
    );
  }

  Widget _resultTile(SearchResult r, ColorScheme cs) {
    final saved = store.series.values.any((s) => s.inLibrary && r.links.any((l) => s.link(l.source)?.ref == l.ref));
    return ListTile(
      key: ValueKey(r.id),
      leading: SizedBox(width: 40, child: CoverImage(url: r.cover?.coverUrl, source: r.cover?.source, radius: 4)),
      title: Text(r.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            if (saved) Pill('In library', color: cs.primary),
            for (final l in r.links.take(4)) SourceBadge(l.source),
            if (r.links.length > 4) Text('+${r.links.length - 4}', style: TextStyle(fontSize: 11, color: cs.outline)),
          ],
        ),
      ),
      trailing: const Icon(Icons.add),
      onTap: () => _pick(r),
    );
  }

  Widget _addedTile(_Added a, ColorScheme cs, TextStyle note) {
    final s = store.series[a.id];
    if (s == null) return const SizedBox.shrink();
    final typed = 'Chapter ${ChapterKey.format(a.chapter)}';
    final hit = importer.matched[a.id];
    final (String status, Widget icon) = switch (importer.states[a.id]) {
      ImportState.matching || null => (
        '$typed · finding chapters…',
        const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
      ),
      ImportState.matched => (
        hit == null ? '$typed · ready' : 'Continues at ${hit.displayTitle}',
        Icon(Icons.check_circle, color: cs.primary),
      ),
      ImportState.failed => (
        "$typed · couldn't load chapters yet. It's matched when you open the title.",
        Icon(Icons.schedule, color: cs.outline),
      ),
    };
    return ListTile(
      key: ValueKey('added-${a.id}'),
      leading: SizedBox(width: 40, child: CoverImage(url: s.coverUrl, source: s.coverSource, radius: 4)),
      title: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Row(
        children: [
          icon,
          const SizedBox(width: 8),
          Expanded(child: Text(status, style: note)),
        ],
      ),
      onTap: () => _edit(a),
      trailing: IconButton(tooltip: 'Undo', icon: const Icon(Icons.undo), onPressed: () => _undo(a)),
    );
  }
}
