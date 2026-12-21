import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wenku8_flutter/catalog.dart';
import 'package:wenku8_flutter/comic_detection.dart';
import 'package:wenku8_flutter/comic_reader_view.dart';
import 'package:wenku8_flutter/comic_thumbnail_grid.dart';
import 'package:wenku8_flutter/comic_thumbnail_strip.dart';
import 'package:wenku8_flutter/library_state.dart';
import 'package:wenku8_flutter/local_books.dart';
import 'package:wenku8_flutter/offline_cache.dart';
import 'package:wenku8_flutter/offline_repository.dart';
import 'package:wenku8_flutter/pages.dart';
import 'package:wenku8_flutter/reader_illustrations.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

String _localUrl(int index) => 'wenku-local://1610612736/img-$index.png';

String _imageParagraph(String url) => '<!--image-->$url<!--image-->';

String _richBody(List<String> paragraphs) => paragraphs.join('\n\n');

Novel _comicBook({int id = 0x60000301, List<NovelChapter>? chapters}) => Novel(
  id: id,
  title: '阶段四测试漫画',
  author: '作者',
  genre: '',
  summary: '',
  colors: const [],
  chapters:
      chapters ??
      [
        const NovelChapter('第一话', '', id: 700),
        const NovelChapter('第二话', '', id: 701),
      ],
);

