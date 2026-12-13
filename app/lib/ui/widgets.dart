import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/net_image.dart';
import '../models/models.dart';
import '../services/mal.dart';
import '../services/tags.dart';
import '../sources/source.dart';

const kGridDelegate = SliverGridDelegateWithMaxCrossAxisExtent(
  maxCrossAxisExtent: 200,
  mainAxisSpacing: 18,
  crossAxisSpacing: 16,
  childAspectRatio: 0.52,
);

Map<String, String> coverHeaders(SourceID? source) =>
    source == null ? const {} : (SourceRegistry.source(source)?.imageHeaders ?? const {});

/// A cover at full sharpness for its on-screen size, 2:3.
class CoverImage extends StatefulWidget {
  const CoverImage({super.key, required this.url, this.source, this.radius = 8});
  final String? url;
  final SourceID? source;
  final double radius;

  @override
  State<CoverImage> createState() => _CoverImageState();
}

class _CoverImageState extends State<CoverImage> {
  /// Covers that already drew once this session (decoded copy is probably still in memory).
  static final _seen = <String>{};
  Timer? _wait;
  bool _go = false;

  @override
  void initState() {
    super.initState();
    // A fast scroll flings past hundreds of covers. Start loading only once a card has stayed
    // mounted a moment, so the visible covers never queue behind ones already scrolled away.
    _wait = Timer(const Duration(milliseconds: 120), () {
      if (mounted) setState(() => _go = true);
    });
  }

  @override
  void dispose() {
    _wait?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final url = widget.url;
    return AspectRatio(
      aspectRatio: 2 / 3,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(widget.radius),
        child: RepaintBoundary(
          child: LayoutBuilder(
            builder: (context, c) {
              final placeholder = ColoredBox(color: cs.surfaceContainerHighest);
              if (url == null) return placeholder;
              final px = (c.maxWidth * MediaQuery.devicePixelRatioOf(context)).ceil();
              final provider = NetImage.sized(url, headers: coverHeaders(widget.source), width: px.clamp(64, 1200));
              // Already decoded in memory (scrolling back up): show at once, no waiting.
              final cached = _CoverImageState._seen.contains(url) || url.startsWith('/') || url.startsWith('file://');
              if (!_go && !cached) return placeholder;
              return Image(
                image: provider,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                filterQuality: FilterQuality.medium,
                frameBuilder: (context, child, frame, sync) {
                  if (frame == null && !sync) return placeholder;
                  if (_seen.length > 600) _seen.clear();
                  _seen.add(url);
                  return child;
                },
                errorBuilder: (_, _, _) =>
                    Stack(fit: StackFit.expand, children: [placeholder, Icon(Icons.image_not_supported_outlined, color: cs.outline)]),
              );
            },
          ),
        ),
      ),
    );
  }
}

Color sourceColor(SourceID id) {
  const palette = [Colors.blue, Colors.green, Colors.purple, Colors.pink, Colors.teal, Colors.indigo, Colors.brown, Colors.cyan, Colors.lime];
  if (id == 'mangadex') return Colors.orange;
  var h = 0;
  for (final c in id.codeUnits) {
    h = (h * 31 + c) & 0xffff;
  }
  return palette[h % palette.length];
}

class SourceBadge extends StatelessWidget {
  const SourceBadge(this.source, {super.key});
  final SourceID source;
  @override
  Widget build(BuildContext context) {
    final c = sourceColor(source);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(20)),
      child: Text(
        SourceRegistry.name(source),
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c),
      ),
    );
  }
}

class Pill extends StatelessWidget {
  const Pill(this.text, {super.key, required this.color, this.icon});
  final String text;
  final Color color;
  final IconData? icon;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
    decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(20)),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[Icon(icon, size: 11, color: Colors.white), const SizedBox(width: 3)],
        Text(text, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white)),
      ],
    ),
  );
}

Color levelColor(ContentRating r) => switch (r) {
  ContentRating.safe => Colors.green,
  ContentRating.suggestive => Colors.orange,
  ContentRating.erotica => Colors.pink,
  ContentRating.pornographic => Colors.red,
};

