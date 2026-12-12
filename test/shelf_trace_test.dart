import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wenku8_flutter/archive_wave.dart';
import 'package:wenku8_flutter/catalog.dart';

void main() {
  for (final (count, loop) in [(10, true), (500, false), (500, true)]) {
    testWidgets('fixed shelf trace count=$count loop=$loop', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final books = List.generate(count, (i) => Novel(
        id: i + 1, title: 'Book $i', author: 'Writer',
        genre: '', summary: '', colors: const [Colors.blue, Colors.grey],
      ));
      final start = loop ? 0 : count ~/ 2;
      await tester.pumpWidget(MaterialApp(home: Scaffold(
        body: ArchiveFileCarousel(books: books, initialIndex: start, repeatFill: loop, onOpen: (_, _) {}),
      )));
      await tester.pumpAndSettle();
      final scene = tester.renderObject<ArchiveShelfSceneRender>(
        find.byElementPredicate(
          (e) => e is RenderObjectElement && e.renderObject is ArchiveShelfSceneRender,
        ),
      );
      final scroll = tester.state<ScrollableState>(
        find.byKey(const ValueKey('archive-file-carousel')),
      );
      final samples = <int>[];
      var rebuilt = 0, peak = 0;
      final slots = find.byWidgetPredicate((w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('archive-slot-'));
      Map<Key, Widget> bank() => {
        for (final w in tester.widgetList<Widget>(slots)) w.key!: w,
      };
      var previous = bank();
      for (var round = 0; round < 6; round++) {
        for (var step = 1; step <= 48; step++) {
          final lane = step <= 12 ? step : step <= 36 ? 24 - step : step - 48;
          final clock = Stopwatch()..start();
          scroll.position.jumpTo((start + lane * 2) * scene.debugPitch);
          await tester.pump(const Duration(milliseconds: 16));
          clock.stop();
          final current = bank();
          final changes = current.entries.where((e) =>
              !identical(previous[e.key], e.value)).length;
          previous = current;
          if (round == 0) continue;
          rebuilt += changes;
          if (changes > peak) peak = changes;
          samples.add(clock.elapsedMicroseconds);
        }
      }
      expect(previous, isNotEmpty);
      if (const bool.fromEnvironment('CHECK_SHELF_REUSE', defaultValue: true)) {
        expect(peak, lessThanOrEqualTo(8));
      }
      expect(scene.debugFocus, closeTo(start.toDouble(), .001));
      samples.sort();
      debugPrint('SHELF_TRACE count=$count loop=$loop steps=${samples.length} changed=$rebuilt peak=$peak '
          'p50_us=${samples[119]} p95_us=${samples[227]} max_us=${samples.last}');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