ComicPageSequence _comicSequence(int count) => ComicPageSequence([
  for (var i = 0; i < count; i++)
    ComicReaderPage(
      url: _localUrl(i + 1),
      chapterIndex: i < count ~/ 2 ? 0 : 1,
      chapterId: i < count ~/ 2 ? 700 : 701,
      paragraph: i < count ~/ 2 ? i : i - count ~/ 2,
    ),
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ComicThumbnailStrip', () {
    Future<void> pumpStrip(
      WidgetTester tester, {
      required ComicPageSequence pages,
      required int currentIndex,
      ComicReadingMode mode = ComicReadingMode.ltr,
      Future<Uint8List?> Function(String url)? loader,
      Map<int, ComicPageMark> marks = const {},
      ValueChanged<int>? onSelect,
      Size size = const Size(360, 640),
      ThemeData? theme,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            backgroundColor: Colors.black,
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ComicThumbnailStrip(
                pages: pages,
                currentIndex: currentIndex,
                mode: mode,
                loadBytes: (url) async =>
                    await (loader ?? (u) async => _png)(url) ?? _png,
                marks: marks,
                onSelect: onSelect ?? (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
    }

    testWidgets('200 pages render lazily and only visible thumbnails load', (
      tester,
    ) async {
      final pages = _comicSequence(200);
      final requested = <String>[];
      await pumpStrip(
        tester,
        pages: pages,
        currentIndex: 0,
        loader: (url) async {
          requested.add(url);
          return _png;
        },
      );
      final strip = find.byKey(const ValueKey('comic-thumbnail-strip'));
      expect(strip, findsOneWidget);
      final built = tester
          .widgetList<ComicThumbnailImage>(find.byType(ComicThumbnailImage))
          .toList();
      expect(built.length, lessThan(40));
      expect(built.every((image) => image.cacheWidth == 160), isTrue);
      expect(requested.length, lessThan(40));
      expect(requested.toSet().length, requested.length);
      // Current page is the first item in LTR, so far pages are untouched.
      expect(requested, contains(_localUrl(1)));
      expect(requested, isNot(contains(_localUrl(120))));
      expect(tester.takeException(), isNull);
    });

    testWidgets('RTL reverses the strip while keeping page numbers in order', (
      tester,
    ) async {
      final pages = _comicSequence(12);
      await pumpStrip(
        tester,
        pages: pages,
        currentIndex: 0,
        mode: ComicReadingMode.rtl,
      );
      final list = tester.widget<ListView>(
        find.byKey(const ValueKey('comic-thumbnail-list')),
      );
      expect(list.reverse, isTrue);
      // Page 1 sits rightmost, page 2 to its left.
      final first = tester.getRect(find.byKey(const ValueKey('comic-thumb-0')));
      final second = tester.getRect(
        find.byKey(const ValueKey('comic-thumb-1')),
      );
      expect(first.left, greaterThan(second.left));
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('comic-thumb-page-0')))
            .data,
        '1',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('comic-thumb-page-1')))
            .data,
        '2',
      );
    });

    testWidgets('LTR keeps ascending order left to right', (tester) async {
      final pages = _comicSequence(12);
      await pumpStrip(tester, pages: pages, currentIndex: 0);
      final list = tester.widget<ListView>(
        find.byKey(const ValueKey('comic-thumbnail-list')),
      );
      expect(list.reverse, isFalse);
      final first = tester.getRect(find.byKey(const ValueKey('comic-thumb-0')));
      final second = tester.getRect(
        find.byKey(const ValueKey('comic-thumb-1')),
      );
      expect(first.left, lessThan(second.left));
    });

    testWidgets('current page is highlighted and marked pages show a dot', (
      tester,
    ) async {
      final pages = _comicSequence(8);
      await pumpStrip(
        tester,
        pages: pages,
        currentIndex: 2,
        marks: {
          2: const ComicPageMark(
            pageIndex: 2,
            bookmarkId: 'b2',
            label: '第 3 话',
          ),
        },
      );
      DecoratedBox boxOf(int index) => tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byKey(ValueKey('comic-thumb-$index')),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final current = boxOf(2).decoration as BoxDecoration;
      final other = boxOf(1).decoration as BoxDecoration;
      expect(current.border, isNotNull);
      expect((current.border as Border).top.color, Colors.white);
      expect(other.border, isNull);
      expect(find.byKey(const ValueKey('comic-thumb-mark-2')), findsOneWidget);
      expect(find.byKey(const ValueKey('comic-thumb-mark-1')), findsNothing);
      final handle = tester.ensureSemantics();
      final semantics = tester.getSemantics(
        find.byKey(const ValueKey('comic-thumb-2')),
      );
      expect(semantics.label, contains('第 3 页，第 3 话'));
      expect(semantics.flagsCollection.isSelected, Tristate.isTrue);
      handle.dispose();
    });

    testWidgets('tap jumps and current page change recenters the strip', (
      tester,
    ) async {
      final pages = _comicSequence(60);
      final selected = <int>[];
      await pumpStrip(
        tester,
        pages: pages,
        currentIndex: 0,
        onSelect: selected.add,
      );
      await tester.tap(find.byKey(const ValueKey('comic-thumb-2')));
      expect(selected, [2]);

      final controller = tester
          .widget<ListView>(find.byKey(const ValueKey('comic-thumbnail-list')))
          .controller!;
      expect(controller.offset, 0);
      // Moving to page 40 centers its thumbnail in the 360px viewport.
      await pumpStrip(
        tester,
        pages: pages,
        currentIndex: 39,
        onSelect: selected.add,
      );
      await tester.pumpAndSettle();
      final rect = tester.getRect(find.byKey(const ValueKey('comic-thumb-39')));
      expect(rect.center.dx, closeTo(180, 2));
      expect(controller.offset, greaterThan(1000));
    });

    testWidgets('a failed thumbnail shows a placeholder without crashing', (
      tester,
    ) async {
      final pages = _comicSequence(6);
      await pumpStrip(
        tester,
        pages: pages,
        currentIndex: 0,
        loader: (url) async {
          if (url == _localUrl(1)) throw StateError('missing');
          return _png;
        },
      );
      await tester.pump();
      final broken = find.descendant(
        of: find.byKey(const ValueKey('comic-thumb-image-0')),
        matching: find.byIcon(Icons.broken_image_outlined),
      );
      expect(broken, findsOneWidget);
      final ok = find.descendant(
        of: find.byKey(const ValueKey('comic-thumb-image-1')),
        matching: find.byType(Image),
      );
      expect(ok, findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('360px narrow dark and light themes render without overflow', (
      tester,
    ) async {
      final pages = _comicSequence(30);
      for (final theme in [ThemeData.dark(), ThemeData.light()]) {
        await pumpStrip(
          tester,
          pages: pages,
          currentIndex: 12,
          theme: theme,
          size: const Size(320, 568),
        );
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('ComicThumbnailOverview', () {
    Future<void> pumpOverview(
      WidgetTester tester, {
      required ComicPageSequence pages,
      int initialIndex = 0,
      Map<int, ComicPageMark> marks = const {},
      Future<Uint8List?> Function(String url)? loader,
      void Function(int?)? onResult,
      Size size = const Size(360, 640),
      ThemeData? theme,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const ValueKey('open-overview'),
                  onPressed: () async {
                    final result = await showComicThumbnailOverview(
                      context: context,
                      pages: pages,
                      initialIndex: initialIndex,
                      loadBytes: (url) async =>
                          await (loader ?? (u) async => _png)(url) ?? _png,
                      readMarks: () => marks,
                      reduceMotion: true,
                    );
                    onResult?.call(result);
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-overview')));
      await tester.pumpAndSettle();
    }

    testWidgets('grid shows page numbers, highlight and mark label badges', (
      tester,
    ) async {
      final pages = _comicSequence(10);
      await pumpOverview(
        tester,
        pages: pages,
        initialIndex: 0,
        marks: {
          3: const ComicPageMark(
            pageIndex: 3,
            bookmarkId: 'b3',
            label: '第 3 话',
          ),
          6: const ComicPageMark(pageIndex: 6, bookmarkId: 'b6'),
        },
      );
      expect(find.byKey(const ValueKey('comic-overview-grid')), findsOneWidget);
      final grid = tester.widget<GridView>(
        find.byKey(const ValueKey('comic-overview-grid')),
      );
      final delegate =
          grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, greaterThanOrEqualTo(3));
      expect(
        find.byKey(const ValueKey('comic-overview-page-3')),
        findsOneWidget,
      );
      expect(find.text('第 4 页 · 第 3 话'), findsOneWidget);
      expect(find.text('第 7 页'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('comic-overview-mark-badge-3')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('comic-overview-mark-badge-6')),
        findsOneWidget,
      );
      BoxDecoration imageBox(int index) =>
          tester
                  .widget<DecoratedBox>(
                    find
                        .descendant(
                          of: find.byKey(
                            ValueKey('comic-overview-page-$index'),
                          ),
                          matching: find.byType(DecoratedBox),
                        )
                        .first,
                  )
                  .decoration
              as BoxDecoration;
      final highlight = imageBox(0).border as Border;
      final normal = imageBox(1).border;
      final theme = Theme.of(
        tester.element(find.byKey(const ValueKey('comic-overview'))),
      );
      expect(highlight.top.color, theme.colorScheme.primary);
      expect(normal, isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('initial position is near the current page', (tester) async {
      final pages = _comicSequence(200);
      await pumpOverview(tester, pages: pages, initialIndex: 120);
      expect(
        find.byKey(const ValueKey('comic-overview-page-120')),
        findsOneWidget,
      );
      final grid = tester.widget<GridView>(
        find.byKey(const ValueKey('comic-overview-grid')),
      );
      expect(grid.controller!.offset, greaterThan(0));
      expect(
        tester
            .widgetList<ComicThumbnailImage>(find.byType(ComicThumbnailImage))
            .length,
        lessThan(60),
      );
    });

    testWidgets('marked filter lists marks in page order and empty state', (
      tester,
    ) async {
      final pages = _comicSequence(10);
      await pumpOverview(tester, pages: pages, initialIndex: 0);
      await tester.tap(
        find.byKey(const ValueKey('comic-overview-filter-marked')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('comic-overview-empty')),
        findsOneWidget,
      );
      expect(find.text('还没有标记页面'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('marked filter orders marks by page and tap pops index', (
      tester,
    ) async {
      final pages = _comicSequence(10);
      final results = <int?>[];
      await pumpOverview(
        tester,
        pages: pages,
        marks: {
          1: const ComicPageMark(pageIndex: 1, bookmarkId: 'b1', label: '彩页'),
          7: const ComicPageMark(
            pageIndex: 7,
            bookmarkId: 'b7',
            label: '第 3 话',
          ),
        },
        onResult: results.add,
      );
      await tester.tap(
        find.byKey(const ValueKey('comic-overview-filter-marked')),
      );
      await tester.pumpAndSettle();
      final first = tester.getRect(
        find.byKey(const ValueKey('comic-overview-marked-1')),
      );
      final second = tester.getRect(
        find.byKey(const ValueKey('comic-overview-marked-7')),
      );
      expect(first.left, lessThan(second.left));
      expect(first.top, second.top);
      expect(find.text('第 2 页 · 彩页', skipOffstage: false), findsOneWidget);
      expect(find.text('第 8 页 · 第 3 话', skipOffstage: false), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('comic-overview-marked-7')));
      await tester.pumpAndSettle();
      expect(results, [7]);
      expect(find.byKey(const ValueKey('comic-overview')), findsNothing);
    });

    testWidgets('all view tap jumps and close pops null; 360px no overflow', (
      tester,
    ) async {
      final pages = _comicSequence(30);
      final results = <int?>[];
      await pumpOverview(
        tester,
        pages: pages,
        onResult: results.add,
        theme: ThemeData.light(),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('comic-overview-page-2')));
      await tester.pumpAndSettle();
      expect(results, [2]);
      await tester.tap(find.byKey(const ValueKey('open-overview')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('comic-overview-close')));
      await tester.pumpAndSettle();
      expect(results, [2, null]);
      await tester.tap(find.byKey(const ValueKey('open-overview')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('comic-overview-filter-marked')),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('Comic mark coordinates via LibraryState', () {
    late LibraryState state;
    late Novel book;

    Future<void> boot() async {
      SharedPreferences.setMockInitialValues({});
      final raw = await SharedPreferences.getInstance();
      state = LibraryState(raw);
      addTearDown(state.dispose);
      book = _comicBook();
    }

    ReadingPosition positionFor(int chapter, int chapterId, int paragraph) =>
        ReadingPosition(
          chapter: chapter,
          chapterId: chapterId,
          offset: 0,
          fraction: 0,
          fontSize: 18,
          lineHeight: 1.72,
          width: 390,
          updatedAt: 1,
          paragraphIndex: paragraph,
        );

    test('duplicate image URLs on distinct pages stay independent', () async {
      await boot();
      final url = _localUrl(9);
      final first = await state.addBookmark(
        novel: book,
        position: positionFor(0, 700, 0),
        imageUrl: url,
        quote: '',
      );
      final second = await state.addBookmark(
        novel: book,
        position: positionFor(0, 700, 1),
        imageUrl: url,
        quote: '',
      );
      final otherChapter = await state.addBookmark(
        novel: book,
        position: positionFor(1, 701, 0),
        imageUrl: url,
        quote: '',
      );
      expect(first, isNotNull);
      expect(second, isNotNull);
      expect(otherChapter, isNotNull);
      expect({first!.id, second!.id, otherChapter!.id}.length, 3);

      final pages = ComicPageSequence([
        ComicReaderPage(
          url: url,
          chapterIndex: 0,
          chapterId: 700,
          paragraph: 0,
        ),
        ComicReaderPage(
          url: url,
          chapterIndex: 0,
          chapterId: 700,
          paragraph: 1,
        ),
        ComicReaderPage(
          url: url,
          chapterIndex: 1,
          chapterId: 701,
          paragraph: 0,
        ),
      ]);
      final marks = comicPageMarksFromBookmarks(
        pages,
        state.bookmarksFor(book.id),
      );
      expect(marks.keys.toSet(), {0, 1, 2});
      expect(marks[0]!.bookmarkId, first.id);
      expect(marks[1]!.bookmarkId, second.id);
      expect(marks[2]!.bookmarkId, otherChapter.id);

      await state.removeBookmark(book.id, second.id);
      final after = comicPageMarksFromBookmarks(
        pages,
        state.bookmarksFor(book.id),
      );
      expect(after.containsKey(1), isFalse);
      expect(after[0]!.bookmarkId, first.id);
      expect(after[2]!.bookmarkId, otherChapter.id);
    });

    test('plain mark add is idempotent; labelled marks are distinct', () async {
      await boot();
      final url = _localUrl(3);
      final plain = await state.addBookmark(
        novel: book,
        position: positionFor(0, 700, 2),
        imageUrl: url,
      );
      final again = await state.addBookmark(
        novel: book,
        position: positionFor(0, 700, 2),
        imageUrl: url,
        quote: '',
      );
      expect(again!.id, plain!.id);
      expect(state.bookmarksFor(book.id).length, 1);
      // A labelled mark and an annotated mark are intentionally separate.
      final labelled = await state.addBookmark(
        novel: book,
        position: positionFor(0, 700, 2),
        imageUrl: url,
        quote: '第 3 话',
      );
      expect(labelled!.id, isNot(plain.id));
      expect(state.bookmarksFor(book.id).length, 2);
    });

    test('image bookmark without paragraphIndex never crashes', () async {
      await boot();
      final saved = await state.addBookmark(
        novel: book,
        position: ReadingPosition(
          chapter: 0,
          chapterId: 700,
          offset: 0,
          fraction: 0,
          fontSize: 18,
          width: 390,
          updatedAt: 1,
        ),
        imageUrl: _localUrl(4),
      );
      expect(saved, isNotNull);
      expect(state.bookmarksFor(book.id).single.isImage, isTrue);
    });

    test(
      'rename updates quote in place, persists and keeps coordinates',
      () async {
        await boot();
        String? id;
        await expectLater(
          state.setBookmarkQuote(book.id, 'missing', 'x'),
          throwsA(isA<FormatException>()),
        );
        final saved = await state.addBookmark(
          novel: book,
          position: positionFor(1, 701, 4),
          imageUrl: _localUrl(5),
        );
        id = saved!.id;
        await state.setBookmarkQuote(book.id, id, '  第 3 话  ');
        var marks = state.bookmarksFor(book.id);
        expect(marks.length, 1);
        expect(marks.single.quote, '第 3 话');
        expect(marks.single.id, id);
        expect(marks.single.position.paragraphIndex, 4);
        expect(marks.single.position.chapterId, 701);

        await state.setBookmarkQuote(book.id, id, '目录');
        marks = state.bookmarksFor(book.id);
        expect(marks.single.quote, '目录');
        // Re-read from persisted preferences to prove storage round trip.
        final raw = await SharedPreferences.getInstance();
        final record = raw.get('reader_bookmarks_${book.id}');
        final decoded =
            jsonDecode(record is String ? record : jsonEncode(record))
                as List<dynamic>;
        expect(decoded.length, 1);
        final restored = ReaderBookmark.fromJson(
          Map<String, dynamic>.from(decoded.single as Map),
        );
        expect(restored.quote, '目录');
        expect(restored.imageUrl, _localUrl(5));
        expect(restored.position.paragraphIndex, 4);

        await state.removeBookmark(book.id, id);
        expect(state.bookmarksFor(book.id), isEmpty);
        final cleared = raw.get('reader_bookmarks_${book.id}');
        expect(
          jsonDecode(cleared is String ? cleared : jsonEncode(cleared)),
          isEmpty,
        );
      },
    );

    test(
      'mark mapping ignores non-image, underlines and unmatched coords',
      () async {
        await boot();
        final pages = _comicSequence(4);
        final textMark = await state.addBookmark(
          novel: book,
          position: positionFor(0, 700, 0),
          quote: '正文书签',
        );
        final shifted = await state.addBookmark(
          novel: book,
          position: positionFor(0, 700, 9),
          imageUrl: pages[0]!.url,
          quote: '第 1 话',
        );
        final marks = comicPageMarksFromBookmarks(pages, [
          ...state.bookmarksFor(book.id),
        ]);
        expect(textMark, isNotNull);
        expect(shifted, isNotNull);
        expect(marks, isEmpty);
        // The same paragraph with a different URL does not match either.
        expect(
          comicMarkForPage(
            page: pages[1]!,
            pageIndex: 1,
            mark: ReaderBookmark(
              id: 'x',
              chapterTitle: '第一话',
              position: positionFor(0, 700, 3),
              imageUrl: _localUrl(999),
            ),
          ),
          isNull,
        );
      },
    );

    test('bookmarkChanges notifies after save, rename and remove', () async {
      await boot();
      var ticks = 0;
      state.bookmarkChanges.addListener(() => ticks++);
      final saved = await state.addBookmark(
        novel: book,
        position: positionFor(0, 700, 0),
        imageUrl: _localUrl(1),
      );
      expect(ticks, 1);
      await state.setBookmarkQuote(book.id, saved!.id, '彩页');
      expect(ticks, 2);
      await state.removeBookmark(book.id, saved.id);
      expect(ticks, 3);
    });
  });

  group('ComicReaderView strip, overview and mark wiring', () {
    testWidgets('overview button in chrome jumps to picked page', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final pages = _comicSequence(8);
      await tester.pumpWidget(
        MaterialApp(
          home: ComicReaderView(
            title: '阶段四测试漫画',
            pages: pages,
            initialIndex: 0,
            preferences: const ComicReaderPreferences(
              mode: ComicReadingMode.ltr,
            ),
            onPreferencesChanged: (_) {},
            onPageChanged: (_) {},
            onExit: () {},
            loader: (url) async => _png,
            cache: ReaderIllustrationCache(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(390 / 2, 844 / 2));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.byKey(const ValueKey('comic-thumbnail-strip')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('comic-overview-button')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('comic-mark-button')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('comic-overview-action')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('comic-overview')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('comic-overview-page-4')));
      await tester.pumpAndSettle();
      final state = tester.state<ComicReaderState>(
        find.byType(ComicReaderView),
      );
      expect(state.currentIndex, 4);
      expect(tester.takeException(), isNull);
    });

    testWidgets('mark button opens sheet, saves label and removes', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final pages = _comicSequence(6);
      final saved = <String>[];
      final removed = <ComicPageMark>[];
      var marks = <int, ComicPageMark>{};
      late StateSetter rebuild;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return ComicReaderView(
                title: '阶段四测试漫画',
                pages: pages,
                initialIndex: 1,
                preferences: const ComicReaderPreferences(
                  mode: ComicReadingMode.ltr,
                ),
                onPreferencesChanged: (_) {},
                onPageChanged: (_) {},
                onExit: () {},
                loader: (url) async => _png,
                cache: ReaderIllustrationCache(),
                marks: marks,
                onSaveMark: (page, index, label) async {
                  saved.add('$index:$label');
                  // Page 1 already carries a mark: emulate the store's
                  // in-place rename instead of appending a second record.
                  final existing = marks[index];
                  rebuild(() {
                    marks = {
                      ...marks,
                      index: ComicPageMark(
                        pageIndex: index,
                        bookmarkId: existing?.bookmarkId ?? 'b$index',
                        label: label,
                      ),
                    };
                  });
                },
                onRemoveMark: (mark) async {
                  removed.add(mark);
                  rebuild(() => marks = {...marks}..remove(mark.pageIndex));
                },
              );
            },
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(180, 320));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      final markButton = find.byKey(const ValueKey('comic-mark-button'));
      expect(markButton, findsOneWidget);
      expect(find.text('标记'), findsOneWidget);

      await tester.tap(markButton);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('comic-mark-remove')), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('comic-mark-input')),
        '第 3 话',
      );
      await tester.tap(find.byKey(const ValueKey('comic-mark-save')));
      await tester.pumpAndSettle();
      expect(saved, ['1:第 3 话']);
      expect(find.text('已标记'), findsOneWidget);
      expect(find.byKey(const ValueKey('comic-thumb-mark-1')), findsOneWidget);

      // Reopen with existing label pre-filled, rename it.
      await tester.tap(markButton);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('comic-mark-input')))
            .controller!
            .text,
        '第 3 话',
      );
      await tester.enterText(
        find.byKey(const ValueKey('comic-mark-input')),
        '第 4 话',
      );
      await tester.tap(find.byKey(const ValueKey('comic-mark-save')));
      await tester.pumpAndSettle();
      expect(saved, ['1:第 3 话', '1:第 4 话']);
      expect(
        tester
            .widget<ComicReaderView>(find.byType(ComicReaderView))
            .marks[1]!
            .bookmarkId,
        'b1',
      );

      // Remove the mark.
      await tester.tap(markButton);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('comic-mark-remove')));
      await tester.pumpAndSettle();
      expect(removed.single.bookmarkId, 'b1');
      expect(find.text('标记'), findsOneWidget);
      expect(find.byKey(const ValueKey('comic-thumb-mark-1')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('slide preview recenters strip as the slider moves', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final pages = _comicSequence(40);
      await tester.pumpWidget(
        MaterialApp(
          home: ComicReaderView(
            title: '阶段四测试漫画',
            pages: pages,
            initialIndex: 0,
            preferences: const ComicReaderPreferences(
              mode: ComicReadingMode.ltr,
            ),
            onPreferencesChanged: (_) {},
            onPageChanged: (_) {},
            onExit: () {},
            loader: (url) async => _png,
            cache: ReaderIllustrationCache(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(180, 320));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      final controller = tester
          .widget<ListView>(find.byKey(const ValueKey('comic-thumbnail-list')))
          .controller!;
      expect(controller.offset, 0);
      await tester.drag(
        find.byKey(const ValueKey('comic-page-slider')),
        const Offset(200, 0),
      );
      await tester.pumpAndSettle();
      final state = tester.state<ComicReaderState>(
        find.byType(ComicReaderView),
      );
      expect(state.currentIndex, greaterThan(10));
      expect(controller.offset, greaterThan(200));
      final rect = tester.getRect(
        find.byKey(ValueKey('comic-thumb-${state.currentIndex}')),
      );
      expect(rect.center.dx, closeTo(180, 4));
      expect(tester.takeException(), isNull);
    });
  });

  group('ReaderPage comic marks end to end', () {
    testWidgets('add, rename and remove marks persist through LibraryState', (
      tester,
    ) async {
      const bookId = 0x60000302;
      final book = Novel(
        id: bookId,
        title: '标记流程漫画',
        author: '作者',
        genre: '',
        summary: '',
        colors: const [],
        chapters: const [
          NovelChapter('第一话', '', id: 800),
          NovelChapter('第二话', '', id: 801),
        ],
      );
      // The same image URL appears on pages 0, 1 and 2 (second chapter).
      final shared = _localUrl(42);
      final bodies = {
        800: _richBody([
          _imageParagraph(shared),
          _imageParagraph(shared),
          '正文',
        ]),
        801: _richBody([_imageParagraph(shared)]),
      };
      SharedPreferences.setMockInitialValues({});
      final raw = await SharedPreferences.getInstance();
      final state = LibraryState(raw);
      addTearDown(state.dispose);
      final store = _FakeStore(book, bodies);
      addTearDown(store.dispose);
      final cacheDir = (Directory(
        '.tmp/verification',
      )..createSync(recursive: true)).createTempSync('comic-nav-');
      final repo = OfflineNovelRepository(
        cache: OfflineCacheStore(cacheDir),
        local: store,
      );
      addTearDown(() {
        repo.dispose();
        if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
      });
      await state.organization.setComicModeOverride(
        bookId,
        ComicModeOverride.comic,
      );
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderPage(
            novel: book,
            state: state,
            repository: repo,
            initialChapter: 0,
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle();
      expect(find.byType(ComicReaderView), findsOneWidget);

      Future<void> settleStore() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pumpAndSettle();
      }

      Future<void> revealChrome() async {
        if (find
            .byKey(const ValueKey('comic-mark-button'))
            .evaluate()
            .isNotEmpty) {
          return;
        }
        await tester.tapAt(const Offset(195, 422));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('comic-page-indicator')),
          findsOneWidget,
          reason: 'center tap reveals the immersive chrome',
        );
      }

      Future<void> openMarkSheet() async {
        await revealChrome();
        await tester.tap(find.byKey(const ValueKey('comic-mark-button')));
        await tester.pumpAndSettle();
      }

      // Page 1 (index 0): add named mark 「第 3 话」.
      await openMarkSheet();
      await tester.enterText(
        find.byKey(const ValueKey('comic-mark-input')),
        '第 3 话',
      );
      await tester.tap(find.byKey(const ValueKey('comic-mark-save')));
      await settleStore();
      expect(state.bookmarksFor(bookId).length, 1);
      expect(state.bookmarksFor(bookId).single.quote, '第 3 话');
      expect(state.bookmarksFor(bookId).single.imageUrl, shared);

      // Rename on the same page must update in place — no duplicates.
      await openMarkSheet();
      await tester.enterText(
        find.byKey(const ValueKey('comic-mark-input')),
        '第 4 话',
      );
      await tester.tap(find.byKey(const ValueKey('comic-mark-save')));
      await settleStore();
      expect(state.bookmarksFor(bookId).length, 1);
      expect(state.bookmarksFor(bookId).single.quote, '第 4 话');

      // Turn to page 2 (index 1) with the same URL and mark it separately.
      await tester.tapAt(const Offset(8, 422));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      final comicState = tester.state<ComicReaderState>(
        find.byType(ComicReaderView),
      );
      expect(comicState.currentIndex, 1);
      final view = tester.widget<ComicReaderView>(find.byType(ComicReaderView));
      expect(view.marks.keys.toSet(), {0});
      expect(view.marks[0]!.label, '第 4 话');

      await openMarkSheet();
      expect(find.byKey(const ValueKey('comic-mark-remove')), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('comic-mark-input')),
        '彩页',
      );
      await tester.tap(find.byKey(const ValueKey('comic-mark-save')));
      await settleStore();
      final marks = state.bookmarksFor(bookId);
      expect(marks.length, 2);
      final view2 = tester.widget<ComicReaderView>(
        find.byType(ComicReaderView),
      );
      expect(view2.marks.keys.toSet(), {0, 1});
      expect(view2.marks[0]!.label, '第 4 话');
      expect(view2.marks[1]!.label, '彩页');
      expect(view2.marks[0]!.bookmarkId, isNot(view2.marks[1]!.bookmarkId));

      // Remove only page 2's mark: page 1 (same URL) must stay intact.
      await openMarkSheet();
      await tester.tap(find.byKey(const ValueKey('comic-mark-remove')));
      await settleStore();
      final remaining = state.bookmarksFor(bookId);
      expect(remaining.length, 1);
      expect(remaining.single.quote, '第 4 话');
      expect(remaining.single.position.paragraphIndex, 0);
      final view3 = tester.widget<ComicReaderView>(
        find.byType(ComicReaderView),
      );
      expect(view3.marks.keys.toSet(), {0});

      // Open the overview from chrome: the marked tab lists both pages with
      // their labels; tapping one jumps back and closes the sheet.
      await revealChrome();
      await tester.tap(find.byKey(const ValueKey('comic-overview-action')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('comic-overview')), findsOneWidget);
      // The all view still shows both pages; the marked view only the one
      // mark that survived (page 2's mark was removed, same URL or not).
      expect(
        find.byKey(const ValueKey('comic-overview-page-1')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('comic-overview-filter-marked')),
      );
      await tester.pumpAndSettle();
      expect(find.text('第 1 页 · 第 4 话', skipOffstage: false), findsOneWidget);
      expect(
        find.byKey(const ValueKey('comic-overview-marked-1')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('comic-overview-marked-0')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('comic-overview')), findsNothing);
      expect(comicState.currentIndex, 0);
      expect(tester.takeException(), isNull);
    });
  });
}

class _FakeStore extends LocalBookStore {
  _FakeStore(this._book, this.bodies)
    : super(Directory('.tmp/verification/comic-nav-unused'));

  final Novel _book;
  final Map<int, String> bodies;

  @override
  List<Novel> get books => [_book];

  @override
  List<Novel> get originals => [_book];

  @override
  Novel? book(int id) => id == _book.id ? _book : null;

  @override
  bool contains(int id) => id == _book.id;

  @override
  Future<String> chapterContent(int id, NovelChapter chapter) async =>
      bodies[chapter.id] ?? chapter.content;
}
