import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/scheduler.dart';

import 'app_interactions.dart' show showNovelFeedback;
import 'app_ui.dart';
import 'comic_image_enhancements.dart';
import 'comic_reader_pages.dart';
import 'comic_reader_preferences.dart';
import 'comic_thumbnail_grid.dart';
import 'comic_thumbnail_strip.dart';
import 'glass_choices.dart';
import 'library_state.dart';
import 'local_platform.dart' show ReaderScreenBinding;
import 'reader_illustrations.dart';
import 'reader_tools.dart' show ReaderValueSlider;

export 'comic_reader_pages.dart';
export 'comic_reader_preferences.dart';

/// Loads encoded bytes for one comic page. Throwing (or returning null) is
/// reported as a page failure with a retry action.
typedef ComicPageLoader = Future<Uint8List?> Function(String url);

/// Which third of the page was tapped.
enum ComicTapRegion { left, center, right }

/// What a tap on a page region does in the current mode.
enum ComicTapAction { previous, next, toggleMenu }

/// Pure page-turn mapping shared by paged modes, vertical scroll mode and
/// tests. In an RTL (right-to-left) book the next page lies on the left and
/// the previous page on the right; LTR mirrors that. [invertTapZones] swaps
/// the two side regions and never changes the reading direction itself.
ComicTapAction comicTapActionFor({
  required ComicReadingMode mode,
  required bool invertTapZones,
  required ComicTapRegion region,
}) {
  if (region == ComicTapRegion.center) return ComicTapAction.toggleMenu;
  final previousOnLeft = mode == ComicReadingMode.ltr;
  final leftIsPrevious = invertTapZones ? !previousOnLeft : previousOnLeft;
  final left = leftIsPrevious ? ComicTapAction.previous : ComicTapAction.next;
  final right = leftIsPrevious ? ComicTapAction.next : ComicTapAction.previous;
  return region == ComicTapRegion.left ? left : right;
}

/// Maps a horizontal position inside [width] to its left / center / right
/// third.
ComicTapRegion comicTapRegionFor(double dx, double width) {
  if (width <= 0) return ComicTapRegion.center;
  if (dx < width / 3) return ComicTapRegion.left;
  if (dx > width * 2 / 3) return ComicTapRegion.right;
  return ComicTapRegion.center;
}

/// Image-only reading surface for comics and picture books. It never runs the
/// novel reader's text layout, line-height, font or paragraph engine.
class ComicReaderView extends StatefulWidget {
  const ComicReaderView({
    super.key,
    required this.title,
    required this.pages,
    required this.initialIndex,
    required this.preferences,
    required this.onPreferencesChanged,
    required this.onPageChanged,
    this.onExit,
    this.onSwitchToNovel,
    this.loader,
    this.cache,
    this.prefetchRadius = 2,
    this.pageKeys,
    this.state,
    this.marks = const {},
    this.onSaveMark,
    this.onRemoveMark,
    this.markChanges,
    this.sizeResolver,
    this.cropCache,
  });

  final String title;
  final ComicPageSequence pages;
  final int initialIndex;
  final ComicReaderPreferences preferences;
  final ValueChanged<ComicReaderPreferences> onPreferencesChanged;

  /// Called when the visible page settles on a new index, and immediately for
  /// programmatic jumps (slider / tap zones).
  final ValueChanged<int> onPageChanged;
  final VoidCallback? onExit;
  final VoidCallback? onSwitchToNovel;

  /// Optional byte loader used instead of [cache] (mainly for tests).
  final ComicPageLoader? loader;

  /// Shared illustration cache; defaults to [ReaderIllustrationCache.shared].
  final ReaderIllustrationCache? cache;

  /// Number of pages before and after the current page to prefetch.
  final int prefetchRadius;

  /// Optional volume-key / external page turns (+1 next, -1 previous).
  final Stream<int>? pageKeys;

  /// When provided, reuses the existing `reader_controls` volume-key channel.
  final LibraryState? state;

  /// Manual page marks keyed by page index, backed by [ReaderBookmark]s.
  final Map<int, ComicPageMark> marks;

  /// Persists a mark label for a page through the shared bookmark store.
  final ComicMarkSaver? onSaveMark;

  /// Removes the current page's mark from the shared bookmark store.
  final ComicMarkRemover? onRemoveMark;

  /// Notifies when bookmarks change outside this view, so an open overview
  /// follows live mark updates.
  final Listenable? markChanges;

  /// Optional page-size override used instead of header inspection (mainly
  /// for tests). Returning null falls back to inspected sizes.
  final Size? Function(String url)? sizeResolver;

  /// Optional border-crop cache override (mainly for tests); defaults to the
  /// shared bounded [comicCropCache].
  final ComicCropCache? cropCache;

  @override
  State<ComicReaderView> createState() => ComicReaderState();
}

class ComicReaderState extends State<ComicReaderView> {
  late int _index;
  bool _chromeVisible = false;
  bool _zoomed = false;
  double _scale = 1;
  PageController? _pageController;
  final _scroll = ScrollController();
  final _listKeys = <int, GlobalKey>{};
  final _listKey = GlobalKey();
  bool _indexResolveScheduled = false;
  int _scrollRefineGeneration = 0;
  StreamSubscription<int>? _pageKeys;
  int _prefetchGeneration = 0;
  final GlobalKey _stripKey = GlobalKey();
  final GlobalKey _markButtonKey = GlobalKey();
  bool _savingMark = false;

  /// Detected page sizes keyed by URL (header inspection only).
  final _imageSizes = <String, Size>{};
  final _sizeRequests = <String>{};

  /// Virtual paged slots; rebuilt when sizes, pages or spread settings change.
  List<ComicDisplaySlot> _slots = const [];
  int _slot = 0;
  final _viewportKey = GlobalKey();

  /// Encoded bytes of loaded pages, shared with the loupe without reloading.
  // A split page can have two mounted halves. Track each surface separately
  // so disposing one never drops the other half's loupe or retains old pages.
  final _loadedBytes = <Object, ({int index, Uint8List bytes})>{};

  Uint8List? _bytesFor(int index) {
    for (final page in _loadedBytes.values) {
      if (page.index == index) return page.bytes;
    }
    return null;
  }

  final _cropRequests = <String>{};

  /// Index of the page currently shown.
  int get currentIndex => _index;

  @visibleForTesting
  int get loadedSurfaceCount => _loadedBytes.length;

  /// Current virtual display slot.
  ComicDisplaySlot get currentSlot => _slot < _slots.length
      ? _slots[_slot]
      : (pageIndex: _index, half: ComicSpreadHalf.full);

  /// Whether the immersive menu bar is visible.
  bool get chromeVisible => _chromeVisible;

  /// Scale of the page under the user's fingers; 1 when not zoomed.
  double get currentScale => _scale;

  /// Whether the visible page is zoomed in (and therefore pans instead of
  /// turning pages on drags and taps).
  bool get isZoomed => _zoomed;

  ReaderIllustrationCache get _cache =>
      widget.cache ?? ReaderIllustrationCache.shared;

  ComicCropCache get _cropCache => widget.cropCache ?? comicCropCache;

  bool get _vertical =>
      widget.preferences.mode == ComicReadingMode.verticalScroll;

  /// Page size of [url], preferring known sizes over header inspection.
  Size? _imageSizeFor(String url) =>
      widget.sizeResolver?.call(url) ?? _imageSizes[url] ?? _cache.sizeOf(url);

