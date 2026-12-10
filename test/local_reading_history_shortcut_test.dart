import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wenku8_flutter/catalog.dart';
import 'package:wenku8_flutter/library_state.dart';
import 'package:wenku8_flutter/local_books.dart';
import 'package:wenku8_flutter/local_library_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('reading history belongs to the shelf header', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    final state = LibraryState(await SharedPreferences.getInstance());
    // Widget tests use fake async; real asynchronous I/O cannot complete there.
    final output = Directory('.tmp/verification')..createSync(recursive: true);
    final root = output.createTempSync('local-header-history-');
    final books = LocalBookStore(root);
    addTearDown(() {
      books.dispose();
      state.dispose();
      root.deleteSync(recursive: true);
    });

    Future<void> showHeader({required bool showcase}) => tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: LocalLibraryPage(
              books: books,
              state: state,
              repository: const DemoNovelRepository(),
              showcase: showcase,
              showHeader: false,
              onOpen: (_, _) {},
            ).buildHeader(context),
          ),
        ),
      ),
    );

    final history = find.byKey(const ValueKey('shelf-reading-history'));
    await showHeader(showcase: false);
    expect(find.byKey(const ValueKey('local-import-book')), findsOneWidget);
    expect(find.byKey(const ValueKey('local-batch-organizer')), findsOneWidget);
    expect(find.byKey(const ValueKey('local-search')), findsOneWidget);
    expect(history, findsNothing);

    await showHeader(showcase: true);
    expect(find.byKey(const ValueKey('local-import-book')), findsNothing);
    expect(find.byKey(const ValueKey('local-batch-organizer')), findsNothing);
    expect(history, findsOneWidget);

    await tester.tap(history);
    await tester.pumpAndSettle();
    expect(find.text('暂无阅读历史'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
