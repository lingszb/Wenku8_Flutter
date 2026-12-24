import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import 'app_ui.dart';
import 'app_palette.dart';
import 'archive_scroll_simulation.dart';
import 'archive_shelf_geometry.dart';
import 'archive_shelf_loading.dart';
import 'catalog.dart';
import 'book_source_badge.dart';
import 'performance_preferences.dart';
import 'library_reflow.dart';
import 'local_book_media.dart';
import 'reader_handoff_navigation.dart';
import 'archive_spine_title.dart';
import 'library_state.dart';
import 'ui_notifiers.dart';

/// Scroll position is the single clock for the continuous extraction wave.
class ArchiveFileCarousel extends StatefulWidget {
  const ArchiveFileCarousel({
    super.key,
    required this.books,
    required this.onOpen,
    this.reduceMotion = false,
    this.animateEntrance = false,
    this.sourceLabel,
    this.library,
    this.entry = ReadingEntry.discovery,
    this.repeatFill = true,
    this.showChrome = true,
    this.initialIndex = 0,
    this.showProgressBar = true,
    this.seriesLabel,
    this.badgeBuilder,
  });
  final List<Novel> books;
  final bool showProgressBar;
  final String? Function(Novel)? seriesLabel;

  /// Optional independent badge (for example the comic marker) shown beside
  /// the source badge. It never replaces or derives from the source label.
  final Widget? Function(Novel)? badgeBuilder;
  final void Function(Novel book, Object heroTag) onOpen;
  final bool reduceMotion;
  final bool animateEntrance;
  final String? Function(Novel)? sourceLabel;
  final LibraryState? library;
  final ReadingEntry entry;
  final bool repeatFill;

  /// Keeps the physical bank while omitting its browsing labels and actions.
  final bool showChrome;

  /// Applied only when this carousel is first mounted, within the book range.
  final int initialIndex;
  @override
  State<ArchiveFileCarousel> createState() => _ArchiveFileCarouselState();
}

