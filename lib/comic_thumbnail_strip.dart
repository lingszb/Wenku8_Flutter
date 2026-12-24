import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import 'comic_reader_pages.dart';
import 'comic_reader_preferences.dart';
import 'library_state.dart' show ReaderBookmark;
import 'local_epub_media.dart' show localEpubImageHeaderDimensions;

/// Loads encoded bytes for one comic page. Throwing (or returning null) is
/// reported as a page failure.
typedef ComicPageLoader = Future<Uint8List?> Function(String url);

/// One manual comic mark at [pageIndex], backed by an ordinary
/// [ReaderBookmark]. [label] is the trimmed bookmark quote; empty means a
/// plain page mark.
@immutable
class ComicPageMark {
  const ComicPageMark({
    required this.pageIndex,
    required this.bookmarkId,
    this.label = '',
  });

  final int pageIndex;
  final String bookmarkId;
  final String label;

  @override
  bool operator ==(Object other) =>
      other is ComicPageMark &&
      other.pageIndex == pageIndex &&
      other.bookmarkId == bookmarkId &&
      other.label == label;

  @override
  int get hashCode => Object.hash(pageIndex, bookmarkId, label);
}

/// Builds the comic mark for [page] when [mark] belongs to it, or null.
/// Matching uses the exact `(chapterId, paragraph, imageUrl)` coordinate so
/// pages that share one image URL never collide.
ComicPageMark? comicMarkForPage({
  required ComicReaderPage page,
  required int pageIndex,
  required ReaderBookmark mark,
}) {
  if (!mark.isImage || mark.isUnderline) return null;
  final position = mark.position;
  if (position.chapterId != page.chapterId) return null;
  if (position.paragraphIndex != page.paragraph) return null;
  if (mark.imageUrl != page.url) return null;
  return ComicPageMark(
    pageIndex: pageIndex,
    bookmarkId: mark.id,
    label: mark.quote.trim(),
  );
}

/// Maps bookmarks to page indices keyed by their exact coordinate. When a
/// page somehow carries several marks, the first one wins.
Map<int, ComicPageMark> comicPageMarksFromBookmarks(
  ComicPageSequence pages,
  Iterable<ReaderBookmark> bookmarks,
) {
  final marks = <int, ComicPageMark>{};
  for (final mark in bookmarks) {
    final position = mark.position;
    if (!mark.isImage || mark.isUnderline) continue;
    final index = pages.exactIndexFor(
      position.chapterId,
      position.paragraphIndex ?? -1,
    );
    if (index == null || marks.containsKey(index)) continue;
    final resolved = comicMarkForPage(
      page: pages[index]!,
      pageIndex: index,
      mark: mark,
    );
    if (resolved != null) marks[index] = resolved;
  }
  return Map.unmodifiable(marks);
}

/// Short label shown on marks and in the overview mark list.
String comicMarkCaption(ComicPageMark mark) =>
    mark.label.isEmpty ? '第 ${mark.pageIndex + 1} 页' : mark.label;

/// Saves a mark label for one page; an empty [label] keeps a plain mark.
typedef ComicMarkSaver =
    Future<void> Function(ComicReaderPage page, int pageIndex, String label);

/// Removes the current page's mark.
typedef ComicMarkRemover = Future<void> Function(ComicPageMark mark);

const double _stripThumbWidth = 44;
const double _stripThumbHeight = 66;
const double _stripGap = 6;
const double _stripHorizontalPadding = 4;
const double _stripExtent = _stripThumbWidth + _stripGap;

/// Shared bytes loader for thumbnails: reuses the reader's [loader] (tests)
/// or the shared [ReaderIllustrationCache] — never a second cache.
Future<Uint8List> loadComicThumbnailBytes({
  required String url,
  required ComicPageLoader? loader,
  required Future<Uint8List> Function(String url) loadFromCache,
}) async {
  if (loader != null) {
    final bytes = await loader(url);
    if (bytes == null) throw StateError('漫画缩略图不存在');
    return bytes;
  }
  return loadFromCache(url);
}

/// Compact thumbnail image that reuses the reader's byte loader. Decoding is
/// bounded by [cacheWidth] and failures collapse to a small placeholder.
class ComicThumbnailImage extends StatefulWidget {
  // Weak byte identity prevents reuse across book revisions and leaves pixel
  // ownership and eviction entirely to Flutter's image cache.
  static final _shown = Expando<({ResizeImageKey key, int width})>();

