import 'dart:async';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../services/chapter_service.dart';
import '../services/discover_model.dart';
import '../services/library_store.dart';
import '../services/mal.dart';
import '../services/tags.dart';
import '../sources/source.dart';
import 'recommendations_page.dart';
import 'series_page.dart';
import 'widgets.dart';

/// Search by title across every enabled site, or Discover by tags.
class SearchPage extends StatefulWidget {
  const SearchPage({super.key});
  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  bool _discover = false;
  final _query = TextEditingController();
  final List<SearchResult> _results = [];
  final Map<SourceID, String> _failures = {};
  bool _searching = false;
  int _searched = 0, _answered = 0, _total = 0, _generation = 0;

  void _open(SearchResult r) {
    final s = LibraryStore.instance.resolve(r.links);
    Navigator.push(context, MaterialPageRoute(builder: (_) => SeriesPage(seriesId: s.id)));
  }

  /// Starts every site's search at once and shows each site's hits as they arrive.
  Timer? _typing;

  /// Search as the user types, after a short pause.
  void _typed() {
    _typing?.cancel();
    _typing = Timer(const Duration(milliseconds: 400), () {
      if (mounted) _run();
    });
  }

  void _run() {
    final q = _query.text.trim();
    if (q.isEmpty) return;
    final gen = ++_generation;
    final sources = LibraryStore.instance.settings.enabledOrder;
    setState(() {
      _results.clear();
      _failures.clear();
      _answered = 0;
      _total = sources.length;
      _searching = sources.isNotEmpty;
      if (sources.isEmpty) _searched++;
    });
    for (final id in sources) {
      ChapterService.searchOne(id, q).then((r) {
        if (gen != _generation || !mounted) return;
        setState(() {
          if (r.$1) {
            for (final m in r.$2) {
              ChapterService.add(m, _results);
            }
          } else {
            _failures[id] = r.$3 ?? 'Failed';
          }
          _answered++;
          if (_answered >= _total) {
            _searching = false;
            _searched++;
          }
        });
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: false, label: Text('By title')),
            ButtonSegment(value: true, label: Text('Discover')),
          ],
          selected: {_discover},
          onSelectionChanged: (v) => setState(() => _discover = v.first),
        ),
        actions: _discover ? discoverActions(context) : null,
      ),
      body: _discover ? const DiscoverView() : _titleSearch(),
    );
  }

  Widget _titleSearch() {
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: SearchBar(
              controller: _query,
              hintText: 'Title',
              leading: const Icon(Icons.search),
              onChanged: (_) => _typed(),
              onSubmitted: (_) => _run(),
              textInputAction: TextInputAction.search,
            ),
          ),
        ),
        if (_searching)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('$_answered of $_total sites answered', style: const TextStyle(fontSize: 12)),
                  const SizedBox(height: 4),
                  LinearProgressIndicator(value: _total == 0 ? null : _answered / _total),
                ],
              ),
            ),
          ),
        if (_results.isEmpty && !_searching)
          SliverToBoxAdapter(
            child: EmptyState(
              icon: Icons.search,
              title: _searched == 0 ? 'Search every source at once' : 'Nothing found',
              message: _searched == 0
                  ? 'Each manga shows up once, with badges for the sites that have it.'
                  : 'Try a different spelling or another title.',
            ),
          ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: FailureList(title: "${_failures.length} source${_failures.length == 1 ? '' : 's'} didn't answer", items: _failures),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.all(16),
          sliver: SliverGrid.builder(
            gridDelegate: kGridDelegate,
            itemCount: _results.length,
            itemBuilder: (context, i) {
              final r = _results[i];
              return SeriesCard(
                key: ValueKey(r.id),
                title: r.title,
                coverUrl: r.cover?.coverUrl,
                coverSource: r.cover?.source,
                sources: [for (final l in r.links) l.source],
                altTitles: r.allTitles,
                level: ContentRating.of(r.links),
                malId: r.malId,
                onTap: () => _open(r),
              );
            },
          ),
        ),
      ],
    );
  }
}

List<Widget> discoverActions(BuildContext context) {
  final model = DiscoverModel.instance;
  return [
    ListenableBuilder(
      listenable: model,
      builder: (context, _) => PopupMenuButton<BrowseSort>(
        tooltip: 'Sort',
        icon: const Icon(Icons.sort),
        initialValue: model.sort,
        onSelected: (s) {
          model.setSort(s);
          DiscoverView.reload();
        },
        itemBuilder: (_) => [for (final s in BrowseSort.values) PopupMenuItem(value: s, child: Text(s.label))],
      ),
    ),
    IconButton(tooltip: 'Tags', icon: const Icon(Icons.sell_outlined), onPressed: () => openTagSheet(context)),
  ];
}

Future<void> openTagSheet(BuildContext context) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => const TagSheet(),
  );
  DiscoverView.reload();
}

