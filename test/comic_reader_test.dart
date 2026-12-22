import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wenku8_flutter/catalog.dart';
import 'package:wenku8_flutter/comic_detection.dart';
import 'package:wenku8_flutter/comic_reader_view.dart';
import 'package:wenku8_flutter/library_state.dart';
import 'package:wenku8_flutter/local_books.dart';
import 'package:wenku8_flutter/local_library_preferences.dart';
import 'package:wenku8_flutter/offline_cache.dart';
import 'package:wenku8_flutter/offline_repository.dart';
import 'package:wenku8_flutter/pages.dart';
import 'package:wenku8_flutter/reader_illustrations.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

String _imageParagraph(String url) => '<!--image-->$url<!--image-->';

String _localUrl(int index) => 'wenku-local://1610612736/img-$index.png';

String _richBody(List<String> paragraphs) => paragraphs.join('\n\n');

Novel _book(List<NovelChapter> chapters) => Novel(
  id: 0x60000101,
  title: '测试漫画',
  author: '作者',
  genre: '',
  summary: '',
  colors: const [],
  chapters: chapters,
);

Future<Uint8List?> _okLoader(String url) async => _png;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('comicReaderPages', () {
    test(
      'flattens single-chapter multi-image and per-chapter image pages',
      () async {
        final chapters = <NovelChapter>[
          const NovelChapter('第1章', '', id: 11),
          const NovelChapter('第2章', '', id: 12),
          const NovelChapter('第3章', '', id: 13),
        ];
        final bodies = <String>[
          _richBody([
            _imageParagraph(_localUrl(1)),
            '正文段落被忽略',
            _imageParagraph(_localUrl(2)),
          ]),
          _richBody([_imageParagraph(_localUrl(3))]),
          _richBody(['纯文字无图']),
        ];
        final sequence = await buildComicPageSequence(
          novel: _book(chapters),
          loadBody: (index, chapter) async => bodies[index],
          batchSize: 2,
        );
        expect(sequence.length, 3);
        expect(sequence.pages.map((p) => p.url), [
          _localUrl(1),
          _localUrl(2),
          _localUrl(3),
        ]);
        expect(
          sequence.pages.map((p) => (p.chapterIndex, p.chapterId, p.paragraph)),
          [(0, 11, 0), (0, 11, 2), (1, 12, 0)],
        );
      },
    );

    test('keeps duplicate URLs as independent coordinates', () async {
      final chapters = <NovelChapter>[
        const NovelChapter('一', '', id: 21),
        const NovelChapter('二', '', id: 22),
      ];
      final url = _localUrl(9);
      final bodies = [
        _richBody([_imageParagraph(url), _imageParagraph(url)]),
        _richBody([_imageParagraph(url)]),
      ];
      final sequence = await buildComicPageSequence(
        novel: _book(chapters),
        loadBody: (index, _) async => bodies[index],
      );
      expect(sequence.length, 3);
      expect(sequence.pages.map((p) => p.url).toSet(), {url});
      expect(sequence.pages.map((p) => (p.chapterId, p.paragraph)), [
        (21, 0),
        (21, 1),
        (22, 0),
      ]);
      expect(sequence.exactIndexFor(21, 1), 1);
      expect(sequence.exactIndexFor(22, 0), 2);
      // Page count survives a round trip through save coordinates.
      for (var i = 0; i < sequence.length; i++) {
        final coord = sequence.saveCoordinate(i)!;
        expect(
          sequence.indexFor(
            chapterId: coord.chapterId,
            paragraph: coord.paragraph,
            chapterIndex: coord.chapterIndex,
          ),
          i,
        );
      }
    });

    test(
      'comicPageIndexFor resolves nearest valid page and back-fills',
      () async {
        final chapters = <NovelChapter>[
          const NovelChapter('一', '', id: 31),
          const NovelChapter('二', '', id: 32),
          const NovelChapter('三', '', id: 33),
        ];
        final bodies = [
          _richBody([
            '文字',
            _imageParagraph(_localUrl(4)),
            _imageParagraph(_localUrl(5)),
          ]),
          _richBody([_imageParagraph(_localUrl(6))]),
          '无图',
        ];
        final sequence = await buildComicPageSequence(
          novel: _book(chapters),
          loadBody: (index, _) async => bodies[index],
        );
        expect(sequence.length, 3);
        // Exact, later-in-chapter, last-in-chapter.
        expect(
          sequence.indexFor(chapterId: 31, paragraph: 1, chapterIndex: 0),
          0,
        );
        expect(
          sequence.indexFor(chapterId: 31, paragraph: 0, chapterIndex: 0),
          0,
        );
        expect(
          sequence.indexFor(chapterId: 31, paragraph: 99, chapterIndex: 0),
          1,
        );
        // Unknown chapter with a chapter index: nearest earlier page.
        expect(
          sequence.indexFor(chapterId: 33, paragraph: 0, chapterIndex: 2),
          2,
        );
        // Unknown chapter without index: first page (never blocks the reader).
        expect(sequence.indexFor(chapterId: 999, paragraph: 0), 0);
        // Empty sequence never resolves.
        expect(
          ComicPageSequence(const []).indexFor(chapterId: 1, paragraph: 0),
          isNull,
        );
        // Back-fill to existing save coordinate format.
        final coord = sequence.saveCoordinate(2)!;
        expect(coord.pageIndex, 0);
        expect(coord.pageCount, 1);
        expect(sequence.saveCoordinate(1)!.pageIndex, 1);
        expect(sequence.saveCoordinate(1)!.pageCount, 2);
        expect(coord.chapterIndex, 1);
        expect(coord.chapterId, 32);
        expect(coord.paragraph, 0);
        expect(sequence.saveCoordinate(9), isNull);
      },
    );

    test('skips damaged chapters without dropping the rest', () async {
      final chapters = <NovelChapter>[
        const NovelChapter('坏', '', id: 41),
        const NovelChapter('好', '', id: 42),
      ];
      final sequence = await buildComicPageSequence(
        novel: _book(chapters),
        loadBody: (index, _) async {
          if (index == 0) throw StateError('unreadable');
          return _richBody([_imageParagraph(_localUrl(7))]);
        },
      );
      expect(sequence.length, 1);
      expect(sequence.pages.single.chapterId, 42);
      expect(sequence.unreadableChapters, 1);
    });
  });

  group('ComicReaderPreferences', () {
    test('defaults, serialization and tolerant decoding', () {
      const defaults = ComicReaderPreferences();
      expect(defaults.mode, ComicReadingMode.rtl);
      expect(defaults.backgroundColor, ComicBackgroundColor.black);
      expect(defaults.imageFit, ComicImageFit.contain);
      expect(defaults.invertTapZones, isFalse);

      const custom = ComicReaderPreferences(
        mode: ComicReadingMode.verticalScroll,
        backgroundColor: ComicBackgroundColor.milk,
        imageFit: ComicImageFit.fitWidth,
        invertTapZones: true,
      );
      expect(ComicReaderPreferences.decode(custom.encode()), custom);
      expect(ComicReaderPreferences.fromJson(custom.toJson()), custom);

      // Missing fields fall back to defaults.
      final partial = ComicReaderPreferences.decode(
        jsonEncode({'mode': 'ltr'}),
      );
      expect(partial.mode, ComicReadingMode.ltr);
      expect(partial.backgroundColor, ComicBackgroundColor.black);
      expect(partial.imageFit, ComicImageFit.contain);
      expect(partial.invertTapZones, isFalse);

      // Unknown and malformed values fall back safely.
      final junk = ComicReaderPreferences.decode(
        jsonEncode({
          'mode': 'diagonal',
          'backgroundColor': 42,
          'imageFit': 'stretch',
          'invertTapZones': 'yes',
        }),
      );
      expect(junk, defaults);
      expect(ComicReaderPreferences.decode('{broken'), defaults);
      expect(ComicReaderPreferences.decode(null), defaults);
      expect(ComicReaderPreferences.fromJson('not a map'), defaults);
    });

    test('persists through LocalLibraryPreferences', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final organization = LocalLibraryPreferences(prefs)..load();
      addTearDown(organization.dispose);
      expect(
        organization.comicReaderPreferences,
        const ComicReaderPreferences(),
      );
      const next = ComicReaderPreferences(
        mode: ComicReadingMode.ltr,
        backgroundColor: ComicBackgroundColor.darkGray,
        imageFit: ComicImageFit.fitWidth,
        invertTapZones: true,
      );
      await organization.setComicReaderPreferences(next);
      expect(organization.comicReaderPreferences, next);
      final reloaded = LocalLibraryPreferences(prefs)..load();
      addTearDown(reloaded.dispose);
      expect(reloaded.comicReaderPreferences, next);
    });
  });

  group('ComicReaderView', () {
    late ComicPageSequence sequence;
    late List<int> reported;

    setUp(() {
      reported = [];
      sequence = ComicPageSequence([
        for (var i = 0; i < 6; i++)
          ComicReaderPage(
            url: _localUrl(i + 1),
            chapterIndex: 0,
            chapterId: 91,
            paragraph: i,
          ),
      ]);
    });

    Future<void> pumpView(
      WidgetTester tester, {
      ComicReaderPreferences prefs = const ComicReaderPreferences(),
      ValueChanged<ComicReaderPreferences>? onPrefs,
      VoidCallback? onSwitch,
      ComicPageLoader? loader,
      int initialIndex = 0,
      Size size = const Size(390, 844),
      Stream<int>? pageKeys,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: ComicReaderView(
            title: '测试漫画标题',
            pages: sequence,
            initialIndex: initialIndex,
            preferences: prefs,
            onPreferencesChanged: onPrefs ?? (_) {},
            onPageChanged: reported.add,
            onExit: () {},
            onSwitchToNovel: onSwitch,
            loader: loader ?? _okLoader,
            cache: ReaderIllustrationCache(),
            pageKeys: pageKeys,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    Future<void> tapRegion(WidgetTester tester, ComicTapRegion region) async {
      const width = 390.0;
      const height = 844.0;
      final dx = switch (region) {
        ComicTapRegion.left => width / 6,
        ComicTapRegion.center => width / 2,
        ComicTapRegion.right => width * 5 / 6,
      };
      await tester.tapAt(Offset(dx, height / 2));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
    }

    testWidgets('paged reader releases surfaces outside the viewport', (
      tester,
    ) async {
      sequence = ComicPageSequence([
        for (var i = 0; i < 65; i++)
          ComicReaderPage(
            url: _localUrl(i + 1),
            chapterIndex: 0,
            chapterId: 91,
            paragraph: i,
          ),
      ]);
      await pumpView(tester);
      final reader = tester.state<ComicReaderState>(
        find.byType(ComicReaderView),
      );
      for (var i = 0; i < 64; i++) {
        await tapRegion(tester, ComicTapRegion.left);
        expect(reader.loadedSurfaceCount, inInclusiveRange(1, 3));
      }
      expect(reported.last, 64);
      expect(
        find.byKey(const ValueKey('comic-zoom-0'), skipOffstage: false),
        findsNothing,
      );
      await tapRegion(tester, ComicTapRegion.right);
      expect(reported.last, 63);
    });

    test('tap zone mapping follows RTL/LTR and invert', () {
      expect(
        comicTapActionFor(
          mode: ComicReadingMode.rtl,
          invertTapZones: false,
          region: ComicTapRegion.left,
        ),
        ComicTapAction.next,
      );
      expect(
        comicTapActionFor(
          mode: ComicReadingMode.rtl,
          invertTapZones: false,
          region: ComicTapRegion.right,
        ),
        ComicTapAction.previous,
      );
      expect(
        comicTapActionFor(
          mode: ComicReadingMode.ltr,
          invertTapZones: false,
          region: ComicTapRegion.left,
        ),
        ComicTapAction.previous,
      );
      expect(
        comicTapActionFor(
          mode: ComicReadingMode.ltr,
          invertTapZones: true,
          region: ComicTapRegion.left,
        ),
        ComicTapAction.next,
      );
      expect(
        comicTapActionFor(
          mode: ComicReadingMode.rtl,
          invertTapZones: true,
          region: ComicTapRegion.right,
        ),
        ComicTapAction.next,
      );
      for (final mode in ComicReadingMode.values) {
        expect(
          comicTapActionFor(
            mode: mode,
            invertTapZones: false,
            region: ComicTapRegion.center,
          ),
          ComicTapAction.toggleMenu,
        );
      }
    });

    testWidgets(
      'RTL: left zone next, right zone previous, drag right goes next',
      (tester) async {
        await pumpView(tester, initialIndex: 1);
        final pager = tester.widget<PageView>(
          find.byKey(const ValueKey('comic-pager')),
        );
        expect(pager.reverse, isTrue);
        expect(pager.physics, isA<PageScrollPhysics>());

        await tapRegion(tester, ComicTapRegion.left);
        expect(reported.last, 2);

        await tapRegion(tester, ComicTapRegion.right);
        expect(reported.last, 1);

        // In RTL, dragging right reveals the next page.
        await tester.drag(
          find.byKey(const ValueKey('comic-pager')),
          const Offset(300, 0),
        );
        await tester.pumpAndSettle();
        expect(reported.last, 2);
      },
    );

    testWidgets(
      'LTR: right zone next, left zone previous, drag left goes next',
      (tester) async {
        await pumpView(
          tester,
          initialIndex: 2,
          prefs: const ComicReaderPreferences(mode: ComicReadingMode.ltr),
        );
        final pager = tester.widget<PageView>(
          find.byKey(const ValueKey('comic-pager')),
        );
        expect(pager.reverse, isFalse);

        await tapRegion(tester, ComicTapRegion.right);
        expect(reported.last, 3);
        await tapRegion(tester, ComicTapRegion.left);
        expect(reported.last, 2);

        await tester.drag(
          find.byKey(const ValueKey('comic-pager')),
          const Offset(-300, 0),
        );
        await tester.pumpAndSettle();
        expect(reported.last, 3);
      },
    );

    testWidgets('invertTapZones swaps side zones', (tester) async {
      await pumpView(
        tester,
        initialIndex: 2,
        prefs: const ComicReaderPreferences(invertTapZones: true),
      );
      await tapRegion(tester, ComicTapRegion.left);
      // RTL + invert: the left zone turns back to page 1.
      expect(reported.last, 1, reason: 'left is previous when inverted');
      await tapRegion(tester, ComicTapRegion.right);
      expect(reported.last, 2);
      // Right zone now advances once more.
      await tapRegion(tester, ComicTapRegion.right);
      expect(reported.last, 3);
    });

    testWidgets('vertical scroll mode lists pages and follows scroll', (
      tester,
    ) async {
      await pumpView(
        tester,
        prefs: const ComicReaderPreferences(
          mode: ComicReadingMode.verticalScroll,
        ),
      );
      expect(find.byKey(const ValueKey('comic-pager')), findsNothing);
      expect(find.byType(ListView), findsOneWidget);
      await tester.drag(find.byType(ListView), const Offset(0, -900));
      await tester.pumpAndSettle();
      expect(reported, isNotEmpty);
      expect(reported.last, greaterThan(0));
    });

    testWidgets('vertical scroll slider jumps to the chosen page', (
      tester,
    ) async {
      await pumpView(
        tester,
        prefs: const ComicReaderPreferences(
          mode: ComicReadingMode.verticalScroll,
        ),
      );
      await tapRegion(tester, ComicTapRegion.center);
      expect(find.text('1 / 6'), findsOneWidget);
      final slider = find.byKey(const ValueKey('comic-page-slider'));
      await tester.drag(slider, const Offset(340, 0));
      await tester.pumpAndSettle();
      expect(reported.last, 5);
      expect(find.text('6 / 6'), findsOneWidget);
    });

    testWidgets('center tap toggles chrome and slider jumps pages', (
      tester,
    ) async {
      await pumpView(tester);
      expect(find.byKey(const ValueKey('comic-page-indicator')), findsNothing);
      await tapRegion(tester, ComicTapRegion.center);
      expect(
        find.byKey(const ValueKey('comic-page-indicator')),
        findsOneWidget,
      );
      expect(find.text('1 / 6'), findsOneWidget);
      // 切回小说入口仅在提供回调时出现。

      final slider = find.byKey(const ValueKey('comic-page-slider'));
      expect(slider, findsOneWidget);
      await tester.drag(slider, const Offset(340, 0));
      await tester.pumpAndSettle();
      expect(reported.last, 5);
      expect(find.text('6 / 6'), findsOneWidget);

      await tapRegion(tester, ComicTapRegion.center);
      expect(find.byKey(const ValueKey('comic-page-indicator')), findsNothing);
    });

    testWidgets('settings sheet changes reading preferences', (tester) async {
      final changes = <ComicReaderPreferences>[];
      await pumpView(tester, onPrefs: changes.add);
      await tapRegion(tester, ComicTapRegion.center);
      await tester.tap(find.byKey(const ValueKey('comic-chrome-settings')));
      await tester.pumpAndSettle();
      expect(find.text('翻页方向'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('comic-reader-mode-ComicReadingMode.ltr')),
      );
      await tester.pumpAndSettle();
      expect(changes.last.mode, ComicReadingMode.ltr);
      await tester.tap(
        find.byKey(const ValueKey('comic-reader-fit-ComicImageFit.fitWidth')),
      );
      await tester.pumpAndSettle();
      expect(changes.last.imageFit, ComicImageFit.fitWidth);
      await tester.tap(
        find.byKey(
          const ValueKey('comic-reader-background-ComicBackgroundColor.milk'),
        ),
      );
      await tester.pumpAndSettle();
      expect(changes.last.backgroundColor, ComicBackgroundColor.milk);
      await tester.tap(
        find.byKey(const ValueKey('comic-reader-tap-zones-true')),
      );
      await tester.pumpAndSettle();
      expect(changes.last.invertTapZones, isTrue);
      await tester.tapAt(const Offset(8, 8));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('switch-to-novel callback fires from chrome', (tester) async {
      var switched = 0;
      await pumpView(tester, onSwitch: () => switched++);
      await tapRegion(tester, ComicTapRegion.center);
      await tester.tap(find.byKey(const ValueKey('comic-switch-novel')));
      await tester.pump();
      expect(switched, 1);
    });

    testWidgets('failed page shows placeholder with retry without crashing', (
      tester,
    ) async {
      var fail = true;
      await pumpView(
        tester,
        loader: (url) async => fail ? throw StateError('missing') : _png,
      );
      await tester.pump();
      // Current page failed.
      expect(find.byKey(const ValueKey('comic-page-loading')), findsNothing);
      expect(find.text('本页图片无法显示'), findsWidgets);
      final retry = find.byKey(const ValueKey('comic-page-retry'));
      expect(retry, findsWidgets);
      fail = false;
      await tester.tap(retry.first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
    });

    testWidgets('360px narrow screen has no overflow in chrome', (
      tester,
    ) async {
      await pumpView(tester, size: const Size(360, 640));
      await tapRegion(tester, ComicTapRegion.center);
      expect(find.text('1 / 6'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('zoom blocks paging and resets on page change', (tester) async {
      final keys = StreamController<int>();
      addTearDown(keys.close);
      await pumpView(tester, initialIndex: 1, pageKeys: keys.stream);
      final zoom = find.byKey(const ValueKey('comic-zoom-1'));
      final center = tester.getCenter(zoom);
      // Double tap to zoom in.
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 100));
      final state = tester.state<ComicReaderState>(
        find.byType(ComicReaderView),
      );
      expect(state.isZoomed, isTrue);
      expect(state.currentScale, closeTo(2, .01));

      // Tap zones are ignored while zoomed.
      await tester.tapAt(Offset(390 / 6, 844 / 2));
      await tester.pump(const Duration(milliseconds: 400));
      expect(state.currentIndex, 1);

      // Drag pans instead of turning pages.
      final before = reported.length;
      await tester.drag(zoom, const Offset(120, 0));
      await tester.pump(const Duration(milliseconds: 100));
      expect(state.currentIndex, 1);
      expect(reported.length, before);

      // Double tap restores scale to 1.
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 100));
      expect(state.isZoomed, isFalse);
      expect(state.currentScale, closeTo(1, .01));

      // Zoom again, then turn pages through the volume-key stream: the new
      // page starts at scale 1 and returning to page 1 is reset too.
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 100));
      expect(state.isZoomed, isTrue);
      keys.add(1);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(state.currentIndex, 2);
      expect(state.isZoomed, isFalse);
      expect(state.currentScale, closeTo(1, .01));
      keys.add(-1);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(state.currentIndex, 1);
      expect(state.isZoomed, isFalse);
    });
  });

  group('ReaderPage comic routing', () {
    const comicBookId = 0x60000201;
    const remoteBookId = 77;

    late _FakeLocalStore store;
    late LibraryState state;

    NovelChapter chapter(int index) =>
        NovelChapter('第${index + 1}页', '', id: 500 + index);

    Novel routingBook(List<NovelChapter> chapters, {int id = comicBookId}) =>
        Novel(
          id: id,
          title: '路由测试书',
          author: '作者',
          genre: '',
          summary: '',
          colors: const [],
          chapters: chapters,
        );

    Map<int, String> imageBodies(int count) => {
      for (var i = 0; i < count; i++)
        500 + i: _imageParagraph(_localUrl(i + 1)),
    };

    Future<void> boot(
      WidgetTester tester, {
      required Novel book,
      ComicModeOverride override = ComicModeOverride.auto,
      Map<int, String>? bodies,
      ({int chapter, int paragraph})? seedPosition,
      NovelRepository? repository,
      bool localBook = true,
      Future<bool> Function(int bookId)? comicDetector,
      bool showChrome = false,
      ReaderBookmark? initialBookmark,
      ComicReaderPreferences? comicPrefs,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final raw = await SharedPreferences.getInstance();
      state = LibraryState(raw);
      addTearDown(state.dispose);
      store = _FakeLocalStore(book, bodies: bodies ?? const {});
      addTearDown(store.dispose);
      final cacheRoot = Directory('.tmp/verification')
        ..createSync(recursive: true);
      final cacheDir = cacheRoot.createTempSync('comic-router-');
      final repo =
          repository ??
          OfflineNovelRepository(
            cache: OfflineCacheStore(cacheDir),
            local: store,
          );
      addTearDown(() {
        if (repo is OfflineNovelRepository) repo.dispose();
        if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
      });
      if (localBook && override != ComicModeOverride.auto) {
        await state.organization.setComicModeOverride(book.id, override);
      }
      if (comicPrefs != null) {
        await state.organization.setComicReaderPreferences(comicPrefs);
      }
      if (showChrome) {
        await state.setReaderChromeVisible(true);
      }
      if (seedPosition != null) {
        await state.savePosition(
          novel: book,
          chapter: seedPosition.chapter,
          offset: 0,
          maximum: 1,
          width: 390,
          paragraphIndex: seedPosition.paragraph,
        );
      }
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
            comicDetectionForTest: comicDetector,
            initialBookmark: initialBookmark,
          ),
        ),
      );
      // Let the async page sequence / detection and the reader settle.
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle();
    }

    bool textReaderShown() => find
        .byKey(const ValueKey('reader-article-boundary'))
        .evaluate()
        .isNotEmpty;

    Future<void> sendReaderPageKey(int direction) async {
      const channel = MethodChannel('org.mewx.wenku8/reader_controls');
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            channel.name,
            channel.codec.encodeMethodCall(MethodCall('page', direction)),
            (_) {},
          );
    }

    testWidgets(
      'comic override enters comic view and writes back coordinates',
      (tester) async {
        final book = routingBook([chapter(0), chapter(1), chapter(2)]);
        await boot(
          tester,
          book: book,
          override: ComicModeOverride.comic,
          bodies: imageBodies(3),
        );
        final view = tester.widget<ComicReaderView>(
          find.byType(ComicReaderView),
        );
        expect(view.initialIndex, 0);
        expect(find.byKey(const ValueKey('comic-pager')), findsOneWidget);
        expect(textReaderShown(), isFalse);

        // RTL left tap turns to page 2 and back-fills the saved coordinate.
        await tester.tapAt(const Offset(390 / 6, 844 / 2));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        final comicState = tester.state<ComicReaderState>(
          find.byType(ComicReaderView),
        );
        expect(comicState.currentIndex, 1);
        final saved = state.positionFor(comicBookId)!;
        expect(saved.chapter, 1);
        expect(saved.chapterId, 501);
        expect(saved.paragraphIndex, 0);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('single-chapter comic saves relative page progress', (
      tester,
    ) async {
      final book = routingBook([chapter(0)]);
      await boot(
        tester,
        book: book,
        override: ComicModeOverride.comic,
        bodies: {
          500: _richBody([
            for (var i = 0; i < 3; i++) _imageParagraph(_localUrl(i + 1)),
          ]),
        },
      );
      await tester.tapAt(const Offset(390 / 6, 844 / 2));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      final saved = state.positionFor(comicBookId)!;
      expect(saved.chapterId, 500);
      expect(saved.paragraphIndex, 1);
      expect(saved.chapterPage, 2);
      expect(saved.chapterPages, 3);
      expect(saved.offset, closeTo(0.5, 0.01));
    });

    testWidgets('reader_controls volume page events turn comic pages', (
      tester,
    ) async {
      final book = routingBook([chapter(0), chapter(1), chapter(2)]);
      await boot(
        tester,
        book: book,
        override: ComicModeOverride.comic,
        bodies: imageBodies(3),
      );
      expect(find.byType(ComicReaderView), findsOneWidget);
      await sendReaderPageKey(1);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      final comicState = tester.state<ComicReaderState>(
        find.byType(ComicReaderView),
      );
      expect(comicState.currentIndex, 1);
      expect(state.positionFor(comicBookId)!.chapterId, 501);
      await sendReaderPageKey(-1);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(comicState.currentIndex, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('comic override restores saved (chapterId, paragraph)', (
      tester,
    ) async {
      final book = routingBook([chapter(0), chapter(1), chapter(2)]);
      await boot(
        tester,
        book: book,
        override: ComicModeOverride.comic,
        bodies: imageBodies(3),
        seedPosition: (chapter: 1, paragraph: 0),
      );
      final view = tester.widget<ComicReaderView>(find.byType(ComicReaderView));
      expect(view.initialIndex, 1);
    });

    testWidgets('auto detection opens comic view when the book is a comic', (
      tester,
    ) async {
      final book = routingBook([chapter(0)]);
      await boot(
        tester,
        book: book,
        bodies: imageBodies(1),
        comicDetector: (id) async => true,
      );
      expect(find.byType(ComicReaderView), findsOneWidget);
    });

    testWidgets('auto detection miss keeps the text reader', (tester) async {
      final book = routingBook([
        NovelChapter('正文', '第一段文字。\n\n第二段文字。', id: 500),
      ]);
      await boot(tester, book: book, comicDetector: (id) async => false);
      expect(find.byType(ComicReaderView), findsNothing);
      expect(textReaderShown(), isTrue);
    });

    testWidgets('auto detection failure degrades to the text reader', (
      tester,
    ) async {
      final book = routingBook([
        NovelChapter('正文', '第一段文字。\n\n第二段文字。', id: 500),
      ]);
      await boot(
        tester,
        book: book,
        comicDetector: (id) async => throw StateError('detection failed'),
      );
      expect(find.byType(ComicReaderView), findsNothing);
      expect(textReaderShown(), isTrue);
    });

    testWidgets('novel override keeps the text reader and offers comic entry', (
      tester,
    ) async {
      final book = routingBook([
        NovelChapter('正文', '第一段文字。\n\n第二段文字。', id: 500),
      ]);
      await boot(
        tester,
        book: book,
        override: ComicModeOverride.novel,
        showChrome: true,
      );
      expect(find.byType(ComicReaderView), findsNothing);
      expect(textReaderShown(), isTrue);
      expect(find.byKey(const ValueKey('reader-comic-entry')), findsOneWidget);
      // The text reader's comic entry flips the book back into comic mode.
      await tester.tap(find.byKey(const ValueKey('reader-comic-entry')));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle();
      expect(find.byType(ComicReaderView), findsOneWidget);
      expect(
        state.organization.comicModeOverride(comicBookId),
        ComicModeOverride.comic,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'switching back to comics keeps the page after a bookmark jump',
      (tester) async {
        await boot(
          tester,
          book: routingBook([chapter(0), chapter(1), chapter(2)]),
          override: ComicModeOverride.comic,
          bodies: imageBodies(3),
          showChrome: true,
          initialBookmark: const ReaderBookmark(
            id: 'first',
            chapterTitle: '第一页',
            position: ReadingPosition(
              chapter: 0,
              chapterId: 500,
              offset: 0,
              fraction: 0,
              fontSize: 16,
              width: 390,
              updatedAt: 1,
              paragraphIndex: 0,
            ),
          ),
        );
        await tester.tapAt(const Offset(65, 422));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        expect(state.positionFor(comicBookId)!.chapterId, 501);
        await tester.tapAt(const Offset(195, 422));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('comic-switch-novel')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('reader-comic-entry')));
        await tester.pumpAndSettle();
        expect(
          tester
              .state<ComicReaderState>(find.byType(ComicReaderView))
              .currentIndex,
          1,
        );
      },
    );

    testWidgets('switch to novel persists the override and restores chapter', (
      tester,
    ) async {
      final book = routingBook([chapter(0), chapter(1), chapter(2)]);
      await boot(
        tester,
        book: book,
        override: ComicModeOverride.comic,
        bodies: imageBodies(3),
      );
      await tester.tapAt(const Offset(390 / 6, 844 / 2));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      // Show the immersive chrome and switch back to the novel reader.
      await tester.tapAt(const Offset(390 / 2, 844 / 2));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('comic-switch-novel')));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle();
      expect(find.byType(ComicReaderView), findsNothing);
      expect(textReaderShown(), isTrue);
      expect(
        state.organization.comicModeOverride(comicBookId),
        ComicModeOverride.novel,
      );
      // The text reader opened on the chapter the comic view was showing.
      expect(state.positionFor(comicBookId)!.chapterId, 501);
      expect(tester.takeException(), isNull);
    });

    const damaged = 'image\n\n<!--reader-rich-v1:!!!-->';

    testWidgets('all damaged chapters can be retried at the saved chapter', (
      tester,
    ) async {
      final bodies = {500: damaged, 501: damaged};
      await boot(
        tester,
        book: routingBook([chapter(0), chapter(1)]),
        override: ComicModeOverride.comic,
        bodies: bodies,
        seedPosition: (chapter: 1, paragraph: 0),
      );
      expect(find.text('漫画页面读取失败'), findsOneWidget);
      bodies.addAll(imageBodies(2));
      await tester.tap(find.byKey(const ValueKey('comic-pages-retry')));
      await tester.pumpAndSettle();
      expect(
        tester
            .state<ComicReaderState>(find.byType(ComicReaderView))
            .currentIndex,
        1,
      );
    });

    testWidgets(
      'a damaged middle chapter warns and keeps the previous anchor',
      (tester) async {
        await boot(
          tester,
          book: routingBook([chapter(0), chapter(1), chapter(2)]),
          override: ComicModeOverride.comic,
          bodies: {...imageBodies(3), 501: damaged},
          seedPosition: (chapter: 1, paragraph: 0),
        );
        expect(find.text('有 1 个章节读取失败，已跳过'), findsOneWidget);
        final view = tester.widget<ComicReaderView>(
          find.byType(ComicReaderView),
        );
        expect(view.pages.length, 2);
        expect(view.initialIndex, 0);
        expect(state.positionFor(comicBookId)!.chapterId, 501);
      },
    );

    testWidgets('failed comic page load uses readable ink on light canvas', (
      tester,
    ) async {
      final book = routingBook([chapter(0)]);
      await boot(
        tester,
        book: book,
        override: ComicModeOverride.comic,
        comicPrefs: const ComicReaderPreferences(
          backgroundColor: ComicBackgroundColor.milk,
        ),
        // No local store is reachable from this repository, so the comic page
        // load fails and shows the error state on the milk canvas.
        repository: const _InlineRepository(),
      );
      expect(
        find.byKey(const ValueKey('comic-pages-loading'), skipOffstage: false),
        findsOneWidget,
        reason: 'the error state reuses the loading container with ink text',
      );
      expect(find.text('无法读取本地漫画页面'), findsOneWidget);
      final retry = tester.widget<TextButton>(
        find.byKey(const ValueKey('comic-pages-retry')),
      );
      final ink = retry.style!.foregroundColor!.resolve({})!;
      expect(ink, Colors.black87);
      expect(ink.computeLuminance(), lessThan(0.2));
    });

    testWidgets('auto detection wait shows theme surface, not black', (
      tester,
    ) async {
      final book = routingBook([chapter(0)]);
      final pending = Completer<bool>();
      SharedPreferences.setMockInitialValues({});
      final raw = await SharedPreferences.getInstance();
      state = LibraryState(raw);
      addTearDown(state.dispose);
      store = _FakeLocalStore(book, bodies: const {});
      addTearDown(store.dispose);
      final cacheDir = (Directory(
        '.tmp/verification',
      )..createSync(recursive: true)).createTempSync('comic-router-');
      final repo = OfflineNovelRepository(
        cache: OfflineCacheStore(cacheDir),
        local: store,
      );
      addTearDown(() {
        repo.dispose();
        if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
      });
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final theme = ThemeData(
        colorScheme: const ColorScheme.light(surface: Color(0xFFFDF6EC)),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: ReaderPage(
            novel: book,
            state: state,
            repository: repo,
            initialChapter: 0,
            comicDetectionForTest: (_) => pending.future,
          ),
        ),
      );
      await tester.pump();
      final cover = tester.widget<ColoredBox>(
        find.byKey(const ValueKey('comic-opening-cover')),
      );
      expect(cover.color, theme.colorScheme.surface);
      expect(cover.color.computeLuminance(), greaterThan(0.8));
      pending.complete(false);
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('comic-opening-cover')), findsNothing);
      expect(textReaderShown(), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('non-local books keep the text reader path', (tester) async {
      final book = routingBook(const [
        NovelChapter('第一章', '在线正文第一段。\n\n在线正文第二段。', id: 900),
      ], id: remoteBookId);
      await boot(
        tester,
        book: book,
        repository: const _InlineRepository(),
        localBook: false,
      );
      expect(find.byType(ComicReaderView), findsNothing);
      expect(textReaderShown(), isTrue);
      expect(find.byKey(const ValueKey('reader-comic-entry')), findsNothing);
      expect(state.positionFor(remoteBookId), isNotNull);
    });
  });
}

class _FakeLocalStore extends LocalBookStore {
  _FakeLocalStore(this._book, {required this.bodies})
    : super(Directory('.tmp/verification/comic-router-unused'));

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

class _InlineRepository extends NovelRepository {
  const _InlineRepository();

  @override
  Future<List<Novel>> list() async => const [];

  @override
  Future<Novel?> find(int id) async => null;

  @override
  Future<List<Novel>> search(String query) async => const [];

  @override
  Future<Novel> detail(Novel novel) async => novel;

  @override
  Future<List<NovelChapter>> chapters(int id) async => const [];

  @override
  Future<String> chapterContent(int novelId, NovelChapter chapter) async =>
      chapter.content;
}
