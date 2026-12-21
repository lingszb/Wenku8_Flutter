import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_interactions.dart';
import 'app_ui.dart';
import 'catalog.dart';
import 'comic_detection.dart';
import 'glass_choices.dart';
import 'local_books.dart';
import 'local_library_preferences.dart';
import 'reader_tools.dart' show ReaderValueSlider;

export 'comic_detection.dart' show ComicModeOverride;

/// Comic/comic-detection settings. Pure helper widgets live here so the
/// detail page, settings page and library can share the same labels.
String comicModeSourceLabel(ComicModeOverride override) => switch (override) {
  ComicModeOverride.comic => '手动指定',
  ComicModeOverride.novel => '手动指定',
  ComicModeOverride.auto => '自动识别',
};

String comicThresholdsSummary(ComicDetectionThresholds thresholds) =>
    '纯图占比 ≥ ${(thresholds.minImageRatio * 100).round()}% · '
    '图片页 ≥ ${thresholds.minImagePages} · '
    '每图文字 ≤ ${thresholds.maxCharsPerImage} 字';

/// Compact, independent comic badge. It is never rendered from `book.genre`
/// or user tags: it only reflects the resolved comic mode and its source.
class ComicModeBadge extends StatelessWidget {
  const ComicModeBadge({
    super.key,
    required this.mode,
    this.onTap,
    this.semanticLabel,
    this.showSource = false,
  });

  final ComicModeOverride mode;
  final VoidCallback? onTap;
  final String? semanticLabel;

