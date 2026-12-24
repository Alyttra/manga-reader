import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/http.dart';
import '../models/models.dart';
import '../services/chapter_service.dart';
import '../services/library_jobs.dart';
import '../services/library_store.dart';
import '../services/mal.dart';
import '../services/source_quality.dart';
import '../services/tags.dart';
import '../sources/mangadex.dart';
import '../sources/source.dart';
import 'author_page.dart';
import 'reader/reader_page.dart';
import 'recommendations_page.dart';
import 'widgets.dart';

/// One manga: its sources, chapters (merged across sites), status, folders and downloads.
class SeriesPage extends StatefulWidget {
  const SeriesPage({super.key, required this.seriesId, this.autoContinue = false});
  final String seriesId;

  /// Opens the reader where you left off as soon as chapters are known (Library › Continue reading).
  final bool autoContinue;

  @override
  State<SeriesPage> createState() => _SeriesPageState();
}

class _SeriesPageState extends State<SeriesPage> {
  final store = LibraryStore.instance;
  final downloads = DownloadManager.instance;
  Map<SourceID, List<SourceChapter>> _lists = {};
  Map<SourceID, String> _failures = {};
  bool _loading = false;
  String _step = '';
  bool _newestFirst = true;
  bool _fullSummary = false;
  bool _autoContinued = false;
  List<MergedChapter> _chapters = [];
  bool _selecting = false;
  final Set<String> _picked = {};
  int? _anchor;

  Series? get _s => store.series[widget.seriesId];

  @override
  void initState() {
    super.initState();
    store.addListener(_remerge);
    SourceQuality.instance.addListener(_remerge);
    _start();
  }

  @override
  void dispose() {
    store.removeListener(_remerge);
    SourceQuality.instance.removeListener(_remerge);
    super.dispose();
  }

  void _remerge() {
    final s = _s;
    if (s == null || !mounted) return;
    final order = store.sourceOrder(s);
    setState(() => _chapters = SourceQuality.instance.apply(s, ChapterService.merge(_lists, order, s.chapterOverrides), order));
  }

  Future<void> _start() async {
    // Cached lists first, so the page is instant; then refresh in the background.
    final cached = await ChapterCache.read(widget.seriesId);
    if (cached != null && mounted) {
      _lists = cached;
      _remerge();
      // A title from Manual Library Import still waiting for its chapter to be matched.
      store.applyImport(widget.seriesId, _chapters);
      _maybeAutoContinue();
    }
    if (!mounted) return;
    await _load();
  }