/// Browse by tag across every enabled site, or by MyAnimeList rating.
class DiscoverView extends StatefulWidget {
  const DiscoverView({super.key});

  static void reload() {
    final st = LibraryStore.instance.settings;
    DiscoverModel.instance.reload(st.enabledOrder, st.allowedRatings);
  }

  @override
  State<DiscoverView> createState() => _DiscoverViewState();
}

class _DiscoverViewState extends State<DiscoverView> {
  final model = DiscoverModel.instance;
  RatedManga? _opening;

  @override
  void initState() {
    super.initState();
    final enabled = LibraryStore.instance.settings.enabledOrder;
    if (model.tags.isEmpty && !model.loadingTags) model.startTags(enabled);
    if (!model.loadedOnce) DiscoverView.reload();
  }

  Future<void> _openRated(RatedManga m) async {
    setState(() => _opening = m);
    final links = await model.findOnSources(m);
    if (!mounted) return;
    setState(() => _opening = null);
    if (links == null || links.isEmpty) {
      showDoubts(context, [
        'None of your enabled sites has a title matching ${m.title}. Try another source in Settings › Sources, or search for it by another name.',
      ]);
      return;
    }
    final s = LibraryStore.instance.resolve(links);
    if (s.coverUrl == null && m.coverUrl != null) s.coverUrl = m.coverUrl;
    Navigator.push(context, MaterialPageRoute(builder: (_) => SeriesPage(seriesId: s.id)));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Stack(
      children: [
        ListenableBuilder(
          listenable: model,
          builder: (context, _) {
            final visible = model.sort == BrowseSort.rating ? const <Shown>[] : model.visible;
            final count = model.sort == BrowseSort.rating ? model.rated.length : visible.length;
            return RefreshIndicator(
              onRefresh: () async => DiscoverView.reload(),
              child: NotificationListener<ScrollNotification>(
                onNotification: (n) {
                  if (n.metrics.pixels > n.metrics.maxScrollExtent - 800) model.loadMore();
                  return false;
                },
                child: CustomScrollView(
                  slivers: [
                    SliverToBoxAdapter(child: _filters(cs)),
                    SliverPadding(
                      padding: const EdgeInsets.all(16),
                      sliver: SliverGrid.builder(
                        gridDelegate: kGridDelegate,
                        itemCount: count,
                        itemBuilder: (context, i) {
                          if (model.sort == BrowseSort.rating) {
                            final m = model.rated[i];
                            return SeriesCard(
                              key: ValueKey('mal${m.malId}'),
                              title: m.englishTitle ?? m.title,
                              coverUrl: m.coverUrl,
                              altTitles: m.allTitles,
                              malId: m.malId,
                              level: m.contentRating,
                              onTap: _opening == null ? () => _openRated(m) : null,
                            );
                          }
                          final sh = visible[i];
                          final r = sh.result;
                          return SeriesCard(
                            key: ValueKey(r.id),
                            title: r.title,
                            coverUrl: r.cover?.coverUrl,
                            coverSource: r.cover?.source,
                            sources: [for (final l in r.links) l.source],
                            altTitles: r.allTitles,
                            level: sh.level ?? ContentRating.of(r.links),
                            malId: r.malId,
                            doubts: sh.doubts,
                            onTap: () {
                              final s = LibraryStore.instance.resolve(r.links);
                              Navigator.push(context, MaterialPageRoute(builder: (_) => SeriesPage(seriesId: s.id)));
                            },
                          );
                        },
                      ),
                    ),
                    SliverToBoxAdapter(child: _footer(count)),
                  ],
                ),
              ),
            );
          },
        ),
        if (_opening != null)
          Center(
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [const CircularProgressIndicator(), const SizedBox(height: 12), Text('Finding ${_opening!.title} on your sites…')],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _filters(ColorScheme cs) {
    final store = LibraryStore.instance;
    final note = TextStyle(fontSize: 12, color: cs.outline);
    final sortedInc = model.include.toList()..sort((a, b) => model.nameOf(a).compareTo(model.nameOf(b)));
    final sortedExc = model.exclude.toList()..sort((a, b) => model.nameOf(a).compareTo(model.nameOf(b)));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.tonalIcon(
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RecommendationsPage())),
              icon: const Icon(Icons.auto_awesome),
              label: const Text('For you'),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Original', style: TextStyle(fontWeight: FontWeight.w600, color: cs.outline)),
              for (final l in OriginalLanguage.values)
                Tooltip(
                  message: l.detail,
                  child: ToggleChip(
                    label: l.label,
                    on: model.languages.contains(l),
                    onTap: () {
                      model.toggleLanguage(l);
                      DiscoverView.reload();
                    },
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (model.sort != BrowseSort.rating)
            Row(
              children: [
                Switch(
                  value: store.settings.hasChaptersOnly,
                  onChanged: (v) {
                    store.settings.hasChaptersOnly = v;
                    store.settingsChanged();
                    DiscoverView.reload();
                  },
                ),
                const SizedBox(width: 6),
                Expanded(child: Text('Has ${_langName(store.settings.language)} chapters')),
              ],
            ),
          if (model.include.isEmpty && model.exclude.isEmpty)
            TextButton.icon(
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              icon: const Icon(Icons.sell_outlined),
              label: const Text('Pick tags to include or leave out'),
              onPressed: () => openTagSheet(context),
            )
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final k in sortedInc)
                  TriChip(name: model.nameOf(k), state: 1, onTap: () {
                    model.cycle(k);
                    DiscoverView.reload();
                  }),
                for (final k in sortedExc)
                  TriChip(name: model.nameOf(k), state: 2, onTap: () {
                    model.cycle(k);
                    DiscoverView.reload();
                  }),
                TextButton(
                  onPressed: () {
                    model.clearTags();
                    DiscoverView.reload();
                  },
                  child: const Text('Clear'),
                ),
              ],
            ),
          if (model.sort == BrowseSort.rating && model.ignoredForRating.isNotEmpty)
            Text('MyAnimeList has no ${model.ignoredForRating.join(', ')} tag, so ratings ignore it.', style: note),
          if (model.sort == BrowseSort.rating && model.ratingError != null)
            Text("MyAnimeList didn't answer: ${model.ratingError}", style: const TextStyle(fontSize: 12, color: Colors.orange)),
          if (model.sort != BrowseSort.rating) ...[
            if (model.checkingCount > 0) Text('Checking ${model.checkingCount} titles against your filters…', style: note),
            if (model.waitingOn.isNotEmpty)
              Text('Waiting on: ${(model.waitingOn.map(SourceRegistry.name).toList()..sort()).join(', ')}', style: note),
            FailureList(title: "${model.skipped.length} site(s) can't use these tags", items: model.skipped),
            FailureList(title: "${model.failures.length} site(s) didn't answer", items: model.failures),
          ],
        ],
      ),
    );
  }

  static String _langName(String code) => switch (code) {
    'en' => 'English',
    'es' || 'es-la' => 'Spanish',
    'pt-br' => 'Portuguese',
    'fr' => 'French',
    'de' => 'German',
    'it' => 'Italian',
    'ru' => 'Russian',
    'id' => 'Indonesian',
    'vi' => 'Vietnamese',
    _ => code,
  };

  Widget _footer(int count) {
    if (model.loading) return const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator()));
    if (model.loadedOnce && count == 0) {
      return const EmptyState(icon: Icons.sell_outlined, title: 'Nothing matches', message: 'Try fewer tags, or turn on more sites in Settings › Sources.');
    }
    if (model.hasMore) {
      return Padding(padding: const EdgeInsets.all(20), child: Center(child: TextButton(onPressed: model.loadMore, child: const Text('Load more'))));
    }
    return const SizedBox(height: 30);
  }
}