  @override
  void initState() {
    super.initState();
    _index = _clamp(widget.initialIndex);
    _syncModeControllers();
    _scroll.addListener(_onListScroll);
    _subscribeKeys();
    _schedulePrefetch();
    if (_vertical && _index > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToIndex(_index);
      });
    }
  }

  @override
  void didUpdateWidget(covariant ComicReaderView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.pageKeys, widget.pageKeys)) _subscribeKeys();
    final modeChanged = oldWidget.preferences.mode != widget.preferences.mode;
    final spreadChanged =
        oldWidget.preferences.spreadMode != widget.preferences.spreadMode;
    if (modeChanged) {
      _zoomed = false;
      _scale = 1;
      _syncModeControllers();
      if (_vertical) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scrollToIndex(_index);
        });
      }
    }
    if (oldWidget.pages.length != widget.pages.length) {
      _index = _clamp(_index);
      _schedulePrefetch();
      _rebuildSlots(pageIndex: _index);
      if (!_vertical) _replaceController();
    }
    if (!modeChanged && spreadChanged) {
      _rebuildSlots(pageIndex: _index);
      if (!_vertical) _replaceController();
    }
  }

  @override
  void dispose() {
    _prefetchGeneration++;
    _pageKeys?.cancel();
    _scroll.removeListener(_onListScroll);
    _pageController?.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // ---- Virtual slots (wide spread splitting) ------------------------------

  /// Rebuilds [_slots] for the current mode from the sizes inspected so far
  /// (shared cache header inspection or pages loaded here). Unknown pages
  /// stay whole; when [keepHalf] is given and the current page is still split
  /// the same way, that half stays on screen.
  void _rebuildSlots({required int pageIndex, ComicSpreadHalf? keepHalf}) {
    final split =
        !_vertical && widget.preferences.spreadMode != ComicSpreadMode.fit;
    final sizes = <int, Size>{};
    if (split) {
      for (var i = 0; i < widget.pages.length; i++) {
        final size = _imageSizeFor(widget.pages[i]!.url);
        if (size != null) sizes[i] = size;
      }
    }
    final slots = comicDisplaySlots(
      pageCount: widget.pages.length,
      pageSizes: sizes,
      mode: split ? widget.preferences.spreadMode : ComicSpreadMode.fit,
    );
    var target = comicSlotForPage(slots, pageIndex);
    if (keepHalf != null) {
      for (var i = 0; i < slots.length; i++) {
        if (slots[i].pageIndex == pageIndex && slots[i].half == keepHalf) {
          target = i;
          break;
        }
      }
    }
    _slots = slots;
    _slot = target;
  }

  void _disposeControllerSoon(PageController? controller) {
    if (controller == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
  }

  void _replaceController() {
    final old = _pageController;
    if (_vertical || widget.pages.isEmpty) {
      _pageController = null;
    } else {
      _pageController = PageController(initialPage: _slot);
    }
    _disposeControllerSoon(old);
  }

  void _syncModeControllers() {
    _rebuildSlots(pageIndex: _index);
    _replaceController();
  }

  void _onDisplaySlotChanged(int slot) {
    if (slot == _slot || slot < 0 || slot >= _slots.length) return;
    final display = _slots[slot];
    final samePage = display.pageIndex == _index;
    setState(() {
      _slot = slot;
      if (!samePage) {
        _index = display.pageIndex;
        _zoomed = false;
        _scale = 1;
      }
    });
    if (!samePage) {
      _schedulePrefetch();
      widget.onPageChanged(display.pageIndex);
    }
  }

  // ---- Page sizes and border crops ----------------------------------------

  /// Records the header size of a loaded page once per URL. Sizes feed wide
  /// spread splitting; when [ComicReaderPreferences.cropBorders] is on, border
  /// detection also runs in the background. Neither blocks the first frame:
  /// the page renders whole until the result is known, and failures keep the
  /// full page.
  void _handlePageBytes(Object owner, int index, Uint8List? bytes) {
    if (!mounted) return;
    if (bytes == null) {
      _loadedBytes.remove(owner);
      return;
    }
    final firstLoad = _bytesFor(index) == null;
    _loadedBytes[owner] = (index: index, bytes: bytes);
    if (widget.sizeResolver != null) {
      if (firstLoad && widget.preferences.cropBorders) setState(() {});
      return;
    }
    final page = index < widget.pages.length ? widget.pages[index] : null;
    if (page == null) return;
    if (firstLoad && widget.preferences.cropBorders) {
      _resolveCrop(page.url, bytes);
      setState(() {});
    }
    final url = page.url;
    if (_imageSizes.containsKey(url) || _sizeRequests.contains(url)) return;
    _sizeRequests.add(url);
    unawaited(
      decodeComicImageSize(bytes)
          .then((size) {
            _sizeRequests.remove(url);
            if (size == null || !mounted) return;
            _imageSizes[url] = size;
            final previousSlot = _slot;
            final keepHalf = _slot < _slots.length ? _slots[_slot].half : null;
            _rebuildSlots(pageIndex: _index, keepHalf: keepHalf);
            final moved = _slot != previousSlot;
            setState(() {});
            final controller = _pageController;
            if (!_vertical &&
                moved &&
                controller != null &&
                controller.hasClients) {
              controller.jumpToPage(_slot);
            }
          })
          .whenComplete(() => _sizeRequests.remove(url)),
    );
  }

  void _resolveCrop(String url, Uint8List bytes) {
    final cache = _cropCache;
    if (cache.peek(url) != null || _cropRequests.contains(url)) return;
    _cropRequests.add(url);
    unawaited(
      cache
          .resolve(url, () => detectComicContentRectFromBytes(bytes))
          .whenComplete(() {
            _cropRequests.remove(url);
            if (mounted) setState(() {});
          }),
    );
  }

  /// Crop rect for [url], or null while unknown so the page renders whole.
  Rect? _cropFor(String url, Uint8List? bytes) {
    if (!widget.preferences.cropBorders || bytes == null) return null;
    final cached = _cropCache.peek(url);
    if (cached != null) return cached;
    _resolveCrop(url, bytes);
    return null;
  }

  // ---- Prefetch ----------------------------------------------------------

  void _schedulePrefetch() {
    final generation = ++_prefetchGeneration;
    final radius = widget.prefetchRadius;
    if (radius <= 0 || widget.pages.isEmpty) return;
    final urls = <String>[];
    for (var offset = 1; offset <= radius; offset++) {
      for (final candidate in [_index + offset, _index - offset]) {
        if (candidate < 0 || candidate >= widget.pages.length) continue;
        final url = widget.pages[candidate]!.url;
        if (!urls.contains(url)) urls.add(url);
      }
    }
    if (urls.isEmpty) return;
    unawaited(_prefetch(urls, generation));
  }

  Future<void> _prefetch(List<String> urls, int generation) async {
    for (final url in urls) {
      if (!mounted || generation != _prefetchGeneration) return;
      final cached = widget.loader == null && _cache.peek(url) != null;
      if (cached) continue;
      try {
        await _loadBytes(url);
      } catch (_) {
        // Speculation stays silent; the visible page owns error feedback.
      }
      if (!mounted || generation != _prefetchGeneration) return;
    }
  }

  Future<Uint8List> _loadBytes(String url) async {
    final loader = widget.loader;
    if (loader != null) {
      final bytes = await loader(url);
      if (bytes == null) throw const FormatException('漫画图片不存在');
      return bytes;
    }
    return _cache.load(url);
  }

  int _clamp(int value) {
    final count = widget.pages.length;
    if (count <= 0) return 0;
    return value.clamp(0, count - 1);
  }

  void _subscribeKeys() {
    _pageKeys?.cancel();
    _pageKeys = widget.pageKeys?.listen((direction) {
      if (!mounted) return;
      _turn(direction < 0 ? -1 : 1);
    });
  }

  // ---- Thumbnails, overview and manual marks -----------------------------

  /// Thumbnails reuse the reader's loader and cache; they never build a
  /// second image cache.
  Future<Uint8List> _loadThumbnailBytes(String url) => loadComicThumbnailBytes(
    url: url,
    loader: widget.loader,
    loadFromCache: _cache.load,
  );

  void _nudgeThumbnailStrip() {
    final state = _stripKey.currentState;
    if (state is ComicThumbnailStripState) state.revealCurrent();
  }

  void _showFeedback(String message) {
    if (!mounted) return;
    showNovelFeedback(context, message);
  }

  Future<void> _openOverview() async {
    if (widget.pages.isEmpty || !mounted) return;
    final reduceMotion =
        widget.state?.reduceMotion == true ||
        MediaQuery.disableAnimationsOf(context);
    // Mark names are read from bookmark ids at open time; external changes
    // rebuild the overview through a revision notifier.
    final selected = await showComicThumbnailOverview(
      context: context,
      pages: widget.pages,
      initialIndex: _index,
      loadBytes: _loadThumbnailBytes,
      readMarks: _readMarks,
      marksRevision: widget.markChanges,
      reduceMotion: reduceMotion,
    );
    if (selected != null && mounted) _jumpTo(selected);
  }

  Future<void> _openMarkSheet() async {
    if (widget.pages.isEmpty || _savingMark) return;
    final page = widget.pages[_index]!;
    final existing = widget.marks[_index];
    final reduceMotion =
        widget.state?.reduceMotion == true ||
        MediaQuery.disableAnimationsOf(context);
    final action = await showJellySheet<_ComicMarkAction>(
      context: context,
      reduceMotion: reduceMotion,
      heightFactor: .58,
      builder: (sheetContext) => _ComicMarkSheet(
        initialLabel: existing?.label ?? '',
        marked: existing != null,
      ),
    );
    if (action == null || !mounted) return;
    final saver = widget.onSaveMark;
    if (saver == null) {
      _showFeedback('当前无法保存标记');
      return;
    }
    if (action.remove) {
      final remover = widget.onRemoveMark;
      if (remover == null || existing == null) return;
      _savingMark = true;
      try {
        await remover(existing);
      } catch (_) {
        _showFeedback('移除标记失败，请重试');
      } finally {
        if (mounted) _savingMark = false;
      }
      return;
    }
    final label = action.label.trim();
    if (existing != null && existing.label == label) return;
    _savingMark = true;
    try {
      await saver(page, _index, label);
    } catch (e) {
      _showFeedback(e is FormatException ? e.message : '保存标记失败，请重试');
    } finally {
      if (mounted) _savingMark = false;
    }
  }

  Map<int, ComicPageMark> _readMarks() => widget.marks;

  // ---- Navigation --------------------------------------------------------

  void _setIndex(int next) {
    if (widget.pages.isEmpty) return;
    final clamped = _clamp(next);
    if (clamped == _index) {
      // Keep an open thumbnail strip centered while the slider is dragged
      // across several pages that resolve to the current one.
      if (_chromeVisible) _nudgeThumbnailStrip();
      return;
    }
    setState(() {
      _index = clamped;
      _zoomed = false;
      _scale = 1;
    });
    _schedulePrefetch();
    widget.onPageChanged(clamped);
  }

  void _turn(int delta) {
    if (widget.pages.isEmpty) return;
    if (!_vertical && _slots.isNotEmpty) {
      // Paged modes step through virtual slots: split spread halves are
      // consecutive slots of the same original page.
      final targetSlot = _slot + delta;
      if (targetSlot < 0 || targetSlot >= _slots.length) return;
      AppHaptics.play(context, HapticCue.pageTurn);
      final controller = _pageController;
      if (controller == null || !controller.hasClients) {
        _onDisplaySlotChanged(targetSlot);
        return;
      }
      final reduceMotion =
          widget.state?.reduceMotion == true ||
          MediaQuery.disableAnimationsOf(context);
      _onDisplaySlotChanged(targetSlot);
      if (reduceMotion) {
        controller.jumpToPage(targetSlot);
      } else {
        controller.animateToPage(
          targetSlot,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
      }
      return;
    }
    final target = _clamp(_index + delta);
    if (target == _index) return;
    AppHaptics.play(context, HapticCue.pageTurn);
    _scrollToIndex(target);
  }

  void _jumpTo(int target) {
    final clamped = _clamp(target);
    if (widget.pages.isEmpty || clamped == _index) return;
    if (_vertical) {
      _scrollToIndex(clamped);
      return;
    }
    _setIndex(clamped);
    final controller = _pageController;
    if (_slots.isNotEmpty && controller != null && controller.hasClients) {
      final slot = comicSlotForPage(_slots, clamped, fallback: _slot);
      _slot = slot;
      controller.jumpToPage(slot);
    }
  }

  double? _verticalOffsetFor(int index) {
    final box = _listKeys[index]?.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return null;
    return viewport.getOffsetToReveal(box, 0.5).offset;
  }

  /// Programmatic jumps and turns own the target until its scroll offset has
  /// been applied, so scroll-driven index resolution cannot rewind it.
  int? _pendingScrollTarget;

  void _scrollToIndex(int target) {
    final clamped = _clamp(target);
    if (!_scroll.hasClients) {
      _setIndex(clamped);
      return;
    }
    _pendingScrollTarget = clamped;
    final position = _scroll.position;
    final exact = _verticalOffsetFor(clamped);
    if (exact != null) {
      position.jumpTo(
        exact.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
      _pendingScrollTarget = null;
      _setIndex(clamped);
      return;
    }
    // Requested page is outside the built window: jump by an estimated
    // offset, then refine after the target item is laid out.
    final estimate = widget.pages.length > 1 && position.maxScrollExtent > 0
        ? position.maxScrollExtent * clamped / (widget.pages.length - 1)
        : 0.0;
    position.jumpTo(
      estimate.clamp(position.minScrollExtent, position.maxScrollExtent),
    );
    _setIndex(clamped);
    final generation = ++_scrollRefineGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_scroll.hasClients ||
          generation != _scrollRefineGeneration) {
        return;
      }
      final refined = _verticalOffsetFor(clamped);
      final next = _scroll.position;
      if (refined != null) {
        final targetOffset = refined.clamp(
          next.minScrollExtent,
          next.maxScrollExtent,
        );
        if ((next.pixels - targetOffset).abs() > 0.5) next.jumpTo(targetOffset);
      }
      _pendingScrollTarget = null;
    });
  }

  void _onListScroll() {
    if (!_vertical || _indexResolveScheduled || _pendingScrollTarget != null) {
      return;
    }
    _indexResolveScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _indexResolveScheduled = false;
      if (!mounted) return;
      _resolveVerticalIndex();
    });
  }

  void _resolveVerticalIndex() {
    if (!_vertical || !_scroll.hasClients || widget.pages.length <= 1) return;
    final listBox = _listKey.currentContext?.findRenderObject();
    if (listBox is! RenderBox || !listBox.hasSize) return;
    final position = _scroll.position;
    final start = position.pixels;
    final end = start + position.viewportDimension;
    final listTop = listBox.localToGlobal(Offset.zero).dy;
    int? best;
    double bestOverlap = -1;
    double bestCenterDistance = double.infinity;
    for (final entry in _listKeys.entries) {
      final box = entry.value.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize || !box.attached) continue;
      final top = box.localToGlobal(Offset.zero).dy - listTop + position.pixels;
      final bottom = top + box.size.height;
      final overlap = math.min(bottom, end) - math.max(top, start);
      if (overlap <= 0) continue;
      final centerDistance = ((top + bottom) / 2 - (start + end) / 2).abs();
      if (overlap > bestOverlap + 0.5 ||
          (overlap >= bestOverlap - 0.5 &&
              centerDistance < bestCenterDistance)) {
        best = entry.key;
        bestOverlap = overlap;
        bestCenterDistance = centerDistance;
      }
    }
    if (best != null && best != _index) _setIndex(best);
  }

  // ---- Gestures ----------------------------------------------------------

  void _handleTap(Offset local, Size size) {
    if (_zoomed) return;
    final region = comicTapRegionFor(local.dx, size.width);
    final action = comicTapActionFor(
      mode: widget.preferences.mode,
      invertTapZones: widget.preferences.invertTapZones,
      region: region,
    );
    switch (action) {
      case ComicTapAction.toggleMenu:
        setState(() => _chromeVisible = !_chromeVisible);
        if (_chromeVisible) {
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => _revealMarkButton(),
          );
        }
      case ComicTapAction.next:
        _turn(1);
      case ComicTapAction.previous:
        _turn(-1);
    }
  }

  void _handleSwipe(double dx) {
    if (_zoomed || _vertical) return;
    final rtl = widget.preferences.mode == ComicReadingMode.rtl;
    // RTL: dragging left reveals the next page (reads right to left).
    // LTR: dragging right reveals the next page (reads left to right).
    final next = rtl ? dx < 0 : dx > 0;
    _turn(next ? 1 : -1);
  }

  void _onZoomChanged(bool zoomed, double scale) {
    if (!mounted) return;
    if (zoomed == _zoomed && (scale - _scale).abs() < 0.001) return;
    setState(() {
      _zoomed = zoomed;
      _scale = scale;
    });
  }

  // ---- Preferences -------------------------------------------------------

  void _applyPreferences(ComicReaderPreferences next) {
    if (next == widget.preferences) return;
    widget.onPreferencesChanged(next);
  }

  Future<void> _openSettings() async {
    final reduceMotion =
        widget.state?.reduceMotion == true ||
        MediaQuery.disableAnimationsOf(context);
    await showJellySheet<void>(
      context: context,
      reduceMotion: reduceMotion,
      heightFactor: .78,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final current = widget.preferences;
          void update(ComicReaderPreferences next) {
            setSheetState(() {});
            _applyPreferences(next);
          }

          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                const ArchiveSection(title: '漫画阅读', code: 'READER / COMIC'),
                GlassChoiceGroup<ComicReadingMode>(
                  name: 'comic-reader-mode',
                  label: '翻页方向',
                  value: current.mode,
                  columns: 3,
                  options: {
                    for (final mode in ComicReadingMode.values)
                      mode: mode.label,
                  },
                  onChanged: (mode) => update(current.copyWith(mode: mode)),
                ),
                GlassChoiceGroup<ComicBackgroundColor>(
                  name: 'comic-reader-background',
                  label: '背景颜色',
                  value: current.backgroundColor,
                  columns: 4,
                  options: {
                    for (final color in ComicBackgroundColor.values)
                      color: color.label,
                  },
                  onChanged: (color) =>
                      update(current.copyWith(backgroundColor: color)),
                ),
                GlassChoiceGroup<ComicImageFit>(
                  name: 'comic-reader-fit',
                  label: '页面适应',
                  value: current.imageFit,
                  columns: 2,
                  options: {
                    for (final fit in ComicImageFit.values) fit: fit.label,
                  },
                  onChanged: (fit) => update(current.copyWith(imageFit: fit)),
                ),
                GlassChoiceGroup<bool>(
                  name: 'comic-reader-tap-zones',
                  label: '点击区',
                  value: current.invertTapZones,
                  columns: 2,
                  options: const {false: '左/右常规', true: '左/右反转'},
                  onChanged: (invert) =>
                      update(current.copyWith(invertTapZones: invert)),
                ),
                GlassChoiceGroup<ComicSpreadMode>(
                  name: 'comic-reader-spread',
                  label: '跨页宽图',
                  value: current.spreadMode,
                  columns: 3,
                  options: {
                    for (final spread in ComicSpreadMode.values)
                      spread: spread.label,
                  },
                  onChanged: (spread) =>
                      update(current.copyWith(spreadMode: spread)),
                ),
                GlassChoiceGroup<bool>(
                  name: 'comic-reader-crop',
                  label: '自动裁白边',
                  value: current.cropBorders,
                  columns: 2,
                  options: const {false: '关闭', true: '开启'},
                  onChanged: (crop) =>
                      update(current.copyWith(cropBorders: crop)),
                ),
                GlassChoiceGroup<bool>(
                  name: 'comic-reader-loupe',
                  label: '长按放大镜',
                  value: current.loupeEnabled,
                  columns: 2,
                  options: const {false: '关闭', true: '开启'},
                  onChanged: (loupe) =>
                      update(current.copyWith(loupeEnabled: loupe)),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: AppText(
                    '点击画面中间可显示或隐藏菜单；左右两侧翻页。双击或双指可放大图片，放大后拖动用于平移看图，切页后自动还原。'
                    '跨页宽图拆分仅在左右翻页模式生效；长按画面并拖动可呼出局部放大镜。',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.6,
                      color: Theme.of(
                        sheetContext,
                      ).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _exit() {
    final onExit = widget.onExit;
    if (onExit != null) {
      onExit();
    } else {
      Navigator.maybePop(context);
    }
  }

  // ---- Build -------------------------------------------------------------

  void _revealMarkButton() {
    if (!mounted || !_chromeVisible) return;
    final context = _markButtonKey.currentContext;
    final box = context?.findRenderObject();
    if (context == null || box is! RenderBox || !box.hasSize || !box.attached) {
      return;
    }
    final viewport = RenderAbstractViewport.maybeOf(box);
    final position = Scrollable.maybeOf(context)?.position;
    if (viewport == null || position == null) return;
    final reveal = viewport.getOffsetToReveal(box, 1);
    final hiddenBy =
        reveal.offset +
        reveal.rect.height -
        position.pixels -
        position.viewportDimension;
    if (hiddenBy <= 0.5) return;
    position.jumpTo(
      (position.pixels + hiddenBy).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final prefs = widget.preferences;
    final canvas = comicCanvasColor(
      prefs.backgroundColor,
      Theme.of(context).brightness,
      Theme.of(context).colorScheme.surface,
    );
    final count = widget.pages.length;

    Widget body;
    if (count == 0) {
      body = _ComicEmptyState(
        canvas: canvas,
        onExit: _exit,
        onSwitchToNovel: widget.onSwitchToNovel,
      );
    } else if (_vertical) {
      body = _buildVertical(canvas);
    } else {
      body = _buildPaged(canvas, prefs.mode == ComicReadingMode.rtl);
    }

    return Semantics(
      container: true,
      label: '漫画阅读器',
      child: Scaffold(
        backgroundColor: canvas,
        resizeToAvoidBottomInset: false,
        body: Stack(
          key: _viewportKey,
          children: [
            Positioned.fill(child: body),
            if (widget.state != null)
              Positioned(
                left: 0,
                top: 0,
                child: IgnorePointer(
                  child: ReaderScreenBinding(
                    state: widget.state!,
                    onPage: _turn,
                  ),
                ),
              ),
            if (chromeVisible)
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: _ComicTopBar(
                  title: widget.title,
                  onBack: _exit,
                  onSwitchToNovel: widget.onSwitchToNovel,
                  onSettings: _openSettings,
                ),
              ),
            if (chromeVisible)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: _ComicBottomBar(
                  index: _index,
                  count: count,
                  half: currentSlot.half,
                  onJump: _jumpTo,
                  marksOpen: widget.onSaveMark != null,
                  marked: widget.marks[_index] != null,
                  onOpenOverview: _openOverview,
                  onOpenMark: _openMarkSheet,
                  markButtonKey: _markButtonKey,
                  strip: ComicThumbnailStrip(
                    key: _stripKey,
                    pages: widget.pages,
                    currentIndex: _index,
                    mode: prefs.mode,
                    loadBytes: _loadThumbnailBytes,
                    marks: widget.marks,
                    onSelect: _jumpTo,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPaged(Color canvas, bool rtl) {
    final prefs = widget.preferences;
    return LayoutBuilder(
      builder: (context, constraints) {
        final controller = _pageController!;
        final slots = _slots;
        return PageView.builder(
          key: const ValueKey('comic-pager'),
          controller: controller,
          reverse: rtl,
          physics: isZoomed
              ? const NeverScrollableScrollPhysics()
              : const PageScrollPhysics(),
          itemCount: slots.length,
          onPageChanged: _onDisplaySlotChanged,
          itemBuilder: (context, slotIndex) {
            final slot = slots[slotIndex];
            final index = slot.pageIndex;
            final page = widget.pages[index]!;
            final current = slotIndex == _slot;
            final split = slot.half != ComicSpreadHalf.full;
            final crop = _cropFor(page.url, _bytesFor(index));
            return _ComicZoomable(
              key: ValueKey(
                split
                    ? 'comic-zoom-$index-${slot.half.name}'
                    : 'comic-zoom-$index',
              ),
              resetToken:
                  '$_slot|${prefs.mode.name}|${prefs.imageFit.name}|'
                  '${prefs.spreadMode.name}',
              tallContent: prefs.imageFit == ComicImageFit.fitWidth,
              viewportKey: _viewportKey,
              loupeEnabled: prefs.loupeEnabled,
              loupeBuilder: (context, surface) => _loupeSurface(
                index: index,
                url: page.url,
                fit: prefs.imageFit,
                naturalSize: false,
                canvas: canvas,
                crop: crop,
                half: slot.half,
              ),
              onZoomChanged: current ? _onZoomChanged : null,
              onTap: _handleTap,
              onSwipe: _handleSwipe,
              child: _comicPageSurface(
                index: index,
                url: page.url,
                fit: prefs.imageFit,
                naturalSize: false,
                canvas: canvas,
                crop: crop,
                half: slot.half,
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildVertical(Color canvas) {
    final prefs = widget.preferences;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final height = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : MediaQuery.sizeOf(context).height;
        final fitWidth = prefs.imageFit == ComicImageFit.fitWidth;
        return ListView.builder(
          key: _listKey,
          controller: _scroll,
          physics: isZoomed ? const NeverScrollableScrollPhysics() : null,
          itemCount: widget.pages.length,
          itemBuilder: (context, index) {
            final page = widget.pages[index]!;
            final current = index == _index;
            final crop = _cropFor(page.url, _bytesFor(index));
            // Keep the scroll extent stable while recycled pages load or fail.
            final size = _imageSizeFor(page.url);
            return SizedBox(
              key: _listKeys.putIfAbsent(index, GlobalKey.new),
              height: fitWidth && size != null && size.width > 0
                  ? width * size.height / size.width
                  : height,
              child: _ComicZoomable(
                key: ValueKey('comic-zoom-$index'),
                resetToken:
                    '$_index|${prefs.mode.name}|${prefs.imageFit.name}|'
                    '${prefs.spreadMode.name}',
                tallContent: fitWidth,
                viewportKey: _viewportKey,
                loupeEnabled: prefs.loupeEnabled && current,
                loupeBuilder: (context, surface) => _loupeSurface(
                  index: index,
                  url: page.url,
                  fit: ComicImageFit.contain,
                  naturalSize: fitWidth,
                  canvas: canvas,
                  crop: crop,
                  half: ComicSpreadHalf.full,
                  width: fitWidth ? width : null,
                  height: fitWidth ? null : height,
                ),
                onZoomChanged: current ? _onZoomChanged : null,
                onTap: _handleTap,
                onSwipe: null,
                child: _comicPageSurface(
                  index: index,
                  url: page.url,
                  fit: ComicImageFit.contain,
                  naturalSize: fitWidth,
                  canvas: canvas,
                  crop: crop,
                  width: fitWidth ? width : null,
                  height: fitWidth ? null : height,
                ),
              ),
            );
          },
        );
      },
    );
  }

  String _pageLabel(int index, ComicSpreadHalf half) => switch (half) {
    ComicSpreadHalf.full => '第 ${index + 1} 页',
    ComicSpreadHalf.right => '第 ${index + 1} 页，右半',
    ComicSpreadHalf.left => '第 ${index + 1} 页，左半',
  };

  /// Main page image: loads bytes, exposes them for sizes and crops, and
  /// renders through [_ComicPageSurface].
  Widget _comicPageSurface({
    required int index,
    required String url,
    required ComicImageFit fit,
    required bool naturalSize,
    required Color canvas,
    required Rect? crop,
    ComicSpreadHalf half = ComicSpreadHalf.full,
    double? width,
    double? height,
  }) => _ComicPageImage(
    url: url,
    fit: fit,
    canvas: canvas,
    label: _pageLabel(index, half),
    loadBytes: _loadBytes,
    cache: _cache,
    width: width,
    height: height,
    naturalSize: naturalSize,
    crop: crop,
    half: half,
    sizeHint: _imageSizeFor(url),
    onBytes: (owner, loaded) => _handlePageBytes(owner, index, loaded),
  );

  /// Loupe content reuses the page bytes already loaded for [index]; returns
  /// null until the page is available so the loupe never triggers another
  /// decode of its own.
  Widget? _loupeSurface({
    required int index,
    required String url,
    required ComicImageFit fit,
    required bool naturalSize,
    required Color canvas,
    required Rect? crop,
    required ComicSpreadHalf half,
    double? width,
    double? height,
  }) {
    final bytes = _bytesFor(index);
    if (bytes == null) return null;
    return _ComicPageSurface(
      url: url,
      bytes: bytes,
      fit: fit,
      canvas: canvas,
      label: _pageLabel(index, half),
      onRetry: null,
      crop: crop,
      half: half,
      sizeHint: _imageSizeFor(url),
      width: width,
      height: height,
      naturalSize: naturalSize,
      excludeFromSemantics: true,
    );
  }
}

/// Canvas color for a comic background preference.
Color comicCanvasColor(
  ComicBackgroundColor background,
  Brightness brightness,
  Color surface,
) => switch (background) {
  ComicBackgroundColor.black => const Color(0xFF000000),
  ComicBackgroundColor.darkGray => const Color(0xFF1C1C1E),
  ComicBackgroundColor.milk => const Color(0xFFF4EFE4),
  ComicBackgroundColor.system => surface,
};

class _ComicTopBar extends StatelessWidget {
  const _ComicTopBar({
    required this.title,
    required this.onBack,
    required this.onSwitchToNovel,
    required this.onSettings,
  });

  final String title;
  final VoidCallback onBack;
  final VoidCallback? onSwitchToNovel;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xB3000000), Color(0x00000000)],
        ),
      ),
      child: Padding(
        padding: EdgeInsets.only(top: padding.top),
        child: SizedBox(
          height: 52,
          child: Row(
            children: [
              const SizedBox(width: 4),
              _WhiteIconButton(
                key: const ValueKey('comic-chrome-back'),
                icon: CupertinoIcons.back,
                label: '返回',
                onPressed: onBack,
              ),
              const SizedBox(width: 2),
              Expanded(
                child: Semantics(
                  header: true,
                  child: AppText(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      height: 1.2,
                    ),
                  ),
                ),
              ),
              if (onSwitchToNovel != null)
                TextButton(
                  key: const ValueKey('comic-switch-novel'),
                  onPressed: onSwitchToNovel,
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(48, 44),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const ArchiveIcon(
                        CupertinoIcons.book,
                        size: 16,
                        color: Colors.white,
                        animate: false,
                      ),
                      const SizedBox(width: 4),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 84),
                        child: const AppText(
                          '切回小说',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              _WhiteIconButton(
                key: const ValueKey('comic-chrome-settings'),
                icon: CupertinoIcons.slider_horizontal_3,
                label: '漫画设置',
                onPressed: onSettings,
              ),
              const SizedBox(width: 4),
            ],
          ),
        ),
      ),
    );
  }
}

class _ComicBottomBar extends StatelessWidget {
  const _ComicBottomBar({
    required this.index,
    required this.count,
    required this.onJump,
    required this.strip,
    this.half = ComicSpreadHalf.full,
    required this.marksOpen,
    required this.marked,
    required this.onOpenOverview,
    required this.onOpenMark,
    required this.markButtonKey,
  });

  final int index;
  final int count;

  /// Split spread half currently shown; full pages show none.
  final ComicSpreadHalf half;
  final ValueChanged<int> onJump;
  final Widget strip;
  final bool marksOpen;
  final bool marked;
  final VoidCallback onOpenOverview;
  final VoidCallback onOpenMark;
  final GlobalKey markButtonKey;

  String _indicatorLabel(int index, int count) {
    final base = '${count == 0 ? 0 : index + 1} / $count';
    return switch (half) {
      ComicSpreadHalf.full => base,
      ComicSpreadHalf.right => '$base · 右',
      ComicSpreadHalf.left => '$base · 左',
    };
  }

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final maxPage = count > 1 ? (count - 1).toDouble() : 0.0;
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00000000), Color(0xB3000000)],
        ),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          12 + padding.left,
          0,
          12 + padding.right,
          padding.bottom + 6,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (count > 1) strip,
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 2),
              child: Row(
                children: [
                  _ComicChromeAction(
                    key: const ValueKey('comic-overview-button'),
                    buttonKey: const ValueKey('comic-overview-action'),
                    icon: CupertinoIcons.square_grid_2x2,
                    label: '总览',
                    onPressed: count > 0 ? onOpenOverview : null,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: AppText(
                      _indicatorLabel(index, count),
                      key: const ValueKey('comic-page-indicator'),
                      maxLines: 1,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (marksOpen)
                    _ComicChromeAction(
                      key: markButtonKey,
                      buttonKey: const ValueKey('comic-mark-button'),
                      icon: marked
                          ? CupertinoIcons.bookmark_fill
                          : CupertinoIcons.bookmark,
                      label: marked ? '已标记' : '标记',
                      highlighted: marked,
                      onPressed: onOpenMark,
                    ),
                ],
              ),
            ),
            if (count > 1)
              ReaderValueSlider(
                sliderKey: const ValueKey('comic-page-slider'),
                label: '翻阅页面',
                value: index.toDouble().clamp(0, maxPage),
                min: 0,
                max: maxPage,
                divisions: count - 1,
                format: (value) =>
                    '第 ${value.round() + 1} 页 / 共 $count 页${half == ComicSpreadHalf.full ? '' : ' · 半边'}',
                onPreview: (value) => onJump(value.round()),
                onCommitted: (value) => onJump(value.round()),
                inline: true,
                showLabels: false,
              ),
          ],
        ),
      ),
    );
  }
}

class _ComicChromeAction extends StatelessWidget {
  const _ComicChromeAction({
    super.key,
    required this.buttonKey,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.highlighted = false,
  });

  final Key buttonKey;
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final accent = Theme.of(context).colorScheme.primary;
    final foreground = !enabled
        ? Colors.white.withValues(alpha: .45)
        : highlighted
        ? accent
        : Colors.white;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      child: Material(
        color: highlighted
            ? accent.withValues(alpha: .2)
            : Colors.white.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          key: buttonKey,
          borderRadius: BorderRadius.circular(16),
          onTap: onPressed,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: 36,
              minWidth: 44,
              maxWidth: 112,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ArchiveIcon(
                    icon,
                    size: 15,
                    color: foreground,
                    animate: false,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: AppText(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: foreground,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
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
  }
}

class _ComicMarkAction {
  const _ComicMarkAction.save(this.label) : remove = false;
  const _ComicMarkAction.remove() : remove = true, label = '';

  final bool remove;
  final String label;
}

class _ComicMarkSheet extends StatefulWidget {
  const _ComicMarkSheet({required this.initialLabel, required this.marked});

  final String initialLabel;
  final bool marked;

  @override
  State<_ComicMarkSheet> createState() => _ComicMarkSheetState();
}

class _ComicMarkSheetState extends State<_ComicMarkSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialLabel,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() =>
      Navigator.of(context).pop(_ComicMarkAction.save(_controller.text));

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        8,
        20,
        16 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            const ArchiveSection(title: '页面标记', code: 'COMIC / MARK'),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('comic-mark-input'),
              controller: _controller,
              autofocus: true,
              maxLength: 30,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _save(),
              style: TextStyle(color: scheme.onSurface, fontSize: 15),
              decoration: InputDecoration(
                labelText: '标记名称（可选）',
                hintText: '例如：第 3 话、目录、彩页',
                errorStyle: TextStyle(color: scheme.error, fontSize: 11),
                suffixIcon: IconButton(
                  key: const ValueKey('comic-mark-input-clear'),
                  tooltip: '清空名称',
                  onPressed: _controller.clear,
                  icon: ArchiveIcon(
                    CupertinoIcons.clear_circled,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                    animate: false,
                  ),
                ),
              ),
              buildCounter:
                  (
                    context, {
                    required currentLength,
                    required isFocused,
                    required maxLength,
                  }) => null,
            ),
            const SizedBox(height: 4),
            AppText(
              '名称留空时作为普通页签保存；标记会出现在「我的 → 书签」并随备份保留。',
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                if (widget.marked)
                  Expanded(
                    child: OutlinedButton(
                      key: const ValueKey('comic-mark-remove'),
                      onPressed: () => Navigator.of(
                        context,
                      ).pop(const _ComicMarkAction.remove()),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: scheme.error,
                        minimumSize: const Size(0, 46),
                      ),
                      child: const AppText(
                        '移除标记',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                if (widget.marked) const SizedBox(width: 10),
                Expanded(
                  flex: widget.marked ? 1 : 2,
                  child: FilledButton(
                    key: const ValueKey('comic-mark-save'),
                    onPressed: _save,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 46),
                    ),
                    child: const AppText(
                      '保存标记',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _WhiteIconButton extends StatelessWidget {
  const _WhiteIconButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    child: IconButton(
      onPressed: onPressed,
      tooltip: label,
      color: Colors.white,
      iconSize: 22,
      constraints: const BoxConstraints.tightFor(width: 44, height: 44),
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.standard,
      icon: ArchiveIcon(icon, size: 21, color: Colors.white, animate: false),
    ),
  );
}

class _ComicEmptyState extends StatelessWidget {
  const _ComicEmptyState({
    required this.canvas,
    required this.onExit,
    this.onSwitchToNovel,
  });

  final Color canvas;
  final VoidCallback onExit;
  final VoidCallback? onSwitchToNovel;

  @override
  Widget build(BuildContext context) {
    final onDark = canvas.computeLuminance() < .5;
    final foreground = onDark
        ? Colors.white.withValues(alpha: .82)
        : Colors.black.withValues(alpha: .78);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ArchiveIcon(
              CupertinoIcons.photo,
              size: 40,
              color: foreground,
              animate: false,
            ),
            const SizedBox(height: 12),
            AppText(
              '这本书没有可显示的漫画页面',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, height: 1.5, color: foreground),
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                OutlinedButton(
                  key: const ValueKey('comic-empty-exit'),
                  onPressed: onExit,
                  style: OutlinedButton.styleFrom(foregroundColor: foreground),
                  child: const AppText('返回'),
                ),
                if (onSwitchToNovel != null)
                  OutlinedButton(
                    key: const ValueKey('comic-empty-switch-novel'),
                    onPressed: onSwitchToNovel,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: foreground,
                    ),
                    child: const AppText('切回小说模式'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Stateless page renderer for already loaded [bytes] inside its box.
///
/// Border [crop] and spread [half] are applied purely through layout and
/// [ClipRect]; the encoded image bytes are never modified or re-encoded. When
/// neither applies (or the intrinsic size is unknown) the page falls back to
/// a plain fitted `Image.memory` exactly like before.
class _ComicPageSurface extends StatelessWidget {
  const _ComicPageSurface({
    required this.url,
    required this.bytes,
    required this.fit,
    required this.canvas,
    required this.label,
    required this.onRetry,
    this.crop,
    this.half = ComicSpreadHalf.full,
    this.sizeHint,
    this.width,
    this.height,
    this.naturalSize = false,
    this.excludeFromSemantics = false,
  });

  final String url;
  final Uint8List bytes;
  final ComicImageFit fit;
  final Color canvas;
  final String label;
  final Rect? crop;
  final ComicSpreadHalf half;
  final Size? sizeHint;
  final VoidCallback? onRetry;
  final double? width;
  final double? height;
  final bool naturalSize;
  final bool excludeFromSemantics;

  Widget _failure() {
    final retry = onRetry;
    if (retry != null) {
      return _ComicPageFailure(canvas: canvas, onRetry: retry);
    }
    final onDark = canvas.computeLuminance() < .5;
    return ColoredBox(
      color: canvas,
      child: Center(
        child: ArchiveIcon(
          Icons.broken_image_outlined,
          size: 32,
          color: onDark ? Colors.white70 : Colors.black54,
          animate: false,
        ),
      ),
    );
  }

  Widget _legacy() => Image.memory(
    bytes,
    key: ValueKey('comic-image-$url'),
    fit: naturalSize
        ? BoxFit.fitWidth
        : fit == ComicImageFit.contain
        ? BoxFit.contain
        : BoxFit.fitWidth,
    width: naturalSize ? width : (width ?? double.infinity),
    height: naturalSize ? null : (height ?? double.infinity),
    alignment: Alignment.center,
    gaplessPlayback: true,
    semanticLabel: excludeFromSemantics ? null : label,
    excludeFromSemantics: excludeFromSemantics,
    filterQuality: FilterQuality.medium,
    errorBuilder: (context, error, stack) => _failure(),
  );

  @override
  Widget build(BuildContext context) {
    final imageSize = sizeHint;
    final cropRect = crop ?? const Rect.fromLTWH(0, 0, 1, 1);
    final cropApplies =
        cropRect.left > .0005 ||
        cropRect.top > .0005 ||
        cropRect.right < .9995 ||
        cropRect.bottom < .9995;
    final split = half != ComicSpreadHalf.full;
    if (imageSize == null ||
        imageSize.width <= 0 ||
        imageSize.height <= 0 ||
        (!cropApplies && !split)) {
      return _legacy();
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final double boxWidth;
        final double boxHeight;
        if (naturalSize) {
          boxWidth =
              width ??
              (constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : imageSize.width);
          boxHeight = boxWidth * imageSize.height / imageSize.width;
        } else {
          boxWidth = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : (width ?? imageSize.width);
          boxHeight = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : (height ?? imageSize.height);
        }
        final geometry = comicPageGeometry(
          imageSize: imageSize,
          boxSize: Size(boxWidth, boxHeight),
          fit: fit,
          naturalSize: naturalSize,
          crop: cropRect,
          half: half,
        );
        final display = geometry.displayRect;
        final image = geometry.imageRect;
        return SizedBox(
          key: ValueKey('comic-page-box-$url'),
          width: boxWidth,
          height: boxHeight,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: display.left,
                top: display.top,
                width: display.width,
                height: display.height,
                child: ClipRect(
                  key: ValueKey('comic-page-canvas-$url'),
                  child: Stack(
                    clipBehavior: Clip.hardEdge,
                    children: [
                      Positioned(
                        left: image.left - display.left,
                        top: image.top - display.top,
                        width: image.width,
                        height: image.height,
                        child: Image.memory(
                          bytes,
                          key: ValueKey('comic-image-$url'),
                          fit: BoxFit.fill,
                          gaplessPlayback: true,
                          semanticLabel: excludeFromSemantics ? null : label,
                          excludeFromSemantics: excludeFromSemantics,
                          filterQuality: FilterQuality.medium,
                          errorBuilder: (context, error, stack) => _failure(),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ComicPageImage extends StatefulWidget {
  const _ComicPageImage({
    required this.url,
    required this.fit,
    required this.canvas,
    required this.label,
    required this.loadBytes,
    required this.cache,
    required this.onBytes,
    this.width,
    this.height,
    this.naturalSize = false,
    this.crop,
    this.half = ComicSpreadHalf.full,
    this.sizeHint,
  });

  final String url;
  final ComicImageFit fit;
  final Color canvas;
  final String label;
  final Future<Uint8List> Function(String url) loadBytes;
  final ReaderIllustrationCache cache;
  final double? width;
  final double? height;

  /// When true the image lays out at its natural aspect height for the given
  /// [width] (vertical continuous reading).
  final bool naturalSize;

  /// Normalized border crop (0..1) reported by border detection.
  final Rect? crop;

  /// Spread half shown when a wide page is split.
  final ComicSpreadHalf half;

  /// Known intrinsic size used for layout before the image provider resolves.
  final Size? sizeHint;

  /// Called with loaded bytes (null after a reset) so the reader can inspect
  /// page sizes and border crops once per URL.
  final void Function(Object owner, Uint8List? bytes) onBytes;

  @override
  State<_ComicPageImage> createState() => _ComicPageImageState();
}

class _ComicPageImageState extends State<_ComicPageImage> {
  Uint8List? _bytes;
  Object? _error;
  bool _loading = true;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _load(notify: false);
  }

  @override
  void didUpdateWidget(covariant _ComicPageImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) _load();
  }

  @override
  void dispose() {
    _generation++;
    widget.onBytes(this, null);
    super.dispose();
  }

  Future<void> _load({bool notify = true}) async {
    final generation = ++_generation;
    if (_bytes != null) widget.onBytes(this, null);
    void reset() {
      _loading = true;
      _error = null;
      _bytes = null;
    }

    if (notify) {
      setState(reset);
    } else {
      reset();
    }
    try {
      final bytes = await widget.loadBytes(widget.url);
      if (!mounted || generation != _generation) return;
      widget.onBytes(this, bytes);
      setState(() {
        _bytes = bytes;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  void _retry() {
    widget.cache.evict(widget.url);
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return _ComicPageFailure(
        key: const ValueKey('comic-page-failed'),
        canvas: widget.canvas,
        onRetry: _retry,
      );
    }
    final bytes = _bytes;
    if (bytes == null || _loading) {
      return ColoredBox(
        key: const ValueKey('comic-page-loading'),
        color: widget.canvas,
        child: const Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CupertinoActivityIndicator(radius: 12),
          ),
        ),
      );
    }
    Widget content = _ComicPageSurface(
      url: widget.url,
      bytes: bytes,
      fit: widget.fit,
      canvas: widget.canvas,
      label: widget.label,
      crop: widget.crop,
      half: widget.half,
      sizeHint: widget.sizeHint,
      onRetry: _retry,
      width: widget.width,
      height: widget.height,
      naturalSize: widget.naturalSize,
    );
    if (!widget.naturalSize &&
        (widget.width != null || widget.height != null)) {
      content = SizedBox(
        width: widget.width ?? double.infinity,
        height: widget.height,
        child: content,
      );
    }
    return ColoredBox(color: widget.canvas, child: content);
  }
}

class _ComicPageFailure extends StatelessWidget {
  const _ComicPageFailure({
    super.key,
    required this.canvas,
    required this.onRetry,
  });

  final Color canvas;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final onDark = canvas.computeLuminance() < .5;
    final foreground = onDark
        ? Colors.white.withValues(alpha: .82)
        : Colors.black.withValues(alpha: .78);
    return ColoredBox(
      color: canvas,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ArchiveIcon(
                Icons.broken_image_outlined,
                size: 36,
                color: foreground,
                animate: false,
              ),
              const SizedBox(height: 10),
              AppText(
                '本页图片无法显示',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: foreground),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                key: const ValueKey('comic-page-retry'),
                onPressed: onRetry,
                style: OutlinedButton.styleFrom(foregroundColor: foreground),
                child: const AppText('重试'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Zoomable / pannable page surface implemented with one scale recognizer so
/// it never steals paged swipes while unzoomed, and prioritizes panning while
/// [isZoomed] is true. A long press while unzoomed shows the balloon loupe.
class _ComicZoomable extends StatefulWidget {
  const _ComicZoomable({
    super.key,
    required this.child,
    required this.resetToken,
    required this.tallContent,
    required this.onZoomChanged,
    required this.onTap,
    required this.onSwipe,
    this.loupeEnabled = false,
    this.loupeBuilder,
    this.viewportKey,
  });

  final Widget child;
  final Object resetToken;
  final bool tallContent;
  final void Function(bool zoomed, double scale)? onZoomChanged;
  final void Function(Offset local, Size size) onTap;
  final ValueChanged<double>? onSwipe;

  /// Whether a long press shows the balloon loupe while unzoomed.
  final bool loupeEnabled;

  /// Builds the page content for the loupe, matching the gesture surface
  /// size; returning null suppresses the loupe for now.
  final Widget? Function(BuildContext context, Size surface)? loupeBuilder;

  /// Viewport used to clamp the loupe inside the visible screen.
  final GlobalKey? viewportKey;

  @override
  State<_ComicZoomable> createState() => _ComicZoomableState();
}

class _ComicZoomableState extends State<_ComicZoomable> {
  static const _maxScale = 4.0;

  double _scale = 1;
  Offset _offset = Offset.zero;
  double _startScale = 1;
  Offset _startOffset = Offset.zero;
  Offset _startFocal = Offset.zero;
  int _pointers = 0;
  double _dragDx = 0;
  Offset _doubleTapLocal = Offset.zero;
  Size _size = Size.zero;
  bool _lastReportedZoomed = false;
  Offset? _loupeFocus;

  bool get _zoomed => _scale > 1.005;

  void _notifyZoom() {
    if (_lastReportedZoomed == _zoomed) return;
    _lastReportedZoomed = _zoomed;
    widget.onZoomChanged?.call(_zoomed, _scale);
  }

  Offset _clampOffset(Offset offset, double scale, Size size) {
    if (scale <= 1.005) return Offset.zero;
    final maxX = (scale - 1) * size.width / 2;
    final maxY = (scale - 1) * size.height / 2 * (widget.tallContent ? 2 : 1);
    return Offset(offset.dx.clamp(-maxX, maxX), offset.dy.clamp(-maxY, maxY));
  }

  @override
  void didUpdateWidget(covariant _ComicZoomable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resetToken != widget.resetToken) {
      _loupeFocus = null;
      if (_scale != 1) {
        _scale = 1;
        _offset = Offset.zero;
        _lastReportedZoomed = false;
      }
    }
    if (!widget.loupeEnabled) _loupeFocus = null;
  }

  /// Actual laid out size of this page surface. In vertical `fitWidth` mode
  /// the incoming constraints are unbounded in height, so the render box is
  /// the authoritative size.
  Size _actualSize() {
    final box = context.findRenderObject();
    if (box is RenderBox &&
        box.hasSize &&
        box.size.width > 0 &&
        box.size.height > 0 &&
        box.size.width.isFinite &&
        box.size.height.isFinite) {
      return box.size;
    }
    return _size;
  }

  Rect _visibleLocalRect(Size surface) {
    final full = Offset.zero & surface;
    final self = context.findRenderObject();
    final viewport = widget.viewportKey?.currentContext?.findRenderObject();
    if (self is! RenderBox ||
        viewport is! RenderBox ||
        !self.hasSize ||
        !viewport.hasSize) {
      return full;
    }
    final selfOrigin = self.localToGlobal(Offset.zero);
    final viewportOrigin = viewport.localToGlobal(Offset.zero);
    final visible = Rect.fromLTWH(
      viewportOrigin.dx - selfOrigin.dx,
      viewportOrigin.dy - selfOrigin.dy,
      viewport.size.width,
      viewport.size.height,
    );
    final clipped = visible.intersect(full);
    if (clipped.width <= 0 || clipped.height <= 0) return full;
    return clipped;
  }

  void _clearLoupe() {
    if (_loupeFocus == null) return;
    setState(() => _loupeFocus = null);
  }

  void _onLongPressStart(LongPressStartDetails details) {
    if (!widget.loupeEnabled || widget.loupeBuilder == null || _zoomed) return;
    setState(() => _loupeFocus = details.localPosition);
  }

  void _onLongPressMoveUpdate(LongPressMoveUpdateDetails details) {
    if (_loupeFocus == null) return;
    if (!widget.loupeEnabled || _zoomed) {
      _clearLoupe();
      return;
    }
    final surface = _actualSize();
    final p = details.localPosition;
    final clamped = Offset(
      p.dx.clamp(0.0, surface.width),
      p.dy.clamp(0.0, surface.height),
    );
    if (clamped == _loupeFocus) return;
    setState(() => _loupeFocus = clamped);
  }

  void _onTapUp(TapUpDetails details) {
    if (_zoomed) return;
    widget.onTap(details.localPosition, _size);
  }

  void _onDoubleTapDown(TapDownDetails details) {
    _doubleTapLocal = details.localPosition;
  }

  void _onDoubleTap() {
    _loupeFocus = null;
    if (_zoomed) {
      setState(() {
        _scale = 1;
        _offset = Offset.zero;
      });
      _notifyZoom();
      return;
    }
    final center = Offset(_size.width / 2, _size.height / 2);
    const next = 2.0;
    // Keep the tapped point fixed while scaling around the view center.
    final offset = _clampOffset(
      (_doubleTapLocal - center) * (1 - next),
      next,
      _size,
    );
    setState(() {
      _scale = next;
      _offset = offset;
    });
    _notifyZoom();
  }

  void _onScaleStart(ScaleStartDetails details) {
    _startScale = _scale;
    _startOffset = _offset;
    _startFocal = details.localFocalPoint;
    _pointers = details.pointerCount;
    _dragDx = 0;
    if (_loupeFocus != null) _loupeFocus = null;
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    if (details.pointerCount != _pointers) {
      _pointers = details.pointerCount;
      _startScale = _scale;
      _startOffset = _offset;
      _startFocal = details.localFocalPoint;
      if (details.pointerCount >= 2) return;
    }
    if (details.pointerCount >= 2) {
      final center = Offset(_size.width / 2, _size.height / 2);
      final nextScale = (_startScale * details.scale).clamp(1.0, _maxScale);
      final childPoint =
          center + (_startFocal - center - _startOffset) / _startScale;
      final rawOffset =
          details.localFocalPoint - center - (childPoint - center) * nextScale;
      final offset = _clampOffset(rawOffset, nextScale, _size);
      if ((nextScale - _scale).abs() > 0.001 || offset != _offset) {
        setState(() {
          _scale = nextScale;
          _offset = offset;
        });
      }
      _notifyZoom();
      return;
    }
    if (_zoomed) {
      final delta = details.localFocalPoint - _startFocal;
      final offset = _clampOffset(_startOffset + delta, _scale, _size);
      if (offset != _offset) setState(() => _offset = offset);
      return;
    }
    _dragDx += details.focalPointDelta.dx;
  }

  void _onScaleEnd(ScaleEndDetails details) {
    _pointers = 0;
    final dx = _dragDx;
    _dragDx = 0;
    if (_zoomed || widget.onSwipe == null) return;
    final velocity = details.velocity.pixelsPerSecond.dx;
    final committed =
        dx.abs() >= 48 || (velocity.abs() >= 350 && velocity.sign == dx.sign);
    if (!committed) return;
    widget.onSwipe!(dx.abs() >= 48 ? dx : velocity);
  }

  Widget? _buildLoupe(BuildContext context) {
    final focus = _loupeFocus;
    if (focus == null ||
        !widget.loupeEnabled ||
        _zoomed ||
        widget.loupeBuilder == null) {
      return null;
    }
    final surface = _actualSize();
    if (surface.width <= 0 ||
        surface.height <= 0 ||
        !surface.width.isFinite ||
        !surface.height.isFinite) {
      return null;
    }
    final magnified = widget.loupeBuilder!(context, surface);
    if (magnified == null) return null;
    final visible = _visibleLocalRect(surface);
    final center = comicLoupeCenter(focus: focus, visibleRect: visible);
    const radius = ComicLoupe.defaultDiameter / 2;
    return Positioned(
      left: center.dx - radius,
      top: center.dy - radius,
      width: ComicLoupe.defaultDiameter,
      height: ComicLoupe.defaultDiameter,
      child: ComicLoupe(
        key: const ValueKey('comic-loupe'),
        focus: focus,
        surfaceSize: surface,
        child: magnified,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _size = constraints.biggest;
        final transform = _scale == 1 && _offset == Offset.zero
            ? null
            : (Matrix4.identity()
                ..translateByDouble(_offset.dx, _offset.dy, 0, 1)
                ..scaleByDouble(_scale, _scale, 1, 1));
        final content = transform == null
            ? widget.child
            : Transform(
                alignment: Alignment.center,
                transform: transform,
                child: widget.child,
              );
        final loupe = _buildLoupe(context);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: _onTapUp,
          onDoubleTapDown: _onDoubleTapDown,
          onDoubleTap: _onDoubleTap,
          onLongPressStart: _onLongPressStart,
          onLongPressMoveUpdate: _onLongPressMoveUpdate,
          onLongPressEnd: (_) => _clearLoupe(),
          onLongPressCancel: _clearLoupe,
          onScaleStart: _onScaleStart,
          onScaleUpdate: _onScaleUpdate,
          onScaleEnd: _onScaleEnd,
          child: ClipRect(
            child: Stack(clipBehavior: Clip.none, children: [content, ?loupe]),
          ),
        );
      },
    );
  }
}
