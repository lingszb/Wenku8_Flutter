import 'dart:async';
import 'dart:math';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_interactions.dart';
import 'app_ui.dart';
import 'app_search_field.dart';
import 'archive_carousel.dart';
import 'book_collection_layout.dart';
import 'book_collection_mode.dart';
import 'book_collection_grid.dart';
import 'book_collection_view_options.dart';
import 'book_collection_region_toolbar.dart';
import 'book_shelf_content_preferences.dart';
import 'book_grid_density.dart';
import 'book_categories.dart';
import 'book_documents.dart';
import 'book_sync.dart';
import 'catalog.dart';
import 'cloud_sources.dart';
import 'comic_ui.dart';
import 'comic_reader_preferences.dart';
import 'comic_image_enhancements.dart' show comicDecodeWidth, isComicWideSpread;
import 'reader_illustrations.dart' show ReaderIllustrationCache;
import 'dock_layout.dart';
import 'glass_choices.dart';
import 'library_state.dart';
import 'library_toolbar.dart';
import 'library_reflow.dart';
import 'local_books.dart';
import 'local_book_importer.dart';
import 'local_library_preferences.dart';
import 'local_series_editor.dart';
import 'book_dynamic_categories.dart';
import 'local_book_removal.dart';
import 'local_book_batch_page.dart';
import 'pages.dart' show NovelRow, ReaderLoaderPage, openReadingHistory;
import 'ui_notifiers.dart';

export 'cloud_book_sync_panel.dart' show CloudBookSyncPanel;

// A single-factor profile baseline; ordinary builds retain the toolbar paint.
Widget _localToolbarPaint(Widget child) =>
    const bool.fromEnvironment(
      'LOCAL_TOOLBAR_REPAINT_BOUNDARY',
      defaultValue: true,
    )
    ? RepaintBoundary(child: child)
    : child;

// Dense rows use a painted action: tablet profiling found that per-row live
// refraction dominates scrolling. Keep the old surface as a diagnostic baseline.
const _localRowGlassAction = bool.fromEnvironment(
  'LOCAL_ROW_GLASS_ACTION',
  defaultValue: false,
);

class LocalLibraryController extends ChangeNotifier {
  VoidCallback? importBooks, organizeBooks, search, refresh;
  bool importing = false;
  void changed() => notifyListeners();
}

Widget _localLibraryHeader(
  BuildContext context,
  LocalLibraryController? controller, {
  bool back = false,
}) {
  Widget header() => Row(
    children: [
      if (back)
        GlassIconButton(
          icon: CupertinoIcons.back,
          label: '返回',
          onPressed: () => Navigator.pop(context),
        ),
      const Expanded(
        child: ArchiveMasthead(title: '本地', code: 'LOCAL ARCHIVE'),
      ),
      GlassIconButton(
        key: const ValueKey('local-import-book'),
        icon: CupertinoIcons.arrow_down_doc,
        label: '导入书籍',
        onPressed: controller?.importBooks,
      ),
      GlassIconButton(
        key: const ValueKey('local-batch-organizer'),
        icon: CupertinoIcons.wand_stars,
        label: '批量整理',
        onPressed: controller?.importing == true
            ? null
            : controller?.organizeBooks,
      ),
      GlassIconButton(
        key: const ValueKey('local-search'),
        icon: CupertinoIcons.search,
        label: '搜索本地书籍',
        onPressed: controller?.search,
      ),
    ],
  );
  return controller == null
      ? header()
      : AnimatedBuilder(animation: controller, builder: (_, _) => header());
}

class LocalLibraryPage extends StatefulWidget {
  const LocalLibraryPage({
    super.key,
    required this.books,
    required this.state,
    required this.onOpen,
    this.onOpenWithCover,
    this.repository,
    this.showHeader = true,
    this.compactMainPageControls = false,
    this.controller,
    this.documents,
    this.cloudSettings,
    this.onSearch,
    this.showcase = false,
  });
  final LocalBookStore books;
  final LibraryState state;
  final void Function(BuildContext, Novel) onOpen;
  final void Function(BuildContext, Novel, Object)? onOpenWithCover;
  final NovelRepository? repository;
  final bool showHeader;
  final bool showcase;
  final bool compactMainPageControls;
  final LocalLibraryController? controller;
  final BookDocuments? documents;
  final CloudSourceSettings? cloudSettings;
  final VoidCallback? onSearch;
  Widget buildHeader(BuildContext context) => _buildHeader(context, controller);

  Widget _buildHeader(BuildContext context, LocalLibraryController? controls) {
    if (!showcase) {
      return _localLibraryHeader(context, controls, back: showHeader);
    }
    final shelfRepository = repository;
    return Row(
      children: [
        if (showHeader)
          GlassIconButton(
            icon: CupertinoIcons.back,
            label: '返回',
            onPressed: () => Navigator.pop(context),
          ),
        const Expanded(
          child: ArchiveMasthead(title: '书架', code: 'PERSONAL ARCHIVE'),
        ),
        if (shelfRepository != null)
          GlassIconButton(
            key: const ValueKey('shelf-reading-history'),
            icon: CupertinoIcons.clock,
            label: '阅读历史',
            onPressed: () =>
                openReadingHistory(context, state, shelfRepository),
          ),
        GlassIconButton(
          icon: CupertinoIcons.search,
          label: '搜索书架',
          onPressed: onSearch ?? controls?.search,
        ),
      ],
    );
  }

