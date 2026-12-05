import 'package:material_ui/material_ui.dart';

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

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final list = await MangaDex.chapters(widget.manga.id);
      if (mounted) setState(() => _chapters = list);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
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
      appBar: AppBar(title: Text(widget.manga.title)),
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
