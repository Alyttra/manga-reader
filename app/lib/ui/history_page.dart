import 'package:material_ui/material_ui.dart';

import '../services/history_store.dart';
import '../services/library_store.dart';
import 'series_page.dart';
import 'widgets.dart';

/// Reading history by day, newest first, searchable by text, tags and date range.
class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

enum _Range { all, today, week, month, year, custom }

class _HistoryPageState extends State<HistoryPage> {
  final _query = HistoryQuery();
  final _text = TextEditingController();
  _Range _range = _Range.all;
  bool _showTags = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _setRange(_Range r) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    switch (r) {
      case _Range.all:
        _query.from = _query.to = null;
      case _Range.today:
        _query.from = today;
        _query.to = today;
      case _Range.week:
        _query.from = today.subtract(const Duration(days: 6));
        _query.to = today;
      case _Range.month:
        _query.from = today.subtract(const Duration(days: 29));
        _query.to = today;
      case _Range.year:
        _query.from = DateTime(now.year);
        _query.to = today;
      case _Range.custom:
        final first = HistoryStore.instance.entries.lastOrNull?.start ?? today;
        final picked = await showDateRangePicker(
          context: context,
          firstDate: DateTime(first.year, first.month, first.day),
          lastDate: today,
          initialDateRange: _query.from != null && _query.to != null
              ? DateTimeRange(start: _query.from!, end: _query.to!)
              : null,
        );
        if (picked == null) return;
        _query.from = picked.start;
        _query.to = picked.end;
    }
    setState(() => _range = r);
  }

  String _rangeLabel(_Range r) => switch (r) {
    _Range.all => 'All time',
    _Range.today => 'Today',
    _Range.week => '7 days',
    _Range.month => '30 days',
    _Range.year => 'This year',
    _Range.custom => _range == _Range.custom && _query.from != null
        ? '${_shortDate(_query.from!)} – ${_shortDate(_query.to!)}'
        : 'Pick dates…',
  };

  void _cycleTag(String key) {
    setState(() {
      if (_query.include.remove(key)) {
        _query.exclude.add(key);
      } else if (!_query.exclude.remove(key)) {
        _query.include.add(key);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: HistoryStore.instance,
      builder: (context, _) {
        final store = HistoryStore.instance;
        final results = store.search(_query);
        final tagFilters = _query.include.length + _query.exclude.length;
        return Scaffold(
          appBar: AppBar(
            title: const Text('History'),
            actions: [
              if (store.entries.isNotEmpty)
                IconButton(icon: const Icon(Icons.delete_sweep_outlined), tooltip: 'Clear history', onPressed: _confirmClear),
            ],
          ),
          body: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: _filters(context, store, tagFilters)),
              if (store.entries.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: EmptyState(
                    icon: Icons.history,
                    title: 'No reading history yet',
                    message: 'Chapters you read show up here, by day.',
                  ),
                )
              else if (results.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: EmptyState(icon: Icons.search_off, title: 'Nothing matches', message: 'Try fewer words, tags or a wider date range.'),
                )
              else
                ..._days(context, results),
              const SliverToBoxAdapter(child: SizedBox(height: 32)),
            ],
          ),
        );
      },
    );
  }

  Widget _filters(BuildContext context, HistoryStore store, int tagFilters) {
    final cs = Theme.of(context).colorScheme;
    final tags = store.tagCounts().entries.toList()..sort((a, b) => b.value.count.compareTo(a.value.count));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _text,
            decoration: InputDecoration(
              hintText: 'Search titles, chapters, sites',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _text.text.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () => setState(() {
                        _text.clear();
                        _query.text = '';
                      }),
                    ),
              isDense: true,
              filled: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
            ),
            onChanged: (v) => setState(() => _query.text = v),
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final r in _Range.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ToggleChip(label: _rangeLabel(r), on: _range == r, onTap: () => _setRange(r)),
                  ),
              ],
            ),
          ),
          if (tags.isNotEmpty) ...[
            const SizedBox(height: 4),
            TextButton.icon(
              onPressed: () => setState(() => _showTags = !_showTags),
              icon: Icon(_showTags ? Icons.expand_less : Icons.expand_more),
              label: Text(tagFilters == 0 ? 'Tags' : 'Tags ($tagFilters)'),
            ),
            if (_showTags)
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final t in tags)
                    TriChip(
                      name: t.value.name,
                      count: t.value.count,
                      state: _query.include.contains(t.key) ? 1 : (_query.exclude.contains(t.key) ? 2 : 0),
                      onTap: () => _cycleTag(t.key),
                    ),
                  if (tagFilters > 0)
                    ActionChip(
                      label: const Text('Reset tags'),
                      onPressed: () => setState(() {
                        _query.include.clear();
                        _query.exclude.clear();
                      }),
                    ),
                ],
              ),
            if (_showTags) Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Tap once to include, twice to exclude.', style: TextStyle(fontSize: 12, color: cs.outline)),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _days(BuildContext context, List<HistoryEntry> results) {
    final out = <Widget>[];
    DateTime? day;
    var group = <HistoryEntry>[];
    void flush() {
      if (group.isEmpty) return;
      final items = group;
      final d = day!;
      final minutes = items.fold<int>(0, (m, e) => m + e.seconds) ~/ 60;
      out.add(SliverToBoxAdapter(child: _DayHeader(label: _dayLabel(d), chapters: items.length, minutes: minutes)));
      out.add(SliverList.builder(itemCount: items.length, itemBuilder: (context, i) => _EntryTile(items[i])));
    }

    for (final e in results) {
      final d = DateTime(e.start.year, e.start.month, e.start.day);
      if (d != day) {
        flush();
        day = d;
        group = [];
      }
      group.add(e);
    }
    flush();
    return out;
  }

  Future<void> _confirmClear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear all history?'),
        content: const Text('This removes every entry. Your library, read chapters and progress stay as they are.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Clear')),
        ],
      ),
    );
    if (ok == true) HistoryStore.instance.clear();
  }
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

