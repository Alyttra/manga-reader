import 'dart:async';

import 'package:flutter/services.dart' show FilteringTextInputFormatter;
import 'package:material_ui/material_ui.dart';

import '../core/image_store.dart';
import '../models/models.dart';
import '../services/chapter_service.dart';
import '../services/discover_model.dart';
import '../services/library_store.dart';
import '../services/tags.dart';
import '../sources/source.dart';
import 'recommendations_page.dart';
import 'series_page.dart';
import 'widgets.dart';

/// One screen for finding manga: a name search, tag and level filters, and a sort, all at once.
class SearchPage extends StatefulWidget {
  const SearchPage({super.key});
  @override
  State<SearchPage> createState() => _SearchPageState();

  /// Starts a search for the current filters. If nothing the sites care about changed since the
  /// results on screen were loaded, they are kept ([force] loads them again, as pull-to-refresh does).
  static void reload({bool force = false}) {
    final st = LibraryStore.instance.settings;
    DiscoverModel.instance.reload(st.enabledOrder, st.allowedRatings, force: force);
  }
}

class _SearchPageState extends State<SearchPage> {
  final model = DiscoverModel.instance;
  late final _query = TextEditingController(text: model.query);

  @override
  void initState() {
    super.initState();
    final enabled = LibraryStore.instance.settings.enabledOrder;
    if (model.tags.isEmpty && !model.loadingTags) model.startTags(enabled);
    if (!model.loadedOnce) SearchPage.reload();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _prefetch?.cancel();
    _query.dispose();
    super.dispose();
  }

  Timer? _debounce;
  Timer? _prefetch;
  final _prefetched = <String>{};

  /// Once scrolling rests, quietly download covers just past the screen, a few at a time.
  /// Only the file download runs (on a background thread); nothing is decoded or built, and any
  /// touch or scroll stops it at once, so it can never cost a frame.
  void _scrollActivity(ScrollNotification n) {
    if (n is ScrollStartNotification || n is ScrollUpdateNotification) {
      _prefetch?.cancel();
    }
    if (n is ScrollEndNotification) {
      _prefetch?.cancel();
      final m = n.metrics;
      final items = model.visible;
      if (items.isEmpty || m.maxScrollExtent <= 0) return;
      var next = (m.pixels / (m.maxScrollExtent + m.viewportDimension) * items.length).floor();
      final end = (next + 80).clamp(0, items.length);
      _prefetch = Timer.periodic(const Duration(milliseconds: 250), (t) {
        var sent = 0;
        while (next < end && sent < 3) {
          final c = items[next++].result.cover;
          final url = c?.coverUrl;
          if (url != null && _prefetched.add(url)) {
            ImageStore.instance.prefetch(url, headers: coverHeaders(c?.source));
            sent++;
          }
        }
        if (next >= end) t.cancel();
      });
    }
  }

