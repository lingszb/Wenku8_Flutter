import 'dart:typed_data';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import 'app_ui.dart';
import 'comic_reader_pages.dart';
import 'comic_thumbnail_strip.dart';

enum _ComicOverviewFilter { all, marked }

const double _overviewTileExtent = 186;
const double _overviewMinTileWidth = 96;
const double _overviewSpacing = 8;

/// Opens the full-volume thumbnail overview. [pages] and [readMarks] are read
/// through callbacks so the grid follows live mark changes while open.
/// Resolves with the tapped page index, or null when dismissed.
Future<int?> showComicThumbnailOverview({
  required BuildContext context,
  required ComicPageSequence pages,
  ValueListenable<ComicPageSequence>? pagesListenable,
  required int initialIndex,
  required Future<Uint8List> Function(String url) loadBytes,
  required Map<int, ComicPageMark> Function() readMarks,
  Listenable? marksRevision,
  void Function(Future<void> Function())? schedule,
  bool reduceMotion = false,
}) => showJellySheet<int>(
  context: context,
  reduceMotion: reduceMotion,
  heightFactor: .9,
  maxWidth: 720,
  builder: (sheetContext) => ComicThumbnailOverview(
    pages: pages,
    pagesListenable: pagesListenable,
    initialIndex: initialIndex,
    loadBytes: loadBytes,
    readMarks: readMarks,
    marksRevision: marksRevision,
    schedule: schedule,
  ),
);

/// Full-volume overview: a lazy 3+ column grid of every page with a compact
/// 「全部 / 已标记」 switch. The marked view doubles as a lightweight,
/// OCR-free chapter menu. Pops with the chosen page index.
class ComicThumbnailOverview extends StatefulWidget {
  const ComicThumbnailOverview({
    super.key,
    required this.pages,
    this.pagesListenable,
    required this.initialIndex,
    required this.loadBytes,
    required this.readMarks,
    this.marksRevision,
    this.schedule,
  });

  final ComicPageSequence pages;
  final ValueListenable<ComicPageSequence>? pagesListenable;
  final int initialIndex;
  final Future<Uint8List> Function(String url) loadBytes;
  final Map<int, ComicPageMark> Function() readMarks;
  final Listenable? marksRevision;
  final void Function(Future<void> Function())? schedule;

  @override
  State<ComicThumbnailOverview> createState() => _ComicThumbnailOverviewState();
}

class _ComicThumbnailOverviewState extends State<ComicThumbnailOverview> {
  final _controller = ScrollController();
  _ComicOverviewFilter _filter = _ComicOverviewFilter.all;
  bool _positioned = false;
  late Map<int, ComicPageMark> _marks = widget.readMarks();
  late ComicPageSequence _pages = widget.pagesListenable?.value ?? widget.pages;

  @override
  void initState() {
    super.initState();
    widget.marksRevision?.addListener(_marksChanged);
    widget.pagesListenable?.addListener(_pagesChanged);
  }

