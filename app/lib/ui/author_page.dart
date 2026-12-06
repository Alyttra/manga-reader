import 'package:material_ui/material_ui.dart';

import '../services/chapter_service.dart';
import '../services/discover_model.dart';
import '../services/library_jobs.dart';
import '../services/library_store.dart';
import '../services/mal.dart';
import '../services/tags.dart';
import 'series_page.dart';
import 'widgets.dart';

/// Everything by one author or artist, from your sites and MyAnimeList.
class AuthorPage extends StatefulWidget {
  const AuthorPage({super.key, required this.name});
  final String name;
  @override
  State<AuthorPage> createState() => _AuthorPageState();
}

class _AuthorPageState extends State<AuthorPage> {
  late final model = AuthorWorksModel(widget.name);
  RatedManga? _finding;

  @override
  void initState() {
    super.initState();
    model.load(LibraryStore.instance.settings.enabledOrder);
  }

  void _openResult(SearchResult r) {
    final s = LibraryStore.instance.resolve(r.links);
    Navigator.push(context, MaterialPageRoute(builder: (_) => SeriesPage(seriesId: s.id)));
  }

  Future<void> _openMal(RatedManga m) async {
    setState(() => _finding = m);
    final links = await DiscoverModel.instance.findOnSources(m);
    if (!mounted) return;
    setState(() => _finding = null);
    if (links == null || links.isEmpty) {
      showDoubts(context, ['None of your enabled sites has ${m.title}.']);
      return;
    }
    final s = LibraryStore.instance.resolve(links);
    if (s.coverUrl == null && m.coverUrl != null) s.coverUrl = m.coverUrl;
    Navigator.push(context, MaterialPageRoute(builder: (_) => SeriesPage(seriesId: s.id)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.name)),
      body: Stack(
        children: [
          ListenableBuilder(
            listenable: model,
            builder: (context, _) {
              final empty = model.results.isEmpty && model.malOnly.isEmpty;
              return CustomScrollView(
                slivers: [
                  if (model.loading && empty)
                    const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))),
                  if (!model.loading && empty)
                    SliverToBoxAdapter(
                      child: EmptyState(
                        icon: Icons.person_search,
                        title: 'No works found',
                        message: 'None of your sites or MyAnimeList list anything by ${widget.name}.',
                      ),
                    ),
                  SliverPadding(
                    padding: const EdgeInsets.all(16),
                    sliver: SliverGrid.builder(
                      gridDelegate: kGridDelegate,
                      itemCount: model.results.length,
                      itemBuilder: (context, i) {
                        final r = model.results[i];
                        return SeriesCard(
                          title: r.title,
                          coverUrl: r.cover?.coverUrl,
                          coverSource: r.cover?.source,
                          sources: [for (final l in r.links) l.source],
                          altTitles: r.allTitles,
                          level: ContentRating.of(r.links),
                          malId: r.malId,
                          onTap: () => _openResult(r),
                        );
                      },
                    ),
                  ),
                  if (model.malOnly.isNotEmpty) ...[
                    const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: Text('Also on MyAnimeList', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                      ),
                    ),
                    const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(16, 2, 16, 0),
                        child: Text('Not found on your sites yet. Tap one to look for it.', style: TextStyle(fontSize: 12)),
                      ),
                    ),
                    SliverPadding(
                      padding: const EdgeInsets.all(16),
                      sliver: SliverGrid.builder(
                        gridDelegate: kGridDelegate,
                        itemCount: model.malOnly.length,
                        itemBuilder: (context, i) {
                          final m = model.malOnly[i];
                          return SeriesCard(
                            title: m.englishTitle ?? m.title,
                            coverUrl: m.coverUrl,
                            altTitles: m.allTitles,
                            malId: m.malId,
                            onTap: _finding == null ? () => _openMal(m) : null,
                          );
                        },
                      ),
                    ),
                  ],
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: FailureList(title: "${model.failures.length} site(s) didn't answer", items: model.failures),
                    ),
                  ),
                ],
              );
            },
          ),
          if (_finding != null)
            Center(
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [const CircularProgressIndicator(), const SizedBox(height: 12), Text('Finding ${_finding!.title} on your sites…')],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