class _ArchiveFileCarouselState extends State<ArchiveFileCarousel>
    with SingleTickerProviderStateMixin {
  ScrollController? _scroll;
  late final _WavePose _pose;
  late final ValueNotifier<int> _active;
  late final ValueNotifier<int> _window;
  static const _windowStride = 8;
  // Floor division keeps negative lanes in the same half-open window.
  int _windowFor(int lane) => (lane / _windowStride).floor();
  int? _targetIndex;
  int _command = 0;
  bool _reduced = false;
  bool _hapticGesture = false;
  int? _lastDetent;
  late final _entrance = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
    value: widget.animateEntrance ? 0 : 1,
  );

  @visibleForTesting
  AnimationController get debugEntranceClock => _entrance;

  void _finishEntrance() {
    if (!_entrance.isCompleted) _entrance.value = 1;
  }

  @override
  void initState() {
    super.initState();
    final initialIndex = widget.books.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, widget.books.length - 1).toInt();
    _pose = _WavePose(
      widget.books.length,
      initialIndex.toDouble(),
      _entrance,
      repeatFill: widget.repeatFill,
    );
    _entrance.addListener(_pose.inkChanged);
    _active = ValueNotifier(initialIndex);
    _window = ValueNotifier(_windowFor(initialIndex));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.reduceMotion ||
        !PerformanceScope.of(context).shelf3d ||
        MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      _finishEntrance();
    } else if (!_entrance.isAnimating && !_entrance.isCompleted) {
      _entrance.forward();
    }
  }

  @override
  void didUpdateWidget(ArchiveFileCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final repeatChanged = oldWidget.repeatFill != widget.repeatFill;
    final oldIndex = oldWidget.books.isEmpty
        ? 0
        : _pose.logicalFocus.round() % oldWidget.books.length;
    final oldBook = oldWidget.books.isEmpty
        ? null
        : oldWidget.books[oldIndex].id;
    _pose.repeatFill = widget.repeatFill;
    _pose.count = widget.books.length;
    if (repeatChanged) {
      final nextIndex = widget.books.indexWhere((book) => book.id == oldBook);
      _pose.move(nextIndex < 0 ? 0 : nextIndex.toDouble());
      _command++;
      _targetIndex = null;
      _hapticGesture = false;
      if (_scroll?.hasClients == true) {
        _scroll!.jumpTo(_pose.logicalFocus * _pose.pitch);
      }
    } else {
      _pose.move(_pose.logicalFocus);
    }
    _active.value = _pose.logicalFocus.round();
    _window.value = _windowFor(_active.value);
    if (widget.reduceMotion) _finishEntrance();
  }

  void _scrolled() {
    if (_scroll?.hasClients != true) return;
    _pose.move(_scroll!.offset / _pose.pitch);
    final lane = _pose.logicalFocus.round();
    if (_active.value != lane) {
      _active.value = lane;
      _window.value = _windowFor(lane);
    }
    if (!_hapticGesture || widget.books.length < 2) return;
    // 0.4.6's click belonged to the approaching book centre, not to the
    // halfway selection boundary. Detect the crossed centre interval too, so
    // a fast frame cannot skip it. The last centre prevents reversal chatter.
    final previous = _lastDetent ?? lane;
    final focus = _pose.logicalFocus;
    final crossed = focus > previous
        ? (focus + .12).floor()
        : focus < previous
        ? (focus - .12).ceil()
        : previous;
    if (crossed == previous) return;
    // Always consume crossings, even when frequency gating drops a fast tick.
    // Never replay skipped books on release, snapping, or a later idle frame.
    _lastDetent = crossed;
    AppHaptics.play(context, HapticCue.shelfStep);
  }

  void _tap(int index) {
    if ((_pose.focus - index).abs() < .03 &&
        _scroll?.position.isScrollingNotifier.value == false) {
      _open(index);
    } else {
      unawaited(_centre(index));
    }
  }

  Future<void> _centre(int index) async {
    if (widget.books.length < 2 || _scroll?.hasClients != true) {
      return;
    }
    if (!widget.repeatFill) index = index.clamp(0, widget.books.length - 1);
    if ((_scroll!.offset - index * _pose.pitch).abs() < .01) return;
    _finishEntrance();
    final command = ++_command;
    _targetIndex = index;
    if (!_hapticGesture) _lastDetent = _pose.logicalFocus.round();
    _hapticGesture = true;
    final target = index * _pose.pitch;
    if (_reduced) {
      _scroll!.jumpTo(target);
    } else {
      await _scroll!.animateTo(
        target,
        duration: NovelMotion.enter,
        curve: const Cubic(.2, 1.06, .35, 1),
      );
    }
    if (mounted && command == _command) {
      _targetIndex = null;
      _hapticGesture = false;
    }
  }

  void _step(int delta) =>
      unawaited(_centre((_targetIndex ?? _active.value) + delta));
  void _open(int index) {
    if (widget.books.isEmpty) return;
    AppHaptics.play(context, HapticCue.action);
    _finishEntrance();
    _command++;
    _targetIndex = null;
    _hapticGesture = false;
    if (_scroll?.hasClients == true) {
      (_scroll!.position as ScrollPositionWithSingleContext).goIdle();
    }
    final book = widget.books[_pose.bookIndex(index)];
    widget.onOpen(book, CoverHeroTag(this, book.id));
  }

  @override
  void dispose() {
    _scroll?.removeListener(_scrolled);
    _scroll?.dispose();
    _entrance.removeListener(_pose.inkChanged);
    _entrance.dispose();
    _pose.dispose();
    _active.dispose();
    _window.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.books.isEmpty) return const SizedBox.shrink();
    if (!PerformanceScope.of(context).shelf3d) {
      return LibraryReflowPart(
        id: this,
        child: _FlatArchiveCarousel(
          books: widget.books,
          onOpen: widget.onOpen,
          sourceLabel: widget.sourceLabel,
          badgeBuilder: widget.badgeBuilder,
          repeatFill: widget.repeatFill,
          showChrome: widget.showChrome,
          initialIndex: widget.initialIndex,
        ),
      );
    }
    _reduced = widget.reduceMotion || MediaQuery.disableAnimationsOf(context);
    return LibraryReflowPart(
      id: this,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Use the browsing pane's actual width, not the device width.
          // Opening an existing workspace detail pane naturally returns
          // this shelf to its compact form instead of nesting two splits.
          final wide =
              widget.showChrome &&
              constraints.maxWidth >= 880 &&
              MediaQuery.orientationOf(context) == Orientation.landscape;
          final width = math.min(
            constraints.maxWidth,
            ArchiveShelfGeometry.maxViewportWidth,
          );
          final spine = _WavePose.spineFor(width);
          final pitch = _WavePose.pitchFor(width);
          final cover = _WavePose.coverFor(width);
          final height = ArchiveShelfGeometry.bodyHeight(cover);
          _pose.configure(width, pitch);
          _scroll ??= ScrollController(
            initialScrollOffset: _pose.logicalFocus * pitch,
            // This state owns the unbounded lane. Nested discovery PageStorage
            // must not restore vertical feed pixels into the horizontal bank.
            keepScrollOffset: false,
          )..addListener(_scrolled);
          final rowHeight = ArchiveShelfGeometry.rowHeight(cover, height);
          final dark = Theme.of(context).brightness == Brightness.dark;
          // Scoped to this layout: a new book list, theme or size starts fresh.
          // A scroll crossing reuses identical widgets for overlapping lanes.
          final volumes = <int, Widget>{};
          final shelf = SizedBox(
            width: width,
            child: Column(
              key: const ValueKey('archive-shelf-arrival'),
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: rowHeight,
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (notification) {
                      if (notification is ScrollStartNotification &&
                          notification.dragDetails != null) {
                        _finishEntrance();
                        _targetIndex = null;
                        _command++;
                        _hapticGesture = true;
                        _lastDetent = _pose.logicalFocus.round();
                      } else if (notification is ScrollStartNotification &&
                          _targetIndex != null) {
                        _hapticGesture = true;
                      } else if (notification is ScrollEndNotification) {
                        _hapticGesture = false;
                      }
                      return false;
                    },
                    child: Scrollable(
                      key: const ValueKey('archive-file-carousel'),
                      controller: _scroll,
                      axisDirection: AxisDirection.right,
                      physics: widget.books.length == 1
                          ? const NeverScrollableScrollPhysics()
                          : _ArchiveSnapPhysics(pose: _pose),
                      viewportBuilder: (context, offset) =>
                          ValueListenableBuilder<int>(
                            valueListenable: _window,
                            builder: (context, window, _) {
                              // Keep physical slots stable across a wrap. Only
                              // the book lookup uses modulo, so even a large
                              // repeating collection mounts one window.
                              final anchor = window * _windowStride;
                              final low = anchor - _pose.edgeSlots;
                              final high =
                                  anchor + _windowStride + _pose.edgeSlots;
                              final loop = _pose.repeatFill && _pose.count > 1;
                              final first = loop ? low : math.max(0, low);
                              final end = loop
                                  ? high
                                  : math.min(_pose.count, high);
                              volumes.removeWhere(
                                (i, _) => i < first || i >= end,
                              );
                              return _ShelfRow(
                                offset: offset,
                                pose: _pose,
                                firstSlot: first,
                                spine: spine,
                                cover: cover,
                                height: height,
                                dark: dark,
                                children: [
                                  for (var i = first; i < end; i++)
                                    volumes.putIfAbsent(
                                      i,
                                      () => _volume(
                                        context,
                                        widget.books[_pose.bookIndex(i)],
                                        i,
                                        spine,
                                        cover,
                                        height,
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                    ),
                  ),
                ),
                // Only labels change at index crossings. Never rebuild the bank for
                // each scroll pixel, and never restart a separate extraction timer.
                if (widget.showChrome && !wide)
                  ValueListenableBuilder<int>(
                    valueListenable: _active,
                    builder: (context, index, _) {
                      final book = widget.books[index % widget.books.length];
                      final scale =
                          MediaQuery.textScalerOf(context).scale(17) / 17;
                      // Keep the original caption's minimum height, but let
                      // the actual text metrics determine its final height.
                      // A fixed SizedBox can overflow by a few pixels when
                      // two-line CJK titles and fallback fonts are laid out.
                      return ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight:
                              16 + 17 * 1.35 * 2 * scale + 12 * 1.4 * scale,
                        ),
                        child: LoadingHandoff(
                          animation: _entrance,
                          crossfade: true,
                          start: .2,
                          end: .75,
                          placeholder: const LoadingSkeleton(
                            layout: SkeletonLayout.actions,
                          ),
                          child: JellyTapSurface(
                            key: const ValueKey('archive-shelf-open'),
                            // Opening from the cover, caption, or semantics
                            // uses the same committed-action feedback in _open.
                            haptic: null,
                            onTap: () => _open(_pose.focus.round()),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        AppText(
                                          book.title,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 17,
                                            height: 1.35,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        _authorLine(
                                          context,
                                          book,
                                          fontSize: 12,
                                        ),
                                        _seriesLine(context, book),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  const ArchiveIcon(
                                    CupertinoIcons.arrow_up_right,
                                    size: 20,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                if (widget.showChrome)
                  ValueListenableBuilder<int>(
                    valueListenable: _active,
                    builder: (context, index, _) => Row(
                      children: [
                        const Spacer(),
                        if (widget.books.length > 1) ...[
                          ArchiveIconButton(
                            tooltip: '上一份档案',
                            haptic: null,
                            onPressed: widget.repeatFill || index > 0
                                ? () => _step(-1)
                                : null,
                            icon: const ArchiveIcon(
                              CupertinoIcons.chevron_left,
                              size: 13,
                            ),
                            visualDensity: VisualDensity.compact,
                          ),
                          Semantics(
                            label:
                                '第 ${index % widget.books.length + 1} 本，共 ${widget.books.length} 本${widget.repeatFill ? '，循环浏览' : ''}',
                            child: ArchiveCode(
                              '${(index % widget.books.length + 1).toString().padLeft(2, '0')} / ${widget.books.length.toString().padLeft(2, '0')}',
                            ),
                          ),
                          ArchiveIconButton(
                            tooltip: '下一份档案',
                            haptic: null,
                            onPressed:
                                widget.repeatFill ||
                                    index < widget.books.length - 1
                                ? () => _step(1)
                                : null,
                            icon: const ArchiveIcon(
                              CupertinoIcons.chevron_right,
                              size: 13,
                            ),
                            visualDensity: VisualDensity.compact,
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          );
          return Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: wide ? 1040 : width),
              child: Row(
                children: [
                  shelf,
                  if (wide) ...[
                    const SizedBox(width: 48),
                    Expanded(
                      child: KeyedSubtree(
                        key: const ValueKey('archive-shelf-wide'),
                        child: _information(context),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _authorLine(
    BuildContext context,
    Novel book, {
    required double fontSize,
  }) => ActiveListenableBuilder(
    listenable: widget.library?.historyChanges ?? _active,
    builder: (context) {
      final progress = widget.library?.readingFractionForNovel(book);
      final colors = Theme.of(context).colorScheme;
      final percentage = progress == null
          ? null
          : '${(progress * 100).round()}%';
      return Row(
        children: [
          Flexible(
            fit: FlexFit.loose,
            child: AppText(
              '${book.author} · ${book.isComplete ? '已完结' : '连载中'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: fontSize,
                height: 1.5,
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
          if (widget.showProgressBar && progress != null) ...[
            const SizedBox(width: 8),
            SizedBox(
              width: 52,
              child: LinearProgressIndicator(
                key: ValueKey('shelf-author-progress-${book.id}'),
                value: progress,
                minHeight: 3,
                borderRadius: BorderRadius.circular(2),
                color: colors.primary,
                backgroundColor: colors.onSurface.withValues(alpha: .08),
                semanticsLabel: '阅读进度（按章节计算）',
                semanticsValue: percentage,
              ),
            ),
            const SizedBox(width: 6),
            AppText(
              percentage!,
              key: ValueKey('shelf-author-percentage-${book.id}'),
              style: TextStyle(
                fontSize: fontSize,
                height: 1.5,
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ],
      );
    },
  );

  Widget _seriesLine(BuildContext context, Novel book) {
    final label = widget.seriesLabel?.call(book);
    if (label == null || label.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: AppText(
        label,
        key: ValueKey('shelf-series-${book.id}'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 12,
          height: 1.5,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _information(BuildContext context) => ActiveListenableBuilder(
    listenable: widget.library?.historyChanges ?? _active,
    builder: (context) => ValueListenableBuilder<int>(
      valueListenable: _active,
      builder: (context, index, _) {
        final book = widget.books[index % widget.books.length];
        final library = widget.library;
        final read = library?.hasRead(book.id) == true;
        final direct = library?.directReadingOn(widget.entry) == true;
        final chapter = library?.chapterForNovel(book) ?? 0;
        final count = book.chapters.isEmpty
            ? book.chapterCount
            : book.chapters.length;
        final saved = library?.positionFor(book.id);
        final progress = count > 0
            ? ((chapter + (saved?.fraction ?? 0)) / count).clamp(0.0, 1.0)
            : null;
        final chapterTitle = read && book.chapters.isNotEmpty
            ? book.readingTitleFor(
                chapter.clamp(0, book.chapters.length - 1),
                paragraph: saved?.paragraphIndex ?? 0,
                offset: saved?.textOffset ?? 0,
              )
            : null;
        final colors = Theme.of(context).colorScheme;
        final muted = colors.onSurfaceVariant;
        final summary = book.summary.trim();
        final scaler = MediaQuery.textScalerOf(context);
        return AnimatedSwitcher(
          key: const ValueKey('archive-shelf-information-switch'),
          duration: _reduced ? Duration.zero : NovelMotion.enter,
          reverseDuration: _reduced ? Duration.zero : NovelMotion.exit,
          switchInCurve: NovelMotion.ease,
          switchOutCurve: NovelMotion.retract,
          layoutBuilder: (current, previous) => Stack(
            alignment: Alignment.topLeft,
            children: [
              // Fast swipes can cross many books before a fade completes.
              // Paint only the latest outgoing book, and never let it take taps.
              if (previous.isNotEmpty)
                IgnorePointer(child: ExcludeSemantics(child: previous.last)),
              ?current,
            ],
          ),
          transitionBuilder: (child, animation) => FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: animation.drive(
                Tween(begin: const Offset(0, .04), end: Offset.zero),
              ),
              child: child,
            ),
          ),
          child: Column(
            key: ValueKey(book.id),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              ArchiveCode(
                '${(index % widget.books.length + 1).toString().padLeft(2, '0')} / ${widget.books.length.toString().padLeft(2, '0')}',
              ),
              const SizedBox(height: 16),
              SizedBox(
                key: const ValueKey('archive-shelf-title-slot'),
                height: scaler.scale(28) * 1.25 * 2,
                child: AppText(
                  book.title,
                  key: const ValueKey('archive-shelf-wide-title'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 28,
                    height: 1.25,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: scaler.scale(14) * 1.5,
                child: _authorLine(context, book, fontSize: 14),
              ),
              _seriesLine(context, book),
              const SizedBox(height: 12),
              SizedBox(
                height: scaler.scale(12) * 1.5 * 2,
                child: AppText(
                  book.tags.take(3).join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, height: 1.5, color: muted),
                ),
              ),
              const SizedBox(height: 20),
              SizedBox(
                key: const ValueKey('archive-shelf-summary-slot'),
                height: scaler.scale(14) * 1.7 * 3,
                child: AppText(
                  summary,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, height: 1.7, color: muted),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                key: const ValueKey('archive-shelf-progress-slot'),
                height: scaler.scale(13) * 1.5 * 2 + 13,
                child: library == null
                    ? null
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AppText(
                            !read
                                ? '尚未开始阅读'
                                : library.finishedReading(book)
                                ? '已读完'
                                : chapterTitle == null
                                ? '读到第 ${chapter + 1} 章'
                                : '读到 $chapterTitle',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.5,
                              color: muted,
                            ),
                          ),
                          const Spacer(),
                          if (widget.showProgressBar &&
                              read &&
                              progress != null)
                            ClipRRect(
                              borderRadius: BorderRadius.circular(2),
                              child: LinearProgressIndicator(
                                value: progress,
                                minHeight: 3,
                                color: colors.onSurface.withValues(alpha: .65),
                                backgroundColor: colors.onSurface.withValues(
                                  alpha: .08,
                                ),
                              ),
                            ),
                        ],
                      ),
              ),
              const SizedBox(height: 24),
              Align(
                alignment: Alignment.centerLeft,
                child: GlassPillButton(
                  key: const ValueKey('archive-shelf-wide-open'),
                  icon: direct
                      ? CupertinoIcons.play_fill
                      : CupertinoIcons.arrow_up_right,
                  label: direct ? (read ? '继续阅读' : '开始阅读') : '查看详情',
                  onPressed: () => _open(_pose.focus.round()),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );

  Widget _volume(
    BuildContext context,
    Novel book,
    int index,
    double spine,
    double cover,
    double height,
  ) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final number = _pose.bookIndex(index) + 1;
    final binding =
        book.colors.firstOrNull ??
        const [
          Color(0xFF55736C),
          Color(0xFF905A44),
          Color(0xFF536687),
          Color(0xFF987C49),
        ][book.id % 4];
    void tap() => _tap(index);
    Widget ink(Widget child, {bool spine = false}) => ArchiveShelfInk(
      animation: _entrance,
      start: _pose.inkStart(index),
      end: _pose.inkStart(index) + .35,
      base: spine
          ? (dark ? ArchiveDesign.darkRaised : const Color(0xFFF2F0E9))
          : dark
          ? Theme.of(context).extension<AppTonalColors>()?.glassSurface ??
                ArchiveDesign.darkSurface
          : Theme.of(context).extension<AppTonalColors>()?.milk ??
                ArchiveDesign.milk,
      ink: Theme.of(context).colorScheme.onSurface,
      spine: spine,
      child: CustomPaint(
        foregroundPainter: _BindingFinish(spine, dark, binding),
        child: child,
      ),
    );
    return _BookVolume(
      key: ValueKey('archive-slot-$index'),
      pose: _pose,
      index: index,
      spine: spine,
      cover: cover,
      height: height,
      dark: dark,
      label: book.title,
      direction: Directionality.of(context),
      onTap: tap,
      children: [
        ExcludeSemantics(
          child: RepaintBoundary(
            child: ink(
              ContentPanel(
                key: ValueKey('archive-spine-$index'),
                haptic: null,
                radius: 0,
                padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 9),
                // Solid physical faces occlude other files; milk comes from shading,
                // not alpha that lets readable rear text bleed through the surface.
                backgroundColor: dark
                    ? ArchiveDesign.darkRaised
                    : const Color(0xFFF2F0E9),
                onTap: tap,
                child: MediaQuery.withNoTextScaling(
                  child: Column(
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: ArchiveCode(number.toString().padLeft(2, '0')),
                      ),
                      const SizedBox(height: 10),
                      Expanded(
                        child: Center(child: ArchiveSpineTitle(book.title)),
                      ),
                      const SizedBox(height: 6),
                      if (widget.badgeBuilder?.call(book) case final badge?)
                        SizedBox(
                          height: 16,
                          child: FittedBox(fit: BoxFit.scaleDown, child: badge),
                        )
                      else
                        ArchiveIcon(
                          CupertinoIcons.circle,
                          size: 6,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                    ],
                  ),
                ),
              ),
              spine: true,
            ),
          ),
        ),
        ExcludeSemantics(
          child: RepaintBoundary(
            child: ink(
              ContentPanel(
                key: ValueKey('archive-cover-$index'),
                haptic: null,
                radius: 0,
                padding: const EdgeInsets.fromLTRB(10, 9, 10, 8),
                backgroundColor: dark
                    ? Theme.of(
                            context,
                          ).extension<AppTonalColors>()?.glassSurface ??
                          ArchiveDesign.darkSurface
                    : Theme.of(context).extension<AppTonalColors>()?.milk ??
                          ArchiveDesign.milk,
                onTap: tap,
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: ArchiveCode(
                            'NO.${number.toString().padLeft(3, '0')}',
                          ),
                        ),
                        if (widget.badgeBuilder?.call(book) case final badge?)
                          Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: badge,
                          ),
                        if (widget.sourceLabel?.call(book) case final label?)
                          BookSourceBadge(label),
                      ],
                    ),
                    const SizedBox(height: 7),
                    Expanded(
                      child: _ShelfCover(
                        book: book,
                        pose: _pose,
                        index: index,
                        width: cover - 20,
                        height: (cover - 20) * 166 / 118,
                        // Only the focused copy participates in Hero. Its stable
                        // identity survives pool wrapping and viewport resizing.
                        heroTag: CoverHeroTag(this, book.id),
                        reduced: _reduced,
                      ),
                    ),
                    if (widget.showChrome) ...[
                      const SizedBox(height: 4),
                      ArchiveCode(ArchiveDesign.fileCode(book.id)),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// A virtual, lazily built loop with no perspective mesh or extraction layers.
/// It keeps discovery's cover navigation available on the lightweight preset.
class _FlatArchiveCarousel extends StatefulWidget {
  const _FlatArchiveCarousel({
    required this.books,
    required this.onOpen,
    this.sourceLabel,
    this.badgeBuilder,
    required this.repeatFill,
    required this.showChrome,
    required this.initialIndex,
  });
  final List<Novel> books;
  final void Function(Novel book, Object heroTag) onOpen;
  final String? Function(Novel)? sourceLabel;
  final Widget? Function(Novel)? badgeBuilder;
  final bool repeatFill;
  final bool showChrome;
  final int initialIndex;
  @override
  State<_FlatArchiveCarousel> createState() => _FlatArchiveCarouselState();
}

class _FlatArchiveCarouselState extends State<_FlatArchiveCarousel> {
  final _heroSource = Object();
  bool _userPaging = false;
  late var _pages = PageController(
    initialPage:
        (widget.repeatFill ? widget.books.length * 10000 : 0) +
        widget.initialIndex.clamp(0, widget.books.length - 1).toInt(),
    viewportFraction: .62,
    keepPage: false,
  );

  @override
  void didUpdateWidget(_FlatArchiveCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repeatFill == widget.repeatFill &&
        (widget.repeatFill || oldWidget.books.length == widget.books.length)) {
      return;
    }
    final oldPage = _pages.hasClients
        ? _pages.page?.round() ?? 0
        : _pages.initialPage;
    final oldId = oldWidget.books.isEmpty
        ? null
        : oldWidget.books[oldPage % oldWidget.books.length].id;
    final matching = widget.books.indexWhere((book) => book.id == oldId);
    final next = matching < 0 ? 0 : matching;
    final previous = _pages;
    _pages = PageController(
      initialPage: (widget.repeatFill ? widget.books.length * 10000 : 0) + next,
      viewportFraction: .62,
      // A finite bank must not restore a previously saved unbounded lane.
      keepPage: false,
    );
    _userPaging = false;
    previous.dispose();
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    key: const ValueKey('archive-flat-carousel'),
    height: 300,
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            if (notification is ScrollStartNotification &&
                notification.dragDetails != null) {
              _userPaging = true;
            } else if (notification is ScrollEndNotification) {
              _userPaging = false;
            }
            return false;
          },
          child: PageView.builder(
            key: ObjectKey(_pages),
            controller: _pages,
            itemCount: widget.repeatFill ? null : widget.books.length,
            onPageChanged: (_) {
              if (_userPaging) AppHaptics.play(context, HapticCue.shelfStep);
            },
            physics: widget.books.length == 1
                ? const NeverScrollableScrollPhysics()
                : null,
            itemBuilder: (context, index) {
              final book = widget.books[index % widget.books.length];
              final tag = (_heroSource, index, book.id);
              return Semantics(
                label: '${book.title}，${book.author}',
                button: true,
                child: JellyTapSurface(
                  onTap: () {
                    widget.onOpen(book, tag);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Center(
                            child: FittedBox(
                              fit: BoxFit.contain,
                              child: Stack(
                                children: [
                                  NovelCover(
                                    book,
                                    width: 154,
                                    height: 220,
                                    heroTag: tag,
                                  ),
                                  if (widget.sourceLabel?.call(book)
                                      case final label?)
                                    Positioned(
                                      top: 5,
                                      right: 5,
                                      child: BookSourceBadge(label),
                                    ),
                                  if (widget.badgeBuilder?.call(book)
                                      case final badge?)
                                    Positioned(top: 5, left: 5, child: badge),
                                ],
                              ),
                            ),
                          ),
                        ),
                        if (widget.showChrome) ...[
                          const SizedBox(height: 12),
                          Center(
                            child: SizedBox(
                              width: 154,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  AppText(
                                    book.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                      height: 1.4,
                                    ),
                                  ),
                                  AppText(
                                    book.author,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    ),
  );
}

/// Keep the bounded shelf window populated until a reader takes over.
/// Only the selected face participates in cover flights.
class _ShelfCover extends StatefulWidget {
  const _ShelfCover({
    required this.book,
    required this.pose,
    required this.index,
    required this.width,
    required this.height,
    required this.heroTag,
    required this.reduced,
  });
  final Novel book;
  final _WavePose pose;
  final int index;
  final double width, height;
  final Object heroTag;
  final bool reduced;
  @override
  State<_ShelfCover> createState() => _ShelfCoverState();
}

class _ShelfCoverState extends State<_ShelfCover> {
  bool get _focused => widget.pose.focus.round() == widget.index;
  late bool _selected;
  ReaderHandoffNavigation? _navigation;
  bool _reading = false;
  int _decodeWidth = 0;
  // Focus changes should only toggle HeroMode. Keep the cover's image stream.
  NovelCover? _face;

  @override
  void initState() {
    super.initState();
    _selected = _focused;
    widget.pose.addListener(_changed);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = ReaderHandoffScope.maybeOf(context);
    if (_navigation != next) {
      _navigation?.removeListener(_readerChanged);
      _navigation = next;
      next?.addListener(_readerChanged);
      _reading = next?.hasReader ?? false;
    }
  }

  void _readerChanged() {
    final reading = _navigation?.hasReader ?? false;
    if (!mounted || reading == _reading) return;
    setState(() {
      _reading = reading;
      _selected = _focused;
    });
    if (reading) _face = null;
    if (!reading || _decodeWidth <= 0) return;
    final bytes = LocalBookMedia.peek(widget.book.coverUrl);
    if (bytes == null) return;
    final thumbnail = ResizeImage.resizeIfNeeded(
      _decodeWidth,
      null,
      MemoryImage(bytes),
    );
    // After the Image listener detaches, release only the shelf-sized key.
    // Preserve live detail art, original bytes and reader illustrations.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final key = await thumbnail.obtainKey(ImageConfiguration.empty);
      if (mounted && _reading) {
        PaintingBinding.instance.imageCache.evict(key, includeLive: false);
      }
    });
  }

  @override
  void didUpdateWidget(_ShelfCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    _face = null;
    if (oldWidget.pose != widget.pose) {
      oldWidget.pose.removeListener(_changed);
      widget.pose.addListener(_changed);
    }
    _selected = _focused;
  }

  void _changed() {
    if (!_reading && _selected != _focused) {
      setState(() => _selected = _focused);
    }
  }

  @override
  void dispose() {
    _navigation?.removeListener(_readerChanged);
    widget.pose.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_reading) return const SizedBox.expand();
    _decodeWidth = novelCoverDecodeWidth(
      widget.width,
      MediaQuery.devicePixelRatioOf(context),
    );
    return Align(
      alignment: Alignment.topCenter,
      child: SizedBox(
        width: widget.width,
        height: widget.height,
        child: HeroMode(
          enabled: _focused && !widget.reduced,
          child: _face ??= NovelCover(
            widget.book,
            width: widget.width,
            height: widget.height,
            heroTag: widget.reduced ? null : widget.heroTag,
          ),
        ),
      ),
    );
  }
}

class _ArchiveSnapPhysics extends ScrollPhysics {
  const _ArchiveSnapPhysics({
    required this.pose,
    super.parent = const ClampingScrollPhysics(),
  });
  final _WavePose pose;
  @override
  _ArchiveSnapPhysics applyTo(ScrollPhysics? ancestor) =>
      _ArchiveSnapPhysics(pose: pose, parent: buildParent(ancestor));
  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    // Preserve fractional focus during layout instead of jumping a frame later.
    if (!oldPosition.hasViewportDimension ||
        oldPosition.viewportDimension <= 0) {
      return newPosition.pixels.clamp(
        newPosition.minScrollExtent,
        newPosition.maxScrollExtent,
      );
    }
    // Infinite extents keep extentBefore/After unchanged, so the framework's
    // last metrics can hold old pixels. Use live pixels with the old pitch.
    final focus =
        newPosition.pixels / _WavePose.pitchFor(oldPosition.viewportDimension);
    if (!isScrolling &&
        oldPosition.viewportDimension != newPosition.viewportDimension) {
      pose.holdLayoutFocus = true;
    }
    return (focus * _WavePose.pitchFor(newPosition.viewportDimension)).clamp(
      newPosition.minScrollExtent,
      newPosition.maxScrollExtent,
    );
  }

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if (pose.holdLayoutFocus && velocity == 0) {
      pose.holdLayoutFocus = false;
      return null;
    }
    pose.holdLayoutFocus = false;
    if (position.outOfRange) {
      return super.createBallisticSimulation(position, velocity);
    }
    final pitch = _WavePose.pitchFor(position.viewportDimension);
    final simulation = ArchiveScrollSimulation(
      position: position.pixels,
      velocity: velocity,
      pitch: pitch,
      minimumVelocity: minFlingVelocity,
      tolerance: toleranceFor(position),
    );
    if ((simulation.target - position.pixels).abs() < .01 && velocity == 0) {
      return null;
    }
    return simulation;
  }
}

class _WavePose extends ChangeNotifier {
  _WavePose(
    this._count,
    this.logicalFocus,
    this.entrance, {
    required bool repeatFill,
  }) : _repeatFill = repeatFill;
  final Animation<double> entrance;
  int _count;
  bool _repeatFill;
  bool get repeatFill => _repeatFill;
  set repeatFill(bool value) {
    if (_repeatFill == value) return;
    _repeatFill = value;
    revision++;
  }

  int revision = 0;
  int get count => _count;
  set count(int value) {
    if (_count == value) return;
    _count = value;
    revision++;
  }

  double logicalFocus;
  double viewport = 340, pitch = pitchFor(340);
  bool _configured = false;
  int edgeSlots = 15;
  bool holdLayoutFocus = false;
  void inkChanged() {
    revision++;
    notifyListeners();
  }

  double inkStart(int index) => ((index - focus + 8) / 24).clamp(0.0, .65);
  double inkProgress(int index) => Interval(
    inkStart(index),
    inkStart(index) + .35,
    curve: Curves.easeOutCubic,
  ).transform(entrance.value.clamp(0.0, 1.0));
  double loadingLift(int index) => entrance.value >= 1
      ? 0
      : archiveLoadingLift(
          index - focus,
          SchedulerBinding.instance.currentSystemFrameTimeStamp,
          1 - inkProgress(index),
        );
  double get focus => count < 2 ? 0 : logicalFocus;
  int bookIndex(int slot) => count < 2
      ? 0
      : repeatFill
      ? slot % count
      : slot.clamp(0, count - 1);
  static const depthX = ArchiveShelfGeometry.depthX;
  static const depthY = ArchiveShelfGeometry.depthY;
  static const radius = 1.48;
  static double spineFor(double width) => ArchiveShelfGeometry.spineFor(width);
  static double pitchFor(double width) => ArchiveShelfGeometry.pitchFor(width);
  static double coverFor(double width) => ArchiveShelfGeometry.coverFor(width);
  static double footprint(double spine, double cover) =>
      ArchiveShelfGeometry.footprint(spine, cover);
  static double pullDistance(double cover) =>
      ArchiveShelfGeometry.pullDistance(cover);
  static double baseY(double cover, double height) =>
      ArchiveShelfGeometry.baseY(cover, height);
  void configure(double width, double nextPitch) {
    if (_configured && viewport == width && pitch == nextPitch) return;
    _configured = true;
    viewport = width;
    pitch = nextPitch;
    final cover = coverFor(width);
    edgeSlots =
        ((width / 2 +
                    footprint(spineFor(width), cover) +
                    pullDistance(cover) * depthX) /
                pitch)
            .ceil() +
        2;
    revision++;
  }

  void move(double next, {bool notify = true}) {
    if (count < 2) next = 0;
    if (!repeatFill && count > 1) next = next.clamp(0, count - 1).toDouble();
    if ((logicalFocus - next).abs() < .000001) return;
    logicalFocus = next;
    revision++;
    if (notify) notifyListeners();
  }

  double railY(int slot) {
    return ArchiveShelfGeometry.railY(slot - focus);
  }

  double weight(int index) {
    final distance = (index - focus).abs();
    if (distance >= radius) return 0;
    final value = math.cos(distance / radius * math.pi / 2);
    // The loading skeleton already shows this crest. Keep its pose throughout
    // the ink handoff instead of dropping the selected book then lifting it.
    return value * value;
  }
}

class _ShelfRow extends MultiChildRenderObjectWidget {
  const _ShelfRow({
    required this.offset,
    required this.pose,
    required this.firstSlot,
    required this.spine,
    required this.cover,
    required this.height,
    required this.dark,
    required super.children,
  });
  final ViewportOffset offset;
  final _WavePose pose;
  final int firstSlot;
  final double spine, cover, height;
  final bool dark;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      ArchiveShelfSceneRender._(
        offset,
        pose,
        firstSlot,
        spine,
        cover,
        height,
        dark,
      );
  @override
  void updateRenderObject(
    BuildContext context,
    ArchiveShelfSceneRender renderObject,
  ) =>
      renderObject._update(offset, pose, firstSlot, spine, cover, height, dark);
}

class _ShelfParentData extends ContainerBoxParentData<RenderBox> {}

/// Parallel x-separated solids have a fixed occlusion order. Sorting by lift or
/// selected index causes impossible intersections and mid-scroll order pops.
class ArchiveShelfSceneRender extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, _ShelfParentData>
    implements PaperCoverOcclusionSource {
  ArchiveShelfSceneRender._(
    this._scrollOffset,
    this._pose,
    this._firstSlot,
    this._spine,
    this._cover,
    this._height,
    this._dark,
  );
  ViewportOffset _scrollOffset;
  _WavePose _pose;
  int _firstSlot;
  double _spine, _cover, _height;
  bool _dark;
  final _boxes = <RenderBox>[];
  double _laneOrigin = 0;
  final _clipLayer = LayerHandle<ClipRectLayer>();
  int debugLayoutCount = 0;

  /// Static shadow ink is shared by every translated volume in this scene.
  @visibleForTesting
  int debugFloorShaderBuildCount = 0;
  Path? _floorPath;
  Paint? _floorPaint;

  /// Number of visibility projections, shared by paint, touch and cover flight.
  @visibleForTesting
  int debugVisibilityCount = 0;
  int _visibleRevision = -1;
  List<int> _visibleSlots = const [];
  double get debugFocus => _pose.logicalFocus;
  int get debugCentreSlot => _pose.focus.round() - _firstSlot;
  int get debugPoolCount => _boxes.length;
  double get debugPitch => _pose.pitch;
  List<int> get debugPaintOrder => _visible;
  @override
  Path? coverOcclusion(RenderBox face) {
    RenderObject? volume = face;
    while (volume != null && volume.parent != this) {
      volume = volume.parent;
    }
    if (volume is! RenderBox) return null;
    final slot = _boxes.indexOf(volume);
    if (slot < 0) return null;
    final faceBounds = MatrixUtils.transformRect(
      face.getTransformTo(null),
      Offset.zero & face.size,
    );
    var mask = Path();
    var occluded = false;
    for (final i in _visible.where((i) => i > slot)) {
      final box = _boxes[i] as ArchiveBoxDepthRender;
      final path = box._solidPath.transform(box.getTransformTo(null).storage);
      if (!path.getBounds().overlaps(faceBounds)) continue;
      // Top and side faces have opposite winding. A mere addPath can cancel
      // overlapping foreground silhouettes and expose holes in the flight.
      mask = Path.combine(PathOperation.union, mask, path);
      occluded = true;
    }
    return occluded ? mask : null;
  }

  Rect get _viewport => Offset.zero & size;
  Offset _offset(int i) {
    final slot = _firstSlot + i;
    return Offset(
      _laneOrigin + (slot - _pose.focus) * _pose.pitch,
      _pose.railY(slot),
    );
  }

  List<int> get _visible {
    if (_visibleRevision == _pose.revision) return _visibleSlots;
    _visibleRevision = _pose.revision;
    debugVisibilityCount++;
    return _visibleSlots = [
      for (var i = 0; i < _boxes.length; i++)
        if (_viewport.overlaps(_boxes[i].paintBounds.shift(_offset(i)))) i,
    ];
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _ShelfParentData) {
      child.parentData = _ShelfParentData();
    }
  }

  void _update(
    ViewportOffset offset,
    _WavePose pose,
    int firstSlot,
    double spine,
    double cover,
    double height,
    bool dark,
  ) {
    final geometryChanged =
        _scrollOffset != offset ||
        _pose != pose ||
        _firstSlot != firstSlot ||
        _spine != spine ||
        _cover != cover ||
        _height != height;
    final inkChanged = _dark != dark;
    final surfaceChanged = _spine != spine || _cover != cover || inkChanged;
    _scrollOffset = offset;
    if (_pose != pose) {
      if (attached) _pose.removeListener(_changed);
      _pose = pose;
      if (attached) _pose.addListener(_changed);
    }
    _firstSlot = firstSlot;
    _spine = spine;
    _cover = cover;
    _height = height;
    _dark = dark;
    if (surfaceChanged) {
      _floorPath = null;
      _floorPaint = null;
    }
    if (geometryChanged) {
      _visibleRevision = -1;
      markNeedsLayout();
    } else if (inkChanged) {
      markNeedsPaint();
    }
  }

  void _changed() {
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _pose.addListener(_changed);
  }

  @override
  void detach() {
    _pose.removeListener(_changed);
    super.detach();
  }

  @override
  void performLayout() {
    _visibleRevision = -1;
    size = constraints.biggest;
    _scrollOffset.applyViewportDimension(size.width);
    // A resized viewport may correct its pixels on the first attempt. Accept
    // the new dimensions before deriving the pool's fractional lane.
    for (var attempt = 0; attempt < 3; attempt++) {
      if (_scrollOffset.applyContentDimensions(
        _pose.count < 2 || !_pose.repeatFill ? 0 : double.negativeInfinity,
        _pose.count < 2
            ? 0
            : _pose.repeatFill
            ? double.infinity
            : (_pose.count - 1) * _pose.pitch,
      )) {
        break;
      }
    }
    _pose.move(_scrollOffset.pixels / _pose.pitch, notify: false);
    _boxes.clear();
    _laneOrigin =
        _pose.viewport / 2 -
        _WavePose.footprint(_spine, _cover) / 2 +
        _WavePose.pullDistance(_cover) * _WavePose.depthX;
    var child = firstChild;
    while (child != null) {
      child.layout(BoxConstraints.tight(Size(_spine + _cover, size.height)));
      _boxes.add(child);
      child = childAfter(child);
    }
    debugLayoutCount++;
  }

  void _floor(Canvas canvas, Offset offset, List<int> visible) {
    if (_floorPath == null) {
      final depth = Offset(
        _cover * _WavePose.depthX,
        _cover * _WavePose.depthY,
      );
      const tail = Offset(-10, 10);
      final front = Offset(_spine, 1.4);
      _floorPath = Path()
        ..addPolygon([
          Offset.zero,
          front,
          front + depth,
          depth,
          depth + tail,
          tail,
        ], true);
      final ink = _dark ? ArchiveDesign.milk : const Color(0xFF8A806B);
      _floorPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [ink.withValues(alpha: .10), ink.withValues(alpha: 0)],
        ).createShader(_floorPath!.getBounds());
      debugFloorShaderBuildCount++;
    }
    for (final i in visible) {
      // Let the contact shadow follow extraction along the shelf plane,
      // leaving the airborne component to separate the book from its shadow.
      final volume = _boxes[i] as ArchiveBoxDepthRender;
      final pull = -volume._origin.dx;
      final origin =
          offset +
          _offset(i) +
          Offset(
            -pull,
            _WavePose.baseY(_cover, _height) +
                _height -
                pull * _WavePose.depthY / _WavePose.depthX,
          );
      canvas.save();
      canvas.translate(origin.dx, origin.dy);
      canvas.drawPath(_floorPath!, _floorPaint!);
      canvas.restore();
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final visible = _visible;
    _clipLayer.layer = context.pushClipRect(
      needsCompositing,
      offset,
      _viewport,
      (context, offset) {
        _floor(context.canvas, offset, visible);
        for (final i in visible) {
          context.paintChild(_boxes[i], offset + _offset(i));
        }
      },
      oldLayer: _clipLayer.layer,
    );
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (final i in _visible.reversed) {
      if (result.addWithPaintOffset(
        offset: _offset(i),
        position: position,
        hitTest: (result, position) =>
            _boxes[i].hitTest(result, position: position),
      )) {
        return true;
      }
    }
    return false;
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final offset = _offset(_boxes.indexOf(child));
    transform.translateByDouble(offset.dx, offset.dy, 0, 1);
  }

  @override
  Rect describeApproximatePaintClip(RenderObject child) => _viewport;

  @override
  void dispose() {
    _clipLayer.layer = null;
    super.dispose();
  }
}

/// Painted inside each retained face, so scrolling only translates the finish.
/// The central strip stays clear for vertical titles and small shelf numbers.
class _BindingFinish extends CustomPainter {
  const _BindingFinish(this.spine, this.dark, this.tint);
  final bool spine, dark;
  final Color tint;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final bounds = Offset.zero & size;
    final light = Colors.white.withValues(alpha: dark ? .14 : .46);
    final shade = Colors.black.withValues(alpha: dark ? .38 : .20);
    final paint = Paint();
    if (!spine) {
      // Board hinge, pressed groove and the thin return on the fore edge.
      final joint = Rect.fromLTWH(0, 0, size.width * .085, size.height);
      paint.shader = LinearGradient(
        colors: [shade, light, shade, const Color(0x00000000)],
        stops: const [0, .28, .46, 1],
      ).createShader(joint);
      canvas.drawRect(joint, paint);
      canvas.drawRect(
        Rect.fromLTWH(size.width - 1.2, 0, 1.2, size.height),
        Paint()..color = shade,
      );
      return;
    }
    final wash = tint.withValues(alpha: dark ? .15 : .11);
    paint.shader = LinearGradient(
      colors: [shade, wash, light, wash, wash, shade, light, shade],
      stops: const [0, .09, .20, .36, .67, .89, .94, 1],
    ).createShader(bounds);
    canvas.drawRect(bounds, paint);
    // Turned cloth at head and tail, with a foil rule below the number.
    final band = Paint()..color = tint.withValues(alpha: dark ? .72 : .64);
    final rim = Paint()..color = light;
    for (final y in [2.0, size.height - 4]) {
      canvas.drawRect(Rect.fromLTWH(1, y, size.width - 2, 2), band);
      canvas.drawRect(Rect.fromLTWH(1, y, size.width - 2, .55), rim);
    }
    canvas.drawRect(Rect.fromLTWH(2, 25, size.width - 4, .7), band);
  }

  @override
  bool shouldRepaint(_BindingFinish oldDelegate) =>
      oldDelegate.spine != spine ||
      oldDelegate.dark != dark ||
      oldDelegate.tint != tint;
}

class _BookVolume extends MultiChildRenderObjectWidget {
  const _BookVolume({
    super.key,
    required this.pose,
    required this.index,
    required this.spine,
    required this.cover,
    required this.height,
    required this.dark,
    required this.label,
    required this.direction,
    required this.onTap,
    required super.children,
  });
  final _WavePose pose;
  final int index;
  final double spine, cover, height;
  final bool dark;
  final String label;
  final TextDirection direction;
  final VoidCallback onTap;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      ArchiveBoxDepthRender._(
        pose,
        index,
        spine,
        cover,
        height,
        dark,
        label,
        direction,
        onTap,
      );
  @override
  void updateRenderObject(
    BuildContext context,
    ArchiveBoxDepthRender renderObject,
  ) => renderObject._update(
    pose,
    index,
    spine,
    cover,
    height,
    dark,
    label,
    direction,
    onTap,
  );
}

class _ArchiveCapHitEntry extends BoxHitTestEntry {
  _ArchiveCapHitEntry(super.target, super.localPosition);
}

/// The top, front and projected side share exactly the same physical vertices.
class ArchiveBoxDepthRender extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, _ShelfParentData> {
  ArchiveBoxDepthRender._(
    this._pose,
    this._index,
    this._spine,
    this._cover,
    this._height,
    this._dark,
    this._label,
    this._direction,
    this._onTap,
  ) {
    _capTap = TapGestureRecognizer(debugOwner: this)
      ..onTap = () {
        _onTap();
      };
  }
  _WavePose _pose;
  int _index;
  double _spine, _cover, _height;
  bool _dark;
  String _label;
  TextDirection _direction;
  VoidCallback _onTap;
  late final TapGestureRecognizer _capTap;
  final _spineLayer = LayerHandle<TransformLayer>();
  final _coverLayer = LayerHandle<TransformLayer>();
  int debugLayoutCount = 0;

  /// Translation does not change a book's cap geometry or gradient.
  @visibleForTesting
  int debugTopShaderBuildCount = 0;
  Path? _capPath;
  late Path _pageEdges, _boards;
  late Paint _boardStroke;
  Paint? _capFill, _capStroke;

  /// Culling, paint and accessibility reuse one exact pose per wave revision.
  @visibleForTesting
  int debugGeometryCount = 0;
  int _geometryRevision = -1;
  Offset _resolvedOrigin = Offset.zero;
  Matrix4? _resolvedBase, _resolvedCover;
  Path? _resolvedTop;
  double get debugOpenFraction => _pose.weight(_index);
  bool get debugSelected => _pose.focus.round() == _index;
  Matrix4 get debugTransform => _coverTransform.clone();
  Matrix4 get debugSpineTransform => _base.clone();
  double get debugFootprint => _WavePose.footprint(_spine, _cover);
  Offset get _origin {
    if (_geometryRevision != _pose.revision) {
      _geometryRevision = _pose.revision;
      debugGeometryCount++;
      _resolvedBase = null;
      _resolvedCover = null;
      _resolvedTop = null;
      _resolvedOrigin =
          ArchiveShelfGeometry.origin(_cover, _height, debugOpenFraction) +
          Offset(0, _pose.loadingLift(_index));
    }
    return _resolvedOrigin;
  }

  Matrix4 get _base {
    final origin = _origin;
    return _resolvedBase ??= Matrix4.identity()
      ..setEntry(0, 2, _WavePose.depthX)
      ..setEntry(1, 2, _WavePose.depthY)
      ..setEntry(1, 0, .10)
      ..setEntry(0, 3, origin.dx)
      ..setEntry(1, 3, origin.dy);
  }

  Matrix4 get _coverTransform {
    final origin = _origin;
    return _resolvedCover ??= Matrix4.identity()
      ..setEntry(0, 0, _WavePose.depthX)
      ..setEntry(1, 0, _WavePose.depthY)
      ..setEntry(0, 3, origin.dx + _spine)
      ..setEntry(1, 3, origin.dy + _spine * .10);
  }

  Path get _topPath {
    final origin = _origin;
    final front = Offset(_spine, _spine * .10);
    final depth = Offset(_cover * _WavePose.depthX, _cover * _WavePose.depthY);
    return _resolvedTop ??= Path()
      ..addPolygon([
        origin,
        origin + front,
        origin + front + depth,
        origin + depth,
      ], true);
  }

  Path get _solidPath {
    List<Offset> face(Matrix4 matrix, double width) => [
      for (final point in [
        Offset.zero,
        Offset(width, 0),
        Offset(width, _height),
        Offset(0, _height),
      ])
        MatrixUtils.transformPoint(matrix, point),
    ];
    return Path()
      ..addPath(_topPath, Offset.zero)
      ..addPolygon(face(_base, _spine), true)
      ..addPolygon(face(_coverTransform, _cover), true);
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _ShelfParentData) {
      child.parentData = _ShelfParentData();
    }
  }

  void _update(
    _WavePose pose,
    int index,
    double spine,
    double cover,
    double height,
    bool dark,
    String label,
    TextDirection direction,
    VoidCallback onTap,
  ) {
    _geometryRevision = -1;
    if (_spine != spine || _cover != cover || _dark != dark) {
      _capPath = null;
      _capFill = null;
      _capStroke = null;
    }
    if (_pose != pose) {
      if (attached) _pose.removeListener(_changed);
      _pose = pose;
      if (attached) _pose.addListener(_changed);
    }
    if (_spine != spine || _cover != cover || _height != height) {
      _spine = spine;
      _cover = cover;
      _height = height;
      markNeedsLayout();
    }
    _index = index;
    _dark = dark;
    _label = label;
    _direction = direction;
    _onTap = onTap;
    _changed();
  }

  void _changed() {
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _pose.addListener(_changed);
  }

  @override
  void detach() {
    _pose.removeListener(_changed);
    _spineLayer.layer = null;
    _coverLayer.layer = null;
    super.detach();
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    firstChild!.layout(BoxConstraints.tight(Size(_spine, _height)));
    lastChild!.layout(BoxConstraints.tight(Size(_cover, _height)));
    debugLayoutCount++;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    _coverLayer.layer = context.pushTransform(
      needsCompositing,
      offset,
      _coverTransform,
      (context, offset) => context.paintChild(lastChild!, offset),
      oldLayer: _coverLayer.layer,
    );
    if (_capPath == null) {
      final front = Offset(_spine, _spine * .10);
      final depth = Offset(
        _cover * _WavePose.depthX,
        _cover * _WavePose.depthY,
      );
      _capPath = Path()
        ..addPolygon([Offset.zero, front, front + depth, depth], true);
      _capFill = Paint()
        ..shader = LinearGradient(
          colors: _dark
              ? [ArchiveDesign.darkRaisedHigh, ArchiveDesign.darkRaised]
              : [const Color(0xFFE3DFD3), ArchiveDesign.milk],
        ).createShader(_capPath!.getBounds());
      _capStroke = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = .4
        ..color = (_dark ? ArchiveDesign.darkMilk : const Color(0xFF9A927F))
            .withValues(alpha: .24);
      // Project page signatures along the binding, recessed between boards.
      // Build once per size/theme, never once per animation sample.
      _pageEdges = Path();
      _boards = Path();
      void line(Path path, double fraction, double inset) {
        final start = front * fraction + depth * inset;
        final end = front * fraction + depth * (1 - inset);
        path
          ..moveTo(start.dx, start.dy)
          ..lineTo(end.dx, end.dy);
      }

      for (final fraction in const [.20, .36, .52, .68, .80]) {
        line(_pageEdges, fraction, .035);
      }
      line(_boards, .055, .01);
      line(_boards, .945, .01);
      _boardStroke = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..color = _dark ? const Color(0x99474139) : const Color(0x88887961);
      debugTopShaderBuildCount++;
    }
    final canvas = context.canvas;
    final origin = offset + _origin;
    canvas.save();
    canvas.translate(origin.dx, origin.dy);
    canvas.drawPath(_capPath!, _capFill!);
    canvas.drawPath(_pageEdges, _capStroke!);
    canvas.drawPath(_boards, _boardStroke);
    canvas.drawPath(_capPath!, _capStroke!);
    canvas.restore();
    _spineLayer.layer = context.pushTransform(
      needsCompositing,
      offset,
      _base,
      (context, offset) => context.paintChild(firstChild!, offset),
      oldLayer: _spineLayer.layer,
    );
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintTransform(
        transform: _base,
        position: position,
        hitTest: (result, position) =>
            firstChild!.hitTest(result, position: position),
      ) ||
      result.addWithPaintTransform(
        transform: _coverTransform,
        position: position,
        hitTest: (result, position) =>
            lastChild!.hitTest(result, position: position),
      );
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!paintBounds.contains(position)) return false;
    if (hitTestChildren(result, position: position)) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    if (_topPath.contains(position)) {
      result.add(_ArchiveCapHitEntry(this, position));
      return true;
    }
    return false;
  }

  @override
  void handleEvent(PointerEvent event, covariant BoxHitTestEntry entry) {
    if (entry is _ArchiveCapHitEntry && event is PointerDownEvent) {
      _capTap.addPointer(event);
    }
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) =>
      transform.multiply(child == firstChild ? _base : _coverTransform);
  @override
  Rect get paintBounds => semanticBounds.inflate(.5);
  @override
  Rect get semanticBounds {
    // Exact projected solid bounds without allocating matrices/paths for every
    // offscreen volume during each culling pass.
    final origin = _origin;
    return Rect.fromLTRB(
      origin.dx,
      origin.dy + _cover * _WavePose.depthY,
      origin.dx + debugFootprint,
      origin.dy + _height + _spine * .10,
    );
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config.isSemanticBoundary = true;
    config.isButton = true;
    config.isSelected = debugSelected;
    config.label = _label;
    config.textDirection = _direction;
    config.onTap = _onTap;
    config.hint = debugSelected ? '中心档案，点按打开书籍' : '点按滚动到中心';
  }

  @override
  void dispose() {
    _capTap.dispose();
    _spineLayer.layer = null;
    _coverLayer.layer = null;
    super.dispose();
  }
}
