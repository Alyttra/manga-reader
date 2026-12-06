import '../models/models.dart';

/// One section of the Updates tab: a day, or a title with its new chapters.
class UpdateSection {
  UpdateSection({this.day, this.seriesId, required this.items});

  /// Set when grouped by day (midnight, local time).
  final DateTime? day;

  /// Set when grouped by title.
  final String? seriesId;
  final List<ChapterUpdate> items;

  DateTime get latest => items.map((u) => u.found).reduce((a, b) => a.isAfter(b) ? a : b);
}

/// Splits [updates] (stored newest first) into sections for [group], ordered by [sort].
/// [titleOf] gives a title's display name and [isNew] whether an update is still unread.
List<UpdateSection> buildUpdateSections(
  List<ChapterUpdate> updates, {
  required UpdatesGroup group,
  required UpdatesSort sort,
  required String Function(String seriesId) titleOf,
  required bool Function(ChapterUpdate u) isNew,
}) {
  // Newest first, keeping the stored order for chapters found in the same check.
  final ordered = [...updates];
  final pos = {for (var i = 0; i < updates.length; i++) updates[i]: i};
  ordered.sort((a, b) {
    final c = b.found.compareTo(a.found);
    return c != 0 ? c : pos[a]!.compareTo(pos[b]!);
  });
  final oldestFirst = sort == UpdatesSort.oldest;
  final items = oldestFirst ? ordered.reversed.toList() : ordered;

  if (group == UpdatesGroup.day) {
    final sections = <UpdateSection>[];
    for (final u in items) {
      final d = DateTime(u.found.year, u.found.month, u.found.day);
      if (sections.isEmpty || sections.last.day != d) sections.add(UpdateSection(day: d, items: []));
      sections.last.items.add(u);
    }
    return sections;
  }

  final byTitle = <String, UpdateSection>{};
  for (final u in items) {
    byTitle.putIfAbsent(u.seriesId, () => UpdateSection(seriesId: u.seriesId, items: [])).items.add(u);
  }
  final sections = byTitle.values.toList();
  int byLatest(UpdateSection a, UpdateSection b) => b.latest.compareTo(a.latest);
  String name(UpdateSection s) => titleOf(s.seriesId!).toLowerCase();
  switch (sort) {
    case UpdatesSort.newest:
      sections.sort(byLatest);
    case UpdatesSort.oldest:
      sections.sort((a, b) => byLatest(b, a));
    case UpdatesSort.title:
      sections.sort((a, b) => name(a).compareTo(name(b)));
    case UpdatesSort.mostNew:
      sections.sort((a, b) {
        final c = b.items.where(isNew).length.compareTo(a.items.where(isNew).length);
        return c != 0 ? c : byLatest(a, b);
      });
  }
  return sections;
}