/// Tags sheet: presets, content levels, then every merged tag by group.
class TagSheet extends StatefulWidget {
  const TagSheet({super.key});
  @override
  State<TagSheet> createState() => _TagSheetState();
}

class _TagSheetState extends State<TagSheet> {
  final model = DiscoverModel.instance;
  String _filter = '';

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final allowed = LibraryStore.instance.settings.allowedRatings;
    final sources = LibraryStore.instance.settings.enabledOrder;
    return ListenableBuilder(
      listenable: model,
      builder: (context, _) {
        final f = _filter.trim().toLowerCase();
        final shown = f.isEmpty ? model.tags : model.tags.where((t) => t.name.toLowerCase().contains(f)).toList();
        final groups = <(String, List<MergedTag>)>[];
        for (final t in shown) {
          if (groups.isNotEmpty && groups.last.$1 == t.group) {
            groups.last.$2.add(t);
          } else {
            groups.add((t.group, [t]));
          }
        }
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.92,
          maxChildSize: 0.95,
          builder: (context, scroll) => ListView(
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            children: [
              Row(
                children: [
                  Text('Tags', style: Theme.of(context).textTheme.titleLarge),
                  const Spacer(),
                  PopupMenuButton<String>(
                    onSelected: (v) {
                      if (v == 'clear') model.clearTags();
                      if (v == 'reload') model.startTags(sources, force: true);
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'clear', child: Text('Clear all tags')),
                      PopupMenuItem(value: 'reload', child: Text('Reload tag lists from sites')),
                    ],
                  ),
                  FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
                ],
              ),
              TextField(
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Find a tag'),
                onChanged: (v) => setState(() => _filter = v),
              ),
              const SizedBox(height: 8),
              Text(
                'Tap a tag once to require it, again to leave it out, and a third time to clear it. Tags that mean the same thing on different sites are merged.',
                style: TextStyle(fontSize: 12, color: cs.outline),
              ),
              if (f.isEmpty) ...[const SizedBox(height: 16), _presets(cs), const SizedBox(height: 16), _levels(cs, allowed)],
              if (model.tags.isEmpty && model.loadingTags)
                Padding(
                  padding: const EdgeInsets.all(40),
                  child: Column(children: [const CircularProgressIndicator(), const SizedBox(height: 8), Text('Loading tags from ${sources.length} sites…')]),
                )
              else if (model.loadingTags)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text('More tags are still arriving from slower sites.', style: TextStyle(fontSize: 12, color: cs.outline)),
                ),
              for (final g in groups) ...[
                const SizedBox(height: 18),
                Text(TagMerger.groupLabel(g.$1), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final t in g.$2)
                      TriChip(
                        name: t.name,
                        state: model.state(t.key).index,
                        count: t.perSource.length > 1 ? t.perSource.length : 0,
                        onTap: () => model.cycle(t.key),
                        onLongPress: () => showDoubts(context, [
                          'On ${(t.perSource.keys.toList()..sort((a, b) => sources.indexOf(a).compareTo(sources.indexOf(b)))).map(SourceRegistry.name).join(', ')}',
                        ]),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              FailureList(title: "${model.tagFailures.length} site(s) didn't send tags", items: model.tagFailures),
            ],
          ),
        );
      },
    );
  }

  Widget _presets(ColorScheme cs) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text('Presets', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const Spacer(),
            if (model.presets.isNotEmpty) TextButton(onPressed: _managePresets, child: const Text('Edit')),
            TextButton.icon(
              icon: const Icon(Icons.add),
              label: const Text('Save current'),
              onPressed: () async {
                final n = await askText(
                  context,
                  title: 'Save filters as preset',
                  hint: 'Name',
                  message: 'Saves the included and excluded tags, content levels, original languages and sort. Using an existing name replaces it.',
                );
                if (n != null) model.savePreset(n);
              },
            ),
          ],
        ),
        if (model.presets.isEmpty)
          Text(
            'Save the current tags, content levels, languages and sort to load them again with one tap.',
            style: TextStyle(fontSize: 12, color: cs.outline),
          )
        else
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final p in model.presets)
                ToggleChip(label: p.name, on: model.isCurrent(p), onTap: () => model.apply(p)),
            ],
          ),
      ],
    );
  }

  Widget _levels(ColorScheme cs, Set<ContentRating> allowed) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Content level', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        Text("MangaDex's rating is used whenever the title is on MangaDex.", style: TextStyle(fontSize: 12, color: cs.outline)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final r in ContentRating.values)
              Tooltip(
                message: r.detail,
                child: ToggleChip(
                  label: r.label,
                  locked: !allowed.contains(r),
                  on: allowed.contains(r) && model.effectiveRatings.contains(r),
                  onTap: () {
                    if (allowed.contains(r)) {
                      model.toggleRating(r);
                    } else {
                      showDoubts(context, ['${r.label} is turned off. Turn it on first in Settings › Language and content. ${r.detail}']);
                    }
                  },
                ),
              ),
          ],
        ),
      ],
    );
  }

  void _managePresets() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => ListenableBuilder(
        listenable: model,
        builder: (context, _) => SafeArea(
          child: ReorderableListView(
            shrinkWrap: true,
            onReorderItem: model.movePreset,
            children: [
              for (final p in model.presets)
                ListTile(
                  key: ValueKey(p.id),
                  title: Text(p.name),
                  subtitle: Text(_summary(p), maxLines: 2, overflow: TextOverflow.ellipsis),
                  onTap: () async {
                    final n = await askText(context, title: 'Rename preset', initial: p.name);
                    if (n != null) model.renamePreset(p, n);
                  },
                  trailing: IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => model.deletePreset(p)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  String _summary(Preset p) {
    final parts = <String>[];
    if (p.include.isNotEmpty) parts.add('+ ${p.include.map(model.nameOf).join(', ')}');
    if (p.exclude.isNotEmpty) parts.add('− ${p.exclude.map(model.nameOf).join(', ')}');
    final levels = [for (final r in ContentRating.values) if (p.ratings.contains(r.name)) r.label];
    if (levels.isNotEmpty) parts.add(levels.join('/'));
    final langs = [for (final l in OriginalLanguage.values) if (p.languages.contains(l.name)) l.label];
    if (langs.isNotEmpty && langs.length < OriginalLanguage.values.length) parts.add(langs.join('/'));
    final s = BrowseSort.values.where((s) => s.name == p.sort).firstOrNull;
    if (s != null) parts.add(s.label);
    return parts.join(' · ');
  }
}
