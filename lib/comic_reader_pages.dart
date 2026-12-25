import 'dart:async';

import 'package:flutter/foundation.dart' show immutable;

import 'catalog.dart' show Novel, NovelChapter;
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
      _byCoordinate[(page.chapterId, page.paragraph)] = i;
    }
  }

  final List<ComicReaderPage> pages;
  final int unreadableChapters;
  final Map<(int, int), int> _byCoordinate = {};
  final Map<int, int> _chapterStart = {};
  final Map<int, int> _chapterCount = {};

  bool get isEmpty => pages.isEmpty;
  bool get isNotEmpty => pages.isNotEmpty;
  int get length => pages.length;
  ComicReaderPage? operator [](int index) =>
      index >= 0 && index < pages.length ? pages[index] : null;

  /// Exact page index for `(chapterId, paragraph)`, or null when absent.
  int? exactIndexFor(int chapterId, int paragraph) =>
      _byCoordinate[(chapterId, paragraph)];

  /// First global page index of [chapterIndex], or null when this snapshot
  /// has no loaded pages for that chapter. Only complete chapters are ever
  /// published, so the page count for a present chapter is final.
  int? chapterStartIndex(int chapterIndex) => _chapterStart[chapterIndex];

  /// Number of known pages in [chapterIndex] (0 when absent or empty).
  int chapterPageCount(int chapterIndex) => _chapterCount[chapterIndex] ?? 0;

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
    final exact = _byCoordinate[(chapterId, paragraph)];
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
List<ComicReaderPage> comicPagesFromParagraphs({
  required List<String> paragraphs,
  required int chapterIndex,
  required int chapterId,
}) {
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
  int concurrentReads = 1,
  bool Function()? cancelled,
  Map<int, List<ComicReaderPage>> scanned = const {},
  int? priorityChapterId,
  void Function(ComicPageSequence)? onPreview,
}) async {
  final chapters = novel.chapters;
  final size = batchSize < 1 ? 1 : batchSize;
  var unreadable = 0;
  Future<List<ComicReaderPage>> read(int index) async {
    final chapter = chapters[index];
    try {
      final body = await loadBody(index, chapter);
      if (cancelled?.call() == true) return const [];
      return comicPagesFromParagraphs(
        paragraphs: ReaderRichBody.decode(body).paragraphs,
        chapterIndex: index,
        chapterId: chapter.id,
      );
    } catch (_) {
      unreadable++;
      return const [];
    }
  }

  // Keep the provisional chapter separate until its global offset is known.
  final first = onPreview != null
      ? chapters.indexWhere((c) => c.id == priorityChapterId)
      : -1;
  List<ComicReaderPage>? preview;
  if (first >= 0 && cancelled?.call() != true) {
    preview = scanned[first] ?? await read(first);
    if (preview.isNotEmpty && cancelled?.call() != true) {
      onPreview!(ComicPageSequence(preview));
    }
  }
  final pages = <ComicReaderPage>[];
  // Only independent local files may overlap. Keep the target read ahead
  // of this queue and commit each batch in source order, even on failures.
  final limit = concurrentReads.clamp(1, 8);
  for (var start = 0; start < chapters.length; start += size) {
    if (cancelled?.call() == true) return ComicPageSequence(const []);
    final end = (start + size).clamp(0, chapters.length);
    final batch = List<List<ComicReaderPage>>.filled(end - start, const []);
    var next = start;
    Future<void> worker() async {
      while (next < end && cancelled?.call() != true) {
        final index = next++;
        batch[index - start] = index == first
            ? preview!
            : scanned[index] ?? await read(index);
      }
    }

    await Future.wait(
      List.generate(limit.clamp(1, batch.length), (_) => worker()),
    );
    if (cancelled?.call() == true) return ComicPageSequence(const []);
    for (final parsed in batch) {
      pages.addAll(parsed);
    }
    if (end < chapters.length && scanned.length != chapters.length) {
      await Future<void>.delayed(Duration.zero);
    }
  }
  return ComicPageSequence(pages, unreadableChapters: unreadable);
}

/// Loading state of one chapter in a [ComicIncrementalSequence].
enum ComicChapterStatus { pending, loading, loaded, failed }