  static ResizeImage? readyPreview(Uint8List bytes) {
    final entry = _shown[bytes];
    if (entry == null) return null;
    final status = PaintingBinding.instance.imageCache.statusForKey(entry.key);
    if (status.pending || !(status.live || status.keepAlive)) return null;
    return ResizeImage(MemoryImage(bytes), width: entry.width);
  }

  const ComicThumbnailImage({
    super.key,
    required this.url,
    required this.cacheWidth,
    required this.loadBytes,
    this.schedule,
    this.foreground = Colors.white70,
    this.placeholderColor = const Color(0x29FFFFFF),
  });

  final String url;
  final int cacheWidth;
  final Future<Uint8List> Function(String url) loadBytes;
  final void Function(Future<void> Function())? schedule;
  final Color foreground;
  final Color placeholderColor;

  @override
  State<ComicThumbnailImage> createState() => _ComicThumbnailImageState();
}

class _ComicThumbnailImageState extends State<ComicThumbnailImage> {
  Uint8List? _bytes;
  int? _heightLimitedWidth;
  bool _failed = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _request();
  }

  @override
  void didUpdateWidget(covariant ComicThumbnailImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url ||
        oldWidget.loadBytes != widget.loadBytes) {
      _request();
    }
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  void _request() {
    final generation = ++_generation;
    _bytes = null;
    _failed = false;
    final schedule = widget.schedule;
    if (schedule == null) {
      unawaited(_load(generation));
    } else {
      schedule(() => _load(generation));
    }
  }

  int get _decodeWidth =>
      (_heightLimitedWidth ?? widget.cacheWidth).clamp(1, widget.cacheWidth);

  Future<void> _load(int generation) async {
    if (!mounted || generation != _generation) return;
    try {
      final bytes = await widget.loadBytes(widget.url);
      if (!mounted || generation != _generation) return;
      final size = localEpubImageHeaderDimensions(bytes);
      // A width-only decode of a long strip can still allocate thousands of rows.
      _heightLimitedWidth = size == null
          ? null
          : (768 * size.width ~/ size.height).clamp(1, size.width);
      if (widget.schedule != null) {
        // Await the actual decode, not just the compressed file read.
        var failed = false;
        await precacheImage(
          ResizeImage(MemoryImage(bytes), width: _decodeWidth),
          context,
          onError: (_, _) => failed = true,
        );
        if (!mounted || generation != _generation) return;
        if (failed) {
          setState(() => _failed = true);
          return;
        }
      }
      setState(() => _bytes = bytes);
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() => _failed = true);
    }
  }

  Widget _placeholder() => ColoredBox(
    color: widget.placeholderColor,
    child: Center(
      child: Icon(
        Icons.broken_image_outlined,
        size: 16,
        color: widget.foreground.withValues(alpha: .7),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (_failed) return _placeholder();
    final bytes = _bytes;
    if (bytes == null) {
      // Keep queued strip cells static while the main page is loading. Each
      // cell already has a page number and an accessible navigation label.
      if (widget.schedule != null) {
        return ColoredBox(color: widget.placeholderColor);
      }
      return ColoredBox(
        color: widget.placeholderColor,
        child: Center(
          child: SizedBox(
            width: 12,
            height: 12,
            child: CupertinoActivityIndicator(
              radius: 6,
              color: widget.foreground.withValues(alpha: .7),
            ),
          ),
        ),
      );
    }
    final width = _decodeWidth;
    final provider = ResizeImage(MemoryImage(bytes), width: width);
    return Image(
      image: provider,
      frameBuilder: (context, child, frame, synchronous) {
        if (frame == 0) {
          provider.obtainKey(ImageConfiguration.empty).then((key) {
            ComicThumbnailImage._shown[bytes] = (key: key, width: width);
          });
        }
        return child;
      },
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      gaplessPlayback: true,
      excludeFromSemantics: true,
      errorBuilder: (context, error, stack) => _placeholder(),
    );
  }
}

/// Compact horizontal thumbnail strip shown in the immersive bottom bar.
/// Lazy (`ListView.builder`) and kept centered on the current page.
class ComicThumbnailStrip extends StatefulWidget {
  const ComicThumbnailStrip({
    super.key,
    required this.pages,
    required this.currentIndex,
    this.scrubbing = false,
    required this.mode,
    required this.loadBytes,
    required this.onSelect,
    this.schedule,
    this.marks = const {},
  });

  final ComicPageSequence pages;
  final int currentIndex;
  final bool scrubbing;
  final ComicReadingMode mode;
  final Future<Uint8List> Function(String url) loadBytes;
  final ValueChanged<int> onSelect;
  final void Function(Future<void> Function())? schedule;
  final Map<int, ComicPageMark> marks;

  static const double height = 74;

  @override
  State<ComicThumbnailStrip> createState() => ComicThumbnailStripState();
}

class ComicThumbnailStripState extends State<ComicThumbnailStrip> {
  final _controller = ScrollController();

  bool get _rtl => widget.mode == ComicReadingMode.rtl;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  @override
  void didUpdateWidget(covariant ComicThumbnailStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentIndex != widget.currentIndex ||
        oldWidget.mode != widget.mode ||
        oldWidget.pages.length != widget.pages.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  void _reveal() {
    if (mounted) revealCurrent();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Offset of [index] inside the scrollable content. A reversed horizontal
  /// list starts at the right edge, so index 0 sits at offset 0 in both
  /// directions and reading order is only reversed visually.
  double _itemOffset(int index) =>
      _stripHorizontalPadding + index * _stripExtent;

  /// Scrolls the current page's thumbnail to the center of the strip.
  void revealCurrent() {
    if (!mounted || !_controller.hasClients || widget.pages.isEmpty) return;
    final position = _controller.position;
    final index = widget.currentIndex.clamp(0, widget.pages.length - 1);
    final itemCenter = _itemOffset(index) + _stripThumbWidth / 2;
    final target = (itemCenter - position.viewportDimension / 2).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if ((position.pixels - target).abs() < 0.5) return;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    // Animating across a long gap would load every intermediate viewport.
    if (widget.scrubbing ||
        reduceMotion ||
        !position.hasContentDimensions ||
        (position.pixels - target).abs() > position.viewportDimension) {
      position.jumpTo(target);
    } else {
      position.animateTo(
        target,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.pages.length;
    if (count == 0) return const SizedBox.shrink();
    final foreground = Colors.white;
    final placeholder = Colors.white.withValues(alpha: .16);
    final accent = Theme.of(context).colorScheme.primary;
    return RepaintBoundary(
      child: SizedBox(
        key: const ValueKey('comic-thumbnail-strip'),
        height: ComicThumbnailStrip.height,
        child: ListView.builder(
          key: const ValueKey('comic-thumbnail-list'),
          scrollCacheExtent: const ScrollCacheExtent.pixels(0),
          controller: _controller,
          scrollDirection: Axis.horizontal,
          reverse: _rtl,
          padding: const EdgeInsets.symmetric(
            horizontal: _stripHorizontalPadding,
          ),
          itemExtent: _stripExtent,
          itemCount: count,
          itemBuilder: (context, index) {
            final page = widget.pages[index]!;
            final current = index == widget.currentIndex;
            final mark = widget.marks[index];
            final caption = mark == null
                ? '第 ${index + 1} 页'
                : '第 ${index + 1} 页，${comicMarkCaption(mark)}';
            return Padding(
              padding: const EdgeInsets.only(right: _stripGap),
              child: Center(
                child: Semantics(
                  button: true,
                  selected: current,
                  label: caption,
                  child: GestureDetector(
                    key: ValueKey('comic-thumb-$index'),
                    behavior: HitTestBehavior.opaque,
                    excludeFromSemantics: true,
                    onTap: () => widget.onSelect(index),
                    child: SizedBox(
                      width: _stripThumbWidth,
                      height: _stripThumbHeight,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: placeholder,
                              borderRadius: BorderRadius.circular(6),
                              border: current
                                  ? Border.all(color: Colors.white, width: 2)
                                  : null,
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(
                                current ? 4 : 6,
                              ),
                              child: ComicThumbnailImage(
                                key: ValueKey('comic-thumb-image-$index'),
                                url: page.url,
                                cacheWidth: 160,
                                schedule: widget.schedule,
                                loadBytes: widget.loadBytes,
                                foreground: foreground,
                                placeholderColor: placeholder,
                              ),
                            ),
                          ),
                          Positioned(
                            right: 2,
                            bottom: 2,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: .62),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 3,
                                  vertical: 1,
                                ),
                                child: Text(
                                  '${index + 1}',
                                  key: ValueKey('comic-thumb-page-$index'),
                                  maxLines: 1,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 9,
                                    height: 1.1,
                                    fontWeight: current
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (mark != null)
                            Positioned(
                              left: 3,
                              top: 3,
                              child: Container(
                                key: ValueKey('comic-thumb-mark-$index'),
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: accent,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: Colors.black.withValues(alpha: .5),
                                    width: 1,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