class LevelBadge extends StatelessWidget {
  const LevelBadge(this.level, {super.key});
  final ContentRating level;
  @override
  Widget build(BuildContext context) =>
      Tooltip(message: level.detail, child: Pill(level.label, color: levelColor(level).withValues(alpha: 0.9)));
}

Color statusColor(ReadStatus s) => switch (s) {
  ReadStatus.reading => Colors.blue,
  ReadStatus.completed => Colors.green,
  ReadStatus.dropped => Colors.grey,
  ReadStatus.planning => Colors.orange,
};

IconData statusIcon(ReadStatus? s) => switch (s) {
  ReadStatus.reading => Icons.menu_book,
  ReadStatus.completed => Icons.check_circle_outline,
  ReadStatus.dropped => Icons.cancel_outlined,
  ReadStatus.planning => Icons.bookmark_add_outlined,
  null => Icons.radio_button_unchecked,
};

/// MyAnimeList ★ score and the content level, asked for as soon as the card is built.
class MalScoreBadge extends StatefulWidget {
  const MalScoreBadge({super.key, required this.title, this.altTitles = const [], this.malId, this.level});
  final String title;
  final List<String> altTitles;
  final int? malId;
  final ContentRating? level;

  @override
  State<MalScoreBadge> createState() => _MalScoreBadgeState();
}

class _MalScoreBadgeState extends State<MalScoreBadge> {
  Timer? _ask;

  @override
  void initState() {
    super.initState();
    // Only ask once the card has stayed on screen a moment: a fast scroll flings past hundreds.
    if (MalRatings.instance.hasAnswer(widget.title)) return;
    _ask = Timer(const Duration(milliseconds: 350), () {
      MalRatings.instance.want(widget.title, altTitles: widget.altTitles, malId: widget.malId);
    });
  }

  @override
  void dispose() {
    _ask?.cancel();
    MalRatings.instance.cancel(widget.title);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: MalRatings.instance.listenTo(widget.title),
      builder: (context, _) {
        final s = MalRatings.instance.score(widget.title);
        final level = widget.level ?? MalRatings.instance.level(widget.title);
        return Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            if (s != null) Pill(s.toStringAsFixed(2), color: Colors.blue.withValues(alpha: 0.9), icon: Icons.star),
            if (level != null) LevelBadge(level),
          ],
        );
      },
    );
  }
}

/// A title card: cover with score/level, unread count, status and the "?" for unconfirmed facts.
class SeriesCard extends StatelessWidget {
  const SeriesCard({
    super.key,
    required this.title,
    this.coverUrl,
    this.coverSource,
    this.badge = 0,
    this.sources = const [],
    this.status,
    this.altTitles = const [],
    this.level,
    this.malId,
    this.doubts = const [],
    this.onTap,
    this.onLongPress,
  });

  final String title;
  final String? coverUrl;
  final SourceID? coverSource;
  final int badge;
  final List<SourceID> sources;
  final ReadStatus? status;
  final List<String> altTitles;
  final ContentRating? level;
  final int? malId;
  final List<String> doubts;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      behavior: HitTestBehavior.opaque,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Stack(
            children: [
              CoverImage(url: coverUrl, source: coverSource),
              Positioned(
                top: 6,
                left: 6,
                right: 40,
                child: MalScoreBadge(title: title, altTitles: altTitles, malId: malId, level: level),
              ),
              if (badge > 0) Positioned(top: 6, right: 6, child: Pill('$badge', color: Colors.red)),
              if (status != null)
                Positioned(
                  bottom: 6,
                  left: 6,
                  child: Pill(status!.label, color: statusColor(status!), icon: statusIcon(status)),
                ),
              if (doubts.isNotEmpty)
                Positioned(
                  bottom: 4,
                  right: 4,
                  child: IconButton(
                    style: IconButton.styleFrom(backgroundColor: Colors.grey.withValues(alpha: 0.85), minimumSize: const Size(30, 30)),
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.question_mark, size: 16, color: Colors.white),
                    tooltip: 'Not confirmed',
                    onPressed: () => showDoubts(context, doubts),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 14)),
          if (sources.isNotEmpty) ...[
            const SizedBox(height: 4),
            // One line, clipped: a scroll view per card is costly in a long grid.
            ClipRect(
              child: OverflowBox(
                alignment: Alignment.centerLeft,
                minWidth: 0,
                maxWidth: double.infinity,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [for (final s in sources) Padding(padding: const EdgeInsets.only(right: 4), child: SourceBadge(s))],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

void showDoubts(BuildContext context, List<String> doubts) {
  showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Not confirmed'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final d in doubts)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [const Icon(Icons.help_outline, size: 18), const SizedBox(width: 8), Expanded(child: Text(d))],
              ),
            ),
        ],
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
    ),
  );
}

