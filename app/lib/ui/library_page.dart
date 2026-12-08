import 'package:material_ui/material_ui.dart';

import '../core/kv.dart';
import '../models/models.dart';
import '../services/chapter_service.dart';
import '../services/library_jobs.dart';
import '../services/library_store.dart';
import '../services/tags.dart';
import 'history_page.dart';
import 'series_page.dart';
import 'widgets.dart';

/// Saved titles: All / Reading / Read / Dropped / Planning to Read / your folders, genre filter, sort, search.
class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});
  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  final store = LibraryStore.instance;
  final updater = LibraryUpdater.instance;
  String _filter = '';
  bool _searching = false;
  String _shelf = KV.get<String>('libraryShelf') ?? 'all';
  Set<String> _include = {}, _exclude = {};

  @override
  void initState() {
    super.initState();
    updater.fillGenres();
  }

  String get _validShelf {
    if (_shelf.startsWith('folder:') && !store.folders.any((f) => 'folder:${f.id}' == _shelf)) return 'all';
    return _shelf;
  }

  void _setShelf(String s) {
    setState(() => _shelf = s);
    KV.set('libraryShelf', s);
  }

  bool _onShelf(Series s, String shelf) {
    if (shelf == 'all') return true;
    if (shelf.startsWith('status:')) return s.readStatus?.name == shelf.substring(7);
    return store.isIn(s.id, shelf.substring(7));
  }

  List<Series> _items() {
    final shelf = _validShelf;
    final f = _filter.toLowerCase();
    return store.sorted(
      store.library.where((s) {
        if (!_onShelf(s, shelf)) return false;
        if (_include.isNotEmpty || _exclude.isNotEmpty) {
          final keys = s.genreKeys;
          if (!_include.every(keys.contains) || _exclude.any(keys.contains)) return false;
        }
        bool has(String t) => t.toLowerCase().contains(f);
        return f.isEmpty || has(s.title) || s.altTitles.any(has) || s.authors.any(has) || s.genres.any(has);
      }).toList(),
    );
  }

  String get _title {
    final shelf = _validShelf;
    if (shelf.startsWith('status:')) return ReadStatus.parse(shelf.substring(7))?.label ?? 'Library';
    if (shelf.startsWith('folder:')) return store.folders.where((f) => 'folder:${f.id}' == shelf).firstOrNull?.name ?? 'Library';
    return 'Library';
  }

  void _openSeries(String id, {bool cont = false}) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => SeriesPage(seriesId: id, autoContinue: cont)));

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([store, updater]),
      builder: (context, _) {
        final items = _items();
        return Scaffold(
          appBar: AppBar(
            title: _searching
                ? TextField(
                    autofocus: true,
                    decoration: const InputDecoration(hintText: 'Filter by title, author or genre', border: InputBorder.none),
                    onChanged: (v) => setState(() => _filter = v),
                  )
                : Text(_title),
            actions: [
              IconButton(
                tooltip: 'History',
                icon: const Icon(Icons.history),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const HistoryPage())),
              ),
              IconButton(
                icon: Icon(_searching ? Icons.close : Icons.search),
                onPressed: () => setState(() {
                  _searching = !_searching;
                  _filter = '';
                }),
              ),
              IconButton(
                tooltip: 'Genres',
                icon: Icon(_include.isEmpty && _exclude.isEmpty ? Icons.filter_alt_outlined : Icons.filter_alt),
                onPressed: _genreSheet,
              ),
              PopupMenuButton<LibrarySort>(
                tooltip: 'Sort',
                icon: const Icon(Icons.sort),
                initialValue: store.settings.librarySort,
                onSelected: (v) {
                  store.settings.librarySort = v;
                  store.settingsChanged();
                },
                itemBuilder: (_) => [for (final s in LibrarySort.values) PopupMenuItem(value: s, child: Text(s.label))],
              ),
              IconButton(
                tooltip: 'Check for updates',
                icon: const Icon(Icons.refresh),
                onPressed: updater.checking ? null : () => updater.check(),
              ),
            ],
          ),
          body: RefreshIndicator(
            onRefresh: () => updater.check(),
            child: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(child: _shelfBar()),
                if (_include.isNotEmpty || _exclude.isNotEmpty) SliverToBoxAdapter(child: _activeGenres()),
                if (store.importedFromSwift != null && store.importedFromSwift! > 0)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: Text(
                        'Brought over ${store.importedFromSwift} saved titles from the previous version of Mio Manga.',
                        style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.outline),
                      ),
                    ),
                  ),
                if (updater.checking)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Checking for new chapters: ${updater.done} of ${updater.total}', style: const TextStyle(fontSize: 12)),
                          const SizedBox(height: 4),
                          LinearProgressIndicator(value: updater.total == 0 ? null : updater.done / updater.total),
                        ],
                      ),
                    ),
                  ),
                if (items.isEmpty) SliverToBoxAdapter(child: _empty()),
                SliverPadding(
                  padding: const EdgeInsets.all(16),
                  sliver: SliverGrid.builder(
                    gridDelegate: kGridDelegate,
                    itemCount: items.length,
                    itemBuilder: (context, i) {
                      final s = items[i];
                      return SeriesCard(
                        key: ValueKey(s.id),
                        title: s.title,
                        coverUrl: s.coverUrl,
                        coverSource: s.coverSource,
                        badge: s.unreadCount,
                        status: s.readStatus,
                        altTitles: s.altTitles,
                        level: ContentRating.of(s.links),
                        malId: s.malId,
                        onTap: () => _openSeries(s.id),
                        onLongPress: () => _cardMenu(s),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _chip(String label, IconData icon, int count, bool selected, VoidCallback onTap, {VoidCallback? onLongPress}) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Material(
        color: selected ? cs.primary : cs.surfaceContainerHighest,
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Icon(icon, size: 16, color: selected ? cs.onPrimary : null),
                const SizedBox(width: 5),
                Text(label, style: TextStyle(fontWeight: FontWeight.w500, color: selected ? cs.onPrimary : null)),
                const SizedBox(width: 5),
                Text('$count', style: TextStyle(color: selected ? cs.onPrimary.withValues(alpha: 0.8) : cs.outline)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _shelfBar() {
    final shelf = _validShelf;
    final lib = store.library;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        children: [
          _chip('All', Icons.collections_bookmark_outlined, lib.length, shelf == 'all', () => _setShelf('all')),
          for (final st in ReadStatus.values)
            _chip(
              st.label,
              statusIcon(st),
              lib.where((s) => s.readStatus == st).length,
              shelf == 'status:${st.name}',
              () => _setShelf('status:${st.name}'),
            ),
          for (final f in store.folders)
            _chip(
              f.name,
              Icons.folder_outlined,
              f.seriesIds.where((id) => store.series[id]?.inLibrary == true).length,
              shelf == 'folder:${f.id}',
              () => _setShelf('folder:${f.id}'),
              onLongPress: () => _folderActions(f),
            ),
          ActionChip(
            avatar: const Icon(Icons.create_new_folder_outlined, size: 18),
            label: const Text('New folder'),
            shape: const StadiumBorder(),
            onPressed: () async {
              final name = await askText(context, title: 'New folder', hint: 'Folder name');
              final f = name == null ? null : store.createFolder(name);
              if (f != null) _setShelf('folder:${f.id}');
            },
          ),
        ],
      ),
    );
  }

  Future<void> _folderActions(LibraryFolder f) async {
    final pick = await pickFrom<String>(context, title: f.name, options: [('Rename', 'rename', false), ('Delete folder', 'delete', false)]);
    if (!mounted) return;
    if (pick == 'rename') {
      final n = await askText(context, title: 'Rename folder', initial: f.name);
      if (n != null) store.renameFolder(f.id, n);
    } else if (pick == 'delete') {
      if (await confirm(context, 'Delete folder "${f.name}"?', message: 'The titles stay in your library.', action: 'Delete folder', destructive: true)) {
        store.deleteFolder(f.id);
      }
    }
  }

  String _genreName(String key) {
    for (final s in store.library) {
      for (final g in s.genres) {
        if (TagMerger.key(g) == key) return g;
      }
    }
    return key;
  }

  Widget _activeGenres() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
    child: Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final k in _include) TriChip(name: _genreName(k), state: 1, onTap: () => setState(() => _include.remove(k))),
        for (final k in _exclude) TriChip(name: _genreName(k), state: 2, onTap: () => setState(() => _exclude.remove(k))),
        TextButton(onPressed: () => setState(() => _include = _exclude = {}), child: const Text('Clear')),
      ],
    ),
  );

  Widget _empty() {
    final filtered = _filter.isNotEmpty || _include.isNotEmpty || _exclude.isNotEmpty;
    final shelf = _validShelf;
    if (filtered) return const EmptyState(icon: Icons.search_off, title: 'No matches', message: 'Try another title or fewer genres.');
    if (shelf == 'all') {
      return const EmptyState(
        icon: Icons.collections_bookmark_outlined,
        title: 'Your library is empty',
        message: 'Find a manga in Search, open it and set a status to save it here.',
      );
    }
    if (shelf.startsWith('status:')) {
      return EmptyState(
        icon: Icons.menu_book,
        title: 'Nothing marked ${ReadStatus.parse(shelf.substring(7))?.label}',
        message: 'Long-press a title, or open it, to set its status.',
      );
    }
    return const EmptyState(icon: Icons.folder_open, title: 'This folder is empty', message: 'Long-press a title and choose Folders to add it here.');
  }

  Future<void> _cardMenu(Series s) async {
    final shelf = _validShelf;
    final pick = await pickFrom<String>(
      context,
      title: s.title,
      options: [
        if (s.lastChapterKey != null) ('Continue reading', 'continue', false),
        ('Status: ${s.readStatus?.label ?? 'None'}', 'status', false),
        ('Folders…', 'folders', false),
        if (shelf.startsWith('folder:')) ('Remove from this folder', 'unfolder', false),
        ('Remove from Library', 'remove', false),
      ],
    );
    if (!mounted || pick == null) return;
    switch (pick) {
      case 'continue':
        _openSeries(s.id, cont: true);
      case 'status':
        final st = await pickFrom<String>(
          context,
          title: 'Status',
          options: [
            for (final st in ReadStatus.values) (st.label, st.name, s.readStatus == st),
            if (s.readStatus != null) ('Clear status (remove from library)', '', false),
          ],
        );
        if (st == null) return;
        final status = ReadStatus.parse(st);
        List<MergedChapter>? all;
        if (status == ReadStatus.read) {
          // Completed means everything is read; use the saved chapter lists.
          final lists = await ChapterCache.read(s.id);
          if (lists != null) all = ChapterService.merge(lists, store.sourceOrder(s), s.chapterOverrides);
        }
        store.setStatus(status, s.id, chapters: all);
      case 'folders':
        await folderMenu(context, s.id);
      case 'unfolder':
        store.toggleFolder(s.id, shelf.substring(7));
      case 'remove':
        if (await confirm(context, 'Remove ${s.title} from your library?', action: 'Remove', destructive: true)) store.remove(s.id);
    }
  }

  void _genreSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheet) {
          final counts = <String, int>{}, names = <String, String>{};
          for (final s in store.library) {
            final seen = <String>{};
            for (final g in s.genres) {
              final k = TagMerger.key(g);
              if (k.isEmpty || !seen.add(k)) continue;
              names.putIfAbsent(k, () => g);
              counts[k] = (counts[k] ?? 0) + 1;
            }
          }
          final keys = names.keys.toList()..sort((a, b) => names[a]!.toLowerCase().compareTo(names[b]!.toLowerCase()));
          final missing = store.library.where((s) => s.genres.isEmpty).length;
          void cycle(String k) {
            setState(() {
              if (_include.remove(k)) {
                _exclude.add(k);
              } else if (!_exclude.remove(k)) {
                _include.add(k);
              }
            });
            setSheet(() {});
          }

          return SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.75,
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Row(
                  children: [
                    Text('Filter by genre', style: Theme.of(context).textTheme.titleLarge),
                    const Spacer(),
                    TextButton(
                      onPressed: () {
                        setState(() => _include = _exclude = {});
                        setSheet(() {});
                      },
                      child: const Text('Clear'),
                    ),
                  ],
                ),
                const Text('Tap once to show only titles with a genre, again to hide titles with it, and a third time to clear it.'),
                if (missing > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      updater.fillingGenres
                          ? 'Looking up genres for $missing saved titles…'
                          : '$missing saved title${missing == 1 ? ' has' : 's have'} no genres yet. They show only when no genre is included.',
                      style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.outline),
                    ),
                  ),
                const SizedBox(height: 12),
                if (keys.isEmpty) const EmptyState(icon: Icons.sell_outlined, title: 'No genres yet'),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final k in keys)
                      TriChip(
                        name: names[k]!,
                        state: _include.contains(k) ? 1 : (_exclude.contains(k) ? 2 : 0),
                        count: counts[k]!,
                        onTap: () => cycle(k),
                      ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
