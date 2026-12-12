import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wenku8_flutter/book_collection_layout.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wenku8_flutter/book_collection_grid.dart';
import 'package:wenku8_flutter/archive_wave.dart';
import 'package:wenku8_flutter/app_ui.dart' show NovelCover;
import 'package:wenku8_flutter/reader_handoff_navigation.dart';
import 'package:wenku8_flutter/archive_shelf_geometry.dart';
import 'package:wenku8_flutter/book_collection_mode.dart';
import 'package:wenku8_flutter/book_collection_view_options.dart';
import 'package:wenku8_flutter/book_grid_density.dart';
import 'package:wenku8_flutter/book_shelf_preferences.dart';
import 'package:wenku8_flutter/catalog.dart';
import 'package:wenku8_flutter/library_state.dart';
import 'package:wenku8_flutter/local_library_preferences.dart';
import 'package:wenku8_flutter/pages.dart';

const book = Novel(
  id: 1042,
  title: '星空旅人与没有尽头的漫长旅途',
  author: '拥有非常漫长名字的作者',
  genre: '',
  summary: '',
  colors: [Colors.blue, Colors.grey],
  chapters: [
    NovelChapter('出发', '正文', id: 11),
    NovelChapter('归来', '正文', id: 12),
  ],
);

class _ReaderVisibility extends ReaderHandoffNavigation {
  bool _open = false;
  @override
  bool get hasReader => _open;
  void showReader(bool open) {
    _open = open;
    notifyListeners();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('shelf pulls out before lifting and preserves both endpoints', () {
    for (final width in [320.0, 390.0, 520.0]) {
      final cover = ArchiveShelfGeometry.coverFor(width);
      final height = ArchiveShelfGeometry.bodyHeight(cover);
      final base = ArchiveShelfGeometry.baseY(cover, height);
      var previous = Offset(0, base);
      for (var step = 0; step <= 100; step++) {
        final point = ArchiveShelfGeometry.origin(cover, height, step / 100);
        expect(point.dx, lessThanOrEqualTo(previous.dx));
        final lift = base + point.dx * ArchiveShelfGeometry.depthY /
            ArchiveShelfGeometry.depthX - point.dy;
        if (step <= 10) expect(lift, closeTo(0, .001));
        if (step == 100) {
          expect(lift, closeTo(height * .60, .001));
          expect(point.dx, closeTo(-cover * .84 * .66, .001));
        }
        previous = point;
      }
    }
  });

  testWidgets('shelf retains distant covers until a reader opens', (tester) async {
    final navigation = _ReaderVisibility();
    addTearDown(navigation.dispose);
    await tester.pumpWidget(MaterialApp(
      home: ReaderHandoffScope(
        navigation: navigation,
        child: Scaffold(
          body: ArchiveFileCarousel(
            books: List.generate(6, (i) => Novel(
              id: i + 1,
              title: 'Book $i',
              author: '',
              genre: '',
              summary: '',
              colors: const [Colors.blue, Colors.grey],
            )),
            repeatFill: false,
            reduceMotion: true,
            onOpen: (_, _) {},
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(NovelCover), findsNWidgets(6));
    final scroll = tester.state<ScrollableState>(
      find.byKey(const ValueKey('archive-file-carousel')),
    );
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.byType(NovelCover), findsNWidgets(6));
    navigation.showReader(true);
    await tester.pump();
    expect(find.byType(NovelCover), findsNothing);
    navigation.showReader(false);
    await tester.pump();
    expect(find.byType(NovelCover), findsNWidgets(6));
  });

  test('adaptive shelf counts keep legacy custom settings', () {
    final custom = BookShelfPreferences.parseOrDefault({
      'minimumBooks': 3,
      'maximumBooks': 10,
      'repeatFill': true,
    });
    expect(custom.useAvailableCount, isFalse);
    expect(custom.featuredCount(2), 0);
    expect(custom.featuredCount(125), 10);

    final adaptive = custom.copyWith(useAvailableCount: true);
    expect(adaptive.featuredCount(0), 0);
    expect(adaptive.featuredCount(1), 1);
    expect(adaptive.featuredCount(125), 125);
    expect(adaptive.shouldRepeatFill, isFalse);
    expect(BookShelfPreferences.tryParse(adaptive.record), adaptive);
    expect(adaptive.copyWith(useAvailableCount: false), custom);
  });

  testWidgets(
    'large finite shelves mount a bounded window and reach the last book',
    (tester) async {
      final books = List.generate(
        500,
        (i) => Novel(
          id: i + 1,
          title: 'Shelf book ${i + 1}',
          author: '',
          genre: '',
          summary: '',
          colors: const [Colors.blue, Colors.grey],
          chapters: const [],
        ),
      );
      int? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ArchiveFileCarousel(
              books: books,
              repeatFill: false,
              reduceMotion: true,
              onOpen: (book, _) => opened = book.id,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scrollable = find.byKey(const ValueKey('archive-file-carousel'));
      final position = tester.state<ScrollableState>(scrollable).position;
      final scene = tester.renderObject<ArchiveShelfSceneRender>(
        find.byElementPredicate(
          (element) =>
              element is RenderObjectElement &&
              element.renderObject is ArchiveShelfSceneRender,
        ),
      );
      expect(scene.debugPoolCount, lessThan(books.length ~/ 4));
      final volume = tester.renderObject<ArchiveBoxDepthRender>(
        find.byElementPredicate(
          (element) =>
              element is RenderObjectElement &&
              element.renderObject is ArchiveBoxDepthRender &&
              (element.renderObject as ArchiveBoxDepthRender).debugSelected,
        ),
      );
      final builds = volume.debugTopShaderBuildCount;
      expect(builds, greaterThan(0));
      position.jumpTo(scene.debugPitch * .25);
      await tester.pump();
      expect(volume.debugTopShaderBuildCount, builds);
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();

      expect(scene.debugFocus, 499);
      expect(scene.debugPoolCount, lessThan(books.length ~/ 4));
      final caption = find.byKey(const ValueKey('archive-shelf-open'));
      expect(
        find.descendant(of: caption, matching: find.text('Shelf book 500')),
        findsOneWidget,
      );
      await tester.tap(caption);
      expect(opened, 500);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('looping shelf bounds its pool across negative and positive laps', (
    tester,
  ) async {
    final books = List.generate(
      100,
      (i) => Novel(
        id: i + 1,
        title: 'Loop ${i + 1}',
        author: '',
        genre: '',
        summary: '',
        colors: const [],
      ),
    );
    int? opened;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ArchiveFileCarousel(
          books: books,
          reduceMotion: true,
          onOpen: (book, _) => opened = book.id,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final scene = tester.renderObject<ArchiveShelfSceneRender>(
      find.byElementPredicate(
        (e) => e is RenderObjectElement && e.renderObject is ArchiveShelfSceneRender,
      ),
    );
    final scroll = tester.state<ScrollableState>(
      find.byKey(const ValueKey('archive-file-carousel')),
    );
    for (final lane in [-101, -1, 0, 99, 100, 203]) {
      scroll.position.jumpTo(lane * scene.debugPitch);
      await tester.pumpAndSettle();
      expect(scene.debugPoolCount, lessThan(50));
      expect(scene.debugPaintOrder, contains(scene.debugCentreSlot));
      await tester.tap(find.byKey(const ValueKey('archive-shelf-open')));
      expect(opened, lane % 100 + 1);
    }
    expect(tester.takeException(), isNull);
  });

  test(
    'legacy display defaults and independent preferences survive reload',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = LocalLibraryPreferences(prefs)..load();
      addTearDown(settings.dispose);
      expect(settings.showSeries, isTrue);
      expect(settings.showProgressBar, isTrue);
      expect(settings.progressDisplay, BookProgressDisplay.percentage);
      await settings.setShowSeries(false);
      await settings.setShowProgressBar(false);
      await settings.setProgressDisplay(BookProgressDisplay.pages);
      final restored = LocalLibraryPreferences(prefs)..load();
      addTearDown(restored.dispose);
      expect(restored.showSeries, isFalse);
      expect(restored.showProgressBar, isFalse);
      expect(restored.progressDisplay, BookProgressDisplay.pages);
    },
  );

  test(
    'measured chapter pages are optional display data and scroll clears them',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final state = LibraryState(prefs);
      addTearDown(state.dispose);
      expect(state.readingProgressLabel(book), '未读');
      await state.savePosition(
        novel: book,
        chapter: 0,
        offset: .5,
        maximum: 1,
        width: 320,
        paragraphIndex: 3,
        textOffset: 9,
        chapterPage: 3,
        chapterPages: 5,
      );
      expect(state.readingFractionForNovel(book), .25);
      expect(state.readingProgressLabel(book), '25.0%');
      expect(state.readingProgressLabel(book, pages: true), '第 1/2 章 · 3/5 页');
      final copy = ReadingPosition.fromJson(
        state.positionFor(book.id)!.toJson(),
      );
      expect(copy.chapterPage, 3);
      expect(copy.chapterPages, 5);
      expect(copy.paragraphIndex, 3);
      expect(copy.textOffset, 9);
      final invalid = ReadingPosition.fromJson({
        ...copy.toJson(),
        'chapterPage': 10,
      });
      expect(invalid.chapterPage, isNull);
      await state.savePosition(
        novel: book,
        chapter: 1,
        offset: 10,
        maximum: 100,
        width: 320,
        paragraphIndex: 2,
        textOffset: 7,
      );
      expect(state.positionFor(book.id)!.chapterPage, isNull);
      expect(state.readingProgressLabel(book, pages: true), '第 2/2 章 · 页码待分页');
      await state.savePosition(
        novel: book,
        chapter: 1,
        offset: 1,
        maximum: 1,
        width: 320,
        chapterPage: 5,
        chapterPages: 5,
      );
      expect(state.readingFractionForNovel(book), 1);
      expect(state.readingProgressLabel(book), '已读完');
    },
  );

  for (final density in [
    const BookGridDensity.auto(),
    ...BookGridSize.values.map(BookGridDensity.sized),
  ]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        'grid slots align with missing series and wrapping title: ${density.value} scale $scale',
        (tester) async {
          tester.view.physicalSize = const Size(900, 1200);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final books = [
            book,
            const Novel(
              id: 1043,
              title: '短书名',
              author: '',
              genre: '',
              summary: '',
              colors: [Colors.grey, Colors.blue],
            ),
          ];
          await tester.pumpWidget(
            MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(scale),
                  disableAnimations: true,
                ),
                child: child!,
              ),
              home: Scaffold(
                body: CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.all(24),
                      sliver: BookCollectionSliver(
                        grid: true,
                        gridDensity: density,
                        gridShowSeries: true,
                        gridShowProgressBar: true,
                        itemCount: books.length,
                        itemBuilder: (context, index) => BookGridTile(
                          key: ValueKey('aligned-tile-$index'),
                          book: books[index],
                          onTap: () {},
                          trailing: const SizedBox.shrink(),
                          seriesLabel: index == 0 ? '系列 · 测试' : null,
                          progress: index == 0 ? '第 5/16 章 · 8/25 页' : '未读',
                          progressValue: index == 0 ? .3 : 0,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          for (final slot in ['title', 'author', 'series']) {
            final a = tester.getRect(
              find.byKey(ValueKey('grid-$slot-slot-1042')),
            );
            final b = tester.getRect(
              find.byKey(ValueKey('grid-$slot-slot-1043')),
            );
            expect(a.top, closeTo(b.top, .01));
            expect(a.bottom, closeTo(b.bottom, .01));
          }
          final a = tester.getRect(
            find.descendant(
              of: find.byKey(const ValueKey('aligned-tile-0')),
              matching: find.byType(LinearProgressIndicator),
            ),
          );
          final b = tester.getRect(
            find.descendant(
              of: find.byKey(const ValueKey('aligned-tile-1')),
              matching: find.byType(LinearProgressIndicator),
            ),
          );
          expect(a.top, closeTo(b.top, .01));
          expect(a.bottom, closeTo(b.bottom, .01));
          expect(
            tester.getRect(find.byKey(const ValueKey('aligned-tile-0'))).bottom,
            closeTo(
              tester
                  .getRect(find.byKey(const ValueKey('aligned-tile-1')))
                  .bottom,
              .01,
            ),
          );
        },
      );
    }
  }

  for (final size in BookGridSize.values) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('grid $size grows metadata for actual text scale $scale', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(320, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        // Model a font with taller metrics than the layout's initial budget.
        final geometry = BookGridViewport(
          width: 272,
          height: 780,
          textScaler: TextScaler.noScaling,
          showSeries: true,
          showProgressBar: true,
        ).resolve(BookGridDensity.sized(size));
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
                disableAnimations: true,
              ),
              child: child!,
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                child: BookGridScope(
                  geometry: geometry,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: geometry.cellWidth,
                      child: BookGridTile(
                        key: const ValueKey('overflow-tile'),
                        book: book,
                        onTap: () {},
                        trailing: const SizedBox(width: 24),
                        seriesLabel: '很长的系列名称',
                        progress: '第 1/2 章 · 3/5 页',
                        progressValue: .25,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final tile = tester.getRect(
          find.byKey(const ValueKey('overflow-tile')),
        );
        final bar = tester.getRect(find.byType(LinearProgressIndicator));
        expect(bar.bottom, lessThanOrEqualTo(tile.bottom));
        expect(bar.left, greaterThanOrEqualTo(tile.left));
        expect(bar.right, lessThanOrEqualTo(tile.right));
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator),
              )
              .value,
          .25,
        );
      });
    }
  }

  for (final brightness in Brightness.values) {
    testWidgets(
      'resume information and footer open the same saved chapter on $brightness',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final state = await LibraryState.load();
        addTearDown(state.dispose);
        await state.savePosition(
          novel: book,
          chapter: 1,
          offset: .11,
          maximum: 1,
          width: 390,
        );
        final opened = <int>[];
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: DetailPage(
              novel: book,
              state: state,
              repository: const DemoNovelRepository(),
              onRead: opened.add,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final information = find.byKey(
          const ValueKey('detail-resume-information'),
        );
        await tester.ensureVisible(information);
        await tester.pumpAndSettle();
        await tester.tap(information);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('detail-read-button')));
        await tester.pumpAndSettle();
        expect(opened, [1, 1]);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'grid and list retain series and progress at large text in $brightness',
      (tester) async {
        tester.view.physicalSize = const Size(320, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final geometry = BookGridViewport(
          width: 272,
          height: 780,
          textScaler: TextScaler.linear(2),
          showSeries: true,
          showProgressBar: true,
        ).resolve(const BookGridDensity.sized(BookGridSize.small));
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(2),
                disableAnimations: true,
              ),
              child: child!,
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      BookGridScope(
                        geometry: geometry,
                        child: SizedBox(
                          width: geometry.cellWidth,
                          child: BookGridTile(
                            book: book,
                            onTap: () {},
                            trailing: const SizedBox(width: 48),
                            progress: '第 1/2 章 · 3/5 页',
                            progressValue: .25,
                            seriesLabel: '系列 · 星空旅人',
                          ),
                        ),
                      ),
                      NovelRow(
                        novel: book,
                        onTap: () {},
                        progress: '25.0%',
                        progressValue: .25,
                        seriesLabel: '系列 · 星空旅人',
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('系列 · 星空旅人'), findsNWidgets(2));
        expect(find.byType(LinearProgressIndicator), findsNWidgets(2));
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final width in [320.0, 1100.0]) {
    testWidgets(
      'shelf author progress updates from real history at width $width',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final state = LibraryState(await SharedPreferences.getInstance());
        addTearDown(state.dispose);
        tester.view.physicalSize = Size(width, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: ArchiveFileCarousel(
                  books: const [book],
                  library: state,
                  reduceMotion: true,
                  repeatFill: false,
                  onOpen: (_, _) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final progress = find.byKey(
          const ValueKey('shelf-author-progress-1042'),
        );
        expect(tester.widget<LinearProgressIndicator>(progress).value, 0);
        expect(
          find.byKey(const ValueKey('shelf-author-percentage-1042')),
          findsOneWidget,
        );
        expect(find.text('0%'), findsWidgets);
        await state.savePosition(
          novel: book,
          chapter: 0,
          offset: .5,
          maximum: 1,
          width: width,
        );
        await tester.pumpAndSettle();
        expect(tester.widget<LinearProgressIndicator>(progress).value, .25);
        expect(find.text('25%'), findsWidgets);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final width in [320.0, 390.0]) {
    testWidgets('pure grid reserves real font metrics at width $width', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final loader = FontLoader('GridMetricsRegression')
          ..addFont(
            rootBundle.load('assets/fonts/ReadingSerifDisplay-Bold.ttf'),
          );
        await loader.load();
      });
      tester.view.physicalSize = Size(width, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final scale in [1.0, 2.0]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              fontFamily: 'GridMetricsRegression',
              brightness: scale == 1 ? Brightness.light : Brightness.dark,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(
              body: CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.all(16),
                    sliver: BookCollectionSliver(
                      grid: true,
                      gridShowSeries: true,
                      gridShowProgressBar: true,
                      gridDensity: const BookGridDensity.sized(
                        BookGridSize.small,
                      ),
                      itemCount: 1,
                      itemBuilder: (context, index) => BookGridTile(
                        book: book,
                        onTap: () {},
                        trailing: const SizedBox(width: 48),
                        seriesLabel: '系列 · 链锯人',
                        progress: '96.3%',
                        progressValue: .963,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final metadata = tester.getRect(
          find.byKey(const ValueKey('grid-metadata-1042')),
        );
        final bar = tester.getRect(find.byType(LinearProgressIndicator));
        expect(bar.bottom, lessThanOrEqualTo(metadata.bottom + .1));
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'collection options expose independent progress and series controls',
    (tester) async {
      var bar = true, series = true;
      var display = BookProgressDisplay.percentage;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: BookCollectionViewOptions(
                    target: BookCollectionViewTarget.collection,
                    mode: BookCollectionMode.list,
                    onModeChanged: (_) {},
                    gridDensity: const BookGridDensity.auto(),
                    onGridDensityChanged: (_) {},
                    showProgressBar: bar,
                    showSeries: series,
                    progressDisplay: display,
                    onShowProgressBarChanged: (v) => setState(() => bar = v),
                    onShowSeriesChanged: (v) => setState(() => series = v),
                    onProgressDisplayChanged: (v) =>
                        setState(() => display = v),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('显示阅读进度条'), findsOneWidget);
      expect(find.text('显示系列信息'), findsOneWidget);
      await tester.tap(find.text('页码'));
      await tester.pumpAndSettle();
      expect(display, BookProgressDisplay.pages);
      expect(tester.takeException(), isNull);
    },
  );
}
