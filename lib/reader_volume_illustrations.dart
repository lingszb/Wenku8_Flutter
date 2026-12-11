import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_interactions.dart';
import 'app_ui.dart';
import 'catalog.dart';
import 'feature_pages.dart';
import 'local_image_layout.dart';
import 'reader_appearance.dart';
import 'reader_content.dart';
import 'reader_illustrations.dart';

class ReaderVolumeIllustrationsPage extends StatefulWidget {
  const ReaderVolumeIllustrationsPage({
    super.key,
    required this.novel,
    required this.chapter,
    required this.loadChapter,
    this.known = const {},
    this.selectCover = false,
    this.reduceMotion = false,
  });
  final Novel novel;
  final int chapter;
  final Future<String> Function(NovelChapter chapter) loadChapter;
  final bool selectCover;
  final Map<int, ReaderContent> known;
  final bool reduceMotion;
  @override
  State<ReaderVolumeIllustrationsPage> createState() =>
      _ReaderVolumeIllustrationsPageState();
}

class _ReaderVolumeIllustrationsPageState
    extends State<ReaderVolumeIllustrationsPage> {
  late final _volumes = NovelVolume.of(widget.novel.chapters);
  late int _scope = _volumes.indexWhere(
    (volume) => widget.chapter >= volume.start && widget.chapter < volume.end,
  );
  NovelVolume? get _volume => _scope < 0 ? null : _volumes[_scope];
  int get _start => _volume?.start ?? 0;
  int get _end => _volume?.end ?? widget.novel.chapters.length;
  int _generation = 0;
  Future<List<void>>? _scan;
  final _imagesByChapter = <int, List<String>>{};
  final _failed = <int>{};
  bool _loading = false;
  void _changeScope(int? scope) {
    if (scope == null || scope == _scope) return;
    setState(() => _scope = scope);
    _load();
  }

  Future<void> _chooseScope() async {
    final scope = await showJellySheet<int>(
      context: context,
      reduceMotion: widget.reduceMotion,
      heightFactor: .72,
      builder: (_) => _IllustrationScopeSheet(
        selected: _scope,
        count: _volumes.length,
        volumeLabel: _volumeLabel,
      ),
    );
    if (mounted) _changeScope(scope);
  }

  String _volumeLabel(int index) {
    final title = _volumes[index].title;
    return title.isEmpty ? '第 ${index + 1} 卷' : title;
  }

  // Small EPUB annotation glyphs are not full-page illustrations.
  List<String> _images(ReaderContent content) {
    final result = <String>[];
    for (final index in content.order) {
      final paragraph = content.paragraphs[index];
      final url = readerIllustrationUrl(paragraph);
      if (url != null &&
          (!widget.selectCover || url.startsWith('wenku-local://')) &&
          !_noteIcon(paragraph)) {
        result.add(url);
      }
    }
    return result;
  }

  bool _noteIcon(String paragraph) {
    final width = LocalImageLayout.fromParagraph(paragraph).width;
    if (width == null) return false;
    final match = RegExp(r'^(\d+(?:\.\d+)?)(em|rem|px|pt)?$').firstMatch(width);
    if (match == null) return false;
    final value = double.parse(match[1]!);
    return switch (match[2]) {
      'em' || 'rem' => value <= 4,
      'pt' => value * 96 / 72 < 80,
      _ => value < 80,
    };
  }

  List<String> get _urls => {
    for (var i = _start; i < _end; i++) ...?_imagesByChapter[i],
  }.toList(growable: false);

  @override
  void initState() {
    super.initState();
    for (final entry in widget.known.entries) {
      if (entry.key >= 0 && entry.key < widget.novel.chapters.length) {
        _imagesByChapter[entry.key] = _images(entry.value);
      }
    }
    _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _failed.clear();
    });
    await _scan;
    if (!mounted || generation != _generation) return;
    final pending = [
      for (var i = _start; i < _end; i++)
        if (!_imagesByChapter.containsKey(i)) i,
    ];
    final illustrationTitle = RegExp(
      r'插[图圖畫画絵]|彩[页頁]|イラスト|illustration',
      caseSensitive: false,
    );
    // Dedicated illustration chapters appear immediately; inline images are
    // then gathered from the remaining chapters in the selected scope.
    pending.sort((a, b) {
      final priorityA =
          illustrationTitle.hasMatch(widget.novel.chapters[a].title) ? 0 : 1;
      final priorityB =
          illustrationTitle.hasMatch(widget.novel.chapters[b].title) ? 0 : 1;
      return priorityA != priorityB ? priorityA - priorityB : a - b;
    });
    var cursor = 0;
    Future<void> next() async {
      while (mounted && generation == _generation && cursor < pending.length) {
        final index = pending[cursor++], chapter = widget.novel.chapters[index];
        try {
          final source = chapter.content.isNotEmpty
              ? chapter.content
              : await widget.loadChapter(chapter);
          final content = await ReaderContent.parse(source);
          if (!mounted || generation != _generation) return;
          setState(() => _imagesByChapter[index] = _images(content));
        } catch (_) {
          if (!mounted || generation != _generation) return;
          setState(() => _failed.add(index));
        }
      }
    }

    await (_scan = Future.wait(
      List.generate(pending.length.clamp(0, 2), (_) => next()),
    ));
    if (mounted && generation == _generation) {
      setState(() => _loading = false);
    }
  }

  Future<void> _open(String url) async {
    if (widget.selectCover) {
      Navigator.pop(context, url);
      return;
    }
    await pushNovelPage<void>(
      context,
      ReaderAppearance.inherit(
        context,
        child: ReaderIllustrationGallery(
          urls: _urls,
          initialUrl: url,
          title: _volume == null || _volumes.length <= 1 ? '全书插图' : '本卷插图',
          fileNamePrefix: widget.novel.title,
        ),
      ),
      slot: ReaderIllustrationGallery,
      reduceMotion: widget.reduceMotion,
    );
  }

  @override
  Widget build(BuildContext context) {
    final images = _urls;
    return ArchiveFeaturePage(
      title: widget.selectCover ? '选择插图作为封面' : '书籍插图',
      code: 'READER / IMAGES',
      child: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: featurePadding(context).copyWith(bottom: 20),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ArchiveSection(
                    title: widget.novel.title,
                    code:
                        '${images.length} IMAGES${_loading ? ' / LOADING' : ''}',
                  ),
                  if (_volumes.length > 1)
                    GlassTextButton(
                      key: const ValueKey('book-illustration-scope'),
                      onPressed: _chooseScope,
                      child: Row(
                        children: [
                          Expanded(
                            child: AppText(
                              _scope < 0 ? '全书插图' : _volumeLabel(_scope),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          const ArchiveIcon(
                            CupertinoIcons.chevron_down,
                            size: 14,
                          ),
                        ],
                      ),
                    ),
                  if (_loading) ...[
                    const SizedBox(height: 10),
                    const AppText('正在整理插图…', style: TextStyle(fontSize: 12)),
                  ],
                  if (_failed.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    AppText(
                      '${_failed.length} 个章节暂未载入${images.isEmpty ? '，可稍后重试' : '，已找到的插图仍可查看'}。',
                      style: const TextStyle(fontSize: 12, height: 1.6),
                    ),
                    GlassTextButton(
                      key: const ValueKey('volume-images-retry'),
                      onPressed: _loading ? null : _load,
                      child: const AppText('重试未载入的章节'),
                    ),
                  ],
                  if (!_loading && images.isEmpty && _failed.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 40),
                      child: AppText('未找到插图。'),
                    ),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 240,
                childAspectRatio: .72,
                mainAxisSpacing: 16,
                crossAxisSpacing: 16,
              ),
              itemCount: images.isEmpty && _loading ? 4 : images.length,
              itemBuilder: (context, index) => images.isEmpty
                  ? const LoadingSkeleton(layout: SkeletonLayout.cover)
                  : ContentPanel(
                      key: ValueKey('volume-image-${images[index]}'),
                      child: ReaderIllustration(
                        url: images[index],
                        fitPage: true,
                        onOpen: () => _open(images[index]),
                        openLabel: widget.selectCover
                            ? '使用插图 ${index + 1} 作为封面'
                            : '查看插图 ${index + 1} 大图',
                      ),
                    ),
            ),
          ),
          SliverToBoxAdapter(
            child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 32),
          ),
        ],
      ),
    );
  }
}

