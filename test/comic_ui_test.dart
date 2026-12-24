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
import 'package:wenku8_flutter/comic_ui.dart';
import 'package:wenku8_flutter/library_state.dart';
import 'package:wenku8_flutter/local_books.dart';
import 'package:wenku8_flutter/local_library_page.dart';
import 'package:wenku8_flutter/local_library_preferences.dart';
import 'package:wenku8_flutter/offline_cache.dart';
import 'package:wenku8_flutter/offline_repository.dart';
import 'package:wenku8_flutter/pages.dart';
import 'package:wenku8_flutter/reader_catalogue.dart';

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
}
