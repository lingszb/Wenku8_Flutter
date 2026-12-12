import 'package:wenku8_flutter/local_series_editor.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wenku8_flutter/archive_icons.dart';
import 'package:wenku8_flutter/book_documents.dart';
import 'package:wenku8_flutter/catalog.dart';
import 'package:wenku8_flutter/library_state.dart';
import 'package:wenku8_flutter/local_books.dart';
import 'package:wenku8_flutter/local_book_batch_page.dart';
import 'package:wenku8_flutter/local_book_removal.dart';
import 'package:wenku8_flutter/local_book_series.dart';
import 'package:wenku8_flutter/local_import_batch.dart';
import 'package:wenku8_flutter/local_import_groups.dart';
import 'package:wenku8_flutter/local_library_page.dart';

class BatchBooks extends LocalBookStore {
  BatchBooks() : super(Directory('.tmp/verification/batch-test-unused'));
  final coverWrites = <(int, String)>[];

  @override
  Future<Novel> setCover(int id, String path) async {
    coverWrites.add((id, path));
    return book(id)!;
  }

  static const first = Novel(
    id: 0x60000001,
    title: '星空旅人 2',
    author: '作者甲',
    genre: '',
    summary: '',
    colors: [],
  );
  static const second = Novel(
    id: 0x60000002,
    title: '星空旅人 1',
    author: '作者甲',
    genre: '',
    summary: '',
    colors: [],
  );
  static const third = Novel(
    id: 0x60000003,
    title: '另一部有着很长很长名字的书籍测试窄屏文字换行',
    author: '作者乙',
    genre: '',
    summary: '',
    colors: [],
  );
  @override
  List<Novel> get books => [first, second, third];
  @override
  List<Novel> get originals => books;
  @override
  Novel? book(int id) => books.where((b) => b.id == id).firstOrNull;
  @override
  bool contains(int id) => book(id) != null;
  @override
  LocalSeriesHint? seriesHint(int id) => id == first.id
      ? const LocalSeriesHint('星空旅人', 2)
      : id == second.id
      ? const LocalSeriesHint('星空旅人', 1)
      : null;
}

class SupplementBooks extends BatchBooks {
  @override
  List<Novel> get books => [
    ...super.books,
    for (final (id, title, author) in const [
      (4, '《星空旅人》番外 夏日', '本地书籍'),
      (5, '星空旅人 SS', '作者甲'),
      (6, '星空旅人外传', '作者乙'),
      (7, '星空旅人归来 番外', '作者甲'),
      (8, '独立故事', '作家'),
      (9, '【番外】独立故事', '作家'),
    ])
      Novel(
        id: 0x60000000 + id,
        title: title,
        author: author,
        genre: '',
        summary: '',
        colors: const [],
      ),
  ];
}

class CoverLibrary extends LibraryState {
  CoverLibrary(super.preferences);

  @override
  Future<void> setShelfMembership(
    int id,
    bool present, {
    Novel? novel,
    int? restoredAddedAt,
  }) async {}
}

class BatchImages extends BookDocuments {
  final released = <String>[];
  var picked = 0;
  int? cancelAt;

  @override
  Future<BookDocumentSelection?> pickImage() async {
    picked++;
    return picked == cancelAt
        ? null
        : BookDocumentSelection(name: '封面$picked.png', path: 'cover-$picked');
  }