  void _maybeAutoContinue() {
    if (!widget.autoContinue || _autoContinued || _chapters.isEmpty) return;
    final t = _continueTarget(_s!, _chapters);
    if (t == null) return;
    _autoContinued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _open(t.$2, t.$3));
  }

  Future<void> _load({bool linkOthers = true}) async {
    final s = _s;
    if (s == null || _loading) return;
    setState(() => _loading = true);
    final order = store.settings.enabledOrder;
    if (linkOthers) {
      final missing = order.where((id) => s.link(id) == null).length;
      if (missing > 0) {
        setState(() => _step = 'Looking for this manga on $missing other sites…');
        final found = await ChapterService.findOnOtherSources(s, order);
        if (found.isNotEmpty) {
          store.mutate(widget.seriesId, (s) {
            for (final m in found) {
              s.setLink(m);
            }
          });
        }
      }
    }
    final current = _s;
    if (current == null || !mounted) return;
    setState(() => _step = 'Loading chapters from ${current.links.length} site${current.links.length == 1 ? '' : 's'}…');
    final (lists, failures) = await ChapterService.fetchChapters(current, order);
    if (!mounted) return;
    // A site that failed this time keeps its last good list.
    final merged = {..._lists, ...lists}..removeWhere((k, _) => current.link(k) == null);
    _lists = merged;
    _failures = failures;
    _remerge();
    if (lists.isNotEmpty) await ChapterCache.write(widget.seriesId, merged);
    store.applyImport(widget.seriesId, _chapters);
    store.ingest(_chapters, widget.seriesId);
    store.markUpdatesSeen(widget.seriesId);
    setState(() => _loading = false);
    _maybeAutoContinue();
    if (_s?.inLibrary == true) LibraryUpdater.instance.fillGenresFor(widget.seriesId);
    // Checks one sample page per copy, once per title, so the sharpest copy is picked first.
    unawaited(SourceQuality.instance.probeIfNeeded(widget.seriesId, _chapters));
  }

  /// Exactly where you stopped: same chapter and page. Moves on only when that chapter was finished.
  (String, int, int)? _continueTarget(Series s, List<MergedChapter> chapters) {
    if (chapters.isEmpty) return null;
    final key = s.lastChapterKey;
    final i = key == null ? -1 : chapters.indexWhere((c) => c.matchesKey(key));
    if (i >= 0) {
      final finished = s.lastPageCount != null ? s.lastPageIndex >= s.lastPageCount! - 1 : s.isRead(chapters[i]);
      if (finished && i + 1 < chapters.length) return ('Continue: ${chapters[i + 1].displayTitle}', i + 1, 0);
      final page = s.lastPageIndex > 0 ? ', page ${s.lastPageIndex + 1}' : '';
      return ('Continue: ${chapters[i].displayTitle}$page', i, s.lastPageIndex);
    }
    final first = chapters.indexWhere((c) => !s.isRead(c));
    return ('Start reading', first < 0 ? 0 : first, 0);
  }

  void _open(int index, int page) {
    Navigator.of(context, rootNavigator: true).push(
      // Not a MaterialPageRoute: on iOS that adds a swipe-from-the-left-edge "back" gesture,
      // which clashes with turning pages. The reader closes with its back button only.
      PageRouteBuilder(
        // Opaque: once the fade ends, the pages underneath (Discover, series) stop being drawn
        // and rebuilt behind the reader, so their background work can't cost reader frames.
        opaque: true,
        pageBuilder: (_, _, _) => ReaderPage(seriesId: widget.seriesId, chapters: _chapters, start: index, startPage: page),
        transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
        transitionDuration: const Duration(milliseconds: 180),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([downloads]),
      builder: (context, _) {
        final s = _s;
        if (s == null) return const Scaffold(body: EmptyState(icon: Icons.help_outline, title: 'Manga not found'));
        final chapters = _chapters;
        final shown = _newestFirst ? List.generate(chapters.length, (i) => chapters.length - 1 - i) : List.generate(chapters.length, (i) => i);
        return Scaffold(
          appBar: AppBar(title: Text(_selecting ? '${_picked.length} selected' : s.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
          bottomNavigationBar: _selecting ? _selectionBar(s, chapters) : null,
          body: RefreshIndicator(
            onRefresh: _load,
            child: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(child: _header(s, chapters)),
                SliverToBoxAdapter(child: _sources(s)),
                SliverToBoxAdapter(child: SimilarSeriesSection(series: s)),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
                    child: Row(
                      children: [
                        Text('${chapters.length} chapters', style: Theme.of(context).textTheme.titleMedium),
                        const Spacer(),
                        TextButton(
                          onPressed: () => setState(() {
                            _selecting = !_selecting;
                            _picked.clear();
                            _anchor = null;
                          }),
                          child: Text(_selecting ? 'Done' : 'Select'),
                        ),
                        TextButton(
                          onPressed: () => setState(() => _newestFirst = !_newestFirst),
                          child: Text(_newestFirst ? 'Newest first' : 'Oldest first'),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_loading)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: Row(
                        children: [
                          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                          const SizedBox(width: 10),
                          Expanded(child: Text(_step, style: TextStyle(color: Theme.of(context).colorScheme.outline))),
                        ],
                      ),
                    ),
                  ),
                SliverList.builder(
                  itemCount: shown.length,
                  itemBuilder: (context, i) => _chapterRow(s, chapters[shown[i]], shown[i], chapters),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 40)),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _header(Series s, List<MergedChapter> chapters) {
    final cs = Theme.of(context).colorScheme;
    final target = _continueTarget(s, chapters);
    final unread = chapters.where((c) => !s.isRead(c)).length;
    final inFolders = store.folders.where((f) => f.seriesIds.contains(s.id)).length;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 140,
                child: Stack(
                  children: [
                    GestureDetector(
                      onTap: () => _pickCover(s),
                      child: CoverImage(url: s.coverUrl, source: s.coverSource),
                    ),
                    Positioned(
                      right: 4,
                      bottom: 4,
                      child: GestureDetector(
                        onTap: () => _pickCover(s),
                        child: CircleAvatar(
                          radius: 14,
                          backgroundColor: Colors.black54,
                          child: Icon(s.coverLocked ? Icons.lock : Icons.photo_library_outlined, size: 15, color: Colors.white),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(s.title, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    MalScoreBadge(title: s.title, altTitles: s.altTitles, malId: s.malId, level: ContentRating.of(s.links)),
                    ListenableBuilder(
                      listenable: MalRatings.instance,
                      builder: (context, _) {
                        final p = MalRatings.instance.score(s.title) == null ? MalRatings.instance.problem(s.title) : null;
                        return p == null ? const SizedBox.shrink() : Text(p, style: TextStyle(fontSize: 11, color: cs.outline));
                      },
                    ),
                    const SizedBox(height: 6),
                    if (s.authors.isNotEmpty)
                      Wrap(
                        spacing: 4,
                        children: [
                          for (final a in s.authors)
                            ActionChip(
                              avatar: const Icon(Icons.person_outline, size: 16),
                              label: Text(a),
                              visualDensity: VisualDensity.compact,
                              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => AuthorPage(name: a))),
                            ),
                        ],
                      ),
                    if (s.status != null) Text(s.status!, style: TextStyle(fontSize: 12, color: cs.outline)),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () => _statusMenu(s),
                          icon: Icon(statusIcon(s.readStatus), color: s.readStatus == null ? null : statusColor(s.readStatus!)),
                          label: Text(s.readStatus?.label ?? 'Add to Library'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => folderMenu(context, s.id),
                          icon: const Icon(Icons.folder_outlined),
                          label: Text(inFolders == 0 ? 'Folders' : 'In $inFolders folder${inFolders == 1 ? '' : 's'}'),
                        ),
                      ],
                    ),
                    if (target != null) ...[
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        onPressed: () => _open(target.$2, target.$3),
                        icon: const Icon(Icons.menu_book),
                        label: Text(target.$1, maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (s.genres.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final g in s.genres)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(20)),
                    child: Text(g, style: const TextStyle(fontSize: 12)),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          _notes(s),
          if ((s.summary ?? '').isNotEmpty) ...[
            const SizedBox(height: 12),
            GestureDetector(
              onTap: () => setState(() => _fullSummary = !_fullSummary),
              child: Text(s.summary!, maxLines: _fullSummary ? null : 4, overflow: _fullSummary ? null : TextOverflow.ellipsis),
            ),
          ],
          const SizedBox(height: 14),
          SegmentedButton<ReadingLayout>(
            segments: const [
              ButtonSegment(value: ReadingLayout.paged, icon: Icon(Icons.auto_stories_outlined), label: Text('Swipe pages')),
              ButtonSegment(value: ReadingLayout.vertical, icon: Icon(Icons.swap_vert), label: Text('Vertical scroll')),
            ],
            selected: {s.layout},
            onSelectionChanged: (v) => store.mutate(s.id, (s) => s.readingLayout = v.first),
          ),
          const SizedBox(height: 12),
          _downloadAll(s, chapters),
          if (chapters.isNotEmpty && unread < chapters.length) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () async {
                final ok = await confirm(
                  context,
                  'Mark all chapters as unread?',
                  message: 'Read progress for this title is cleared so you can start over. The status stays as it is.',
                  action: 'Mark all as unread',
                );
                if (ok) store.markAllUnread(s.id);
              },
              icon: const Icon(Icons.restart_alt),
              label: const Text('Mark all as unread'),
            ),
          ],
          if (chapters.isNotEmpty && unread > 0) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () async {
                final ok = await confirm(
                  context,
                  'Mark all ${chapters.length} chapters as read?',
                  message:
                      'Continue reading will pick up after the last chapter. To stop partway, long-press a chapter and choose Mark read up to here.',
                  action: 'Mark all as read',
                );
                if (ok) store.markReadThrough(s.id, chapters, chapters.length - 1);
              },
              icon: const Icon(Icons.done_all),
              label: Text('Mark all as read ($unread unread)'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _downloadAll(Series s, List<MergedChapter> chapters) {
    if (chapters.isEmpty) return const SizedBox.shrink();
    final saved = chapters.where((c) => downloads.isDownloaded(s.id, c.key)).length;
    final jobs = downloads.jobsFor(s.id);
    final failed = jobs.where((j) => j.error != null).length;
    if (jobs.isNotEmpty) {
      final active = jobs.where((j) => j.error == null).firstOrNull;
      final progress = ((saved + (active?.progress ?? 0)) / chapters.length).clamp(0.0, 1.0);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LinearProgressIndicator(value: progress),
          Row(
            children: [
              Expanded(
                child: Text(
                  failed == jobs.length
                      ? 'Downloaded $saved of ${chapters.length} chapters · $failed failed'
                      : 'Downloading $saved of ${chapters.length} chapters${failed > 0 ? ' · $failed failed' : ''}',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              if (failed > 0) TextButton(onPressed: () => downloads.retryAll(s.id), child: const Text('Retry failed')),
              TextButton(onPressed: () => downloads.cancelAll(s.id), child: const Text('Cancel', style: TextStyle(color: Colors.red))),
            ],
          ),
        ],
      );
    }
    if (saved == chapters.length) {
      return Row(
        children: [
          const Icon(Icons.download_done, color: Colors.green),
          const SizedBox(width: 6),
          Text('All ${chapters.length} chapters downloaded', style: const TextStyle(color: Colors.green)),
        ],
      );
    }
    final todo = _unreadToDownload(s, chapters);
    if (todo.isEmpty) {
      return Text('Nothing unread to download. Use Select to pick chapters.', style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.outline));
    }
    return OutlinedButton.icon(
      onPressed: () => downloads.enqueue(s, todo, auto: true),
      icon: const Icon(Icons.download),
      label: Text('Download unread (${todo.length} chapters)'),
    );
  }

  /// Every unread chapter, plus the two most recent read ones for context, minus what is saved.
  List<MergedChapter> _unreadToDownload(Series s, List<MergedChapter> chapters) {
    final context = <int>{};
    for (var i = chapters.length - 1; i >= 0 && context.length < 2; i--) {
      if (s.isRead(chapters[i])) context.add(i);
    }
    return [
      for (var i = 0; i < chapters.length; i++)
        if ((!s.isRead(chapters[i]) || context.contains(i)) && !downloads.isDownloaded(s.id, chapters[i].key)) chapters[i],
    ];
  }

  void _toggle(int index, List<MergedChapter> all) => setState(() {
        final k = all[index].key;
        if (!_picked.remove(k)) _picked.add(k);
        _anchor = index;
      });

  /// Long-press while selecting: pick everything between the last tapped chapter and this one.
  void _pickRange(int index, List<MergedChapter> all) => setState(() {
        final a = _anchor ?? index;
        final lo = a < index ? a : index, hi = a < index ? index : a;
        for (var i = lo; i <= hi; i++) {
          _picked.add(all[i].key);
        }
        _anchor = index;
      });

  Widget _selectionBar(Series s, List<MergedChapter> chapters) {
    final picked = [for (final c in chapters) if (_picked.contains(c.key)) c];
    final toDownload = picked.where((c) => !downloads.isDownloaded(s.id, c.key)).toList();
    final toDelete = picked.where((c) => downloads.isDownloaded(s.id, c.key)).toList();
    void select(bool Function(MergedChapter) test) => setState(() {
          _picked
            ..clear()
            ..addAll(chapters.where(test).map((c) => c.key));
        });
    return Material(
      elevation: 8,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    ActionChip(label: const Text('All'), onPressed: () => select((_) => true)),
                    const SizedBox(width: 6),
                    ActionChip(label: const Text('Unread'), onPressed: () => select((c) => !s.isRead(c))),
                    const SizedBox(width: 6),
                    ActionChip(label: const Text('Not downloaded'), onPressed: () => select((c) => !downloads.isDownloaded(s.id, c.key))),
                    const SizedBox(width: 6),
                    ActionChip(label: const Text('Downloaded'), onPressed: () => select((c) => downloads.isDownloaded(s.id, c.key))),
                    const SizedBox(width: 6),
                    ActionChip(label: const Text('Read'), onPressed: () => select(s.isRead)),
                    const SizedBox(width: 6),
                    ActionChip(label: const Text('Clear'), onPressed: () => setState(_picked.clear)),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: toDownload.isEmpty
                          ? null
                          : () {
                              downloads.enqueue(s, toDownload);
                              setState(() => _picked.clear());
                            },
                      icon: const Icon(Icons.download),
                      label: Text('Download (${toDownload.length})'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: Colors.red),
                      onPressed: toDelete.isEmpty
                          ? null
                          : () async {
                              final ok = await confirm(
                                context,
                                'Delete ${toDelete.length} downloaded chapters?',
                                message: 'They can be downloaded again later.',
                                action: 'Delete',
                              );
                              if (!ok) return;
                              for (final c in toDelete) {
                                downloads.delete(s.id, c.key);
                              }
                              if (mounted) setState(() => _picked.clear());
                            },
                      icon: const Icon(Icons.delete_outline),
                      label: Text('Delete (${toDelete.length})'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sources(Series s) {
    final cs = Theme.of(context).colorScheme;
    final order = store.sourceOrder(s);
    final preferred = order.where((id) => s.link(id) != null).firstOrNull;
    final linkable = store.settings.enabledOrder.where((id) => s.link(id) == null).toList();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(padding: EdgeInsets.fromLTRB(16, 10, 16, 4), child: Text('Sources', style: TextStyle(fontWeight: FontWeight.w600))),
              for (final link in s.links)
                ListTile(
                  dense: true,
                  leading: SourceBadge(link.source),
                  title: Text(link.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_bestSize(s, link.source) case final q?) Text('${q.width}px · ', style: TextStyle(color: cs.outline)),
                      if (_lists[link.source] != null) Text('${_lists[link.source]!.length} ch.', style: TextStyle(color: cs.outline)),
                      if (_failures[link.source] != null)
                        IconButton(
                          icon: const Icon(Icons.warning_amber, color: Colors.amber),
                          onPressed: () => showDoubts(context, ['${SourceRegistry.name(link.source)}: ${_failures[link.source]}']),
                        ),
                    ],
                  ),
                  onLongPress: () async {
                    if (await confirm(context, 'Unlink ${SourceRegistry.name(link.source)}?', action: 'Unlink', destructive: true)) {
                      store.mutate(s.id, (s) => s.links.removeWhere((l) => l.source == link.source));
                      _lists.remove(link.source);
                      _remerge();
                    }
                  },
                ),
              Wrap(
                children: [
                  if (linkable.isNotEmpty)
                    TextButton.icon(
                      icon: const Icon(Icons.add_link),
                      label: const Text('Find on another site'),
                      onPressed: () async {
                        final id = await pickFrom<SourceID>(
                          context,
                          title: 'Find on',
                          options: [for (final id in linkable) (SourceRegistry.name(id), id, false)],
                        );
                        if (id == null || !mounted) return;
                        final m = await showModalBottomSheet<SourceManga>(
                          context: context,
                          isScrollControlled: true,
                          showDragHandle: true,
                          builder: (_) => LinkSourceSheet(source: id, query: s.title),
                        );
                        if (m != null) {
                          store.mutate(s.id, (s) => s.setLink(m));
                          _load(linkOthers: false);
                        }
                      },
                    ),
                  TextButton.icon(
                    icon: const Icon(Icons.star_outline),
                    label: Text('Source: ${s.preferredSources == null || preferred == null ? 'automatic' : SourceRegistry.name(preferred)}'),
                    onPressed: () async {
                      final pick = await pickFrom<String>(
                        context,
                        title: 'Source for this manga',
                        options: [
                          for (final l in s.links) (SourceRegistry.name(l.source), l.source, s.preferredSources != null && l.source == preferred),
                          ('Automatic (best quality, then your source order)', '', s.preferredSources == null),
                        ],
                      );
                      if (pick == null) return;
                      if (pick.isEmpty) {
                        store.mutate(s.id, (s) {
                          s.preferredSources = null;
                          s.chapterOverrides = {};
                        });
                      } else {
                        store.prefer(pick, null, s.id, from: preferred);
                      }
                    },
                  ),
                  if (store.settings.autoQuality)
                    TextButton.icon(
                      icon: SourceQuality.instance.isChecking(s.id)
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.hd_outlined),
                      label: Text(SourceQuality.instance.isChecking(s.id) ? 'Checking quality…' : 'Re-check quality'),
                      onPressed: SourceQuality.instance.isChecking(s.id)
                          ? null
                          : () => SourceQuality.instance.probeIfNeeded(s.id, _chapters, force: true),
                    ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Text(
                  'Chapters missing on your chosen source are filled in from the next one. Long-press a chapter to pick its source.',
                  style: TextStyle(fontSize: 12, color: cs.outline),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chapterRow(Series s, MergedChapter ch, int index, List<MergedChapter> all) {
    final cs = Theme.of(context).colorScheme;
    final read = s.isRead(ch);
    final date = ch.chosen.date;
    final picked = _picked.contains(ch.key);
    return ListTile(
      selected: _selecting && picked,
      leading: _selecting ? Checkbox(value: picked, onChanged: (_) => _toggle(index, all)) : null,
      title: Text(
        ch.displayTitle,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: read ? cs.outline : null, fontWeight: read ? FontWeight.normal : FontWeight.w500),
      ),
      subtitle: Wrap(
        spacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (ch.uncertain)
            Tooltip(
              message: 'Might be a duplicate or misnumbered. Long-press for details.',
              child: Icon(Icons.help_outline, size: 16, color: cs.tertiary),
            ),
          SourceBadge(ch.chosen.source),
          if (ch.sources.length > 1) Text('+${ch.sources.length - 1}', style: const TextStyle(fontSize: 11)),
          if (ch.chosen.parts != null) Text('${ch.chosen.parts!.length} parts', style: const TextStyle(fontSize: 12)),
          if (ch.chosen.group != null) Text(ch.chosen.group!, style: const TextStyle(fontSize: 12)),
          if (date != null) Text('${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}', style: const TextStyle(fontSize: 12)),
          if (ch.matchesKey(s.lastChapterKey) && s.lastPageIndex > 0)
            Text('Page ${s.lastPageIndex + 1}', style: TextStyle(fontSize: 12, color: cs.primary)),
        ],
      ),
      trailing: _downloadIndicator(s, ch),
      onTap: _selecting ? () => _toggle(index, all) : () => _open(index, ch.matchesKey(s.lastChapterKey) ? s.lastPageIndex : 0),
      onLongPress: _selecting ? () => _pickRange(index, all) : () => _chapterMenu(s, ch, index, all),
    );
  }

  /// The sharpest checked copy from this site, for the Sources card.
  CopyQuality? _bestSize(Series s, SourceID source) {
    final m = SourceQuality.instance.forSeries(s.id);
    return m.entries.where((e) => e.key.startsWith('$source|')).map((e) => e.value).fold<CopyQuality?>(
      null,
      (a, b) => a == null || b.width > a.width ? b : a,
    );
  }

  /// "1400×2000 · Best quality" in the chapter's Read from list.
  Widget? _copyLabel(Series s, MergedChapter ch, SourceID src) {
    final copy = ch.options.firstWhere((o) => o.source == src);
    final q = SourceQuality.instance.of(s.id, copy);
    final parts = [
      ?copy.group,
      if (q != null) q.label,
    ];
    final best = q != null && store.settings.autoQuality && _isBest(s, ch, copy);
    if (parts.isEmpty && !best) return null;
    return Text([...parts, if (best) '★ Best quality'].join(' · '), style: const TextStyle(fontSize: 13));
  }

  bool _isBest(Series s, MergedChapter ch, SourceChapter copy) {
    final ranked = SourceQuality.rank(ch.options, store.sourceOrder(s), quality: (c) => SourceQuality.instance.of(s.id, c), unreliable: SourceStats.instance.isSlow);
    return ranked.first.source == copy.source;
  }

  Widget _downloadIndicator(Series s, MergedChapter ch) {
    if (downloads.isDownloaded(s.id, ch.key)) return const Icon(Icons.download_done, color: Colors.green);
    final j = downloads.job(s.id, ch.key);
    if (j != null) {
      if (j.error != null) {
        return IconButton(icon: const Icon(Icons.refresh, color: Colors.red), onPressed: () => downloads.retry(j));
      }
      return SizedBox(width: 22, height: 22, child: CircularProgressIndicator(value: j.total == 0 ? null : j.progress, strokeWidth: 2.5));
    }
    return IconButton(
      icon: Icon(Icons.download_outlined, color: Theme.of(context).colorScheme.outline),
      onPressed: () => downloads.enqueue(s, [ch]),
    );
  }

  Future<void> _chapterMenu(Series s, MergedChapter ch, int index, List<MergedChapter> all) async {
    final read = s.isRead(ch);
    final downloaded = downloads.isDownloaded(s.id, ch.key);
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 4), child: Text(ch.displayTitle, style: Theme.of(context).textTheme.titleMedium)),
            for (final d in ch.doubts)
              ListTile(dense: true, leading: const Icon(Icons.help_outline), title: Text(d)),
            if (ch.sources.length == 1 && ch.chosen.note != null)
              ListTile(dense: true, leading: SourceBadge(ch.chosen.source), title: Text(ch.chosen.note!)),
            if (ch.sources.length > 1) ...[
              const Padding(padding: EdgeInsets.fromLTRB(20, 8, 20, 0), child: Text('Read from', style: TextStyle(fontWeight: FontWeight.w600))),
              for (final src in ch.sources)
                ListTile(
                  leading: SourceBadge(src),
                  title: _copyLabel(s, ch, src),
                  subtitle: switch (ch.options.firstWhere((o) => o.source == src).note) {
                    final String n => Text(n),
                    _ => null,
                  },
                  trailing: src == ch.chosen.source ? const Icon(Icons.check) : null,
                  onTap: () => Navigator.pop(context, 'src:$src'),
                ),
              const Divider(),
            ],
            ListTile(
              leading: Icon(read ? Icons.remove_done : Icons.done),
              title: Text(read ? 'Mark as unread' : 'Mark as read'),
              onTap: () => Navigator.pop(context, 'toggle'),
            ),
            ListTile(leading: const Icon(Icons.done_all), title: const Text('Mark read up to here'), onTap: () => Navigator.pop(context, 'upto')),
            ListTile(leading: const Icon(Icons.checklist), title: const Text('Select chapters'), onTap: () => Navigator.pop(context, 'select')),
            if (downloaded)
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.red),
                title: const Text('Delete download', style: TextStyle(color: Colors.red)),
                onTap: () => Navigator.pop(context, 'delete'),
              )
            else ...[
              ListTile(leading: const Icon(Icons.download), title: const Text('Download'), onTap: () => Navigator.pop(context, 'dl')),
              ListTile(
                leading: const Icon(Icons.download_for_offline_outlined),
                title: const Text('Download this and next 9'),
                onTap: () => Navigator.pop(context, 'dl10'),
              ),
            ],
          ],
        ),
      ),
    );
    if (action == null) return;
    if (action.startsWith('src:')) {
      store.prefer(action.substring(4), ch.key, s.id, from: ch.chosen.source);
    } else if (action == 'toggle') {
      store.setRead(s.id, ch, !read);
    } else if (action == 'upto') {
      store.markReadThrough(s.id, all, index);
    } else if (action == 'select') {
      setState(() {
        _selecting = true;
        _picked
          ..clear()
          ..add(ch.key);
        _anchor = index;
      });
    } else if (action == 'delete') {
      downloads.delete(s.id, ch.key);
    } else if (action == 'dl') {
      downloads.enqueue(s, [ch]);
    } else if (action == 'dl10') {
      downloads.enqueue(s, all.sublist(index, (index + 10).clamp(0, all.length)));
    }
  }

  Future<void> _statusMenu(Series s) async {
    final pick = await pickFrom<String>(
      context,
      title: 'Status',
      options: [
        for (final st in ReadStatus.values) (st.label, st.name, s.readStatus == st),
        if (s.readStatus != null) ('Clear status', '', false),
      ],
    );
    if (pick == null) return;
    final status = ReadStatus.parse(pick);
    final wasSaved = s.inLibrary;
    if (status == ReadStatus.completed && _chapters.isNotEmpty && _chapters.any((c) => !s.isRead(c))) {
      // Completed means everything is read.
      store.setStatus(status, s.id, chapters: _chapters);
    } else {
      store.setStatus(status, s.id);
    }
    if (status != null && !wasSaved) LibraryUpdater.instance.fillGenresFor(s.id);
  }

  /// Choose a cover from what the sources have and freeze it, or release a frozen one.
  Future<void> _pickCover(Series s) async {
    final md = s.links.where((l) => l.source == 'mangadex').firstOrNull;
    final fromLinks = <(String?, String, SourceID)>[
      for (final l in s.links)
        if (l.coverUrl != null) (SourceRegistry.name(l.source), l.coverUrl!, l.source),
    ];
    final future = md == null ? Future.value(<(String?, String)>[]) : MangaDexSource.covers(md.ref).catchError((_) => <(String?, String)>[]);
    final picked = await showModalBottomSheet<(String, SourceID)?>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: FutureBuilder<List<(String?, String)>>(
          future: future,
          builder: (context, snap) {
            final seen = <String>{};
            final all = <(String, String, SourceID)>[
              for (final c in fromLinks)
                if (seen.add(c.$2)) (c.$1 ?? '', c.$2, c.$3),
              for (final c in snap.data ?? const <(String?, String)>[])
                if (seen.add(c.$2)) (c.$1 == null ? 'MangaDex' : 'Vol. ${c.$1}', c.$2, 'mangadex'),
            ];
            return SizedBox(
              height: MediaQuery.sizeOf(context).height * 0.75,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text('Choose a cover', style: Theme.of(context).textTheme.titleMedium),
                        ),
                        if (snap.connectionState != ConnectionState.done)
                          const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                        if (s.coverLocked) TextButton(onPressed: () => Navigator.pop(context, ('', '')), child: const Text('Unfreeze')),
                      ],
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 20),
                    child: Align(alignment: Alignment.centerLeft, child: Text('The cover you pick stays, even if a site changes it.')),
                  ),
                  Expanded(
                    child: GridView.builder(
                      padding: const EdgeInsets.all(16),
                      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 130,
                        childAspectRatio: 0.55,
                        crossAxisSpacing: 10,
                        mainAxisSpacing: 10,
                      ),
                      itemCount: all.length,
                      itemBuilder: (context, i) {
                        final c = all[i];
                        return GestureDetector(
                          onTap: () => Navigator.pop(context, (c.$2, c.$3)),
                          child: Column(
                            children: [
                              Expanded(
                                child: DecoratedBox(
                                  position: DecorationPosition.foreground,
                                  decoration: BoxDecoration(
                                    border: c.$2 == s.coverUrl ? Border.all(color: Theme.of(context).colorScheme.primary, width: 3) : null,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: CoverImage(url: c.$2, source: c.$3),
                                ),
                              ),
                              Text(c.$1, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    if (picked == null) return;
    if (picked.$1.isEmpty) {
      store.unfreezeCover(s.id);
    } else {
      store.setCover(s.id, picked.$1, picked.$2);
    }
  }

  Widget _notes(Series s) {
    final cs = Theme.of(context).colorScheme;
    final has = (s.notes ?? '').isNotEmpty;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _editNotes(s),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(12)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.sticky_note_2_outlined, size: 18, color: cs.outline),
            const SizedBox(width: 8),
            Expanded(
              child: has
                  ? Text(s.notes!)
                  : Text('Add a note (e.g. which volume cover is this one?)', style: TextStyle(color: cs.outline)),
            ),
            Icon(Icons.edit_outlined, size: 16, color: cs.outline),
          ],
        ),
      ),
    );
  }

  Future<void> _editNotes(Series s) async {
    final c = TextEditingController(text: s.notes ?? '');
    final saved = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Notes'),
        content: TextField(
          controller: c,
          autofocus: true,
          minLines: 3,
          maxLines: 8,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'Anything to help you remember this title'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, c.text), child: const Text('Save')),
        ],
      ),
    );
    c.dispose();
    if (saved != null) store.setNotes(s.id, saved);
  }
}