/// Read-only view of one chapter's incremental loading state.
@immutable
class ComicChapterInfo {
  const ComicChapterInfo({
    required this.index,
    required this.id,
    required this.title,
    required this.status,
    this.pageCount = 0,
  });

  final int index;
  final int id;
  final String title;
  final ComicChapterStatus status;

  /// Real number of image pages in this chapter once [status] is [loaded].
  /// Pending, loading and failed chapters report 0; no page count is guessed.
  final int pageCount;

  bool get isLoaded => status == ComicChapterStatus.loaded;
  bool get isFailed => status == ComicChapterStatus.failed;
  bool get isPending =>
      status == ComicChapterStatus.pending ||
      status == ComicChapterStatus.loading;
  bool get hasPages => isLoaded && pageCount > 0;
  bool get isEmpty => isLoaded && pageCount == 0;

  @override
  bool operator ==(Object other) =>
      other is ComicChapterInfo &&
      other.index == index &&
      other.id == id &&
      other.title == title &&
      other.status == status &&
      other.pageCount == pageCount;

  @override
  int get hashCode => Object.hash(index, id, title, status, pageCount);

  @override
  String toString() =>
      'ComicChapterInfo($index, $id, $status, pages: $pageCount)';
}

/// Chapter-wise incremental loader for a comic book.
///
/// The target chapter is read first so the reader can show its first screen
/// without waiting for the whole book. Remaining chapters load in outward
/// order `c, c+1, c-1, c+2, c-2, ...` with bounded concurrency. A published
/// [snapshot] only contains pages from fully loaded chapters, so page counts
/// are always real and never guessed. Chapter bodies that throw or fail to
/// decode are marked [ComicChapterStatus.failed] and skipped; empty chapters
/// load with zero pages.
///
/// [cached] supplies chapters already restored from the book's persistent
/// local page index. They keep their exact source coordinates and are treated
/// as fully loaded, so a cold start or reopen reads no cached chapter body.
/// [onChapterLoaded] persists each newly parsed chapter (never a failed one)
/// before it is published; persistence failures are ignored.
///
/// [onChanged] runs asynchronously (coalesced) after chapter results change.
/// [onSettled] runs once after the initial load queue drains (and again after
/// a retry drains) with the failure count. [cancel] stops both callbacks and
/// discards late results from in-flight reads.
class ComicIncrementalSequence {
  ComicIncrementalSequence({
    required this.novel,
    required Future<String> Function(int chapterIndex, NovelChapter chapter)
    loadBody,
    required int targetChapterId,
    this.targetParagraph = 0,
    int concurrency = 1,
    Map<int, List<ComicReaderPage>> scanned = const {},
    Map<int, List<ComicReaderPage>> cached = const {},
    Future<Map<int, List<ComicReaderPage>>>? remainingCache,
    Future<void> Function(int chapterIndex, List<ComicReaderPage> pages)?
    onChapterLoaded,
    bool Function()? cancelled,
    void Function(ComicIncrementalSequence sequence)? onChanged,
    void Function(ComicIncrementalSequence sequence)? onSettled,
  }) : _loadBody = loadBody,
       _cancelledByOwner = cancelled,
       _concurrency = concurrency.clamp(1, 4),
       _remainingCache = remainingCache,
       _onChapterLoaded = onChapterLoaded,
       _onChanged = onChanged,
       _onSettled = onSettled,
       targetChapterId = targetChapterId {
    final chapters = novel.chapters;
    targetChapterIndex = chapters.indexWhere((c) => c.id == targetChapterId);
    if (targetChapterIndex < 0 && chapters.isNotEmpty) targetChapterIndex = 0;
    _status = List.filled(chapters.length, ComicChapterStatus.pending);
    _pages = List<List<ComicReaderPage>?>.filled(chapters.length, null);
    _remaining = chapters.length;
    // Cached pages are validated against the source chapter before reuse;
    // freshly scanned detection pages take precedence for the same chapter.
    final preloaded = <int, List<ComicReaderPage>>{...cached, ...scanned};
    preloaded.forEach((index, pages) {
      if (index < 0 || index >= chapters.length) return;
      // Only accept pages that belong to this exact source chapter.
      var valid = true;
      var lastParagraph = -1;
      for (final page in pages) {
        if (page.chapterIndex != index ||
            page.chapterId != chapters[index].id ||
            page.paragraph <= lastParagraph) {
          valid = false;
          break;
        }
        lastParagraph = page.paragraph;
      }
      if (!valid) return;
      _pages[index] = List.unmodifiable(pages);
      _status[index] = ComicChapterStatus.loaded;
      _remaining--;
      if (pages.isNotEmpty) _pageRevision++;
    });
    if (remainingCache != null) _cacheReady = false;
  }

