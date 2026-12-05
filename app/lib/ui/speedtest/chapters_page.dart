import 'package:material_ui/material_ui.dart';

import '../../core/chapter_cache.dart';
import '../../sources/mangadex.dart';
import '../reader/reader_page.dart';

class ChaptersPage extends StatefulWidget {
  const ChaptersPage({super.key, required this.manga});
  final MdManga manga;

  @override
  State<ChaptersPage> createState() => _ChaptersPageState();
}

class _ChaptersPageState extends State<ChaptersPage> {
  List<MdChapter>? _chapters;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  bool _refreshing = false;

  /// Shows the saved chapter list right away, then checks MangaDex for new chapters
  /// in the background and updates the list if anything changed.
  Future<void> _load() async {
    setState(() => _error = null);
    final cached = await ChapterCache.read(widget.manga.id);
    if (cached != null && mounted) setState(() => _chapters = cached);
    if (mounted) setState(() => _refreshing = true);
    try {
      final list = await MangaDex.chapters(widget.manga.id);
      await ChapterCache.write(widget.manga.id, list);
      if (mounted) setState(() => _chapters = list);
    } catch (e) {
      // With a saved list on screen, a failed refresh is not worth interrupting reading.
      if (mounted && _chapters == null) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  void _read(int i) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ReaderPage(manga: widget.manga, chapters: _chapters!, start: i),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = _chapters;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.manga.title),
        bottom: _refreshing && _chapters != null
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: _error != null
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Could not load chapters.\n$_error', textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  FilledButton(onPressed: _load, child: const Text('Try again')),
                ],
              ),
            )
          : list == null
          ? const Center(child: CircularProgressIndicator())
          : list.isEmpty
          ? const Center(child: Text('No English chapters on MangaDex'))
          : ListView.separated(
              itemCount: list.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, i) => ListTile(
                title: Text(list[i].label),
                subtitle: list[i].group == null ? null : Text(list[i].group!),
                trailing: Text(
                  widget.manga.longStrip ? 'Scroll' : 'Swipe',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                onTap: () => _read(i),
              ),
            ),
    );
  }
}