  /// Searches shortly after the last keystroke, so results appear as you type.
  void _typed(String _) {
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () {
      final q = _query.text.trim();
      if (mounted && q != model.query && (q.isEmpty || q.length >= 2)) _submit();
    });
  }

  void _submit() {
    _debounce?.cancel();
    model.query = _query.text.trim();
    SearchPage.reload();
  }

  void _open(SearchResult r) {
    final s = LibraryStore.instance.resolve(r.links);
    Navigator.push(context, MaterialPageRoute(builder: (_) => SeriesPage(seriesId: s.id)));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: SearchBar(
          controller: _query,
          hintText: 'Search by title, within your filters',
          leading: const Icon(Icons.search),
          trailing: [
            if (_query.text.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.close),
                onPressed: () {
                  _query.clear();
                  _submit();
                },
              ),
          ],
          onChanged: _typed,
          onSubmitted: (_) => _submit(),
          textInputAction: TextInputAction.search,
        ),
        actions: [
          ListenableBuilder(
            listenable: model,
            builder: (context, _) => PopupMenuButton<BrowseSort>(
              tooltip: 'Sort',
              icon: const Icon(Icons.sort),
              initialValue: model.sort,
              onSelected: (s) {
                model.setSort(s);
                SearchPage.reload();
              },
              itemBuilder: (_) => [for (final s in BrowseSort.values) PopupMenuItem(value: s, child: Text(s.label))],
            ),
          ),
          IconButton(tooltip: 'Filters and tags', icon: const Icon(Icons.sell_outlined), onPressed: () => openTagSheet(context)),
        ],
      ),
      body: ListenableBuilder(
        listenable: model,
        builder: (context, _) {
          final visible = model.visible;
          final count = visible.length;
          return RefreshIndicator(
            onRefresh: () async => SearchPage.reload(force: true),
            child: NotificationListener<ScrollNotification>(
              onNotification: (n) {
                _scrollActivity(n);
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
                          onTap: () => _open(r),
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
          Row(
            children: [
              Switch(
                value: store.settings.hasChaptersOnly,
                onChanged: (v) {
                  store.settings.hasChaptersOnly = v;
                  store.settingsChanged();
                  SearchPage.reload();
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
              label: const Text('Pick tags, languages and other filters'),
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
                    SearchPage.reload();
                  }),
                for (final k in sortedExc)
                  TriChip(name: model.nameOf(k), state: 2, onTap: () {
                    model.cycle(k);
                    SearchPage.reload();
                  }),
                TextButton(
                  onPressed: () {
                    model.clearTags();
                    SearchPage.reload();
                  },
                  child: const Text('Clear'),
                ),
              ],
            ),
          if (model.sort == BrowseSort.rating)
            Text('Sorted by MyAnimeList score. Titles are scored as they load, so the order can shift at first.', style: note),
          if (model.checkingCount > 0) Text('Checking ${model.checkingCount} titles against your filters…', style: note),
          if (model.waitingOn.isNotEmpty)
            Text('Waiting on: ${(model.waitingOn.map(SourceRegistry.name).toList()..sort()).join(', ')}', style: note),
          if (!model.searching) FailureList(title: "${model.skipped.length} site(s) can't use these tags", items: model.skipped),
          FailureList(title: "${model.failures.length} site(s) didn't answer", items: model.failures),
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
      return EmptyState(
        icon: model.searching ? Icons.search : Icons.sell_outlined,
        title: 'Nothing matches',
        message: model.searching
            ? 'No title with that name passes your filters. Try another spelling, fewer tags, or more sites in Settings › Sources.'
            : 'Try fewer tags, or turn on more sites in Settings › Sources.',
      );
    }
    if (model.hasMore) {
      return Padding(padding: const EdgeInsets.all(20), child: Center(child: TextButton(onPressed: model.loadMore, child: const Text('Load more'))));
    }
    return const SizedBox(height: 30);
  }
}

Future<void> openTagSheet(BuildContext context) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => const TagSheet(),
  );
  SearchPage.reload();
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
  late final _minChapters = TextEditingController(text: model.minChapters > 0 ? '${model.minChapters}' : '');
  Timer? _minDebounce;

  void _applyMin() {
    _minDebounce?.cancel();
    model.setMinChapters(int.tryParse(_minChapters.text.trim()) ?? 0);
  }

  @override
  void dispose() {
    _minDebounce?.cancel();
    _applyMin();
    _minChapters.dispose();
    super.dispose();
  }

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
        final langAt = groups.indexWhere((g) => g.$1 != 'format') < 0 ? groups.length : groups.indexWhere((g) => g.$1 != 'format');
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
                  Text('Filters', style: Theme.of(context).textTheme.titleLarge),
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
              if (f.isEmpty) ...[const SizedBox(height: 16), _presets(cs), const SizedBox(height: 16), _levels(cs, allowed), const SizedBox(height: 16), _more(cs)],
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
              for (var gi = 0; gi <= groups.length; gi++) ...[
                if (gi == langAt && f.isEmpty) ..._languages(cs),
                if (gi < groups.length) ..._group(groups[gi], sources),
              ],
              const SizedBox(height: 12),
              FailureList(title: "${model.tagFailures.length} site(s) didn't send tags", items: model.tagFailures),
            ],
          ),
        );
      },
    );
  }

  List<Widget> _group((String, List<MergedTag>) g, List<SourceID> sources) => [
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
  ];

  /// The language section goes right after Format (or first when there is no Format group).
  List<Widget> _languages(ColorScheme cs) => [
    const SizedBox(height: 18),
    const Text('Original language', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
    const SizedBox(height: 8),
    Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final l in OriginalLanguage.values)
          Tooltip(
            message: l.detail,
            child: ToggleChip(label: l.label, on: model.languages.contains(l), onTap: () => model.toggleLanguage(l)),
          ),
      ],
    ),
  ];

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

  /// Minimum chapters and which saved titles to hide.
  Widget _more(ColorScheme cs) {
    final store = LibraryStore.instance;
    final st = store.settings;
    void set(void Function() change) {
      setState(change);
      store.settingsChanged();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text('Minimum chapters', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            ),
            SizedBox(
              width: 90,
              child: TextField(
                controller: _minChapters,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                textAlign: TextAlign.center,
                decoration: const InputDecoration(isDense: true, hintText: 'Any', border: OutlineInputBorder()),
                onChanged: (_) {
                  _minDebounce?.cancel();
                  _minDebounce = Timer(const Duration(milliseconds: 600), _applyMin);
                },
                onSubmitted: (_) => _applyMin(),
                onTapOutside: (_) => _applyMin(),
              ),
            ),
          ],
        ),
        Text("Chapters are counted on MangaDex. Titles with no MangaDex copy still show, marked with a ?.", style: TextStyle(fontSize: 12, color: cs.outline)),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Hide Dropped titles'),
          value: st.hideDropped,
          onChanged: (v) => set(() => st.hideDropped = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Hide Completed titles'),
          value: st.hideCompleted,
          onChanged: (v) => set(() => st.hideCompleted = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Hide Reading titles'),
          value: st.hideReading,
          onChanged: (v) => set(() => st.hideReading = v),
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