  @override
  Future<void> releaseBooks(Iterable<BookDocumentSelection> books) async {
    released.addAll(books.map((book) => book.path!));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences preferences;
  late LibraryState library;
  late BatchBooks books;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    library = LibraryState(preferences);
    books = BatchBooks();
  });
  tearDown(() {
    library.dispose();
    books.dispose();
  });

  test('hide and restore keep books and survive state reload', () async {
    final result = await removeLocalBooks(
      ids: [BatchBooks.first.id],
      choice: LocalBookRemoval.shelfOnly,
      books: books,
      library: library,
    );
    expect(result.removed, {BatchBooks.first.id});
    expect(result.failed, isEmpty);
    expect(books.contains(BatchBooks.first.id), isTrue);
    expect(library.localBookVisible(BatchBooks.first.id), isFalse);
    final reloaded = LibraryState(preferences);
    expect(reloaded.localBookVisible(BatchBooks.first.id), isFalse);
    await reloaded.setLocalBooksHidden([BatchBooks.first.id], false);
    expect(reloaded.localBookVisible(BatchBooks.first.id), isTrue);
    expect(preferences.getStringList('local_shelf_hidden'), isEmpty);
    reloaded.dispose();
  });

  test('series review sorts selected volumes and never mutates books', () {
    final groups = localImportGroups(books, [
      BatchBooks.first.id,
      BatchBooks.second.id,
      BatchBooks.third.id,
    ]);
    expect(groups, hasLength(1));
    expect(groups.single.volumes.map((v) => v.bookId), [
      BatchBooks.second.id,
      BatchBooks.first.id,
    ]);
    expect(books.books, hasLength(3));
    expect(localImportGroups(books, [BatchBooks.third.id]), isEmpty);
  });

  test('supplements need a matching main title and unambiguous authors', () {
    final store = SupplementBooks();
    addTearDown(store.dispose);
    List<int> ids(List<int> values) => values.map((v) => 0x60000000 + v).toList();
    final groups = suggestSupplementGroups(store, ids([1, 2, 4, 5, 7, 8, 9]));
    expect(groups, hasLength(2));
    expect(groups.first.volumes.map((v) => v.bookId), ids([2, 1, 4, 5]));
    expect(groups.last.volumes.map((v) => v.bookId), ids([8, 9]));
    expect(suggestSupplementGroups(store, ids([1, 4, 6])), isEmpty);
    expect(suggestSupplementGroups(store, ids([4, 5])), isEmpty);
    expect(suggestSupplementGroups(store, ids([1, 7])), isEmpty);
  });

  testWidgets('batch classification uses the shared create and select flow', (tester) async {
    final ids = {BatchBooks.first.id, BatchBooks.second.id};
    await tester.pumpWidget(MaterialApp(
      home: LocalBookBatchPage(books: books, library: library, selected: ids),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('批量分类'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移动分类'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('category-create')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('category-name')), '番外');
    await tester.tap(find.byKey(const ValueKey('category-save')));
    await tester.pumpAndSettle();
    final org = library.organization;
    final group = org.groups.keys.single;
    expect(org.groupOf(BatchBooks.first.id), isNot(group));
    final row = find.byKey(ValueKey('category-select-$group'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    for (final id in ids) {
      expect(org.groupOf(id), group);
    }
    expect(org.groupOf(BatchBooks.third.id), isNot(group));
  });

  testWidgets('single book title matches stay scoped and require confirmation', (tester) async {
    final store = SupplementBooks();
    addTearDown(store.dispose);
    await tester.pumpWidget(MaterialApp(home: LocalSeriesEditor(
      book: store.books.last, books: store, library: library,
    )));
    await tester.pumpAndSettle();
    final button = find.byKey(const ValueKey('series-title-match'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.textContaining('独立故事 ·'), findsOneWidget);
    expect(find.textContaining('星空旅人'), findsNothing);
    await tester.tap(find.textContaining('独立故事 ·'));
    await tester.pumpAndSettle();
    expect(store.series, isEmpty);
  });

  testWidgets('regex review is opt-in and leaves originals untouched', (tester) async {
    final store = SupplementBooks();
    addTearDown(store.dispose);
    await tester.pumpWidget(MaterialApp(
      home: LocalBookBatchPage(books: store, library: library),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('推荐合并'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('书名正则匹配'));
    await tester.pumpAndSettle();
    expect(find.text('找到 2 组疑似合并项'), findsOneWidget);
    expect(find.textContaining('确认合并 '), findsNothing);
    expect(store.series, isEmpty);
  });

  testWidgets('local library opens the organizer independently of import', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: LocalLibraryPage(books: books, state: library, onOpen: (_, _) {}),
      ),
    );
    expect(find.text('正在整理本地书库'), findsNothing);
    expect(find.text(BatchBooks.first.title), findsWidgets);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('local-import-book')), findsOneWidget);
    final organizer = find.byKey(const ValueKey('local-batch-organizer'));
    final icon = tester.widget<ArchiveIcon>(
      find.descendant(of: organizer, matching: find.byType(ArchiveIcon)),
    );
    expect(ArchiveIconSymbols.resolve(icon.icon), ArchiveSymbol.wand);
    expect(icon.animate, isTrue);
    await tester.tap(organizer);
    await tester.pumpAndSettle();
    expect(find.byType(LocalBookBatchPage), findsOneWidget);
    expect(find.text('推荐合并'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final (mode, cancel) in [
    ('共用一张图片', false),
    ('按勾选顺序逐本配图', false),
    ('按勾选顺序逐本配图', true),
  ]) {
    testWidgets('cover queue $mode picker cancellation $cancel', (
      tester,
    ) async {
      final images = BatchImages()..cancelAt = cancel ? 2 : null;
      final coverLibrary = CoverLibrary(preferences);
      addTearDown(coverLibrary.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: LocalBookBatchPage(
            books: books,
            library: coverLibrary,
            documents: images,
          ),
        ),
      );
      await tester.tap(find.text('批量封面'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(BatchBooks.second.title));
      await tester.pump();
      await tester.tap(find.text(BatchBooks.first.title));
      await tester.pumpAndSettle();
      expect(find.text('队列第 1 本 · 作者甲'), findsOneWidget);
      await tester.tap(find.text('更换封面'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(mode));
      await tester.pumpAndSettle();

      if (mode == '按勾选顺序逐本配图') {
        for (var i = 1; i <= 2; i++) {
          expect(find.text('选择图片 $i / 2'), findsOneWidget);
          await tester.tap(find.text('选择图片'));
          await tester.pumpAndSettle();
        }
      }

      expect(books.coverWrites, isEmpty);
      if (cancel) {
        expect(images.released, ['cover-1']);
      } else {
        expect(find.text('1. ${BatchBooks.second.title}'), findsOneWidget);
        expect(find.text('2. ${BatchBooks.first.title}'), findsOneWidget);
        await tester.tap(find.widgetWithText(TextButton, '更换封面'));
        await tester.pumpAndSettle();
        expect(books.coverWrites, [
          (BatchBooks.second.id, 'cover-1'),
          (BatchBooks.first.id, mode == '共用一张图片' ? 'cover-1' : 'cover-2'),
        ]);
        expect(images.released, ['cover-1', if (mode != '共用一张图片') 'cover-2']);
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final (size, scale) in [
    (const Size(320, 640), 1.0),
    (const Size(390, 844), 1.6),
  ]) {
    testWidgets('search selection persists at $size scale $scale', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: LocalBookBatchPage(books: books, library: library),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.enterText(find.byType(TextField), '作者甲');
      await tester.pump();
      await tester.tap(find.text('全选结果'));
      await tester.pump();
      expect(find.text('已选 2 本'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '另一部');
      await tester.pump();
      expect(find.text('已选 2 本'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