  final Novel novel;
  final Future<String> Function(int chapterIndex, NovelChapter chapter)
  _loadBody;
  final bool Function()? _cancelledByOwner;
  final int _concurrency;
  Future<Map<int, List<ComicReaderPage>>>? _remainingCache;
  bool _cacheReady = true;
  final Future<void> Function(int chapterIndex, List<ComicReaderPage> pages)?
  _onChapterLoaded;
  final void Function(ComicIncrementalSequence sequence)? _onChanged;
  final void Function(ComicIncrementalSequence sequence)? _onSettled;

  final int targetChapterId;
  final int targetParagraph;
  late int targetChapterIndex;

  late final List<ComicChapterStatus> _status;
  late final List<List<ComicReaderPage>?> _pages;
  late int _remaining;
  int _nextRank = 0;
  late int _queueCenter = targetChapterIndex;

  int _active = 0;
  int _generation = 0;
  int _pageRevision = 0;
  int _publishedRevision = -1;
  bool _started = false;
  bool _cancelled = false;
  bool _finished = false;
  bool _targetSettled = false;
  bool _settledReported = false;
  bool _notifyScheduled = false;
  ComicPageSequence? _published;

  // Opening anchor stays fixed. A newer seek supersedes speculative
  // requests, while loaded and in-flight chapters keep their status.
  int? _nextPending() {
    while (_nextRank < 2 * _status.length) {
      final rank = _nextRank++;
      final index =
          _queueCenter + (rank.isOdd ? (rank + 1) ~/ 2 : -(rank ~/ 2));
      if (index >= 0 &&
          index < _status.length &&
          _status[index] == ComicChapterStatus.pending) {
        return index;
      }
    }
    return null;
  }

  /// Snapshot of pages from fully loaded chapters, or null while the target
  /// chapter (or its fallback anchor) has not produced a usable first screen.
  ComicPageSequence? get snapshot {
    if (_started && !_cancelled && _targetSettled) {
      _maybePublish(forceEmpty: _finished);
    }
    return _published;
  }

  /// Complete ordered chapter metadata including loading states.
  List<ComicChapterInfo> get chapters {
    final source = novel.chapters;
    return List.unmodifiable([
      for (var i = 0; i < source.length; i++)
        ComicChapterInfo(
          index: i,
          id: source[i].id,
          title: source[i].title,
          status: _status[i],
          pageCount: _status[i] == ComicChapterStatus.loaded
              ? (_pages[i]?.length ?? 0)
              : 0,
        ),
    ]);
  }

  bool get isStarted => _started;
  bool get isComplete => _finished;
  int get activeReads => _active;
  bool get validatingCache => !_cacheReady && _active == 0;
  int get failedChapters =>
      _status.where((s) => s == ComicChapterStatus.failed).length;
  bool get hasPendingChapters => _status.any(
    (s) => s == ComicChapterStatus.pending || s == ComicChapterStatus.loading,
  );
  int get loadedPageCount {
    var total = 0;
    for (var i = 0; i < _pages.length; i++) {
      if (_status[i] == ComicChapterStatus.loaded) total += _pages[i]!.length;
    }
    return total;
  }

  /// Starts loading. Chapters already supplied through `scanned` are reused
  /// without another body read. The published snapshot can be read
  /// synchronously after this call when the target chapter is already known.
  void start() {
    if (_started || _cancelled) return;
    _started = true;
    if (novel.chapters.isEmpty) {
      _finished = true;
      _published = ComicPageSequence(const []);
      _scheduleNotify();
      return;
    }
    _targetSettled =
        _status[targetChapterIndex] == ComicChapterStatus.loaded ||
        _status[targetChapterIndex] == ComicChapterStatus.failed;
    _maybePublish();
    if (_allSettled && _cacheReady) {
      _finished = true;
      _maybePublish(forceEmpty: true);
    }
    if (_published != null) _scheduleNotify();
    if (!_finished) _dispatch();
    _watchRemainingCache();
  }