  /// Shows the short source (自动 / 手动) next to 漫画 for the detail page.
  final bool showSource;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = scheme.primary;
    final badge = MergeSemantics(
      child: Semantics(
        label: semanticLabel ?? '漫画 · ${comicModeSourceLabel(mode)}',
        button: onTap != null,
        excludeSemantics: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: foreground.withValues(alpha: .12),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(
              color: foreground.withValues(alpha: .35),
              width: .7,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ArchiveIcon.symbol(
                  ArchiveSymbol.image,
                  size: 12,
                  color: foreground,
                  animate: false,
                ),
                const SizedBox(width: 3),
                AppText(
                  showSource
                      ? '漫画 · ${mode == ComicModeOverride.comic ? '手动' : '自动'}'
                      : '漫画',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: showSource ? 11 : 10,
                    height: 1.25,
                    fontWeight: FontWeight.w700,
                    color: foreground,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (onTap == null) return badge;
    return JellyTapSurface(onTap: onTap, child: badge);
  }
}

/// Three-state content mode selector shown from the detail page. It calls
/// [LocalLibraryPreferences.setComicModeOverride] and never touches genre.
Future<ComicModeOverride?> showComicModeSheet({
  required BuildContext context,
  required LocalLibraryPreferences organization,
  required int bookId,
  required bool reduceMotion,
}) => showJellySheet<ComicModeOverride>(
  context: context,
  reduceMotion: reduceMotion,
  heightFactor: .62,
  builder: (sheet) => AnimatedBuilder(
    animation: organization,
    builder: (sheetContext, _) {
      final current = organization.comicModeOverride(bookId);
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            const ArchiveSection(title: '内容模式', code: 'BOOK / CONTENT MODE'),
            GlassChoiceGroup<ComicModeOverride>(
              name: 'comic-mode',
              label: '本书内容模式',
              value: current,
              options: const {
                ComicModeOverride.auto: '自动识别',
                ComicModeOverride.comic: '漫画',
                ComicModeOverride.novel: '小说',
              },
              onChanged: (value) => Navigator.pop(sheetContext, value),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: AppText(
                '自动识别会按当前阈值判断；手动指定只影响这本书。内容模式不会改写本书的分类或标签。',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.6,
                  color: Theme.of(sheetContext).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      );
    },
  ),
);

/// Small lazy cache for `LocalBookStore.comicProfile` queries. The first
/// reader starts a background lookup; every other caller that asks for the
/// same id awaits that request instead of starting a duplicate scan. Rebuilt
/// when the store replaces or removes a book so stale profiles are refreshed.
class ComicProfileCache extends ChangeNotifier {
  ComicProfileCache(this.books) {
    books.addListener(_booksChanged);
  }

  final LocalBookStore books;
  final Map<int, Future<ComicProfile?>> _requests = {};
  final Map<int, ComicProfile?> _profiles = {};
  final Map<int, Novel?> _bookRefs = {};
  bool _disposed = false;

  void _booksChanged() {
    // Book objects are replaced on edits, merges and removals; drop matching
    // cached or pending profiles so the next reader rescans them. Unchanged
    // books keep their cached profile, so scrolling never repeats I/O.
    final ids = {..._requests.keys, ..._profiles.keys, ..._bookRefs.keys};
    for (final id in ids) {
      final now = books.book(id);
      if (now == null || !identical(_bookRefs[id], now)) {
        _requests.remove(id);
        _profiles.remove(id);
        _bookRefs.remove(id);
      }
    }
  }

  /// Returns the cached profile synchronously when available, otherwise
  /// starts (or reuses) a background lookup and returns null for now.
  ComicProfile? peek(int id) {
    if (_profiles.containsKey(id)) return _profiles[id];
    final pending = _requests[id];
    if (pending != null) return null;
    _bookRefs[id] = books.book(id);
    final request = _load(id);
    _requests[id] = request;
    unawaited(request.then((profile) => _complete(id, request, profile)));
    return null;
  }

  Future<ComicProfile?> _load(int id) async {
    try {
      return await books.comicProfile(id);
    } catch (_) {
      return null;
    }
  }

  void _complete(int id, Future<ComicProfile?> request, ComicProfile? profile) {
    if (_disposed || !identical(_requests[id], request)) return;
    _requests.remove(id);
    _profiles[id] = profile;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    books.removeListener(_booksChanged);
    _requests.clear();
    super.dispose();
  }
}

String _averageCharsLabel(ComicProfile profile) {
  if (profile.imagePages <= 0) return '—';
  final value = profile.averageCharsPerImage;
  if (!value.isFinite) return '—';
  return value == value.roundToDouble()
      ? '${value.round()}'
      : value.toStringAsFixed(1);
}

/// Detail page block for local books and merged local volumes. It shows the
/// three-state content mode entry, an independent comic badge when the book
/// resolves to comic, and the lazily loaded auto-detection basis. Detection is
/// read-only and never rewrites `book.genre`, tags or other metadata.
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

  Future<void> _chooseMode() async {
    final selected = await showComicModeSheet(
      context: context,
      organization: widget.organization,
      bookId: widget.bookId,
      reduceMotion: widget.reduceMotion,
    );
    if (selected == null || !mounted) return;
    try {
      await widget.organization.setComicModeOverride(widget.bookId, selected);
    } catch (e) {
      if (mounted) {
        showNovelFeedback(
          context,
          e is FormatException ? e.message : '内容模式保存失败，请重试',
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
    // Manual overrides show immediately; automatic comics show the badge as
    // soon as the lazy detection resolves.
    final effectiveComic =
        override == ComicModeOverride.comic ||
        (override == ComicModeOverride.auto && detection?.isComic == true);
    final modeLabel = switch (override) {
      ComicModeOverride.auto => '自动识别',
      ComicModeOverride.comic => '漫画',
      ComicModeOverride.novel => '小说',
    };
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Column(
      key: const ValueKey('detail-comic-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (effectiveComic)
              ComicModeBadge(
                key: const ValueKey('detail-comic-badge'),
                mode: override,
                showSource: true,
                onTap: _chooseMode,
              ),
            GlassTextButton(
              key: const ValueKey('detail-comic-mode'),
              compact: true,
              onPressed: _chooseMode,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppText(
                    '内容模式 · $modeLabel',
                    style: const TextStyle(fontSize: 13),
                  ),
                  const SizedBox(width: 4),
                  const ArchiveIcon(CupertinoIcons.chevron_right, size: 11),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (detection != null && profile != null) ...[
          AppText(
            '纯图 ${(profile.imageRatio * 100).round()}% · '
            '${profile.imagePages} 页 · '
            '${_averageCharsLabel(profile)} 字/图',
            key: const ValueKey('detail-comic-basis'),
            style: TextStyle(fontSize: 12, height: 1.5, color: muted),
          ),
          const SizedBox(height: 2),
          AppText(
            detection.summary,
            key: const ValueKey('detail-comic-summary'),
            style: TextStyle(fontSize: 12, height: 1.5, color: muted),
          ),
        ] else if (_loading)
          AppText(
            '正在分析内容…',
            key: const ValueKey('detail-comic-loading'),
            style: TextStyle(fontSize: 12, height: 1.5, color: muted),
          )
        else
          AppText(
            '暂未读取到识别依据',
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
  });

  final int bookId;
  final LocalLibraryPreferences organization;
  final ComicProfileCache? cache;
  final bool listen;

  Widget _badge() {
    final override = organization.comicModeOverride(bookId);
    if (override == ComicModeOverride.novel) return const SizedBox.shrink();
    if (override == ComicModeOverride.comic) {
      return ComicModeBadge(mode: override);
    }
    final profile = cache?.peek(bookId);
    if (profile == null) return const SizedBox.shrink();
    final resolved = resolveComicMode(
      detection: detectComic(profile, thresholds: organization.comicThresholds),
    );
    return resolved
        ? const ComicModeBadge(mode: ComicModeOverride.auto)
        : const SizedBox.shrink();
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
