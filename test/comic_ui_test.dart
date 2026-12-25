import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wenku8_flutter/archive_wave.dart';
import 'package:wenku8_flutter/catalog.dart';
import 'package:wenku8_flutter/comic_detection.dart';
import 'package:wenku8_flutter/comic_image_enhancements.dart';
import 'package:wenku8_flutter/comic_reader_view.dart';
import 'package:wenku8_flutter/comic_ui.dart';
import 'package:wenku8_flutter/library_state.dart';
import 'package:wenku8_flutter/local_books.dart';
import 'package:wenku8_flutter/local_library_page.dart';
import 'package:wenku8_flutter/local_library_preferences.dart';
import 'package:wenku8_flutter/offline_cache.dart';
import 'package:wenku8_flutter/offline_repository.dart';
import 'package:wenku8_flutter/pages.dart';
import 'package:wenku8_flutter/reader_catalogue.dart';
import 'package:wenku8_flutter/reader_illustrations.dart';
import 'package:wenku8_flutter/reader_sheet_motion.dart';
import 'package:wenku8_flutter/reader_spine_turn.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

Uint8List _zip(Map<String, List<int>> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

typedef _Doc = ({String href, String body});

Uint8List _epub({
  required String title,
  required List<_Doc> docs,
  Map<String, List<int>> images = const {},
  String? renditionLayout,
}) {
  final files = <String, List<int>>{
    'META-INF/container.xml': utf8.encode(
      '<?xml version="1.0"?><container version="1.0" '
      'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
      '<rootfiles><rootfile full-path="OEBPS/content.opf" '
      'media-type="application/oebps-package+xml"/></rootfiles></container>',
    ),
  };
  final manifest = StringBuffer();
  final spine = StringBuffer();
  for (var i = 0; i < docs.length; i++) {
    manifest.writeln(
      '<item id="d$i" href="${docs[i].href}" '
      'media-type="application/xhtml+xml"/>',
    );
    spine.writeln('<itemref idref="d$i"/>');
    files['OEBPS/${docs[i].href}'] = utf8.encode(
      '<?xml version="1.0" encoding="utf-8"?><html '
      'xmlns="http://www.w3.org/1999/xhtml"><head><title></title></head>'
      '<body>${docs[i].body}</body></html>',
    );
  }
  var imageIndex = 0;
  for (final entry in images.entries) {
    manifest.writeln(
      '<item id="img${imageIndex++}" href="${entry.key}" '
      'media-type="image/png"/>',
    );
    files['OEBPS/${entry.key}'] = entry.value;
  }
  final metadata = renditionLayout == null
      ? ''
      : '<meta property="rendition:layout">$renditionLayout</meta>';
  files['OEBPS/content.opf'] = utf8.encode(
    '<?xml version="1.0" encoding="utf-8"?><package '
    'xmlns="http://www.idpf.org/2007/opf" version="3.0" '
    'unique-identifier="id"><metadata '
    'xmlns:dc="http://purl.org/dc/elements/1.1/">'
    '<dc:identifier id="id">t</dc:identifier><dc:title>$title</dc:title>'
    '<dc:creator>测试作者</dc:creator>$metadata</metadata>'
    '<manifest>$manifest</manifest><spine>$spine</spine></package>',
  );
  return _zip(files);
}

/// Fixed-layout page-per-image comic (auto-detected as comic).
Uint8List _comicEpub({int pages = 3}) {
  final images = <String, List<int>>{};
  final docs = <_Doc>[];
  for (var i = 1; i <= pages; i++) {
    images['images/p$i.png'] = _png;
    docs.add((
      href: 'p$i.xhtml',
      body: '<div><img src="images/p$i.png"/></div>',
    ));
  }
  return _epub(
    title: '固定版式漫画',
    docs: docs,
    images: images,
    renditionLayout: 'pre-paginated',
  );
}

class _MemoryBooks extends LocalBookStore {
  _MemoryBooks(this._items)
    : super(Directory('.tmp/verification/comic-ui-unused'));

  final List<Novel> _items;

  @override
  List<Novel> get books => _items;

  @override
  List<Novel> get originals => _items;

  @override
  Novel? book(int id) => _items.where((book) => book.id == id).firstOrNull;

  @override
  bool contains(int id) => book(id) != null;
}

Novel _chapterBook(int id, String title) => Novel(
  id: id,
  title: title,
  author: '作者$id',
  genre: '',
  summary: '',
  colors: const [Color(0xFF202020), Color(0xFF333333)],
  chapters: const [NovelChapter('第 1 章', '', id: 0)],
);

class _FixedCache extends ComicProfileCache {
  _FixedCache(super.books, this._profiles);

  final Map<int, ComicProfile?> _profiles;

  @override
  ComicProfile? peek(int id) => _profiles[id];
}

/// Lets pending preference writes reach the mock store before a sheet pop
/// triggers a reload from the stored record.
Future<void> _settleWrites(WidgetTester tester, SharedPreferences prefs) async {
  for (var i = 0; i < 50; i++) {
    final stored = prefs.getString(LocalLibraryPreferences.key) ?? '';
    if (stored.contains('"contentFilter":"comic"')) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('directoryVolumes folds consecutive page rows and keeps the rest', () {
    final book = Novel(
      id: 1,
      title: '分卷漫画',
      author: '作者',
      genre: '',
      summary: '',
      colors: const [],
      chapters: [
        NovelChapter('封面', '', id: 1, volumeId: 1, volumeTitle: '第一卷'),
        for (var i = 1; i <= 45; i++)
          NovelChapter(
            '第 $i 页',
            '',
            id: 100 + i,
            volumeId: 1,
            volumeTitle: '第一卷',
          ),
        const NovelChapter('后记', '', id: 200, volumeId: 1, volumeTitle: '第一卷'),
        const NovelChapter('第二卷', '', id: 201, volumeId: 2, volumeTitle: '第二卷'),
        const NovelChapter(
          'Page 1',
          '',
          id: 301,
          volumeId: 2,
          volumeTitle: '第二卷',
        ),
        const NovelChapter(
          'Page 2',
          '',
          id: 302,
          volumeId: 2,
          volumeTitle: '第二卷',
        ),
        const NovelChapter('短篇', '', id: 303, volumeId: 2, volumeTitle: '第二卷'),
      ],
    );
    final groups = book.directoryVolumes;
    final pageGroups = groups
        .where((group) => group.firstPage != null)
        .toList(growable: false);
    expect(pageGroups.map((group) => group.title), [
      '第一卷 · 第 1–20 页',
      '第一卷 · 第 21–40 页',
      '第一卷 · 第 41–45 页',
    ]);
    expect(pageGroups.map((group) => group.firstPage), [1, 21, 41]);
    expect(pageGroups.map((group) => group.length), [20, 20, 5]);
    // Runs shorter than 20 pages and real headings stay as authored rows.
    final other = groups
        .where((group) => group.firstPage == null)
        .toList(growable: false);
    expect(other.map((group) => group.title), ['第一卷', '第一卷', '第二卷']);
    expect(other.map((group) => (group.start, group.end)), [
      (0, 1),
      (46, 47),
      (47, 51),
    ]);
    expect(book.directory[47].title, '第二卷');
    expect(book.directory[50].title, '短篇');
    expect(book.directory[1].chapter, 1);
    expect(book.directoryIndexFor(25), 25);
  });

  testWidgets(
    'reader catalogue searches folded page groups and shows the page unit',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final book = Novel(
        id: 2,
        title: '分页漫画',
        author: '作者',
        genre: '',
        summary: '',
        colors: const [],
        chapters: [
          for (var i = 1; i <= 25; i++)
            NovelChapter('第 $i 页', '', id: i, volumeId: 1),
        ],
      );
      int? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    picked = await showModalBottomSheet<int>(
                      context: context,
                      builder: (_) =>
                          ReaderCatalogue(novel: book, currentChapter: 0),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('第 1–20 页'), findsOneWidget);
      expect(find.text('20 页'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('reader-catalogue-search-toggle')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('reader-chapter-search')),
        '22',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('reader-chapter-21')));
      await tester.pumpAndSettle();
      expect(picked, 21);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('settings comic thresholds edit, persist and reset', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final state = LibraryState(prefs);
    addTearDown(state.dispose);
    final organization = state.organization;

    await tester.pumpWidget(MaterialApp(home: SettingsPage(state: state)));
    final entry = find.byKey(const ValueKey('settings-comic-entry'));
    await tester.scrollUntilVisible(
      entry,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('仅影响自动识别结果，不影响手动指定的书籍和原书标签。'), findsOneWidget);

    final slider = find.byKey(const ValueKey('comic-threshold-ratio'));
    final width = tester.getSize(slider).width;
    await tester.drag(slider, Offset(width * .25, 0));
    await tester.pumpAndSettle();
    expect(organization.comicThresholds.minImageRatio, greaterThan(0.75));
    expect(
      ComicDetectionThresholds.decode(
        prefs.getString(comicThresholdsPreferenceKey),
      ),
      organization.comicThresholds,
    );

    final increasePages = find.byKey(
      const ValueKey('comic-step-increase-pages'),
    );
    await tester.ensureVisible(increasePages);
    await tester.pumpAndSettle();
    await tester.tap(increasePages);
    await tester.pumpAndSettle();
    expect(organization.comicThresholds.minImagePages, 21);

    final decreaseChars = find.byKey(
      const ValueKey('comic-step-decrease-chars'),
    );
    await tester.ensureVisible(decreaseChars);
    await tester.pumpAndSettle();
    await tester.tap(decreaseChars);
    await tester.pumpAndSettle();
    expect(organization.comicThresholds.maxCharsPerImage, 20);

    final reset = find.byKey(const ValueKey('comic-thresholds-reset'));
    await tester.ensureVisible(reset);
    await tester.pumpAndSettle();
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(organization.comicThresholds, const ComicDetectionThresholds());
    expect(
      ComicDetectionThresholds.decode(
        prefs.getString(comicThresholdsPreferenceKey),
      ),
      const ComicDetectionThresholds(),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'detail page combines mode button with icon and image and text counts',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final state = LibraryState(await SharedPreferences.getInstance());
      addTearDown(state.dispose);
      final organization = state.organization;
      final output = Directory('.tmp/verification')
        ..createSync(recursive: true);
      final root = output.createTempSync('comic-detail-');
      final store = LocalBookStore(root);
      late Novel imported;
      await tester.runAsync(() async {
        imported = await store.import(
          LocalBookInput('comic.epub', _comicEpub()),
        );
        await store.comicProfile(imported.id);
      });
      addTearDown(() {
        store.dispose();
        if (root.existsSync()) root.deleteSync(recursive: true);
      });
      final id = imported.id;
      expect(store.book(id)!.genre, '本地导入');
      final cacheRoot = Directory('${root.path}-cache');
      final repository = OfflineNovelRepository(
        cache: OfflineCacheStore(cacheRoot),
        local: store,
      );
      addTearDown(() {
        repository.dispose();
        if (cacheRoot.existsSync()) cacheRoot.deleteSync(recursive: true);
      });

      await tester.pumpWidget(
        MaterialApp(
          home: DetailPage(
            novel: store.book(id)!,
            state: state,
            repository: repository,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump();

      final badge = find.byKey(const ValueKey('detail-comic-badge'));
      expect(badge, findsOneWidget);
      expect(find.text('漫画'), findsOneWidget);
      expect(find.text('3 张图  ·  0 字'), findsOneWidget);
      expect(find.byKey(const ValueKey('detail-comic-mode')), findsNothing);
      expect(find.byKey(const ValueKey('detail-comic-summary')), findsNothing);
      expect(organization.comicModeOverride(id), ComicModeOverride.auto);

      Future<void> choose(ComicModeOverride value) async {
        await tester.tap(badge);
        await tester.pumpAndSettle();
        expect(find.text('自动识别'), findsNothing);
        await tester.tap(
          find.byKey(ValueKey('comic-mode-ComicModeOverride.${value.name}')),
        );
        await tester.pumpAndSettle();
      }

      await choose(ComicModeOverride.novel);
      expect(organization.comicModeOverride(id), ComicModeOverride.novel);
      expect(badge, findsOneWidget);
      expect(find.text('小说'), findsOneWidget);
      expect(store.book(id)!.genre, '本地导入');

      await choose(ComicModeOverride.comic);
      expect(organization.comicModeOverride(id), ComicModeOverride.comic);
      expect(find.byKey(const ValueKey('detail-comic-badge')), findsOneWidget);
      expect(find.text('漫画'), findsOneWidget);
      expect(store.book(id)!.genre, '本地导入');
      expect(store.book(id)!.tags, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'ComicProfileCache caches, dedupes and invalidates changed books',
    () async {
      final output = Directory('.tmp/verification')
        ..createSync(recursive: true);
      final root = output.createTempSync('comic-cache-');
      final store = LocalBookStore(root);
      addTearDown(() {
        store.dispose();
        if (root.existsSync()) root.deleteSync(recursive: true);
      });
      final imported = await store.import(
        LocalBookInput('comic.epub', _comicEpub()),
      );
      final cache = ComicProfileCache(store);
      addTearDown(cache.dispose);
      // First peek starts one lazy lookup and returns null; repeats dedupe.
      expect(cache.peek(imported.id), isNull);
      expect(cache.peek(imported.id), isNull);
      ComicProfile? profile;
      for (var i = 0; i < 100 && profile == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        profile = cache.peek(imported.id);
      }
      expect(profile, isNotNull);
      expect(profile!.imagePages, 3);
      // A replaced book object invalidates the cached profile.
      await store.updateMetadata(
        imported.id,
        title: '新标题',
        author: store.book(imported.id)!.author,
        summary: '',
        tags: const ['手动标签'],
      );
      expect(cache.peek(imported.id), isNull);
      expect(store.book(imported.id)!.tags, contains('手动标签'));
    },
  );

  testWidgets('ComicLibraryBadge resolves automatic profiles lazily', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final organization = LocalLibraryPreferences(prefs)..load();
    addTearDown(organization.dispose);
    const comicId = 0x60000001;
    const novelId = 0x60000002;
    const unknownId = 0x60000003;
    final store = _MemoryBooks([
      _chapterBook(comicId, '识别为漫画的书'),
      _chapterBook(novelId, '普通小说'),
      _chapterBook(unknownId, '尚未识别'),
    ]);
    addTearDown(store.dispose);
    final cache = _FixedCache(store, {
      comicId: const ComicProfile(imagePages: 195, totalUnits: 195),
      novelId: const ComicProfile(
        imagePages: 0,
        totalUnits: 40,
        bodyChars: 900,
      ),
    });
    addTearDown(cache.dispose);
    expect(
      comicLibraryResolved(comicId, organization: organization, cache: cache),
      isTrue,
    );
    expect(
      comicLibraryResolved(novelId, organization: organization, cache: cache),
      isFalse,
    );
    expect(
      comicLibraryResolved(unknownId, organization: organization, cache: cache),
      isNull,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              for (final id in [comicId, novelId, unknownId])
                ComicLibraryBadge(
                  key: ValueKey('badge-$id'),
                  bookId: id,
                  organization: organization,
                  cache: cache,
                ),
            ],
          ),
        ),
      ),
    );
    expect(find.byType(ComicModeBadge), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('badge-$comicId')),
        matching: find.byType(ComicModeBadge),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('badge-$novelId')),
        matching: find.byType(ComicModeBadge),
      ),
      findsNothing,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ArchiveFileCarousel(
            books: store.books.take(2).toList(),
            repeatFill: false,
            reduceMotion: true,
            onOpen: (_, _) {},
            badgeBuilder: (book) => ComicLibraryBadge(
              bookId: book.id,
              organization: organization,
              cache: cache,
              shelf: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final badges = tester
        .widgetList<ComicModeBadge>(find.byType(ComicModeBadge))
        .toList();
    expect(badges.map((badge) => badge.comic).toSet(), {true, false});
    expect(badges.every((badge) => badge.iconOnly), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('local library filters by comic mode and reacts to overrides', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final state = LibraryState(prefs);
    addTearDown(state.dispose);
    final organization = state.organization;
    const comicId = 0x60000001;
    const novelId = 0x60000002;
    final comic = _chapterBook(comicId, '识别为漫画的书');
    final novel = _chapterBook(novelId, '普通小说');
    final store = _MemoryBooks([comic, novel]);
    addTearDown(store.dispose);
    // Both books use manual overrides so the filter and badge state are
    // deterministic without disk scans; automatic resolution is covered by
    // the ComicLibraryBadge test above.
    await tester.runAsync(() async {
      await organization.setView(LocalLibraryView.list);
      await organization.setComicModeOverride(comicId, ComicModeOverride.comic);
      await organization.setComicModeOverride(novelId, ComicModeOverride.novel);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: LocalLibraryPage(books: store, state: state, onOpen: (_, _) {}),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(comic.title), findsWidgets);
    expect(find.text(novel.title), findsWidgets);
    expect(find.byType(ComicModeBadge), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('local-filter')));
    await tester.pumpAndSettle();
    final comicChoice = find.byKey(const ValueKey('library-option-内容类型-comic'));
    await tester.dragUntilVisible(
      comicChoice,
      find.byType(SingleChildScrollView).last,
      const Offset(0, -120),
    );
    await tester.pumpAndSettle();
    await tester.tap(comicChoice);
    await tester.pumpAndSettle();
    expect(organization.contentFilter, 'comic');
    await _settleWrites(tester, prefs);
    // The filter sheet stays open; close it through its modal barrier so the
    // list behind it shows the filtered result.
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.text(comic.title), findsWidgets);
    expect(find.text(novel.title), findsNothing);

    // Manual overrides take effect immediately: the comic disappears from
    // the comic filter and the novel appears with a manual badge.
    await tester.runAsync(() async {
      await organization.setComicModeOverride(comicId, ComicModeOverride.novel);
      await organization.setComicModeOverride(novelId, ComicModeOverride.comic);
    });
    await tester.pumpAndSettle();
    expect(find.text(comic.title), findsNothing);
    expect(find.text(novel.title), findsWidgets);
    expect(
      find.descendant(
        of: find.ancestor(
          of: find.text(novel.title).last,
          matching: find.byType(NovelRow),
        ),
        matching: find.byType(ComicModeBadge),
      ),
      findsOneWidget,
    );

    await tester.runAsync(
      () => organization.setContentFilter(ComicContentFilter.all.value),
    );
    await tester.pumpAndSettle();
    expect(find.text(comic.title), findsWidgets);
    expect(find.text(novel.title), findsWidgets);
    expect(find.byType(ComicModeBadge), findsOneWidget);

    await tester.runAsync(
      () => organization.setContentFilter(ComicContentFilter.novel.value),
    );
    await tester.pumpAndSettle();
    expect(find.text(comic.title), findsWidgets);
    expect(find.text(novel.title), findsNothing);
    expect(
      find.descendant(
        of: find.ancestor(
          of: find.text(comic.title).last,
          matching: find.byType(NovelRow),
        ),
        matching: find.byType(ComicModeBadge),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  group('comic page-turn effects and chrome motion', () {
    ComicPageSequence sequence(int count) => ComicPageSequence([
      for (var i = 0; i < count; i++)
        ComicReaderPage(
          url: 'wenku-local://1610612736/comic-ui-${i + 1}.png',
          chapterIndex: 0,
          chapterId: 0x60000901,
          paragraph: i,
        ),
    ]);

    Future<ComicReaderState> pumpReader(
      WidgetTester tester, {
      required ComicPageSequence pages,
      ComicReaderPreferences preferences = const ComicReaderPreferences(),
      int initialIndex = 0,
      ValueChanged<ComicReaderPreferences>? onPreferences,
      ValueChanged<int>? onPage,
      Size size = const Size(390, 844),
      bool disableAnimations = false,
      Size? Function(String url)? sizeResolver,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var current = preferences;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setHost) => MediaQuery(
              data: MediaQueryData(
                disableAnimations: disableAnimations,
                size: size,
              ),
              child: ComicReaderView(
                title: '翻页测试漫画',
                pages: pages,
                initialIndex: initialIndex,
                preferences: current,
                onPreferencesChanged: (next) {
                  onPreferences?.call(next);
                  setHost(() => current = next);
                },
                onPageChanged: onPage ?? (_) {},
                onExit: () {},
                loader: (_) async => _png,
                cache: ReaderIllustrationCache(),
                sizeResolver: sizeResolver,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      return tester.state<ComicReaderState>(find.byType(ComicReaderView));
    }

    test('preferences round trip page effect and speed with safe fallbacks', () {
      const defaults = ComicReaderPreferences();
      expect(defaults.pageEffect, ReaderPageEffect.slide);
      expect(defaults.effectivePageEffect, ReaderPageEffect.slide);
      expect(defaults.pageSpeed, ReaderPageSpeed.normal);

      const custom = ComicReaderPreferences(
        pageEffect: ReaderPageEffect.paper,
        pageSpeed: ReaderPageSpeed.quick,
      );
      expect(ComicReaderPreferences.decode(custom.encode()), custom);
      expect(ComicReaderPreferences.fromJson(custom.toJson()), custom);
      expect(custom.toString(), contains('pageEffect: paper'));
      expect(custom.toString(), contains('pageSpeed: quick'));
      expect(
        custom.copyWith(pageEffect: ReaderPageEffect.fade).pageSpeed,
        ReaderPageSpeed.quick,
      );

      final legacy = ComicReaderPreferences.decode(jsonEncode({'mode': 'ltr'}));
      expect(legacy.pageEffect, ReaderPageEffect.slide);
      expect(legacy.pageSpeed, ReaderPageSpeed.normal);

      // Staggered paragraph motion and unknown values fall back to slide/normal.
      final fallback = ComicReaderPreferences.fromJson({
        'pageEffect': 'staggered',
        'pageSpeed': 'warp',
      });
      expect(fallback.pageEffect, ReaderPageEffect.slide);
      expect(fallback.effectivePageEffect, ReaderPageEffect.slide);
      expect(fallback.pageSpeed, ReaderPageSpeed.normal);
      expect(
        ComicReaderPreferences.fromJson({
          'pageEffect': 'cover',
          'pageSpeed': 'relaxed',
        }),
        const ComicReaderPreferences(
          pageEffect: ReaderPageEffect.cover,
          pageSpeed: ReaderPageSpeed.relaxed,
        ),
      );
    });

    testWidgets('settings choose page effect and speed', (tester) async {
      final changes = <ComicReaderPreferences>[];
      await pumpReader(
        tester,
        pages: sequence(3),
        onPreferences: changes.add,
        size: const Size(360, 640),
      );
      await tester.tapAt(const Offset(180, 320));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('comic-chrome-settings')));
      await tester.pumpAndSettle();
      expect(find.text('翻页效果'), findsOneWidget);
      expect(find.text('翻页速度'), findsOneWidget);
      expect(find.text('纸页翻动'), findsOneWidget);
      expect(find.text('渐隐'), findsOneWidget);

      final sheetScroll = find.descendant(
        of: find.byType(SingleChildScrollView).last,
        matching: find.byType(Scrollable),
      );
      Future<void> tapKey(String key) async {
        final target = find.byKey(ValueKey(key));
        await tester.scrollUntilVisible(target, 80, scrollable: sheetScroll);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tapKey('comic-reader-page-effect-ReaderPageEffect.cover');
      expect(changes.last.pageEffect, ReaderPageEffect.cover);
      await tapKey('comic-reader-page-speed-ReaderPageSpeed.quick');
      expect(changes.last.pageEffect, ReaderPageEffect.cover);
      expect(changes.last.pageSpeed, ReaderPageSpeed.quick);
      await tapKey('comic-reader-page-effect-ReaderPageEffect.none');
      expect(changes.last.pageEffect, ReaderPageEffect.none);
      expect(find.text('翻页速度'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    for (final mode in [ComicReadingMode.rtl, ComicReadingMode.ltr]) {
      for (final effect in comicPageEffects) {
        testWidgets('${effect.name} turns forward in ${mode.name}', (
          tester,
        ) async {
          final reported = <int>[];
          final state = await pumpReader(
            tester,
            pages: sequence(4),
            preferences: ComicReaderPreferences(mode: mode, pageEffect: effect),
            onPage: reported.add,
          );
          final forwardX = mode == ComicReadingMode.rtl ? 390 / 6 : 390 * 5 / 6;
          await tester.tapAt(Offset(forwardX, 422));
          // The page surface also recognizes double tap, so a single tap
          // commits after the double-tap timeout on the next frame.
          await tester.pump(const Duration(milliseconds: 350));
          if (effect == ReaderPageEffect.cover ||
              effect == ReaderPageEffect.fade) {
            expect(
              find.byWidgetPredicate(
                (widget) => widget is ReaderSheetMotion && widget.active,
              ),
              findsWidgets,
            );
          } else if (effect == ReaderPageEffect.paper) {
            expect(
              find.byWidgetPredicate(
                (widget) => widget is ReaderSpineTurn && widget.active,
              ),
              findsWidgets,
            );
          }
          await tester.pumpAndSettle();
          expect(reported, [1]);
          expect(state.currentIndex, 1);
          expect(tester.takeException(), isNull);
        });
      }
    }

    for (final mode in [ComicReadingMode.rtl, ComicReadingMode.ltr]) {
      testWidgets('paper follows a drag and commits in ${mode.name}', (
        tester,
      ) async {
        final state = await pumpReader(
          tester,
          pages: sequence(3),
          initialIndex: 1,
          preferences: ComicReaderPreferences(
            mode: mode,
            pageEffect: ReaderPageEffect.paper,
          ),
        );
        final dx = mode == ComicReadingMode.rtl ? 120.0 : -120.0;
        final gesture = await tester.startGesture(const Offset(195, 422));
        // Cross the touch slop first, then drag within the sheet.
        await gesture.moveBy(Offset(dx.sign * 30, 0));
        await tester.pump();
        await gesture.moveBy(Offset(dx.sign * 90, 0));
        await tester.pump();
        final active = find.byWidgetPredicate(
          (widget) => widget is ReaderSpineTurn && widget.active,
        );
        expect(active, findsWidgets);
        final leaf = tester.widget<ReaderSpineTurn>(active.first);
        expect(leaf.single, isTrue);
        expect(leaf.fromRight, mode == ComicReadingMode.ltr);
        await gesture.moveBy(Offset(dx, 0));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(state.currentIndex, 2);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('cover respects split wide spreads and zoom locks paging', (
      tester,
    ) async {
      final wideUrl = 'wenku-local://1610612736/comic-ui-1.png';
      final sizes = {wideUrl: const Size(200, 100)};
      final state = await pumpReader(
        tester,
        pages: sequence(2),
        preferences: const ComicReaderPreferences(
          mode: ComicReadingMode.ltr,
          spreadMode: ComicSpreadMode.splitLtr,
          pageEffect: ReaderPageEffect.cover,
        ),
        sizeResolver: (url) => sizes[url],
      );
      expect(state.currentSlot.half, ComicSpreadHalf.left);
      await tester.tapAt(const Offset(390 * 5 / 6, 422));
      await tester.pump(const Duration(milliseconds: 350));
      expect(
        find.byWidgetPredicate(
          (widget) => widget is ReaderSheetMotion && widget.active,
        ),
        findsWidgets,
      );
      await tester.pumpAndSettle();
      expect(state.currentSlot.half, ComicSpreadHalf.right);
      expect(state.currentIndex, 0);

      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 100));
      expect(state.isZoomed, isTrue);
      await tester.tapAt(const Offset(390 * 5 / 6, 422));
      await tester.pump(const Duration(milliseconds: 300));
      expect(state.currentIndex, 0);
      expect(state.currentSlot.half, ComicSpreadHalf.right);
      expect(tester.takeException(), isNull);
    });

    testWidgets('vertical scroll mode ignores paged effects', (tester) async {
      final state = await pumpReader(
        tester,
        pages: sequence(4),
        preferences: const ComicReaderPreferences(
          mode: ComicReadingMode.verticalScroll,
          pageEffect: ReaderPageEffect.paper,
        ),
      );
      expect(find.byKey(const ValueKey('comic-pager')), findsNothing);
      expect(
        find.byWidgetPredicate(
          (widget) => widget is ReaderSpineTurn || widget is ReaderSheetMotion,
        ),
        findsNothing,
      );
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
      await tester.pumpAndSettle();
      expect(state.currentIndex, greaterThan(0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('chrome animates in and out without leaving stale bars', (
      tester,
    ) async {
      await pumpReader(tester, pages: sequence(2));
      expect(find.byKey(const ValueKey('comic-chrome-back')), findsNothing);
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byKey(const ValueKey('comic-chrome-back')), findsOneWidget);
      final opening = tester.widget<Opacity>(
        find.byKey(const ValueKey('comic-top-bar-opacity')),
      );
      expect(opening.opacity, greaterThan(0));
      expect(opening.opacity, lessThan(1));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Opacity>(
              find.byKey(const ValueKey('comic-top-bar-opacity')),
            )
            .opacity,
        1,
      );

      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byKey(const ValueKey('comic-chrome-back')), findsOneWidget);
      expect(
        tester
            .widget<Opacity>(
              find.byKey(const ValueKey('comic-top-bar-opacity')),
            )
            .opacity,
        lessThan(1),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('comic-chrome-back')), findsNothing);
      expect(find.byKey(const ValueKey('comic-page-indicator')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('reduced motion skips page and chrome animation', (
      tester,
    ) async {
      final reported = <int>[];
      final state = await pumpReader(
        tester,
        pages: sequence(3),
        preferences: const ComicReaderPreferences(
          pageEffect: ReaderPageEffect.paper,
        ),
        onPage: reported.add,
        disableAnimations: true,
      );
      await tester.tapAt(const Offset(390 / 6, 422));
      await tester.pump(const Duration(milliseconds: 350));
      expect(state.currentIndex, 1);
      expect(reported, [1]);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              (widget is ReaderSpineTurn && widget.active) ||
              (widget is ReaderSheetMotion && widget.active),
        ),
        findsNothing,
      );
      await tester.pumpAndSettle();

      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const ValueKey('comic-chrome-back')), findsOneWidget);
      expect(
        tester
            .widget<Opacity>(
              find.byKey(const ValueKey('comic-top-bar-opacity')),
            )
            .opacity,
        1,
      );
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const ValueKey('comic-chrome-back')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
