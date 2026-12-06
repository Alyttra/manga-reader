import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../services/discover_model.dart';
import '../services/library_store.dart';
import '../services/mal.dart';
import '../services/recommendations.dart';
import 'series_page.dart';
import 'widgets.dart';

/// Looks a MyAnimeList title up on your enabled sites and opens it, or explains why it can't.
Future<void> openRatedManga(BuildContext context, RatedManga m) async {
  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(SnackBar(content: Text('Finding ${m.englishTitle ?? m.title} on your sites…')));
  final links = await DiscoverModel.instance.findOnSources(m);
  messenger.hideCurrentSnackBar();
  if (!context.mounted) return;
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

/// "For you": picks from your Reading/Read tags, and "Because you read X" rows.
class RecommendationsPage extends StatefulWidget {
  const RecommendationsPage({super.key});
  @override
  State<RecommendationsPage> createState() => _RecommendationsPageState();
}

class _RecommendationsPageState extends State<RecommendationsPage> {
  final model = Recommendations.instance;

  @override
  void initState() {
    super.initState();
    model.load();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('For you')),
      body: ListenableBuilder(
        listenable: Listenable.merge([model, LibraryStore.instance]),
        builder: (context, _) {
          final taste = model.taste;
          final picks = model.picks;
          final seeds = model.seeds;
          final empty = picks.isEmpty && seeds.isEmpty;
          return RefreshIndicator(
            onRefresh: () async => model.load(force: true),
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                if (taste.isEmpty)
                  const SliverToBoxAdapter(
                    child: EmptyState(
                      icon: Icons.auto_awesome,
                      title: 'Nothing to go on yet',
                      message: 'Mark a few titles as Reading or Read in your library, and recommendations will be built from their tags.',
                    ),
                  )
                else ...[
                  SliverToBoxAdapter(child: _summary(taste, cs)),
                  if (model.loading && empty)
                    const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))),
                  if (model.error != null)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: Text(model.error!, style: TextStyle(color: cs.error)),
                      ),
                    ),
                  if (!model.loading && empty && model.error == null)
                    const SliverToBoxAdapter(
                      child: EmptyState(
                        icon: Icons.search_off,
                        title: 'No new matches',
                        message: 'Everything that matched is already in your library. Pull to refresh later.',
                      ),
                    ),
                  for (final row in seeds) ...[
                    SliverToBoxAdapter(child: _heading('Because you read ${row.seedTitle}')),
                    SliverToBoxAdapter(child: SimilarRow(items: row.items)),
                  ],
                  if (picks.isNotEmpty) ...[
                    SliverToBoxAdapter(child: _heading('Matches your tags')),
                    SliverPadding(
                      padding: const EdgeInsets.all(16),
                      sliver: SliverGrid.builder(
                        gridDelegate: kGridDelegate,
                        itemCount: picks.length,
                        itemBuilder: (context, i) {
                          final p = picks[i];
                          final m = p.manga;
                          return Tooltip(
                            message: p.because.isEmpty ? '' : 'Because you like ${p.because.join(', ')}',
                            child: SeriesCard(
                              key: ValueKey('rec${m.malId}'),
                              title: m.englishTitle ?? m.title,
                              coverUrl: m.coverUrl,
                              altTitles: m.allTitles,
                              malId: m.malId,
                              level: m.contentRating,
                              onTap: () => openRatedManga(context, m),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                  const SliverToBoxAdapter(child: SizedBox(height: 40)),
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _summary(Taste taste, ColorScheme cs) {
    final liked = taste.liked.take(6).map(taste.nameOf).join(', ');
    final disliked = taste.disliked.take(4).map(taste.nameOf).join(', ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Based on: $liked', style: TextStyle(fontSize: 12, color: cs.outline)),
          if (disliked.isNotEmpty)
            Text('Less of: $disliked (from titles you dropped)', style: TextStyle(fontSize: 12, color: cs.outline)),
          if (model.loading && model.fetched != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 8),
                  Text('Refreshing…', style: TextStyle(fontSize: 12, color: cs.outline)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
    child: Text(text, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis),
  );
}

/// A sideways row of MyAnimeList titles; tapping one finds it on your sites.
class SimilarRow extends StatelessWidget {
  const SimilarRow({super.key, required this.items});
  final List<RatedManga> items;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 262,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 14),
        itemBuilder: (context, i) {
          final m = items[i];
          return SizedBox(
            width: 130,
            child: SeriesCard(
              title: m.englishTitle ?? m.title,
              coverUrl: m.coverUrl,
              altTitles: m.allTitles,
              malId: m.malId,
              level: m.contentRating,
              onTap: () => openRatedManga(context, m),
            ),
          );
        },
      ),
    );
  }
}

/// "Similar series" on a title's page, from MyAnimeList's recommendations for it.
class SimilarSeriesSection extends StatefulWidget {
  const SimilarSeriesSection({super.key, required this.series});
  final Series series;
  @override
  State<SimilarSeriesSection> createState() => _SimilarSeriesSectionState();
}

class _SimilarSeriesSectionState extends State<SimilarSeriesSection> {
  Future<List<RatedManga>>? _items;
  int? _forId;

  void _start() {
    final id = widget.series.malId;
    if (id == null || id == _forId) return;
    _forId = id;
    _items = SimilarSeries.of(id);
  }

  @override
  Widget build(BuildContext context) {
    _start();
    final f = _items;
    if (f == null) return const SizedBox.shrink();
    return FutureBuilder<List<RatedManga>>(
      future: f,
      builder: (context, snap) {
        final items = snap.data ?? const [];
        if (items.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: Text('Similar series', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            ),
            SimilarRow(items: items),
          ],
        );
      },
    );
  }
}
