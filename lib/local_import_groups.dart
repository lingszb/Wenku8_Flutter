import 'catalog.dart';
import 'local_books.dart';
import 'local_book_series.dart';
import 'local_import_batch.dart' show LocalImportGroup;

/// Suggestions are limited to selected originals and their existing collection.
/// Ambiguous targets require the user to choose in the series editor.
List<LocalImportGroup> suggestLocalImportGroups(
  LocalBookStore books,
  List<int> bookIds,
) {
  final selected = bookIds.toSet();
  final candidates = <String, List<Novel>>{};
  for (final book in books.originals) {
    if (!selected.contains(book.id) ||
        books.seriesFor(book.id) != null ||
        books.isOmnibus(book.id)) {
      continue;
    }
    final name = books.seriesName(book.id);
    if (name == null) continue;
    final author = book.author == '本地书籍' ? '' : seriesTitleKey(book.author);
    (candidates['${seriesTitleKey(name)}\u0000$author'] ??= []).add(book);
  }
  final result = <LocalImportGroup>[];
  for (final originals in candidates.values) {
    final name = books.seriesName(originals.first.id)!;
    final author = originals.first.author;
    final targets = books.series
        .where(
          (series) =>
              seriesTitleKey(books.seriesName(series.id) ?? '') ==
                  seriesTitleKey(name) &&
              (author == '本地书籍' ||
                  series.author == '本地书籍' ||
                  seriesTitleKey(series.author) == seriesTitleKey(author)),
        )
        .toList();
    if (originals.length < 2 && targets.isEmpty) continue;
    final target = targets.length == 1 ? targets.single : null;
    final volumes = <({int bookId, String title})>[
      ...?target?.volumes.map(
        (volume) => (bookId: volume.bookId, title: volume.title),
      ),
      for (final book in originals)
        (
          bookId: book.id,
          title: books.seriesHint(book.id)?.volumeTitle ?? book.title,
        ),
    ];
    // Preserve existing order on ties and unknown volume numbers.
    final positions = {
      for (final (index, volume) in volumes.indexed) volume.bookId: index,
    };
    volumes.sort((a, b) {
      final order = (books.seriesHint(a.bookId)?.number ?? double.infinity)
          .compareTo(books.seriesHint(b.bookId)?.number ?? double.infinity);
      return order != 0
          ? order
          : positions[a.bookId]!.compareTo(positions[b.bookId]!);
    });
    result.add(
      LocalImportGroup(
        seed: originals.first.id,
        title: target?.title ?? name,
        needsTarget: targets.length > 1,
        targetId: target?.id,
        volumes: volumes,
      ),
    );
  }
  return result;
}

// Match a named work plus an explicit supplement marker. A shared prefix
// alone is insufficient, especially for books with no author metadata.
final _supplement = RegExp(
  r'番外(?:篇|編)?|外[传傳]|短篇(?:集)?|特典|附录|後日談|后日谈|'
  r'\b(?:side[ _-]*stor(?:y|ies)|extra|special|ss)\b',
  caseSensitive: false,
);
final _edgeMarks = RegExp(r'^[\s._\-—·:：《》【】\[\]（）()]+|[\s._\-—·:：《》【】\[\]（）()]+$');
final _extension = RegExp(r'\.(?:epub|txt)$', caseSensitive: false);
final _onlyDigits = RegExp(r'^[0-9０-９]+$');

String _authorKey(String author) =>
    const {'本地书籍', '未知', '未知作者', '佚名'}.contains(author.trim())
    ? ''
    : seriesTitleKey(author);

/// Explicit batch preview only. Never persist inferred series metadata.
List<LocalImportGroup> suggestSupplementGroups(
  LocalBookStore books,
  List<int> bookIds,
) {
  final selected = bookIds.toSet();
  final byTitle = <String, List<Novel>>{};
  final extras = <int>{};
  final names = <int, String>{};
  final targets = <String, List<LocalBookSeries>>{};
  for (final series in books.series) {
    if (series.deleted || !selected.contains(series.id)) continue;
    final key = seriesTitleKey(books.seriesName(series.id) ?? series.title);
    (targets[key] ??= []).add(series);
  }
  for (final book in books.originals) {
    if (!selected.contains(book.id) ||
        books.seriesFor(book.id) != null ||
        books.isOmnibus(book.id)) {
      continue;
    }
    final title = book.title.trim().replaceFirst(_extension, '');
    final marker = _supplement.firstMatch(title);
    var name = books.seriesName(book.id) ?? title;
    if (marker != null) {
      extras.add(book.id);
      final prefix = title.substring(0, marker.start).replaceAll(_edgeMarks, '');
      final stem = prefix.isEmpty
          ? title.substring(marker.end).replaceAll(_edgeMarks, '')
          : prefix;
      if (stem.isNotEmpty) {
        name = inferLocalSeries(stem)?.title ?? stem;
      } else if (_supplement.hasMatch(name)) {
        continue;
      }
    }
    final key = seriesTitleKey(name);
    if (key.length < 2 || _onlyDigits.hasMatch(key)) continue;
    names[book.id] = name;
    (byTitle[key] ??= []).add(book);
  }

  final result = <LocalImportGroup>[];
  for (final entry in byTitle.entries) {
    if (!entry.value.any((b) => extras.contains(b.id))) continue;
    final existing = targets[entry.key] ?? const <LocalBookSeries>[];
    final authors = {
      for (final b in entry.value) _authorKey(b.author),
      for (final s in existing) _authorKey(s.author),
    }..remove('');
    // An unattributed extra may follow one known author, never choose
    // between unrelated authors or competing collections.
    final groups = <String, List<Novel>>{};
    for (final b in entry.value) {
      final author = _authorKey(b.author);
      if (author.isEmpty && authors.length > 1) continue;
      final key = author.isEmpty ? authors.firstOrNull ?? '' : author;
      (groups[key] ??= []).add(b);
    }
    for (final group in groups.entries) {
      final matches = existing.where((s) {
        final key = _authorKey(s.author);
        return key == group.key || key.isEmpty && authors.length <= 1;
      }).toList();
      if (matches.length > 1) continue;
      final target = matches.firstOrNull;
      final main = group.value.where((b) => !extras.contains(b.id)).toList();
      final side = group.value.where((b) => extras.contains(b.id)).toList();
      if (side.isEmpty || main.isEmpty && target == null) continue;
      main.sort((a, b) {
        final order = (books.seriesHint(a.id)?.number ?? 0)
            .compareTo(books.seriesHint(b.id)?.number ?? 0);
        return order != 0 ? order : a.id.compareTo(b.id);
      });
      final seed = main.firstOrNull ?? side.first;
      result.add(LocalImportGroup(
        seed: seed.id,
        title: target?.title ?? names[seed.id]!,
        targetId: target?.id,
        volumes: [
          ...?target?.volumes.map((v) => (bookId: v.bookId, title: v.title)),
          for (final b in main)
            (bookId: b.id, title: books.seriesHint(b.id)?.volumeTitle ?? b.title),
          for (final b in side) (bookId: b.id, title: b.title),
        ],
      ));
    }
  }
  return result;
}