class _IllustrationScopeSheet extends StatefulWidget {
  const _IllustrationScopeSheet({
    required this.selected,
    required this.count,
    required this.volumeLabel,
  });

  final int selected, count;
  final String Function(int) volumeLabel;

  @override
  State<_IllustrationScopeSheet> createState() =>
      _IllustrationScopeSheetState();
}

class _IllustrationScopeSheetState extends State<_IllustrationScopeSheet> {
  bool _choosingVolume = false;
  late int _volume = math.max(0, widget.selected);
  late final _wheel = FixedExtentScrollController(initialItem: _volume);

  @override
  void dispose() {
    _wheel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
    children: [
      Row(
        children: [
          const Expanded(
            child: ArchiveSection(title: '插图范围', code: 'READER / IMAGES'),
          ),
          GlassIconButton(
            icon: CupertinoIcons.xmark,
            label: '取消选择插图范围',
            onPressed: () => Navigator.pop(context),
          ),
        ],
      ),
      const SizedBox(height: 10),
      AppText(
        '当前：${widget.selected < 0 ? '全书插图' : widget.volumeLabel(widget.selected)}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 12),
      ),
      const SizedBox(height: 12),
      SizedBox(
        height: (MediaQuery.sizeOf(context).height * .34).clamp(156.0, 290.0),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              flex: 5,
              child: ListView(
                padding: EdgeInsets.zero,
                children: [
                  GlassTextButton(
                    key: const ValueKey('book-illustration-scope-all'),
                    compact: true,
                    selected: !_choosingVolume && widget.selected < 0,
                    onPressed: () => Navigator.pop(context, -1),
                    child: const Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: AppText('全书'),
                    ),
                  ),
                  GlassTextButton(
                    key: const ValueKey('book-illustration-scope-volume'),
                    compact: true,
                    selected: _choosingVolume,
                    onPressed: () => setState(() => _choosingVolume = true),
                    child: const Row(
                      children: [
                        Expanded(child: AppText('分卷')),
                        ArchiveIcon(CupertinoIcons.chevron_right, size: 11),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            VerticalDivider(
              width: 1,
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 6,
              child: _choosingVolume
                  ? CupertinoPicker.builder(
                      key: const ValueKey('book-illustration-volume-wheel'),
                      scrollController: _wheel,
                      itemExtent: math.max(
                        56,
                        MediaQuery.textScalerOf(context).scale(14) * 2.8 + 8,
                      ),
                      childCount: widget.count,
                      onSelectedItemChanged: (index) =>
                          setState(() => _volume = index),
                      itemBuilder: (_, index) => Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: AppText(
                            widget.volumeLabel(index),
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    )
                  : const Center(
                      child: AppText('选择左侧范围', textAlign: TextAlign.center),
                    ),
            ),
          ],
        ),
      ),
      if (_choosingVolume) ...[
        const SizedBox(height: 12),
        AppText(
          '已选：${widget.volumeLabel(_volume)}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12),
        ),
        const SizedBox(height: 8),
        GlassTextButton(
          key: const ValueKey('book-illustration-volume-confirm'),
          onPressed: () => Navigator.pop(context, _wheel.selectedItem),
          child: const AppText('查看该卷插图'),
        ),
      ],
    ],
  );
}