  @override
  State<LocalLibraryPage> createState() => _LocalLibraryPageState();
}

class _LocalLibraryPageState extends State<LocalLibraryPage>
    with WidgetsBindingObserver {
  late final _documents = widget.documents ?? BookDocuments();
  late final _controller = widget.controller ?? LocalLibraryController();
  late final _cloudSources = widget.cloudSettings ?? CloudSourceSettings();
  late final _importer = LocalBookImporter(
    books: widget.books,
    library: widget.state,
    documents: _documents,
    cloudSettings: _cloudSources,
  );
  final _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'local-library-search');
  bool _searchOpen = false;
  BookSync? _sync;
  LocalLibraryPreferences? _organization;
  final _gridViewport = ValueNotifier<BookGridViewport?>(null);
  String? _error;
  bool _importing = false;
  (int, int)? _importProgress;
  bool? _routeCurrent;
  bool _scanActive = false;
  late final _bookChanges = Listenable.merge([
    widget.books,
    widget.state.historyChanges,
    widget.state.shelfViewChanges,
  ]);
  Listenable? _viewChanges;
  ComicProfileCache? _comicProfiles;
  List<Novel>? _visibleBooks;
  String? _visibleQuery;
  List<Novel>? _membershipBooks;
  List<Novel>? _shelfBooks;
  Map<String, String>? _shelfCategories;

  void _invalidateBooks() {
    _visibleBooks = null;
    _membershipBooks = null;
    _shelfBooks = null;
    _shelfCategories = null;
  }

  List<Novel> _localMembership() => _membershipBooks ??= widget.books.books
      .where((book) => widget.state.localBookVisible(book.id))
      .toList(growable: false);

  /// The featured shelf and the lower index understand the same dynamic
  /// queries; named categories continue to be user-managed assignments.
  Map<String, String> _shelfCategoryOptions(
    LocalLibraryPreferences organization,
  ) {
    if (_shelfCategories != null) return _shelfCategories!;
    final members = _localMembership();
    final categories = <String, String>{
      LocalLibraryPreferences.all: '全部书籍',
      LocalLibraryPreferences.unfiled: '未分类',
      ...organization.groups,
      for (final entry in BookDynamicCategories.authors(members).entries)
        entry.key: '作者 · ${entry.value.label}',
      for (final entry in BookDynamicCategories.tags(members).entries)
        entry.key: entry.key == LocalLibraryPreferences.noTag
            ? entry.value.label
            : '标签 · ${entry.value.label}',
      for (final entry in BookDynamicCategories.series(
        members,
        local: widget.books,
      ).entries)
        entry.key: entry.key == LocalLibraryPreferences.noSeries
            ? entry.value.label
            : '系列 · ${entry.value.label}',
    };
    for (final selected in [
      organization.selected,
      organization.shelfContent.category,
    ]) {
      if (LocalLibraryPreferences.dynamicCategory(selected) &&
          !categories.containsKey(selected)) {
        categories[selected] = '${organization.nameOf(selected)}（暂无匹配）';
      }
    }
    return _shelfCategories = categories;
  }

  String _shelfCategory(LocalLibraryPreferences organization) {
    final requested = organization.shelfContent.category;
    // Missing dynamic results are not grounds for resetting a saved query.
    if (LocalLibraryPreferences.dynamicCategory(requested)) return requested;
    return _shelfCategoryOptions(organization).containsKey(requested)
        ? requested
        : LocalLibraryPreferences.all;
  }

  List<Novel> _featuredBooks(
    LocalLibraryPreferences? organization,
    List<Novel> collection,
  ) {
    if (organization == null) return const [];
    final preferences = organization.shelfContent;
    if (preferences.followCollection) return collection;
    if (_shelfBooks != null) return _shelfBooks!;
    final category = _shelfCategory(organization);
    final result = _localMembership().where((book) {
      if (!organization.matchesCategory(
        book,
        category,
        seriesKey: BookDynamicCategories.seriesKey(book, widget.books),
      )) {
        return false;
      }
      if (!_contentFilter(organization).matches(
        comicLibraryResolved(
          book.id,
          organization: organization,
          cache: _comicProfiles,
        ),
      )) {
        return false;
      }
      return switch (preferences.readingFilter) {
        'recent' => widget.state.hasRead(book.id),
        'unread' => !widget.state.hasRead(book.id),
        'reading' =>
          widget.state.hasRead(book.id) && !widget.state.finishedReading(book),
        'finished' => widget.state.finishedReading(book),
        _ => true,
      };
    }).toList();
    // The independent shelf shares membership, not the index's active query or
    // category. Resolve sort keys once and retain this projection until data changes.
    if (preferences.sort != BookShelfContentSort.original) {
      final readTimes = preferences.sort == BookShelfContentSort.recentRead
          ? {
              for (final book in result)
                book.id: widget.state.lastReadAt(book.id),
            }
          : const <int, int>{};
      final addedTimes = preferences.sort == BookShelfContentSort.recentAdded
          ? {
              for (final book in result)
                book.id: widget.books.importedAt(book.id),
            }
          : const <int, int>{};
      result.sort((a, b) {
        final order = switch (preferences.sort) {
          BookShelfContentSort.recentRead => readTimes[b.id]!.compareTo(
            readTimes[a.id]!,
          ),
          BookShelfContentSort.recentAdded => addedTimes[b.id]!.compareTo(
            addedTimes[a.id]!,
          ),
          BookShelfContentSort.title => a.title.compareTo(b.title),
          BookShelfContentSort.original => 0,
        };
        return order != 0 ? order : a.title.compareTo(b.title);
      });
    }
    return _shelfBooks = result;
  }

  List<Novel> _filteredBooks(LocalLibraryPreferences? organization) {
    if (organization == null) return const [];
    final query = _search.text;
    if (_visibleBooks != null && _visibleQuery == query) return _visibleBooks!;
    _visibleQuery = query;
    final addedTimes = <int, int>{};
    final readTimes = <int, int>{};
    // A combined volume may derive its import date from hundreds of originals.
    // Each sort key is read at most once, even when many comparisons tie.
    int addedAt(int id) => addedTimes[id] ??= widget.books.importedAt(id);
    int readAt(int id) =>
        readTimes[id] ??= widget.state.positionFor(id)?.updatedAt ?? 0;
    return _visibleBooks = organization
        .filter(
          _localMembership(),
          query: query,
          addedAt: addedAt,
          readAt: readAt,
          seriesKeyFor: (id) {
            final book = widget.books.book(id);
            return book == null
                ? null
                : BookDynamicCategories.seriesKey(book, widget.books);
          },
        )
        .where(
          (book) => switch (organization.readingFilter) {
            'unread' => !widget.state.hasRead(book.id),
            'reading' =>
              widget.state.hasRead(book.id) &&
                  !widget.state.finishedReading(book),
            'finished' => widget.state.finishedReading(book),
            _ => true,
          },
        )
        .where(
          (book) => _contentFilter(organization).matches(
            comicLibraryResolved(
              book.id,
              organization: organization,
              cache: _comicProfiles,
            ),
          ),
        )
        .toList(growable: false);
  }

  ComicContentFilter _contentFilter(LocalLibraryPreferences organization) =>
      ComicContentFilter.parse(organization.contentFilter);

  /// Resolves the auto profiles needed by the active content filter. Results
  /// arrive through [ComicProfileCache] listeners, which invalidate the
  /// cached list and rebuild once; nothing is scanned inside `build()`.
  void _primeComicProfiles(
    LocalLibraryPreferences organization,
    ComicContentFilter filter,
  ) {
    final cache = _comicProfiles;
    if (cache == null || filter == ComicContentFilter.all) return;
    for (final book in _localMembership()) {
      if (organization.comicModeOverride(book.id) != ComicModeOverride.auto) {
        continue;
      }
      // peek() is a no-op for cached and in-flight ids, so repeated builds
      // never start duplicate scans.
      cache.peek(book.id);
    }
  }

  Widget _comicBadge(Novel book, {bool listen = true, bool shelf = false}) =>
      ComicLibraryBadge(
        bookId: book.id,
        organization: _organization!,
        cache: _comicProfiles,
        listen: listen,
        shelf: shelf,
      );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller.refresh = _reload;
    _controller.search = widget.onSearch ?? _toggleSearch;
    _controller.importBooks = _openImport;
    _controller.organizeBooks = _openBatch;
    _importer.addListener(_importChanged);
    _importing = _importer.busy;
    _importProgress = _importer.progress;
    _error = _importer.error;
    // Keep data invalidation cheap even while this retained tab is offstage.
    // Import progress, keyboard and viewport changes reuse the ordered books.
    _bookChanges.addListener(_invalidateBooks);
    _load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!widget.showcase && state == AppLifecycleState.resumed && mounted) {
      _importer.scanOnEntry(context, resumed: true);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final current = ModalRoute.isCurrentOf(context);
    final scanActive =
        !widget.showcase &&
        current != false &&
        TickerMode.valuesOf(context).enabled;
    if (scanActive && !_scanActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _importer.scanOnEntry(context);
      });
    }
    _scanActive = scanActive;
    if (current == true && _routeCurrent == false) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.isCurrentOf(context) == true) _reload();
      });
    }
    _routeCurrent = current;
  }

  void _toggleSearch() {
    setState(() {
      _searchOpen = !_searchOpen;
      if (!_searchOpen) {
        _searchFocus.unfocus();
        _search.clear();
      }
    });
    if (_searchOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _searchOpen &&
            _searchFocus.canRequestFocus &&
            ModalRoute.isCurrentOf(context) != false) {
          _searchFocus.requestFocus();
        }
      });
    }
  }

  Future<void> _openImport() async {
    _searchFocus.unfocus();
    await _importer.openImportPage(context, sync: _sync);
    if (mounted) _reload();
  }

  void _openBatch() {
    _searchFocus.unfocus();
    unawaited(
      openLocalBookBatch(
        context,
        books: widget.books,
        library: widget.state,
        documents: widget.documents,
      ),
    );
  }

  void _importChanged() {
    if (!mounted) return;
    setState(() {
      _importing = _importer.busy;
      _importProgress = _importer.progress;
      _error = _importer.error;
    });
    _controller
      ..importing = _importing
      ..importBooks = _importing ? null : _openImport
      ..changed();
  }

  Future<void> _load() async {
    try {
      // LibraryState already owns the restored preferences. Publish the
      // book list on the first build, before sync services do any work.
      final organization = widget.state.organization;
      if (_organization != organization) {
        _organization?.removeListener(_invalidateBooks);
        organization.addListener(_invalidateBooks);
      }
      if (_comicProfiles == null) {
        final cache = ComicProfileCache(widget.books);
        cache.addListener(_invalidateBooks);
        _comicProfiles = cache;
      }
      _organization = organization;
      _viewChanges = Listenable.merge([
        _bookChanges,
        organization,
        _comicProfiles!,
      ]);
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final sync = BookSync(
        books: widget.books,
        state: widget.state,
        preferences: prefs,
        documents: _documents,
        organization: organization,
        cloudSources: _cloudSources,
      );
      setState(() => _sync = sync);
      _controller.changed();
      await Future.wait([sync.load(), _cloudSources.load()]);
    } catch (_) {
      if (mounted) setState(() => _error = '本地书库设置读取失败，请重试');
    }
  }

  void _reload() {
    try {
      _organization?.refresh();
      if (mounted) setState(() {});
    } catch (_) {
      if (mounted) setState(() => _error = '本地分类读取失败，请重试');
    }
  }

  Future<void> _save(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (mounted) {
        showNovelFeedback(
          context,
          e is FormatException ? e.message : '设置保存失败，请重试',
        );
      }
    }
  }

  Future<void> _volumes(Novel book, {bool suggested = false}) async {
    final result = await pushNovelPage<LocalSeriesEditResult>(
      context,
      LocalSeriesEditor(
        book: book,
        books: widget.books,
        library: widget.state,
        suggested: suggested,
      ),
      reduceMotion: widget.state.reduceMotion,
    );
    if (!mounted || result == null) return;
    _organization?.refresh();
    showNovelFeedback(
      context,
      result.dissolved
          ? '已恢复为独立书籍'
          : '已保存《${widget.books.book(result.bookId!)!.title}》的分卷',
    );
  }

  Future<void> _remove(Novel book) async {
    await _save(() async {
      await chooseLocalBookRemoval(
        context,
        book: book,
        books: widget.books,
        library: widget.state,
      );
    });
  }

  Future<void> _bookMenu(Novel book) async {
    final organization = _organization!;
    final currentCategory = organization.groupOf(book.id);
    final seriesLabel = widget.books.seriesFor(book.id) == null
        ? '合并分卷'
        : '管理分卷';
    final value = await showJellySheet<String>(
      context: context,
      reduceMotion: widget.state.reduceMotion,
      builder: (sheet) {
        Widget action(
          String value,
          String label,
          IconData icon, {
          bool destructive = false,
        }) {
          final color = destructive ? Theme.of(sheet).colorScheme.error : null;
          return GlassTextButton(
            key: ValueKey('local-book-action-$value'),
            onPressed: () => Navigator.pop(sheet, value),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                ArchiveIcon(icon, size: 18, color: color),
                const SizedBox(width: 8),
                Flexible(
                  child: AppText(label, style: TextStyle(color: color)),
                ),
              ],
            ),
          );
        }

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ArchiveSection(title: book.title, code: 'LOCAL / ORGANIZE'),
              GlassChoiceGroup<String>(
                name: 'local-book-category',
                label: '移至分类',
                value: currentCategory,
                options: {
                  LocalLibraryPreferences.unfiled: '未分类',
                  ...organization.groups,
                },
                leading: (category) => ArchiveIcon(
                  category == currentCategory
                      ? CupertinoIcons.check_mark
                      : CupertinoIcons.folder,
                  size: 16,
                ),
                onChanged: (category) => Navigator.pop(sheet, category),
              ),
              const SizedBox(height: 20),
              Divider(height: 1, color: Theme.of(sheet).dividerColor),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: action(
                      '_series',
                      seriesLabel,
                      CupertinoIcons.rectangle_stack,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: action(
                      '_batch',
                      '批量选择',
                      CupertinoIcons.checkmark_circle,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              action(
                '_delete',
                '移除书籍',
                CupertinoIcons.trash,
                destructive: true,
              ),
            ],
          ),
        );
      },
    );
    if (!mounted || value == null) return;
    if (value == '_series') {
      await _volumes(book);
    } else if (value == '_delete') {
      await _remove(book);
    } else if (value == '_batch') {
      await openLocalBookBatch(
        context,
        books: widget.books,
        library: widget.state,
        selected: {book.id},
      );
    } else {
      await _save(() => organization.assign(book.id, value));
    }
  }

  Future<void> _categories() => showBookCategories(
    context,
    _organization!,
    books: widget.books.books.where(
      (book) => widget.state.localBookVisible(book.id),
    ),
    localBooks: widget.books,
    reduceMotion: widget.state.reduceMotion,
  );

  Future<void> _display({
    BookCollectionViewTarget target = BookCollectionViewTarget.all,
  }) async {
    final organization = _organization!;
    final layout = await showJellySheet<bool>(
      context: context,
      reduceMotion: widget.state.reduceMotion,
      heightFactor: .82,
      builder: (_) => AnimatedBuilder(
        animation: Listenable.merge([organization, _gridViewport]),
        builder: (context, _) => SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: BookCollectionViewOptions(
            target: target,
            standaloneShelf: true,
            mode: organization.viewMode.hasShelf
                ? BookCollectionMode.shelfList
                : organization.viewMode,
            onModeChanged: (mode) =>
                _save(() => organization.setViewMode(mode)),
            showProgressBar: organization.showProgressBar,
            showSeries: organization.showSeries,
            progressDisplay: organization.progressDisplay,
            onShowProgressBarChanged: (value) =>
                _save(() => organization.setShowProgressBar(value)),
            onShowSeriesChanged: (value) =>
                _save(() => organization.setShowSeries(value)),
            onProgressDisplayChanged: (value) =>
                _save(() => organization.setProgressDisplay(value)),
            gridDensity: organization.gridDensity,
            shelfPreferences: organization.shelfPreferences,
            shelfContent: organization.shelfContent,
            shelfCategoryOptions: _shelfCategoryOptions(organization),
            shelfSortOptions: const {
              BookShelfContentSort.original: '原始顺序',
              BookShelfContentSort.recentRead: '最近阅读',
              BookShelfContentSort.recentAdded: '最近导入',
              BookShelfContentSort.title: '书名',
            },
            shelfContentHint: '书架只展示书籍；导入与批量整理请前往本地。',
            reduceMotion: widget.state.reduceMotion,
            onShelfPreferencesChanged: (preferences) =>
                _save(() => organization.setShelfPreferences(preferences)),
            gridViewport: _gridViewport.value,
            onGridDensityChanged: (density) =>
                _save(() => organization.setGridDensity(density)),
            onShowLayoutOptions: target == BookCollectionViewTarget.all
                ? null
                : () => Navigator.pop(context, true),
          ),
        ),
      ),
    );
    if (mounted && layout == true) await _display();
  }

  Future<void> _shelfFilters() => showJellySheet<void>(
    context: context,
    reduceMotion: widget.state.reduceMotion,
    heightFactor: .82,
    builder: (_) => AnimatedBuilder(
      animation: _organization!,
      builder: (context, _) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            BookShelfContentOptions(
              value: _organization!.shelfContent,
              categoryOptions: _shelfCategoryOptions(_organization!),
              sortOptions: const {
                BookShelfContentSort.original: '原始顺序',
                BookShelfContentSort.recentRead: '最近阅读',
                BookShelfContentSort.recentAdded: '最近导入',
                BookShelfContentSort.title: '书名',
              },
              reduceMotion: widget.state.reduceMotion,
              onChanged: (value) =>
                  _save(() => _organization!.setShelfContent(value)),
            ),
            const SizedBox(height: 12),
            Divider(height: 1, color: Theme.of(context).dividerColor),
            const SizedBox(height: 8),
            GlassChoiceGroup<String>(
              name: 'local-content-filter',
              label: '内容类型',
              value: _contentFilter(_organization!).value,
              options: const {'all': '全部', 'comic': '漫画', 'novel': '小说'},
              onChanged: (value) =>
                  _save(() => _organization!.setContentFilter(value)),
            ),
          ],
        ),
      ),
    ),
  );

  Future<void> _chooseShelfCategory() async {
    final organization = _organization!;
    final category = await chooseBookCollectionRegionCategory(
      context,
      options: _shelfCategoryOptions(organization),
      selected: organization.shelfContent.followCollection
          ? organization.selected
          : _shelfCategory(organization),
      reduceMotion: widget.state.reduceMotion,
      chooseCustomCategory: (sheet) => chooseBookCategory(
        sheet,
        organization,
        selected: _shelfCategory(organization),
        reduceMotion: widget.state.reduceMotion,
      ),
    );
    if (category != null && mounted) {
      await _save(
        () => organization.setShelfContent(
          organization.shelfContent.copyWith(
            followCollection: false,
            category: category,
          ),
        ),
      );
    }
  }

  Widget _collectionToolbar(LocalLibraryPreferences? organization, int count) {
    final category = organization == null
        ? '全部书籍'
        : _shelfCategoryOptions(organization)[organization.selected] ??
              organization.nameOf(organization.selected);
    return LibraryToolbar(
      categoryKey: const ValueKey('local-category'),
      optionsKey: const ValueKey('local-filter'),
      viewKey: const ValueKey('local-display'),
      category: category,
      count: count,
      loading: organization == null,
      activeFilters:
          (organization?.readingFilter == 'all' ? 0 : 1) +
          (organization != null &&
                  _contentFilter(organization) != ComicContentFilter.all
              ? 1
              : 0),
      onCategory: organization == null ? null : _categories,
      onOptions: organization == null ? null : _filters,
      onView: organization == null ? null : () => _display(),
    );
  }

  Widget _searchField() => AnimatedOptionSection(
    expanded: _searchOpen,
    child: Padding(
      padding: const EdgeInsets.only(top: 14),
      child: AppSearchField(
        controller: _search,
        focusNode: _searchFocus,
        hint: '搜索本地书名、作者',
        onChanged: (_) => setState(() {}),
      ),
    ),
  );

  Widget _shelfToolbar(LocalLibraryPreferences organization, int count) =>
      BookCollectionRegionToolbar(
        key: const ValueKey('local-shelf-region-heading'),
        title: '立体书架',
        category:
            _shelfCategoryOptions(
              organization,
            )[organization.shelfContent.followCollection
                ? organization.selected
                : _shelfCategory(organization)] ??
            organization.nameOf(organization.selected),
        count: count,
        categoryKey: const ValueKey('local-shelf-category'),
        filterKey: const ValueKey('local-shelf-filter'),
        viewKey: const ValueKey('local-shelf-display'),
        onCategory: _chooseShelfCategory,
        onFilter: _shelfFilters,
        onView: () => _display(),
      );

  Future<void> _filters() async {
    final organization = _organization!;
    await showJellySheet<void>(
      context: context,
      reduceMotion: widget.state.reduceMotion,
      heightFactor: .72,
      builder: (_) => AnimatedBuilder(
        animation: organization,
        builder: (_, _) => LibraryViewOptions(
          showView: false,
          shelf: organization.viewMode.hasShelf,
          reading: organization.readingFilter,
          sort: organization.sort.name,
          onView: (v) => _save(
            () => organization.setView(
              v ? LocalLibraryView.shelf : LocalLibraryView.list,
            ),
          ),
          onReading: (v) => _save(() => organization.setReadingFilter(v)),
          content: _contentFilter(organization).value,
          onContent: (v) => _save(() => organization.setContentFilter(v)),
          onSort: (v) => _save(
            () => organization.setSort(LocalLibrarySort.values.byName(v)),
          ),
        ),
      ),
    );
  }

  void _open(Novel book, Object tag) {
    if (widget.onOpenWithCover case final open?) {
      open(context, book, tag);
    } else {
      widget.onOpen(context, book);
    }
  }

  String _gridProgress(Novel book) => widget.state.readingProgressLabel(
    book,
    pages: _organization?.progressDisplay == BookProgressDisplay.pages,
  );

  double? _progressValue(Novel book) => _organization?.showProgressBar == false
      ? null
      : widget.state.readingFractionForNovel(book);

  String? _seriesLabel(Novel book) {
    if (_organization?.showSeries == false) return null;
    final name = widget.books.seriesName(book.id);
    return name == null || name.isEmpty ? null : '系列 · $name';
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller
      ..importBooks = null
      ..organizeBooks = null
      ..search = null
      ..refresh = null;
    if (widget.controller == null) _controller.dispose();
    _sync?.dispose();
    _importer.removeListener(_importChanged);
    _importer.dispose();
    _bookChanges.removeListener(_invalidateBooks);
    _organization?.removeListener(_invalidateBooks);
    _comicProfiles?.removeListener(_invalidateBooks);
    _comicProfiles?.dispose();
    if (widget.cloudSettings == null) _cloudSources.dispose();
    _search.dispose();
    _gridViewport.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  int? _lastRandomId;
  final _random = Random();

  void _readNow(Novel book) {
    final repository = widget.repository;
    if (repository == null) return;
    unawaited(
      pushNovelPage<void>(
        context,
        ReaderLoaderPage(
          novel: book,
          state: widget.state,
          repository: repository,
        ),
        reduceMotion: widget.state.reduceMotion,
        slot: ('reader-entry', book.id),
      ),
    );
  }

  void _randomRead() {
    final members = _localMembership();
    if (members.isEmpty) {
      showNovelFeedback(context, '暂无可读书籍，请先到本地导入');
      return;
    }
    final candidates = members.length > 1
        ? members.where((book) => book.id != _lastRandomId).toList()
        : members;
    final book = candidates[_random.nextInt(candidates.length)];
    _lastRandomId = book.id;
    _readNow(book);
  }

  String _recentProgress(Novel book) {
    final timestamp = widget.state.lastReadAt(book.id);
    if (timestamp <= 0) return _gridProgress(book);
    final date = DateTime.fromMillisecondsSinceEpoch(timestamp);
    String pad(int value) => value.toString().padLeft(2, '0');
    return '${_gridProgress(book)} · ${date.year}-${pad(date.month)}-${pad(date.day)} ${pad(date.hour)}:${pad(date.minute)}';
  }

  (Novel, int, ComicReaderPreferences, ComicModeOverride)? _warmRequest;

  void _warmRecentComic(Novel? book) {
    final store = widget.books;
    final state = widget.state;
    if (book == null) {
      _warmRequest = null;
      return;
    }
    final prefs = state.organization.comicReaderPreferences;
    final mode = state.organization.comicModeOverride(book.id);
    if (mode == ComicModeOverride.auto &&
        !book.prePaginated &&
        store.cachedComicDecision(
              book.id,
              state.organization.comicThresholds,
            ) !=
            true) {
      _warmRequest = null;
      return;
    }
    final key = (book, state.lastReadAt(book.id), prefs, mode);
    if (key == _warmRequest) return;
    _warmRequest = key;
    if (mode == ComicModeOverride.novel) return;
    final position = state.positionFor(book.id);
    if (position == null) return;
    final index = state.chapterForPosition(book, position);
    if (index == null || index < 0 || index >= book.chapters.length) return;
    bool current() =>
        mounted &&
        _warmRequest == key &&
        identical(store, widget.books) &&
        identical(book, store.book(book.id));
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!current()) return;
      final route = ModalRoute.of(context);
      bool visible() => current() && route?.isCurrent != false;
      if (!visible()) {
        _warmRequest = null;
        return;
      }
      try {
        // Only read an existing index. Never scan chapter bodies on the shelf.
        final pages = await store.warmComicChapter(book, index);
        if (!visible() || pages == null || pages.isEmpty) return;
        final paragraph = position.paragraphIndex ?? 0;
        final target = pages.firstWhere(
          (p) => p.paragraph >= paragraph,
          orElse: () => pages.last,
        );
        if (!mounted || !current()) return;
        final viewport = MediaQuery.sizeOf(context);
        final width = viewport.width * MediaQuery.devicePixelRatioOf(context);
        final split =
            prefs.mode != ComicReadingMode.verticalScroll &&
            prefs.spreadMode != ComicSpreadMode.fit;
        await ReaderIllustrationCache.shared.prefetch(
          [target.url],
          context: context,
          available: viewport,
          current: visible,
          comicWidth: (size) => comicDecodeWidth(
            size,
            width,
            fraction: split && isComicWideSpread(size) ? .5 : 1,
            detail: false,
          ),
        );
      } catch (_) {
        // Speculative reads must not replace the reader's normal error/retry UI.
      }
    });
  }

  Widget _readingEntries() {
    final members = {for (final book in _localMembership()) book.id: book};
    final recent = widget.state.readingHistoryIds
        .where(members.containsKey)
        .take(3)
        .map((id) => members[id]!)
        .toList();
    _warmRecentComic(recent.firstOrNull);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            GlassTextButton(
              key: const ValueKey('shelf-random-read'),
              onPressed: widget.repository == null || members.isEmpty
                  ? null
                  : _randomRead,
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ArchiveIcon.symbol(ArchiveSymbol.randomRead, size: 20),
                  SizedBox(width: 8),
                  AppText('随机阅读'),
                ],
              ),
            ),
            if (widget.repository != null)
              GlassTextButton(
                key: const ValueKey('shelf-recent-read'),
                onPressed: () => openReadingHistory(
                  context,
                  widget.state,
                  widget.repository!,
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ArchiveIcon.symbol(ArchiveSymbol.recentRead, size: 20),
                    SizedBox(width: 8),
                    AppText('最近阅读'),
                  ],
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        if (recent.isEmpty)
          const Padding(
            padding: EdgeInsets.only(bottom: 20),
            child: AppText('还没有阅读记录，从书架挑一本开始吧。'),
          ),
        for (final book in recent)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: NovelRow(
              key: ValueKey('shelf-recent-${book.id}'),
              novel: book,
              progress: _recentProgress(book),
              progressValue: _progressValue(book),
              comicBadge: _organization == null ? null : _comicBadge(book),
              onTap: () => _readNow(book),
            ),
          ),
        const Divider(height: 24),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final organization = _organization;
    final body = GlassHeaderLayout(
      showHeader: widget.showHeader,
      header: widget._buildHeader(context, _controller),
      body: CompactMainPageControls(
        enabled: widget.compactMainPageControls,
        child: Column(
          children: [
            if (_importer.hasStatus)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  24,
                  MediaQuery.paddingOf(context).top +
                      FrostedHeader.toolbarHeight +
                      12,
                  24,
                  8,
                ),
                child: LocalImportStatus(importer: _importer),
              ),
            Expanded(
              child: ActiveListenableBuilder(
                listenable: _viewChanges ?? _bookChanges,
                builder: (context) {
                  final contentFilter = organization == null
                      ? ComicContentFilter.all
                      : _contentFilter(organization);
                  if (organization != null) {
                    _primeComicProfiles(organization, contentFilter);
                  }
                  final books = _filteredBooks(organization);
                  final featured = organization?.viewMode.hasShelf == true
                      ? _featuredBooks(organization, books)
                      : const <Novel>[];
                  final shelf =
                      organization?.showsShelf(featured.length) == true;
                  final shelfMode = organization?.viewMode.hasShelf == true;
                  final grid =
                      !shelfMode && organization?.viewMode.isGrid == true;
                  final independent =
                      organization?.viewMode.hasShelf == true &&
                      organization?.shelfContent.followCollection == false;
                  // Both pages reuse the same exclusive list, shelf and grid layouts.
                  final rows = books;
                  return LoadedContentSequence(
                    generation: (
                      organization?.selected,
                      organization?.readingFilter,
                      organization?.contentFilter,
                      organization?.comicThresholds,
                      organization?.sort,
                      organization?.shelfContent.record,
                      _search.text,
                      shelf,
                      grid,
                    ),
                    child: CustomScrollView(
                      key: PageStorageKey(
                        widget.showcase ? 'showcase-library' : 'local-library',
                      ),
                      clipBehavior: LibraryReflowScope.clipOf(context),
                      cacheExtent: BookCollectionLayout.cacheExtentFor(
                        MediaQuery.sizeOf(context).width - 48,
                        base: 250,
                        grid: grid,
                      ),
                      slivers: [
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            24,
                            _importer.hasStatus
                                ? 12
                                : MediaQuery.paddingOf(context).top +
                                      FrostedHeader.toolbarHeight +
                                      20,
                            24,
                            14,
                          ),
                          sliver: SliverToBoxAdapter(
                            // SliverToBoxAdapter does not retain its child's picture
                            // like SliverList does. Keep the toolbar/labels out of the
                            // scroll repaint path; glass still resolves its transform
                            // and live backdrop when the retained layers composite.
                            child: _localToolbarPaint(
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (widget.showcase) _readingEntries(),
                                  if (shelfMode)
                                    _shelfToolbar(
                                      organization!,
                                      featured.length,
                                    )
                                  else ...[
                                    _collectionToolbar(
                                      organization,
                                      books.length,
                                    ),
                                    _searchField(),
                                  ],
                                  const SizedBox(height: 14),
                                  if (widget.books.books.isEmpty &&
                                      organization != null) ...[
                                    AppText(
                                      widget.showcase
                                          ? '书架还空着，请到本地页面导入书籍。'
                                          : '还没有本地书籍，点击右上角导入按钮添加。',
                                      style: TextStyle(height: 1.7),
                                    ),
                                  ],
                                  if (organization == null)
                                    BookCollectionSkeleton(
                                      rows: 2,
                                      grid: grid,
                                      gridDensity:
                                          organization?.gridDensity ??
                                          const BookGridDensity.auto(),
                                      label: _importProgress == null
                                          ? '正在整理本地书库'
                                          : '正在导入 ${_importProgress!.$1} / ${_importProgress!.$2} 本',
                                    ),
                                  if ((_error ?? widget.books.seriesError) !=
                                      null) ...[
                                    AppText(
                                      (_error ?? widget.books.seriesError)!,
                                      style: TextStyle(
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.error,
                                      ),
                                    ),
                                    if (organization == null)
                                      GlassTextButton(
                                        onPressed: _load,
                                        child: const AppText('重试'),
                                      ),
                                  ],
                                  if (organization != null &&
                                      books.isEmpty &&
                                      widget.books.books.isNotEmpty &&
                                      !shelfMode)
                                    const Padding(
                                      padding: EdgeInsets.symmetric(
                                        vertical: 24,
                                      ),
                                      child: AppText('没有符合条件的书籍，换个分类或关键词试试。'),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        if (shelfMode && featured.isEmpty)
                          const SliverPadding(
                            padding: EdgeInsets.fromLTRB(24, 0, 24, 20),
                            sliver: SliverToBoxAdapter(
                              child: AppText('立体书架暂无符合条件的书籍'),
                            ),
                          ),
                        if (shelfMode && featured.isNotEmpty && !shelf)
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
                            sliver: SliverToBoxAdapter(
                              child: AppText(
                                '当前范围共 ${featured.length} 本，达到 ${organization!.shelfPreferences.minimumBooks} 本时显示立体书架。',
                                style: const TextStyle(fontSize: 13),
                              ),
                            ),
                          ),
                        if (shelf)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                              ),
                              child: ArchiveFileCarousel(
                                key: ValueKey((
                                  'local-shelf',
                                  independent
                                      ? organization!.shelfContent.record
                                      : (
                                          organization!.selected,
                                          organization.readingFilter,
                                          organization.sort,
                                          _search.text,
                                        ),
                                  independent
                                      ? _shelfCategory(organization)
                                      : null,
                                )),
                                books: featured
                                    .take(
                                      organization.shelfPreferences
                                          .featuredCount(featured.length),
                                    )
                                    .toList(),
                                repeatFill: organization
                                    .shelfPreferences
                                    .shouldRepeatFill,
                                library: widget.state,
                                showProgressBar: organization.showProgressBar,
                                seriesLabel: _seriesLabel,
                                badgeBuilder: (book) =>
                                    _comicBadge(book, shelf: true),
                                entry: widget.showcase
                                    ? ReadingEntry.shelf
                                    : ReadingEntry.local,
                                reduceMotion: widget.state.reduceMotion,
                                animateEntrance: false,
                                onOpen: _open,
                              ),
                            ),
                          ),
                        if (!shelfMode)
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            sliver: BookCollectionSliver(
                              shareRowGlass: !grid,
                              grid: grid,
                              gridShowSeries: organization?.showSeries ?? true,
                              gridShowProgressBar:
                                  organization?.showProgressBar ?? true,
                              gridDensity:
                                  organization?.gridDensity ??
                                  const BookGridDensity.auto(),
                              gridBottomInset: widget.showHeader
                                  ? MediaQuery.paddingOf(context).bottom + 32
                                  : DockLayout.scrollPaddingOf(context),
                              onGridViewport: (v) => _gridViewport.value = v,
                              itemCount: rows.length,
                              itemBuilder: (context, index) {
                                final book = rows[index],
                                    tag = ValueKey(
                                      'local-cover-${rows[index].id}',
                                    );
                                return LoadedContentItem(
                                  key: ValueKey(book.id),
                                  index: index,
                                  placeholder: grid
                                      ? const BookGridSkeleton()
                                      : const BookRowSkeleton(),
                                  child: grid
                                      ? BookGridTile(
                                          key: ValueKey(
                                            'local-grid-book-${book.id}',
                                          ),
                                          book: book,
                                          coverHeroTag: tag,
                                          onTap: () => _open(book, tag),
                                          progress: _gridProgress(book),
                                          progressValue: _progressValue(book),
                                          seriesLabel: _seriesLabel(book),
                                          comicBadge: _comicBadge(book),
                                          trailing: widget.showcase
                                              ? const SizedBox.shrink()
                                              : GlassIconButton.custom(
                                                  label: '整理 ${book.title}',
                                                  onPressed: () =>
                                                      _bookMenu(book),
                                                  liveGlass: false,
                                                  transparent: true,
                                                  child: const ArchiveIcon(
                                                    CupertinoIcons.ellipsis,
                                                    size: 18,
                                                  ),
                                                ),
                                        )
                                      : NovelRow(
                                          novel: book,
                                          progress: _gridProgress(book),
                                          progressValue: _progressValue(book),
                                          seriesLabel: _seriesLabel(book),
                                          comicBadge: _comicBadge(book),
                                          coverHeroTag: tag,
                                          onTap: () => _open(book, tag),
                                          trailing: widget.showcase
                                              ? null
                                              : GlassIconButton(
                                                  icon: CupertinoIcons.ellipsis,
                                                  label: '整理 ${book.title}',
                                                  onPressed: () =>
                                                      _bookMenu(book),
                                                  liveGlass:
                                                      _localRowGlassAction,
                                                ),
                                        ),
                                );
                              },
                            ),
                          ),
                        SliverToBoxAdapter(
                          child: SizedBox(
                            height: widget.showHeader
                                ? MediaQuery.paddingOf(context).bottom + 32
                                : DockLayout.scrollPaddingOf(context),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    return widget.showHeader ? Scaffold(body: Atmosphere(child: body)) : body;
  }
}
