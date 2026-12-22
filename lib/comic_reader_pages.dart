import 'dart:async';

import 'package:flutter/foundation.dart' show immutable;

import 'catalog.dart' show Novel, NovelChapter;
import 'local_books.dart';
import 'reader_content.dart' show readerIllustrationUrl;
import 'reader_rich_content.dart' show ReaderRichBody;

/// One image page of a comic book. Pages are identified by their source
/// coordinate `(chapterId, paragraph)`; the same image URL can appear on many
/// pages (for example repeated panel art or a placeholder), so URLs are never
/// used as identity.
@immutable
class ComicReaderPage {
  const ComicReaderPage({
    required this.url,
    required this.chapterIndex,
    required this.chapterId,
    required this.paragraph,
  });

  final String url;
  final int chapterIndex;
  final int chapterId;
  final int paragraph;

  @override
  bool operator ==(Object other) =>
      other is ComicReaderPage &&
      other.url == url &&
      other.chapterIndex == chapterIndex &&
      other.chapterId == chapterId &&
      other.paragraph == paragraph;

  @override
  int get hashCode => Object.hash(url, chapterIndex, chapterId, paragraph);

  @override
  String toString() =>
      'ComicReaderPage(chapterId: $chapterId, paragraph: $paragraph, url: $url)';
}

/// Ordered, coordinate-addressed list of comic pages with O(1) lookups.
class ComicPageSequence {
  ComicPageSequence(List<ComicReaderPage> pages, {this.unreadableChapters = 0})
    : pages = List.unmodifiable(pages) {
    for (var i = 0; i < this.pages.length; i++) {
      final page = this.pages[i];
      // The builder emits each chapter's images contiguously in source order.
      _chapterStart.putIfAbsent(page.chapterIndex, () => i);
      _chapterCount[page.chapterIndex] =
          i - _chapterStart[page.chapterIndex]! + 1;
      // Coordinates are unique by construction: one paragraph holds one image.
      _byCoordinate['${page.chapterId}:${page.paragraph}'] = i;
    }
  }

  final List<ComicReaderPage> pages;
  final int unreadableChapters;
  final Map<String, int> _byCoordinate = {};
  final Map<int, int> _chapterStart = {};
  final Map<int, int> _chapterCount = {};

  bool get isEmpty => pages.isEmpty;
  int get length => pages.length;
  ComicReaderPage? operator [](int index) =>
      index >= 0 && index < pages.length ? pages[index] : null;

  /// Exact page index for `(chapterId, paragraph)`, or null when absent.
  int? exactIndexFor(int chapterId, int paragraph) =>
      _byCoordinate['$chapterId:$paragraph'];

  /// Nearest valid page index for a saved reading anchor, or null when the
  /// sequence is empty.
  ///
  /// Resolution order:
  /// 1. exact `(chapterId, paragraph)`;
  /// 2. same chapter, first page at or after `paragraph`;
  /// 3. same chapter, its last page;
  /// 4. when [chapterIndex] is known, the last page of the closest earlier
  ///    chapter, else the first page of a later chapter;
  /// 5. otherwise (a chapter id the sequence no longer contains) the first
  ///    page, which keeps an unreadable anchor from blocking the reader.
  int? indexFor({
    required int chapterId,
    required int paragraph,
    int? chapterIndex,
  }) {
    if (pages.isEmpty) return null;
    final exact = _byCoordinate['$chapterId:$paragraph'];
    if (exact != null) return exact;
    int? firstLaterInChapter;
    int? lastInChapter;
    for (var i = 0; i < pages.length; i++) {
      final page = pages[i];
      if (page.chapterId != chapterId) continue;
      if (page.paragraph >= paragraph && firstLaterInChapter == null) {
        firstLaterInChapter = i;
      }
      lastInChapter = i;
    }
    if (firstLaterInChapter != null) return firstLaterInChapter;
    if (lastInChapter != null) return lastInChapter;
    if (chapterIndex != null) {
      int? nearestBefore;
      for (var i = 0; i < pages.length; i++) {
        final page = pages[i];
        if (page.chapterIndex < chapterIndex) {
          nearestBefore = i;
        } else if (page.chapterIndex > chapterIndex) {
          return nearestBefore ?? i;
        }
      }
      if (nearestBefore != null) return nearestBefore;
    }
    return 0;
  }

  /// Progress-save coordinate for [index]: `(chapterIndex, chapterId,
  /// paragraph)`. Returns null when out of range.
  ({
    int chapterIndex,
    int chapterId,
    int paragraph,
    int pageIndex,
    int pageCount,
  })?
  saveCoordinate(int index) {
    final page = this[index];
    if (page == null) return null;
    return (
      chapterIndex: page.chapterIndex,
      chapterId: page.chapterId,
      paragraph: page.paragraph,
      pageIndex: index - _chapterStart[page.chapterIndex]!,
      pageCount: _chapterCount[page.chapterIndex]!,
    );
  }
}

/// Splits one stored chapter body into image pages. Non-image paragraphs are
/// ignored because the comic view renders images only.
List<ComicReaderPage> comicPagesFromBody({
  required String body,
  required int chapterIndex,
  required int chapterId,
}) {
  final paragraphs = ReaderRichBody.decode(body).paragraphs;
  final pages = <ComicReaderPage>[];
  for (var i = 0; i < paragraphs.length; i++) {
    final url = readerIllustrationUrl(paragraphs[i]);
    if (url == null) continue;
    pages.add(
      ComicReaderPage(
        url: url,
        chapterIndex: chapterIndex,
        chapterId: chapterId,
        paragraph: i,
      ),
    );
  }
  return pages;
}

/// Flattens every chapter of [novel] into ordered comic pages.
///
/// [loadBody] returns the stored chapter body (encoded rich text or legacy
/// plain text). A missing or damaged chapter is skipped so one bad file does
/// not hide the remaining pages. Chapters are loaded in batches of
/// [batchSize] with a yield between batches so large books keep yielding to
/// the UI thread.
Future<ComicPageSequence> buildComicPageSequence({
  required Novel novel,
  required Future<String> Function(int chapterIndex, NovelChapter chapter)
  loadBody,
  int batchSize = 8,
}) async {
  final pages = <ComicReaderPage>[];
  var unreadable = 0;
  final size = batchSize < 1 ? 1 : batchSize;
  final chapters = novel.chapters;
  for (var start = 0; start < chapters.length; start += size) {
    final end = start + size > chapters.length ? chapters.length : start + size;
    final batch = <List<ComicReaderPage>>[];
    for (var index = start; index < end; index++) {
      final chapter = chapters[index];
      try {
        batch.add(
          comicPagesFromBody(
            body: await loadBody(index, chapter),
            chapterIndex: index,
            chapterId: chapter.id,
          ),
        );
      } catch (_) {
        // A damaged chapter is skipped; the rest of the book stays readable.
        unreadable++;
      }
    }
    for (final parsed in batch) {
      pages.addAll(parsed);
    }
    if (end < chapters.length) await Future<void>.delayed(Duration.zero);
  }
  return ComicPageSequence(pages, unreadableChapters: unreadable);
}

/// Convenience loader that reads chapter bodies from a [LocalBookStore].
Future<ComicPageSequence> loadComicPagesFromStore({
  required LocalBookStore store,
  required Novel novel,
}) => buildComicPageSequence(
  novel: novel,
  loadBody: (index, chapter) => store.chapterContent(novel.id, chapter),
);
