import 'package:material_ui/material_ui.dart';

import '../../core/image_store.dart';
import '../../core/net_image.dart';
import '../../sources/mangadex.dart';
import '../perf_badge.dart';
import '../reader/reader_page.dart';
import 'chapters_page.dart';

/// Phase 1 speed test: a large cover grid (MangaDex's most followed titles, loading
/// more as you scroll) that opens straight into the reader.
class GridPage extends StatefulWidget {
  const GridPage({super.key});

  @override
  State<GridPage> createState() => _GridPageState();
}

class _GridPageState extends State<GridPage> {
  final _items = <MdManga>[];
  final _scroll = ScrollController();
  bool _loading = false, _end = false, _stripOnly = false;
  bool _hasChapters = true; // only titles with English chapters readable here
  int _fetched = 0; // titles fetched from MangaDex so far (before filtering)
  String? _error;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      final p = _scroll.position;
      if (p.pixels > p.maxScrollExtent - p.viewportDimension * 2) _more();
    });
    _more();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    setState(() {
      _items.clear();
      _fetched = 0;
      _end = false;
      _error = null;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    await _more();
  }

  Future<void> _more() async {
    if (_loading || _end) return;
    setState(() => _loading = true);
    try {
      var page = _query.isNotEmpty
          ? await MangaDex.search(_query, hasChapters: _hasChapters)
          : await MangaDex.popular(offset: _fetched, longStripOnly: _stripOnly, hasChapters: _hasChapters);
      final raw = page.length;
      if (_hasChapters && page.isNotEmpty) {
        final ok = await MangaDex.readableIds([for (final m in page) m.id]);
        page = page.where((m) => ok.contains(m.id)).toList();
      }
      if (!mounted) return;
      setState(() {
        _fetched += raw;
        _items.addAll(page);
        // Search returns one page; the popular list stops after 600 titles.
        _end = _query.isNotEmpty || raw == 0 || _fetched >= 600;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
    // If filtering left too few titles to scroll, fetch the next batch straight away.
    if (mounted && _error == null && !_end && _items.length < 24) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _more());
    }
  }

  Future<void> _open(MdManga m) async {
    Navigator.push(context, MaterialPageRoute(builder: (_) => ChaptersPage(manga: m)));
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final columns = (width / 170).floor().clamp(2, 8);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final coverPx = (width / columns * dpr).round();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Mio Manga · speed test'),
        actions: [
          IconButton(
            tooltip: 'Run speed test',
            icon: const Icon(Icons.speed),
            onPressed: () => runSpeedTest(context, _scroll),
          ),
          IconButton(
            tooltip: 'Clear image cache',
            icon: const Icon(Icons.cleaning_services_outlined),
            onPressed: () async {
              await ImageStore.instance.clear();
              PaintingBinding.instance.imageCache.clear();
              if (context.mounted) {
                ScaffoldMessenger.of(context)
                    .showSnackBar(const SnackBar(content: Text('Image cache cleared')));
              }
            },
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(108),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Column(
              children: [
                TextField(
                  decoration: const InputDecoration(
                    hintText: 'Search MangaDex',
                    prefixIcon: Icon(Icons.search),
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  textInputAction: TextInputAction.search,
                  onSubmitted: (t) {
                    _query = t.trim();
                    _reload();
                  },
                ),
                const SizedBox(height: 6),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      FilterChip(
                        label: const Text('Long strip only'),
                        selected: _stripOnly,
                        onSelected: (v) {
                          _stripOnly = v;
                          _query = '';
                          _reload();
                        },
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        label: const Text('Has English chapters'),
                        selected: _hasChapters,
                        onSelected: (v) {
                          _hasChapters = v;
                          _reload();
                        },
                      ),
                      const SizedBox(width: 12),
                      Text('${_items.length} titles', style: Theme.of(context).textTheme.bodySmall),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      body: Stack(
        children: [
          if (_error != null && _items.isEmpty)
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Could not reach MangaDex.\n$_error', textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  FilledButton(onPressed: _reload, child: const Text('Try again')),
                ],
              ),
            )
          else
            GridView.builder(
              controller: _scroll,
              padding: const EdgeInsets.all(10),
              scrollCacheExtent: const ScrollCacheExtent.viewport(1),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                childAspectRatio: 0.62,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
              ),
              itemCount: _items.length + (_loading ? 1 : 0),
              itemBuilder: (context, i) {
                if (i >= _items.length) return const Center(child: CircularProgressIndicator());
                final m = _items[i];
                return _Cover(manga: m, decodeWidth: coverPx, onTap: () => _open(m));
              },
            ),
          if (ReaderSettings.showPerf)
            const Positioned(top: 8, left: 0, right: 0, child: Center(child: PerfBadge())),
        ],
      ),
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.manga, required this.decodeWidth, required this.onTap});
  final MdManga manga;
  final int decodeWidth;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: ColoredBox(
                color: const Color(0xFF26222E),
                child: manga.coverUrl == null
                    ? const Icon(Icons.image_not_supported_outlined)
                    : Image(
                        image: NetImage.sized(manga.coverUrl!, headers: MangaDex.headers, width: decodeWidth),
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                        frameBuilder: (context, child, frame, sync) => AnimatedOpacity(
                          opacity: frame == null ? 0 : 1,
                          duration: sync ? Duration.zero : const Duration(milliseconds: 180),
                          child: child,
                        ),
                        errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            manga.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13),
          ),
        ],
      ),
    );
  }
}