String _shortDate(DateTime d) {
  final s = '${_months[d.month - 1]} ${d.day}';
  return d.year == DateTime.now().year ? s : '$s, ${d.year}';
}

String _dayLabel(DateTime d) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final diff = today.difference(d).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  if (diff < 7) return _weekdays[d.weekday - 1];
  return '${_weekdays[d.weekday - 1]}, ${_shortDate(d)}';
}

String _time(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '$h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
}

class _DayHeader extends StatelessWidget {
  const _DayHeader({required this.label, required this.chapters, required this.minutes});
  final String label;
  final int chapters, minutes;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final time = minutes >= 60 ? '${minutes ~/ 60} h ${minutes % 60} min' : '$minutes min';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Row(
        children: [
          Text(label, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
          const Spacer(),
          Text('$chapters ${chapters == 1 ? 'chapter' : 'chapters'} · $time', style: TextStyle(fontSize: 13, color: cs.outline)),
        ],
      ),
    );
  }
}

class _EntryTile extends StatelessWidget {
  const _EntryTile(this.e);
  final HistoryEntry e;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final series = LibraryStore.instance.series[e.seriesId];
    final mins = (e.seconds / 60).round();
    final progress = e.finished
        ? 'Finished'
        : (e.pageCount != null && e.pageCount! > 0 ? 'Page ${e.lastPage + 1} of ${e.pageCount}' : 'Page ${e.lastPage + 1}');
    return Dismissible(
      key: ValueKey(e.id),
      direction: DismissDirection.endToStart,
      background: Container(
        color: Colors.red.withValues(alpha: 0.8),
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        child: const Icon(Icons.delete_outline, color: Colors.white),
      ),
      onDismissed: (_) => HistoryStore.instance.delete(e.id),
      child: ListTile(
        leading: SizedBox(width: 40, child: CoverImage(url: series?.coverUrl, source: series?.coverSource, radius: 4)),
        title: Text(e.seriesTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(e.chapterTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 2),
            Row(
              children: [
                SourceBadge(e.source),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    '${_time(e.start)} · ${mins < 1 ? '<1' : mins} min · $progress',
                    style: TextStyle(fontSize: 12, color: e.finished ? cs.primary : cs.outline),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ],
        ),
        isThreeLine: true,
        onTap: series == null
            ? null
            : () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SeriesPage(seriesId: e.seriesId))),
      ),
    );
  }
}
