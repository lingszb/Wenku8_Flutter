import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_interactions.dart';
import 'app_ui.dart';
import 'catalog.dart';
import 'comic_detection.dart';
import 'local_books.dart';
import 'local_library_preferences.dart';
import 'reader_tools.dart' show ReaderValueSlider;

export 'comic_detection.dart' show ComicModeOverride;

ArchiveSymbol _symbol(bool comic) =>
    comic ? ArchiveSymbol.comic : ArchiveSymbol.novel;
String _label(bool comic) => comic ? '漫画' : '小说';

String comicThresholdsSummary(ComicDetectionThresholds thresholds) =>
    '纯图占比 ≥ ${(thresholds.minImageRatio * 100).round()}% · '
    '图片页 ≥ ${thresholds.minImagePages} · '
    '每图文字 ≤ ${thresholds.maxCharsPerImage} 字';

class ComicModeBadge extends StatelessWidget {
  const ComicModeBadge({super.key, required this.comic, this.iconOnly = false});

  final bool comic;
  final bool iconOnly;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: _label(comic),
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(5),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: iconOnly ? 3 : 5,
            vertical: 2,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ArchiveIcon.symbol(
                _symbol(comic),
                size: iconOnly ? 16 : 13,
                animate: false,
                color: scheme.onSurface,
              ),
              if (!iconOnly) ...[
                const SizedBox(width: 3),
                AppText(
                  _label(comic),
                  style: TextStyle(
                    color: scheme.onSurface,
                    fontSize: 10,
                    height: 1.25,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Small lazy cache for `LocalBookStore.comicProfile` queries. The first
/// reader starts a background lookup; every other caller that asks for the
/// same id awaits that request instead of starting a duplicate scan. Rebuilt
/// when the store replaces or removes a book so stale profiles are refreshed.
class ComicProfileCache extends ChangeNotifier {
  ComicProfileCache(this.books) {
    books.addListener(_booksChanged);
  }

  final LocalBookStore books;
  // A single shelf frame can mount many spines. Leave I/O capacity for the
  // page the user opens rather than scanning all visible books concurrently.
  final _queued = <int>{};
  int _running = 0;
  final Map<int, ComicProfile?> _profiles = {};
  final Map<int, Novel?> _bookRefs = {};
  bool _disposed = false;

  void _booksChanged() {
    // Book objects are replaced on edits, merges and removals; drop matching
    // cached or pending profiles so the next reader rescans them. Unchanged
    // books keep their cached profile, so scrolling never repeats I/O.
    final ids = _bookRefs.keys.toList();
    for (final id in ids) {
      final now = books.book(id);
      if (now == null || !identical(_bookRefs[id], now)) {
        _queued.remove(id);
        _profiles.remove(id);
        _bookRefs.remove(id);
      }
    }
  }

  /// Returns the cached profile synchronously when available, otherwise
  /// starts (or reuses) a background lookup and returns null for now.
  ComicProfile? peek(int id) {
    if (_profiles.containsKey(id)) return _profiles[id];
    if (_disposed || _bookRefs.containsKey(id)) return null;
    _bookRefs[id] = books.book(id);
    _queued.add(id);
    _drain();
    return null;
  }

  void _drain() {
    while (!_disposed && _running < 2 && _queued.isNotEmpty) {
      final id = _queued.first;
      _queued.remove(id);
      _running++;
      unawaited(_load(id, _bookRefs[id]));
    }
  }

  Future<void> _load(int id, Novel? book) async {
    bool obsolete() =>
        _disposed ||
        !_bookRefs.containsKey(id) ||
        !identical(_bookRefs[id], book);
    ComicProfile? profile;
    try {
      profile = await books.comicProfile(id, cancelled: obsolete);
    } catch (_) {
      // An unavailable book stays unclassified, never labeled as a novel.
      profile = null;
    } finally {
      _running--;
      _drain();
    }
    if (obsolete()) return;
    _profiles[id] = profile;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    books.removeListener(_booksChanged);
    _queued.clear();
    _bookRefs.clear();
    super.dispose();
  }
}

/// Resolve the initial mode lazily. Only explicit choices are persisted.
class DetailComicSection extends StatefulWidget {
  const DetailComicSection({
    super.key,
    required this.bookId,
    required this.store,
    required this.organization,
    this.reduceMotion = false,
  });

  final int bookId;
  final LocalBookStore store;
  final LocalLibraryPreferences organization;
  final bool reduceMotion;

  @override
  State<DetailComicSection> createState() => _DetailComicSectionState();
}

class _DetailComicSectionState extends State<DetailComicSection> {
  ComicDetectionResult? _detection;
  ComicDetectionThresholds? _thresholds;
  bool _loading = true;
  int _generation = 0;

  /// Merged-series snapshots can be rebuilt asynchronously; when the store
  /// has no snapshot yet and reports it as a visible local book, wait for its
  /// change notification instead of showing a permanent failure.
  bool _awaitingStore = false;

  @override
  void initState() {
    super.initState();
    widget.organization.addListener(_organizationChanged);
    widget.store.addListener(_storeChanged);
    _thresholds = widget.organization.comicThresholds;
    _startLoad(++_generation);
  }

  void _storeChanged() {
    if (!_awaitingStore || !mounted) return;
    final book = widget.store.book(widget.bookId);
    final visible =
        book != null || widget.store.seriesFor(widget.bookId) != null;
    if (!visible) return;
    _awaitingStore = false;
    _reload();
  }

  @override
  void didUpdateWidget(DetailComicSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.organization != widget.organization) {
      oldWidget.organization.removeListener(_organizationChanged);
      widget.organization.addListener(_organizationChanged);
    }
    if (oldWidget.store != widget.store) {
      oldWidget.store.removeListener(_storeChanged);
      widget.store.addListener(_storeChanged);
    }
    if (oldWidget.bookId != widget.bookId ||
        oldWidget.store != widget.store ||
        oldWidget.organization != widget.organization) {
      _thresholds = widget.organization.comicThresholds;
      _awaitingStore = false;
      _reload();
    }
  }

  void _organizationChanged() {
    final next = widget.organization.comicThresholds;
    if (next != _thresholds) {
      _thresholds = next;
      _reload();
      return;
    }
    if (mounted) setState(() {});
  }

  void _reload() {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _detection = null;
    });
    _startLoad(generation);
  }

  void _startLoad(int generation) => unawaited(_load(generation));

  Future<void> _load(int generation) async {
    final store = widget.store;
    if (store.book(widget.bookId) == null) {
      // The local snapshot may still be resolving. Wait for the store change
      // when this id is a known local series; otherwise degrade safely.
      if (store.seriesFor(widget.bookId) != null) {
        _awaitingStore = true;
        return;
      }
      _awaitingStore = false;
      if (mounted && generation == _generation) {
        setState(() {
          _detection = null;
          _loading = false;
        });
      }
      return;
    }
    try {
      final result = await store.comicDetection(
        widget.bookId,
        thresholds: _thresholds ?? widget.organization.comicThresholds,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _detection = result;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      // A failed or unreadable chapter degrades the basis text without
      // blocking the detail page or changing the resolved mode.
      setState(() {
        _detection = null;
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.organization.removeListener(_organizationChanged);
    widget.store.removeListener(_storeChanged);
    super.dispose();
  }

  Future<void> _chooseMode(bool? current) async {
    final id = widget.bookId;
    final organization = widget.organization;
    final selected = await showJellySheet<ComicModeOverride>(
      context: context,
      reduceMotion: widget.reduceMotion,
      builder: (sheet) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final option in [
                ComicModeOverride.comic,
                ComicModeOverride.novel,
              ])
                Builder(
                  builder: (context) {
                    final comic = option == ComicModeOverride.comic;
                    return ListTile(
                      key: ValueKey('comic-mode-$option'),
                      leading: ArchiveIcon.symbol(
                        _symbol(comic),
                        animate: !widget.reduceMotion,
                      ),
                      title: AppText(_label(comic)),
                      selected: current == comic,
                      trailing: current == comic
                          ? const ArchiveIcon(CupertinoIcons.check_mark)
                          : null,
                      onTap: () => Navigator.of(sheet).pop(option),
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted ||
        id != widget.bookId ||
        organization != widget.organization ||
        selected == null) {
      return;
    }
    try {
      await widget.organization.setComicModeOverride(widget.bookId, selected);
    } catch (e) {
      if (mounted) {
        showNovelFeedback(
          context,
          e is FormatException ? e.message : '读法保存失败，请重试',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final organization = widget.organization;
    final override = organization.comicModeOverride(widget.bookId);
    final detection = _detection;
    final profile = detection?.profile;
    final comic = override == ComicModeOverride.auto
        ? detection?.isComic
        : override == ComicModeOverride.comic;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Column(
      key: const ValueKey('detail-comic-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GlassTextButton(
          key: const ValueKey('detail-comic-badge'),
          compact: true,
          onPressed: () => _chooseMode(comic),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (comic != null) ...[
                ArchiveIcon.symbol(
                  _symbol(comic),
                  trigger: override,
                  animate: !widget.reduceMotion,
                  size: 19,
                ),
                const SizedBox(width: 6),
              ],
              AppText(
                comic == null ? '选择读法' : _label(comic),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 6),
              const ArchiveIcon(CupertinoIcons.chevron_down, size: 12),
            ],
          ),
        ),
        const SizedBox(height: 6),
        if (profile != null) ...[
          AppText(
            '${profile.imageCount} 张图  ·  ${profile.bodyChars} 字',
            key: const ValueKey('detail-comic-basis'),
            style: TextStyle(fontSize: 13, height: 1.5, color: muted),
          ),
        ] else if (_loading)
          AppText(
            '正在分析内容…',
            key: const ValueKey('detail-comic-loading'),
            style: TextStyle(fontSize: 12, height: 1.5, color: muted),
          )
        else
          AppText(
            '暂未读取到内容统计',
            key: const ValueKey('detail-comic-unavailable'),
            style: TextStyle(fontSize: 12, height: 1.5, color: muted),
          ),
      ],
    );
  }
}

/// Threshold configuration panel used by the settings page. Every edit is
/// persisted immediately through [LocalLibraryPreferences.setComicThresholds].
class ComicSettingsSection extends StatefulWidget {
  const ComicSettingsSection({
    super.key,
    required this.organization,
    this.onError,
  });

  final LocalLibraryPreferences organization;
  final void Function(String message)? onError;

  @override
  State<ComicSettingsSection> createState() => _ComicSettingsSectionState();
}

class _ComicSettingsSectionState extends State<ComicSettingsSection> {
  ComicDetectionThresholds? _pending;

  ComicDetectionThresholds get _current =>
      _pending ?? widget.organization.comicThresholds;

  Future<void> _save(ComicDetectionThresholds next) async {
    final checked = next.clamped;
    setState(() => _pending = checked);
    try {
      await widget.organization.setComicThresholds(checked);
      if (mounted && _pending == checked) {
        setState(() => _pending = null);
      }
    } catch (e) {
      if (!mounted) return;
      if (_pending == checked) setState(() => _pending = null);
      widget.onError?.call(e is FormatException ? e.message : '漫画识别阈值保存失败，请重试');
    }
  }

  int _ratioPercent(double value) => ((value * 100).round() / 5).round() * 5;

  @override
  Widget build(BuildContext context) {
    final organization = widget.organization;
    return AnimatedBuilder(
      animation: organization,
      builder: (context, _) {
        final thresholds = _current;
        final ratioPercent = thresholds.minImageRatio * 100;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const ArchiveSection(
              title: '漫画识别',
              code: 'SYSTEM / COMIC',
              subtitle: '自动识别的判定阈值',
            ),
            const SizedBox(height: 12),
            ContentPanel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ReaderValueSlider(
                    sliderKey: const ValueKey('comic-threshold-ratio'),
                    label: '纯图占比阈值',
                    value: ratioPercent.clamp(50, 95),
                    min: 50,
                    max: 95,
                    divisions: 9,
                    format: (value) => '${_ratioPercent(value)}%',
                    onCommitted: (value) => unawaited(
                      _save(
                        ComicDetectionThresholds(
                          minImageRatio: _ratioPercent(value) / 100,
                          minImagePages: thresholds.minImagePages,
                          maxCharsPerImage: thresholds.maxCharsPerImage,
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: AppText(
                      '纯图片内容单元占总内容单元的比例达到该值时参与判定。',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.5,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const Divider(height: 22),
                  _StepperRow(
                    key: const ValueKey('comic-threshold-pages'),
                    id: 'pages',
                    label: '最少图片页',
                    description:
                        '纯图片页不少于 ${thresholds.minImagePages} 页时才可能判为漫画。',
                    value: thresholds.minImagePages,
                    onDecrease:
                        thresholds.minImagePages <=
                            ComicDetectionThresholds.minImagePagesLimit
                        ? null
                        : () => unawaited(
                            _save(
                              ComicDetectionThresholds(
                                minImageRatio: thresholds.minImageRatio,
                                minImagePages: thresholds.minImagePages - 1,
                                maxCharsPerImage: thresholds.maxCharsPerImage,
                              ),
                            ),
                          ),
                    onIncrease:
                        thresholds.minImagePages >=
                            ComicDetectionThresholds.maxImagePagesLimit
                        ? null
                        : () => unawaited(
                            _save(
                              ComicDetectionThresholds(
                                minImageRatio: thresholds.minImageRatio,
                                minImagePages: thresholds.minImagePages + 1,
                                maxCharsPerImage: thresholds.maxCharsPerImage,
                              ),
                            ),
                          ),
                  ),
                  const Divider(height: 22),
                  _StepperRow(
                    key: const ValueKey('comic-threshold-chars'),
                    id: 'chars',
                    label: '平均每图文字上限',
                    description:
                        '每张图片平均携带的文字不超过 ${thresholds.maxCharsPerImage} 字。',
                    value: thresholds.maxCharsPerImage,
                    unit: '字',
                    onDecrease:
                        thresholds.maxCharsPerImage <=
                            ComicDetectionThresholds.minCharsPerImageLimit
                        ? null
                        : () => unawaited(
                            _save(
                              ComicDetectionThresholds(
                                minImageRatio: thresholds.minImageRatio,
                                minImagePages: thresholds.minImagePages,
                                maxCharsPerImage:
                                    thresholds.maxCharsPerImage - 5,
                              ),
                            ),
                          ),
                    onIncrease:
                        thresholds.maxCharsPerImage >=
                            ComicDetectionThresholds.maxCharsPerImageLimit
                        ? null
                        : () => unawaited(
                            _save(
                              ComicDetectionThresholds(
                                minImageRatio: thresholds.minImageRatio,
                                minImagePages: thresholds.minImagePages,
                                maxCharsPerImage:
                                    thresholds.maxCharsPerImage + 5,
                              ),
                            ),
                          ),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    alignment: WrapAlignment.start,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      GlassTextButton(
                        key: const ValueKey('comic-thresholds-reset'),
                        onPressed:
                            thresholds == const ComicDetectionThresholds()
                            ? null
                            : () => unawaited(
                                _save(const ComicDetectionThresholds()),
                              ),
                        child: const AppText('恢复默认阈值'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  AppText(
                    '仅影响自动识别结果，不影响手动指定的书籍和原书标签。',
                    key: const ValueKey('comic-thresholds-note'),
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.6,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            AppText(
              comicThresholdsSummary(thresholds),
              key: const ValueKey('comic-thresholds-summary'),
              style: TextStyle(
                fontSize: 12,
                height: 1.6,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _StepperRow extends StatelessWidget {
  const _StepperRow({
    super.key,
    required this.id,
    required this.label,
    required this.description,
    required this.value,
    required this.onDecrease,
    required this.onIncrease,
    this.unit,
  });

  final String id;
  final String label;
  final String description;
  final int value;
  final VoidCallback? onDecrease;
  final VoidCallback? onIncrease;
  final String? unit;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Expanded(
            child: AppText(
              label,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 8),
          GlassIconButton.custom(
            key: ValueKey('comic-step-decrease-$id'),
            label: '减少$label',
            onPressed: onDecrease,
            liveGlass: false,
            transparent: true,
            child: ArchiveIcon(
              CupertinoIcons.minus,
              size: 18,
              color: onDecrease == null
                  ? Theme.of(context).disabledColor
                  : null,
              animate: false,
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 52),
            child: AppText(
              unit == null ? '$value' : '$value $unit',
              textAlign: TextAlign.center,
              maxLines: 1,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
          ),
          GlassIconButton.custom(
            key: ValueKey('comic-step-increase-$id'),
            label: '增加$label',
            onPressed: onIncrease,
            liveGlass: false,
            transparent: true,
            child: ArchiveIcon(
              CupertinoIcons.plus,
              size: 18,
              color: onIncrease == null
                  ? Theme.of(context).disabledColor
                  : null,
              animate: false,
            ),
          ),
        ],
      ),
      Padding(
        padding: const EdgeInsets.only(top: 4),
        child: AppText(
          description,
          style: TextStyle(
            fontSize: 12,
            height: 1.5,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    ],
  );
}

/// Effective comic mode for a library item. Manual comic/novel overrides apply
/// immediately; automatic books resolve from the cached profile once the lazy
/// lookup started by [profile] completes. A null result means "not known yet".
bool? comicLibraryResolved(
  int bookId, {
  required LocalLibraryPreferences organization,
  required ComicProfileCache? cache,
}) {
  final override = organization.comicModeOverride(bookId);
  if (override != ComicModeOverride.auto) {
    return override == ComicModeOverride.comic;
  }
  final profile = cache?.peek(bookId);
  if (profile == null) return null;
  return resolveComicMode(
    detection: detectComic(profile, thresholds: organization.comicThresholds),
  );
}

/// Library badge that mirrors [comicLibraryResolved]. Only the automatic mode
/// listens to the cache; manual overrides rebuild with the surrounding
/// AnimatedBuilder on [LocalLibraryPreferences].
class ComicLibraryBadge extends StatelessWidget {
  const ComicLibraryBadge({
    super.key,
    required this.bookId,
    required this.organization,
    required this.cache,
    this.listen = true,
    this.shelf = false,
  });

  final int bookId;
  final LocalLibraryPreferences organization;
  final ComicProfileCache? cache;
  final bool listen;
  final bool shelf;

  Widget _badge() {
    final comic = comicLibraryResolved(
      bookId,
      organization: organization,
      cache: cache,
    );
    if (comic == null || (!shelf && !comic)) return const SizedBox.shrink();
    return ComicModeBadge(comic: comic, iconOnly: shelf);
  }

  @override
  Widget build(BuildContext context) {
    final listenable = cache;
    if (!listen || listenable == null) return _badge();
    return AnimatedBuilder(
      animation: listenable,
      builder: (context, _) => _badge(),
    );
  }
}

/// Content type filter used by the local library.
enum ComicContentFilter {
  all('all', '全部'),
  comic('comic', '漫画'),
  novel('novel', '小说');

  const ComicContentFilter(this.value, this.label);
  final String value;
  final String label;

  static ComicContentFilter parse(String? value) => values.firstWhere(
    (item) => item.value == value,
    orElse: () => ComicContentFilter.all,
  );

  /// Applies the filter with [resolved] as the effective mode. A book whose
  /// detection is still pending matches only the "all" view.
  bool matches(bool? resolved) => switch (this) {
    ComicContentFilter.all => true,
    ComicContentFilter.comic => resolved == true,
    ComicContentFilter.novel => resolved == false,
  };
}