  void _watchRemainingCache() {
    final future = _remainingCache;
    if (future == null) return;
    _remainingCache = null;
    unawaited(
      future.then(
        _applyRemainingCache,
        onError: (Object _) => _applyRemainingCache(const {}),
      ),
    );
  }

  /// Merges chapters whose cached pages finished validating after the
  /// priority chapter was already shown, then lets truly missing chapters
  /// load from their source. Never overrides loaded, loading or failed ones.
  void _applyRemainingCache(Map<int, List<ComicReaderPage>> pages) {
    if (_cancelled || _cancelledByOwner?.call() == true || _cacheReady) return;
    final chapters = novel.chapters;
    pages.forEach((index, pages) {
      if (index < 0 || index >= _status.length) return;
      if (_status[index] != ComicChapterStatus.pending) return;
      var valid = true;
      var lastParagraph = -1;
      for (final page in pages) {
        if (page.chapterIndex != index ||
            page.chapterId != chapters[index].id ||
            page.paragraph <= lastParagraph) {
          valid = false;
          break;
        }
        lastParagraph = page.paragraph;
      }
      if (!valid) return;
      _pages[index] = List.unmodifiable(pages);
      _status[index] = ComicChapterStatus.loaded;
      _remaining--;
      if (pages.isNotEmpty) _pageRevision++;
    });
    _cacheReady = true;
    if (!_targetSettled &&
        _status[targetChapterIndex] == ComicChapterStatus.loaded) {
      _targetSettled = true;
    }
    final done = _allSettled;
    if (done) _finished = true;
    _maybePublish(forceEmpty: done);
    if (done && _published == null) _published = ComicPageSequence(const []);
    _scheduleNotify();
    if (_started && !done) _dispatch();
  }

  /// Gives [chapterIndex] priority ahead of the normal outward queue. A
  /// failed chapter is reset and retried; an already loaded chapter is left
  /// untouched. Returns true when the chapter is now pending or loading.
  bool prioritizeChapter(int chapterIndex) {
    if (_cancelled || chapterIndex < 0 || chapterIndex >= _status.length) {
      return false;
    }
    final status = _status[chapterIndex];
    if (status == ComicChapterStatus.loaded) return false;
    if (status == ComicChapterStatus.failed) {
      _status[chapterIndex] = ComicChapterStatus.pending;
      _remaining++;
      _finished = false;
      _settledReported = false;
      if (chapterIndex == targetChapterIndex) _targetSettled = false;
      if (_published != null && _published!.isEmpty) _published = null;
    }
    _queueCenter = chapterIndex;
    _nextRank = 0;
    if (!_started) return true;
    _dispatch();
    _scheduleNotify();
    return true;
  }

  /// Re-queues every failed chapter; loaded pages stay available. Returns
  /// false when there is nothing to retry.
  bool retryFailed() {
    if (_cancelled) return false;
    var any = false;
    for (var i = 0; i < _status.length; i++) {
      if (_status[i] != ComicChapterStatus.failed) continue;
      _status[i] = ComicChapterStatus.pending;
      _remaining++;
      any = true;
    }
    if (!any) return false;
    _finished = false;
    _settledReported = false;
    _nextRank = 0;
    _targetSettled = _status[targetChapterIndex] == ComicChapterStatus.loaded;
    if (_published != null && _published!.isEmpty) _published = null;
    if (_started) {
      _dispatch();
      _scheduleNotify();
    }
    return true;
  }