/// Folder picker with "New folder…".
Future<void> folderMenu(BuildContext context, String seriesId) async {
  final store = LibraryStore.instance;
  final pick = await pickFrom<String>(
    context,
    title: 'Folders',
    options: [
      for (final f in store.folders) (f.name, f.id, store.isIn(seriesId, f.id)),
      ('New folder…', '', false),
    ],
  );
  if (pick == null || !context.mounted) return;
  if (pick.isEmpty) {
    final name = await askText(context, title: 'New folder', hint: 'Folder name');
    final f = name == null ? null : store.createFolder(name);
    if (f != null) store.toggleFolder(seriesId, f.id);
  } else {
    store.toggleFolder(seriesId, pick);
  }
}

/// Pick the right match on one site when automatic linking missed it.
class LinkSourceSheet extends StatefulWidget {
  const LinkSourceSheet({super.key, required this.source, required this.query});
  final SourceID source;
  final String query;
  @override
  State<LinkSourceSheet> createState() => _LinkSourceSheetState();
}

class _LinkSourceSheetState extends State<LinkSourceSheet> {
  late final _q = TextEditingController(text: widget.query);
  List<SourceManga> _results = [];
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    final src = SourceRegistry.source(widget.source);
    if (src == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      _results = await withTimeout(20, () => src.search(_q.text));
    } catch (e) {
      _error = describe(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.8,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _q,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: 'Search ${SourceRegistry.name(widget.source)}',
              ),
              onSubmitted: (_) => _run(),
            ),
          ),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null) Padding(padding: const EdgeInsets.all(12), child: Text(_error!, style: const TextStyle(color: Colors.red))),
          Expanded(
            child: ListView(
              children: [
                for (final m in _results)
                  ListTile(
                    leading: SizedBox(width: 44, child: CoverImage(url: m.coverUrl, source: m.source, radius: 4)),
                    title: Text(m.title),
                    onTap: () => Navigator.pop(context, m),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
