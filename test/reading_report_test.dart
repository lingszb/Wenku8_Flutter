import 'package:wenku8_flutter/reading_activity.dart';
import 'package:wenku8_flutter/reading_report_options.dart';

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wenku8_flutter/catalog.dart';
import 'package:wenku8_flutter/library_state.dart';
import 'package:wenku8_flutter/reading_moment_export.dart';
import 'package:wenku8_flutter/reading_report_page.dart';
import 'package:wenku8_flutter/reading_report_range.dart';

void main() {
  test('visible pages settle once and merge without double counting', () async {
    final store = ReadingActivityStore();
    final day = DateTime(2026, 4, 12);
    var elapsed = Duration.zero;
    final session = ReadingActivitySession(
      store: store,
      bookId: 42,
      now: () => day.add(elapsed),
      elapsed: () => elapsed,
    );
    session.recordVisiblePage(88);
    session.setActive(true);
    elapsed = const Duration(seconds: 2);
    session.recordVisiblePage(31);
    session.recordVisiblePage(0);
    session.dispose();
    final copy = ReadingActivityStore(record: store.encode());
    await copy.mergeRecord(store.encode());
    expect(copy.volumeBetween(day, day), (pages: 2, characters: 31));
    expect(copy.volumeBetween(DateTime(2026), DateTime(2026, 3)), isNull);
    copy.dispose();
    store.dispose();
  });

  test('report signature and palette survive reopening', () async {
    SharedPreferences.setMockInitialValues({});
    await const ReadingReportOptions(
      palette: ReadingReportPalette.plum,
      nickname: '小满',
      signature: false,
    ).save();
    final saved = await ReadingReportOptions.load();
    expect(saved.palette, ReadingReportPalette.plum);
    expect(saved.nickname, '小满');
    expect(saved.signature, isFalse);
  });

  testWidgets('historical report and PNG share the selected interval', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await const ReadingReportOptions(
      palette: ReadingReportPalette.blue,
      nickname: '秋水',
      signature: true,
    ).save();
    final state = await LibraryState.load();
    addTearDown(state.dispose);
    for (final day in [2, 9]) {
      await state.readingActivity.recordInterval(
        bookId: 1042,
        startedAt: DateTime(2026, 1, day, 12),
        elapsed: Duration(minutes: day),
      );
    }
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: ReadingReportPage(
          state: state,
          repository: const DemoNovelRepository(),
          now: DateTime(2026, 1, 10),
          initialRange: ReadingReportRange(
            from: DateTime(2026, 1, 1),
            until: DateTime(2026, 1, 3),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('2026.01.01 — 2026.01.03'), findsOneWidget);
    expect(find.text('选择日期范围'), findsNothing);
    final finder = find.byType(ReadingReportCard);
    final card = tester.widget<ReadingReportCard>(finder);
    expect(card.options.palette, ReadingReportPalette.blue);
    expect(find.text('秋水'), findsOneWidget);
    expect(card.data.periodSeconds, 120);
    expect(card.data.seconds, [null, 120, 0]);
    final context = tester.element(finder);
    final png = await tester.runAsync(
      () => renderReadingCardPng(
        context,
        ReadingReportCard(card.data, options: card.options),
      ),
    );
    final header = ByteData.sublistView(png!);
    expect(header.getUint32(0), 0x89504e47);
    expect(header.getUint32(16), inInclusiveRange(1, 1080));
    expect(header.getUint32(20), inInclusiveRange(1, 4500));
    expect(tester.takeException(), isNull);
  });
}