  /// Stops the queue: no further reads are dispatched and late results or
  /// callbacks from this instance are ignored.
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _generation++;
  }

  bool _isCurrent(int token) =>
      !_cancelled && token == _generation && _cancelledByOwner?.call() != true;

  bool get _allSettled => _remaining == 0;

  void _dispatch() {
    if (!_started || _cancelled || _finished) return;
    if (_cancelledByOwner?.call() == true) return;
    while (_active < _concurrency) {
      if (!_targetSettled) {
        // Read the target chapter alone first so the first screen does not
        // wait for a full concurrent batch.
        if (targetChapterIndex >= 0 &&
            _status[targetChapterIndex] == ComicChapterStatus.pending) {
          _beginRead(targetChapterIndex);
        }
        return;
      }
      // Validate the rest of the local page index before starting background
      // source reads, so cached neighbours are not read a second time.
      if (!_cacheReady) return;
      final next = _nextPending();
      if (next == null) return;
      _beginRead(next);
    }
  }

  void _beginRead(int index) {
    _status[index] = ComicChapterStatus.loading;
    _active++;
    unawaited(_loadChapter(index, _generation));
  }

  Future<void> _loadChapter(int index, int token) async {
    final chapter = novel.chapters[index];
    List<ComicReaderPage>? parsed;
    var failed = false;
    try {
      final body = await _loadBody(index, chapter);
      if (!_isCurrent(token)) return;
      final paragraphs = ReaderRichBody.decode(body).paragraphs;
      if (!_isCurrent(token)) return;
      parsed = comicPagesFromParagraphs(
        paragraphs: paragraphs,
        chapterIndex: index,
        chapterId: chapter.id,
      );
      if (_onChapterLoaded case final persist?) {
        try {
          await persist(index, List.unmodifiable(parsed));
        } catch (_) {
          // The page index is optional cache; a write failure never fails a
          // readable chapter.
        }
        if (!_isCurrent(token)) return;
      }
    } catch (_) {
      if (!_isCurrent(token)) return;
      failed = true;
    }
    _active--;
    _remaining--;
    if (failed) {
      _status[index] = ComicChapterStatus.failed;
    } else {
      _status[index] = ComicChapterStatus.loaded;
      final pages = List<ComicReaderPage>.unmodifiable(parsed ?? const []);
      _pages[index] = pages;
      if (pages.isNotEmpty) _pageRevision++;
    }
    if (index == targetChapterIndex) _targetSettled = true;
    final done = _allSettled && _cacheReady;
    if (done) _finished = true;
    // Build later snapshots only when consumed (at most once per UI frame).
    if (_published == null || done) _maybePublish(forceEmpty: done);
    if (done && _published == null) {
      _published = ComicPageSequence(const []);
    }
    _scheduleNotify();
    if (!done) _dispatch();
  }

  void _maybePublish({bool forceEmpty = false}) {
    if (_cancelled) return;
    if (_pageRevision == 0 && !forceEmpty) return;
    if (_published != null &&
        _publishedRevision == _pageRevision &&
        (!forceEmpty || _published!.unreadableChapters == failedChapters)) {
      return;
    }
    final count = _status.length;
    if (count == 0) return;
    final targetStatus = _status[targetChapterIndex];
    final bool targetHasPages =
        targetStatus == ComicChapterStatus.loaded &&
        (_pages[targetChapterIndex]?.isNotEmpty ?? false);
    var ready = targetHasPages;
    if (!ready) {
      final targetSettled =
          targetStatus == ComicChapterStatus.loaded ||
          targetStatus == ComicChapterStatus.failed;
      if (!targetSettled) return;
      if (targetChapterIndex > 0) {
        final prev = _status[targetChapterIndex - 1];
        ready =
            prev == ComicChapterStatus.loaded ||
            prev == ComicChapterStatus.failed;
      } else if (count > 1) {
        final next = _status[1];
        ready =
            next == ComicChapterStatus.loaded ||
            next == ComicChapterStatus.failed;
      } else {
        ready = true;
      }
      if (!ready && _allSettled) ready = true;
    }
    if (!ready) return;
    final pages = <ComicReaderPage>[];
    for (var i = 0; i < count; i++) {
      if (_status[i] == ComicChapterStatus.loaded) {
        pages.addAll(_pages[i] ?? const []);
      }
    }
    if (pages.isEmpty && !forceEmpty && !_allSettled) return;
    _published = ComicPageSequence(pages, unreadableChapters: failedChapters);
    _publishedRevision = _pageRevision;
  }

  void _scheduleNotify() {
    if (_notifyScheduled || _cancelled) return;
    _notifyScheduled = true;
    scheduleMicrotask(() {
      _notifyScheduled = false;
      if (_cancelled || _cancelledByOwner?.call() == true) return;
      _onChanged?.call(this);
      if (_finished && !_settledReported) {
        _settledReported = true;
        _onSettled?.call(this);
      }
    });
  }
}