/// Tri-state tag chip: off, included (+, green), excluded (−, red, struck through).
class TriChip extends StatelessWidget {
  const TriChip({super.key, required this.name, required this.state, this.count = 0, required this.onTap, this.onLongPress});
  final String name;
  final int state; // 0 off, 1 include, 2 exclude
  final int count;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bg = switch (state) {
      1 => Colors.green.withValues(alpha: 0.85),
      2 => Colors.red.withValues(alpha: 0.85),
      _ => cs.surfaceContainerHighest,
    };
    return Material(
      color: bg,
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (state == 1) const Icon(Icons.add, size: 14, color: Colors.white),
              if (state == 2) const Icon(Icons.remove, size: 14, color: Colors.white),
              if (state != 0) const SizedBox(width: 3),
              Text(
                name,
                style: TextStyle(
                  fontSize: 14,
                  color: state == 0 ? null : Colors.white,
                  decoration: state == 2 ? TextDecoration.lineThrough : null,
                  decorationColor: Colors.white,
                ),
              ),
              if (count > 0 && state == 0) ...[
                const SizedBox(width: 4),
                Text('$count', style: TextStyle(fontSize: 11, color: cs.outline)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Simple on/off capsule.
class ToggleChip extends StatelessWidget {
  const ToggleChip({super.key, required this.label, required this.on, required this.onTap, this.locked = false});
  final String label;
  final bool on;
  final bool locked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: on ? cs.primary : cs.surfaceContainerHighest,
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (locked) ...[Icon(Icons.lock, size: 12, color: cs.outline), const SizedBox(width: 4)],
              Text(label, style: TextStyle(color: on ? cs.onPrimary : (locked ? cs.outline : null))),
            ],
          ),
        ),
      ),
    );
  }
}

/// A centered empty-state message.
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, this.message});
  final IconData icon;
  final String title;
  final String? message;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 60, horizontal: 24),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 48, color: Theme.of(context).colorScheme.outline),
        const SizedBox(height: 12),
        Text(title, style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
        if (message != null) ...[
          const SizedBox(height: 6),
          Text(message!, textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.outline)),
        ],
      ],
    ),
  );
}

/// Source errors, collapsed under one line.
class FailureList extends StatelessWidget {
  const FailureList({super.key, required this.title, required this.items});
  final String title;
  final Map<SourceID, String> items;
  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      dense: true,
      title: Text(title, style: const TextStyle(fontSize: 13)),
      children: [
        for (final e in items.entries)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SourceBadge(e.key),
                const SizedBox(width: 8),
                Expanded(child: Text(e.value, style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.outline))),
              ],
            ),
          ),
      ],
    );
  }
}

Future<String?> askText(BuildContext context, {required String title, String initial = '', String hint = '', String? message}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (message != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(message)),
          TextField(controller: c, autofocus: true, decoration: InputDecoration(hintText: hint), onSubmitted: (v) => Navigator.pop(context, v)),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, c.text), child: const Text('Save')),
      ],
    ),
  );
}

Future<bool> confirm(BuildContext context, String title, {String? message, String action = 'OK', bool destructive = false}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: message == null ? null : Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(
          style: destructive ? FilledButton.styleFrom(backgroundColor: Colors.red) : null,
          onPressed: () => Navigator.pop(context, true),
          child: Text(action),
        ),
      ],
    ),
  );
  return r == true;
}

/// A bottom sheet of choices; returns the tapped index.
Future<T?> pickFrom<T>(BuildContext context, {String? title, required List<(String, T, bool)> options}) {
  return showModalBottomSheet<T>(
    context: context,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          if (title != null) Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
          for (final o in options)
            ListTile(
              title: Text(o.$1),
              trailing: o.$3 ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(context, o.$2),
            ),
        ],
      ),
    ),
  );
}
