import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../services/library_jobs.dart';
import '../services/library_store.dart';
import '../services/updates_view.dart';
import 'series_page.dart';
import 'widgets.dart';

/// New chapters for every title marked Reading, grouped by day or by title, with sort options. Checks on its own while open
/// (every 15 minutes) and when the app comes back to the front.
class UpdatesPage extends StatefulWidget {
  const UpdatesPage({super.key});
  @override
  State<UpdatesPage> createState() => _UpdatesPageState();
}

class _UpdatesPageState extends State<UpdatesPage> {
  final store = LibraryStore.instance;
  final updater = LibraryUpdater.instance;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    updater.checkIfStale(maxAge: const Duration(minutes: 5));
    _timer = Timer.periodic(const Duration(minutes: 15), (_) => updater.check(updater.readingIds));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  static String _day(DateTime d) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    if (day == today) return 'Today';
    if (day == today.subtract(const Duration(days: 1))) return 'Yesterday';
    const wd = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    const mo = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${wd[d.weekday - 1]}, ${mo[d.month - 1]} ${d.day}';
  }

  static String _ago(DateTime d) {
    final m = DateTime.now().difference(d).inMinutes;
    if (m < 1) return 'just now';
    if (m < 60) return '$m min ago';
    if (m < 1440) return '${m ~/ 60} h ago';
    return '${m ~/ 1440} days ago';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([store, updater]),
      builder: (context, _) {
        final visible = store.updates.where((u) => store.series[u.seriesId]?.inLibrary == true && !store.isHiddenMature(store.series[u.seriesId]!)).toList();
        final settings = store.settings;
        final byTitle = settings.updatesGroup == UpdatesGroup.title;
        final sections = buildUpdateSections(
          visible,
          group: settings.updatesGroup,
          sort: settings.updatesSort,
          titleOf: (id) => store.series[id]?.title ?? '',
          isNew: _isNew,
        );
        final rows = <Widget>[
          for (final sec in sections) ...[
            if (byTitle) _titleHeader(sec) else _dayHeader(sec.day!),
            for (final u in sec.items) _row(u, compact: byTitle),
          ],
        ];
        return Scaffold(
          appBar: AppBar(
            title: const Text('Updates'),
            actions: [
              IconButton(
                tooltip: 'Check now',
                icon: const Icon(Icons.refresh),
                onPressed: updater.checking || updater.readingIds.isEmpty ? null : () => updater.check(updater.readingIds),
              ),
              PopupMenuButton<Object>(
                tooltip: 'Group and sort',
                icon: const Icon(Icons.sort),
                onSelected: (v) {
                  if (v is UpdatesGroup) {
                    settings.updatesGroup = v;
                    if (v == UpdatesGroup.day && settings.updatesSort.byTitleOnly) settings.updatesSort = UpdatesSort.newest;
                  } else if (v is UpdatesSort) {
                    settings.updatesSort = v;
                  }
                  store.settingsChanged();
                },
                itemBuilder: (_) => [
                  for (final g in UpdatesGroup.values) CheckedPopupMenuItem(value: g, checked: settings.updatesGroup == g, child: Text(g.label)),
                  const PopupMenuDivider(),
                  for (final o in UpdatesSort.values)
                    if (byTitle || !o.byTitleOnly) CheckedPopupMenuItem(value: o, checked: settings.updatesSort == o, child: Text(o.label)),
                ],
              ),
              PopupMenuButton<String>(
                enabled: store.updates.isNotEmpty,
                onSelected: (v) => v == 'seen' ? store.markUpdatesSeen() : store.clearUpdates(),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'seen', child: Text('Mark all as seen')),
                  PopupMenuItem(value: 'clear', child: Text('Clear list')),
                ],
              ),
            ],
          ),
          body: RefreshIndicator(
            onRefresh: () => updater.check(updater.readingIds),
            child: ListView(
              children: [
                if (updater.checking)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Checking ${updater.done} of ${updater.total} titles', style: const TextStyle(fontSize: 12)),
                        const SizedBox(height: 4),
                        LinearProgressIndicator(value: updater.total == 0 ? null : updater.done / updater.total),
                      ],
                    ),
                  )
                else if (store.lastUpdateCheck != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: Text(
                      'Checked ${_ago(store.lastUpdateCheck!)}${updater.failed > 0 ? ' · ${updater.failed} couldn\'t load' : ''}',
                      style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.outline),
                    ),
                  ),
                if (visible.isEmpty && !updater.checking)
                  updater.readingIds.isEmpty
                      ? const EmptyState(
                          icon: Icons.menu_book,
                          title: 'Nothing marked Reading',
                          message: "Set a title's status to Reading and its new chapters show up here.",
                        )
                      : EmptyState(
                          icon: Icons.notifications_none,
                          title: 'No new chapters yet',
                          message: 'New chapters for your ${updater.readingIds.length} Reading titles appear here.',
                        ),
                ...rows,
              ],
            ),
          ),
        );
      },
    );
  }

  bool _isNew(ChapterUpdate u) => !u.seen && !(store.series[u.seriesId]?.readChapters.contains(u.chapterKey) ?? false);

  Widget _dayHeader(DateTime d) =>
      Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 4), child: Text(_day(d), style: const TextStyle(fontWeight: FontWeight.w600)));

  Widget _titleHeader(UpdateSection sec) {
    final s = store.series[sec.seriesId];
    final fresh = sec.items.where(_isNew).length;
    final cs = Theme.of(context).colorScheme;
    return ListTile(
      contentPadding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
      leading: SizedBox(width: 44, child: CoverImage(url: s?.coverUrl, source: s?.coverSource, radius: 4)),
      title: Text(s?.title ?? 'Unknown title', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(
        '${sec.items.length} chapter${sec.items.length == 1 ? '' : 's'}${fresh > 0 ? ' · $fresh new' : ''} · ${_ago(sec.latest)}',
        style: TextStyle(fontSize: 12, color: cs.outline),
      ),
      trailing: fresh > 0
          ? IconButton(tooltip: 'Mark as seen', icon: const Icon(Icons.done_all), onPressed: () => store.markUpdatesSeen(sec.seriesId))
          : null,
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => SeriesPage(seriesId: sec.seriesId!))),
    );
  }

  Widget _row(ChapterUpdate u, {bool compact = false}) {
    final s = store.series[u.seriesId];
    final read = s?.readChapters.contains(u.chapterKey) ?? false;
    final fresh = !u.seen && !read;
    final cs = Theme.of(context).colorScheme;
    if (compact) {
      return ListTile(
        dense: true,
        contentPadding: const EdgeInsets.only(left: 76, right: 16),
        title: Text(u.chapterTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: read ? cs.outline : null)),
        subtitle: Wrap(spacing: 6, children: [SourceBadge(u.source), if (read) const Text('Read', style: TextStyle(fontSize: 12))]),
        trailing: fresh ? const Icon(Icons.circle, size: 10, color: Colors.blue) : null,
        onTap: () {
          store.markSeen(u);
          Navigator.push(context, MaterialPageRoute(builder: (_) => SeriesPage(seriesId: u.seriesId)));
        },
        onLongPress: () {
          store.toggleRead(u.seriesId, u.chapterKey);
          store.markSeen(u);
        },
      );
    }
    return ListTile(
      leading: SizedBox(width: 44, child: CoverImage(url: s?.coverUrl, source: s?.coverSource, radius: 4)),
      title: Text(s?.title ?? 'Unknown title', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(u.chapterTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: read ? cs.outline : null)),
          const SizedBox(height: 2),
          Wrap(spacing: 6, children: [SourceBadge(u.source), if (read) const Text('Read', style: TextStyle(fontSize: 12))]),
        ],
      ),
      trailing: fresh ? const Icon(Icons.circle, size: 10, color: Colors.blue) : null,
      onTap: () {
        store.markSeen(u);
        Navigator.push(context, MaterialPageRoute(builder: (_) => SeriesPage(seriesId: u.seriesId)));
      },
      onLongPress: () {
        store.toggleRead(u.seriesId, u.chapterKey);
        store.markSeen(u);
      },
    );
  }
}