  @override
  void didUpdateWidget(covariant ComicThumbnailOverview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.marksRevision != widget.marksRevision) {
      oldWidget.marksRevision?.removeListener(_marksChanged);
      widget.marksRevision?.addListener(_marksChanged);
    }
    if (oldWidget.pagesListenable != widget.pagesListenable) {
      oldWidget.pagesListenable?.removeListener(_pagesChanged);
      widget.pagesListenable?.addListener(_pagesChanged);
    }
    _pages = widget.pagesListenable?.value ?? widget.pages;
    if (oldWidget.pages != widget.pages) _marks = widget.readMarks();
  }

  @override
  void dispose() {
    widget.marksRevision?.removeListener(_marksChanged);
    widget.pagesListenable?.removeListener(_pagesChanged);
    _controller.dispose();
    super.dispose();
  }

  void _marksChanged() {
    if (!mounted) return;
    setState(() => _marks = widget.readMarks());
  }

  void _pagesChanged() {
    if (!mounted) return;
    final pages = widget.pagesListenable?.value ?? widget.pages;
    setState(() {
      _pages = pages;
      _marks = widget.readMarks();
    });
  }

  static int columnsForWidth(double width) {
    final usable = width.isFinite ? width - 24 : 336.0;
    return (usable / _overviewMinTileWidth).floor().clamp(3, 6);
  }

  List<int> _markedIndices() {
    final count = _pages.length;
    return [
      for (final index in _marks.keys)
        if (index >= 0 && index < count) index,
    ]..sort();
  }

  /// Places the grid near [ComicThumbnailOverview.initialIndex] once its
  /// first layout is known.
  void _revealInitial(int columns) {
    if (_positioned) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _positioned || !_controller.hasClients) return;
      final count = _pages.length;
      if (count == 0) return;
      _positioned = true;
      final index = widget.initialIndex.clamp(0, count - 1);
      final position = _controller.position;
      final row = index ~/ columns;
      final rowStride = _overviewTileExtent + _overviewSpacing;
      final target =
          (row * rowStride -
                  position.viewportDimension / 2 +
                  _overviewTileExtent / 2)
              .clamp(position.minScrollExtent, position.maxScrollExtent);
      position.jumpTo(target);
    });
  }

  void _select(int index) => Navigator.of(context).pop(index);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final marked = _markedIndices();
    return Material(
      key: const ValueKey('comic-overview'),
      color: scheme.surface,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: AppText(
                        '全卷总览',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('comic-overview-close'),
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    color: scheme.onSurface,
                    constraints: const BoxConstraints.tightFor(
                      width: 44,
                      height: 44,
                    ),
                    padding: EdgeInsets.zero,
                    icon: const ArchiveIcon(
                      CupertinoIcons.xmark,
                      size: 18,
                      animate: false,
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _OverviewFilterChip(
                    key: const ValueKey('comic-overview-filter-all'),
                    label: '全部',
                    count: _pages.length,
                    selected: _filter == _ComicOverviewFilter.all,
                    onTap: () =>
                        setState(() => _filter = _ComicOverviewFilter.all),
                  ),
                  _OverviewFilterChip(
                    key: const ValueKey('comic-overview-filter-marked'),
                    label: '已标记',
                    count: marked.length,
                    selected: _filter == _ComicOverviewFilter.marked,
                    onTap: () =>
                        setState(() => _filter = _ComicOverviewFilter.marked),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: _filter == _ComicOverviewFilter.all
                  ? _buildAllGrid()
                  : _buildMarkedGrid(context, scheme, marked),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAllGrid() => LayoutBuilder(
    builder: (context, constraints) {
      final columns = columnsForWidth(constraints.maxWidth);
      _revealInitial(columns);
      return GridView.builder(
        key: const ValueKey('comic-overview-grid'),
        controller: _controller,
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: _overviewSpacing,
          crossAxisSpacing: _overviewSpacing,
          mainAxisExtent: _overviewTileExtent,
        ),
        itemCount: _pages.length,
        itemBuilder: (context, index) {
          final page = _pages[index]!;
          return _OverviewTile(
            key: ValueKey('comic-overview-page-$index'),
            page: page,
            index: index,
            current: index == widget.initialIndex,
            mark: _marks[index],
            loadBytes: widget.loadBytes,
            schedule: widget.schedule,
            onTap: () => _select(index),
          );
        },
      );
    },
  );

  Widget _buildMarkedGrid(
    BuildContext context,
    ColorScheme scheme,
    List<int> marked,
  ) {
    if (marked.isEmpty) {
      return Center(
        key: const ValueKey('comic-overview-empty'),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ArchiveIcon(
                CupertinoIcons.bookmark,
                size: 32,
                color: scheme.onSurfaceVariant,
                animate: false,
              ),
              const SizedBox(height: 10),
              AppText(
                '还没有标记页面',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  color: scheme.onSurfaceVariant,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 4),
              AppText(
                '阅读时点击菜单中的「标记」，可为各话或彩页加上名称。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  color: scheme.onSurfaceVariant.withValues(alpha: .85),
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = columnsForWidth(constraints.maxWidth);
        return GridView.builder(
          key: const ValueKey('comic-overview-marked-grid'),
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisSpacing: _overviewSpacing,
            crossAxisSpacing: _overviewSpacing,
            mainAxisExtent: _overviewTileExtent,
          ),
          itemCount: marked.length,
          itemBuilder: (context, slot) {
            final index = marked[slot];
            final page = _pages[index]!;
            return _OverviewTile(
              key: ValueKey('comic-overview-marked-$index'),
              page: page,
              index: index,
              current: index == widget.initialIndex,
              mark: _marks[index],
              loadBytes: widget.loadBytes,
              schedule: widget.schedule,
              emphasizeMark: true,
              onTap: () => _select(index),
            );
          },
        );
      },
    );
  }
}

class _OverviewTile extends StatelessWidget {
  const _OverviewTile({
    super.key,
    required this.page,
    required this.index,
    required this.current,
    required this.mark,
    required this.loadBytes,
    required this.onTap,
    this.schedule,
    this.emphasizeMark = false,
  });

  final ComicReaderPage page;
  final int index;
  final bool current;
  final ComicPageMark? mark;
  final Future<Uint8List> Function(String url) loadBytes;
  final VoidCallback onTap;
  final void Function(Future<void> Function())? schedule;
  final bool emphasizeMark;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mark = this.mark;
    final placeholder = scheme.surfaceContainerHighest;
    final foreground = scheme.onSurface;
    final caption = mark == null
        ? '第 ${index + 1} 页'
        : '第 ${index + 1} 页，${comicMarkCaption(mark)}';
    return Semantics(
      button: true,
      selected: current,
      label: caption,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(3),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: placeholder,
                          borderRadius: BorderRadius.circular(8),
                          border: current
                              ? Border.all(color: scheme.primary, width: 2.5)
                              : null,
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(
                            current ? 5.5 : 8,
                          ),
                          child: ComicThumbnailImage(
                            key: ValueKey('comic-overview-image-$index'),
                            url: page.url,
                            cacheWidth: 240,
                            loadBytes: loadBytes,
                            schedule: schedule,
                            foreground: scheme.onSurfaceVariant,
                            placeholderColor: placeholder,
                          ),
                        ),
                      ),
                      Positioned(
                        right: 4,
                        bottom: 4,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: current
                                ? scheme.primary
                                : Colors.black.withValues(alpha: .62),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 2,
                            ),
                            child: Text(
                              '${index + 1}',
                              key: ValueKey('comic-overview-page-no-$index'),
                              maxLines: 1,
                              style: TextStyle(
                                color: current
                                    ? scheme.onPrimary
                                    : Colors.white,
                                fontSize: 11,
                                height: 1.1,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (mark != null)
                        Positioned(
                          left: 4,
                          top: 4,
                          child: DecoratedBox(
                            key: ValueKey(
                              emphasizeMark
                                  ? 'comic-overview-mark-label-$index'
                                  : 'comic-overview-mark-badge-$index',
                            ),
                            decoration: BoxDecoration(
                              color: scheme.primary.withValues(alpha: .95),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 72),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 2,
                                ),
                                child: Text(
                                  comicMarkCaption(mark),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: scheme.onPrimary,
                                    fontSize: 10,
                                    height: 1.2,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  mark == null
                      ? '第 ${index + 1} 页'
                      : '第 ${index + 1} 页 · ${comicMarkCaption(mark)}',
                  key: ValueKey('comic-overview-caption-$index'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.3,
                    color: current ? scheme.primary : foreground,
                    fontWeight: current ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OverviewFilterChip extends StatelessWidget {
  const _OverviewFilterChip({
    super.key,
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = selected ? scheme.onPrimary : scheme.onSurface;
    final background = selected
        ? scheme.primary
        : scheme.surfaceContainerHighest.withValues(alpha: .6);
    return Semantics(
      button: true,
      selected: selected,
      label: '$label，$count 页',
      excludeSemantics: true,
      child: Material(
        color: background,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36, minWidth: 64),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: foreground,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '$count',
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 12,
                      color: foreground.withValues(alpha: .75),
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
