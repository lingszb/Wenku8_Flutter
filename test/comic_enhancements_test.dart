import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wenku8_flutter/comic_image_enhancements.dart';
import 'package:wenku8_flutter/comic_reader_view.dart';
import 'package:wenku8_flutter/reader_illustrations.dart';

/// Tiny valid 1x1 PNG used where image content is irrelevant.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

String _localUrl(int index) => 'wenku-local://1610612736/enh-${index + 1}.png';

/// Builds a solid-color RGBA buffer.
Uint8List _solid(int width, int height, int r, int g, int b, [int a = 255]) {
  final bytes = Uint8List(width * height * 4);
  for (var i = 0; i < bytes.length; i += 4) {
    bytes[i] = r;
    bytes[i + 1] = g;
    bytes[i + 2] = b;
    bytes[i + 3] = a;
  }
  return bytes;
}

/// Paints a darker content rectangle inside a [border] margin.
Uint8List _framed({
  required int width,
  required int height,
  required int left,
  required int top,
  required int right,
  required int bottom,
  List<int> border = const [255, 255, 255],
  List<int> content = const [120, 40, 40],
}) {
  final bytes = _solid(width, height, border[0], border[1], border[2]);
  for (var y = top; y < height - bottom; y++) {
    for (var x = left; x < width - right; x++) {
      final o = (y * width + x) * 4;
      bytes[o] = content[0];
      bytes[o + 1] = content[1];
      bytes[o + 2] = content[2];
    }
  }
  return bytes;
}

Future<Uint8List> _solidPng(int width, int height, int r, int g, int b) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = Color.fromARGB(255, r, g, b),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  test(
    'page decode scales by screen and split, caps area and never upscales',
    () {
      expect(comicDecodeWidth(const Size(640, 800), 1080), isNull);
      expect(comicDecodeWidth(const Size(4000, 2000), 800), 1600);
      expect(comicDecodeWidth(const Size(4000, 2000), 800, detail: false), 800);
      expect(
        comicDecodeWidth(
          const Size(4000, 2000),
          800,
          fraction: .5,
          detail: false,
        ),
        1600,
      );
      expect(comicDecodeWidth(const Size(4000, 2000), 800, fraction: .5), 3200);
      final width = comicDecodeWidth(const Size(4000, 16000), 1440)!;
      expect(width * width * 4, lessThanOrEqualTo(8 * 1024 * 1024));
    },
  );
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ComicReaderPreferences enhancements', () {
    test('defaults include new fields', () {
      const prefs = ComicReaderPreferences();
      expect(prefs.spreadMode, ComicSpreadMode.fit);
      expect(prefs.cropBorders, isFalse);
      expect(prefs.loupeEnabled, isTrue);
    });

    test('copyWith, json round trip, equality and toString', () {
      const custom = ComicReaderPreferences(
        spreadMode: ComicSpreadMode.splitRtl,
        cropBorders: true,
        loupeEnabled: false,
      );
      expect(ComicReaderPreferences.decode(custom.encode()), custom);
      expect(ComicReaderPreferences.fromJson(custom.toJson()), custom);
      expect(
        custom.hashCode,
        ComicReaderPreferences.fromJson(custom.toJson()).hashCode,
      );
      expect(custom.toString(), contains('splitRtl'));
      expect(custom.toString(), contains('cropBorders: true'));

      final edited = custom.copyWith(
        spreadMode: ComicSpreadMode.splitLtr,
        loupeEnabled: true,
      );
      expect(edited.spreadMode, ComicSpreadMode.splitLtr);
      expect(edited.cropBorders, isTrue);
      expect(edited.loupeEnabled, isTrue);
      expect(edited, isNot(custom));
    });

    test('legacy JSON without new fields falls back to defaults', () {
      final legacy = ComicReaderPreferences.decode(
        jsonEncode({
          'mode': 'ltr',
          'backgroundColor': 'milk',
          'imageFit': 'fitWidth',
          'invertTapZones': true,
        }),
      );
      expect(legacy.mode, ComicReadingMode.ltr);
      expect(legacy.backgroundColor, ComicBackgroundColor.milk);
      expect(legacy.imageFit, ComicImageFit.fitWidth);
      expect(legacy.invertTapZones, isTrue);
      expect(legacy.spreadMode, ComicSpreadMode.fit);
      expect(legacy.cropBorders, isFalse);
      expect(legacy.loupeEnabled, isTrue);

      // Malformed new fields also fall back safely.
      final junk = ComicReaderPreferences.fromJson({
        'spreadMode': 'diagonal',
        'cropBorders': 'yes',
        'loupeEnabled': 0,
      });
      expect(junk.spreadMode, ComicSpreadMode.fit);
      expect(junk.cropBorders, isFalse);
      expect(junk.loupeEnabled, isTrue);
    });
  });

  group('wide spread splitting', () {
    test('isComicWideSpread thresholds', () {
      expect(isComicWideSpread(const Size(100, 200)), isFalse);
      expect(isComicWideSpread(const Size(100, 100)), isFalse);
      // Slightly wide square stays whole.
      expect(isComicWideSpread(const Size(110, 100)), isFalse);
      expect(isComicWideSpread(const Size(114, 100)), isFalse);
      expect(isComicWideSpread(const Size(116, 100)), isTrue);
      expect(isComicWideSpread(const Size(200, 100)), isTrue);
      expect(isComicWideSpread(const Size(300, 0)), isFalse);
    });

    test('slot mapping keeps order and original page index', () {
      final sizes = <int, Size>{
        0: const Size(75, 100), // tall
        1: const Size(110, 100), // slightly wide square
        2: const Size(200, 100), // wide spread
        3: const Size(100, 100),
      };

      final fit = comicDisplaySlots(
        pageCount: 4,
        pageSizes: sizes,
        mode: ComicSpreadMode.fit,
      );
      expect(fit.map((s) => s.pageIndex), [0, 1, 2, 3]);
      expect(fit.every((s) => s.half == ComicSpreadHalf.full), isTrue);

      final rtl = comicDisplaySlots(
        pageCount: 4,
        pageSizes: sizes,
        mode: ComicSpreadMode.splitRtl,
      );
      expect(rtl, [
        (pageIndex: 0, half: ComicSpreadHalf.full),
        (pageIndex: 1, half: ComicSpreadHalf.full),
        (pageIndex: 2, half: ComicSpreadHalf.right),
        (pageIndex: 2, half: ComicSpreadHalf.left),
        (pageIndex: 3, half: ComicSpreadHalf.full),
      ]);

      final ltr = comicDisplaySlots(
        pageCount: 4,
        pageSizes: sizes,
        mode: ComicSpreadMode.splitLtr,
      );
      expect(ltr.sublist(2, 4), [
        (pageIndex: 2, half: ComicSpreadHalf.left),
        (pageIndex: 2, half: ComicSpreadHalf.right),
      ]);

      // Unknown sizes stay whole; the first slot of page 2 is its first half.
      final partial = comicDisplaySlots(
        pageCount: 3,
        pageSizes: {2: const Size(200, 100)},
        mode: ComicSpreadMode.splitRtl,
      );
      expect(partial, [
        (pageIndex: 0, half: ComicSpreadHalf.full),
        (pageIndex: 1, half: ComicSpreadHalf.full),
        (pageIndex: 2, half: ComicSpreadHalf.right),
        (pageIndex: 2, half: ComicSpreadHalf.left),
      ]);
      expect(comicSlotForPage(partial, 2), 2);
      expect(comicSlotForPage(partial, 1), 1);
      expect(comicSlotForPage(partial, 99), 0);
      expect(comicSlotForPage(const [], 1), 0);
    });

    test('geometry clips halves and crops without re-encoding', () {
      const imageSize = Size(200, 100);
      final rightHalf = comicPageGeometry(
        imageSize: imageSize,
        boxSize: const Size(390, 844),
        fit: ComicImageFit.contain,
        naturalSize: false,
        half: ComicSpreadHalf.right,
      );
      final leftHalf = comicPageGeometry(
        imageSize: imageSize,
        boxSize: const Size(390, 844),
        fit: ComicImageFit.contain,
        naturalSize: false,
        half: ComicSpreadHalf.left,
      );
      // Half-width (100x100) content fits the 390-wide box at 3.9x by width.
      expect(rightHalf.sourceRect, const Rect.fromLTWH(0.5, 0, 0.5, 1));
      expect(rightHalf.displayRect.width, closeTo(390, 0.01));
      expect(rightHalf.displayRect.height, closeTo(390, 0.01));
      expect(rightHalf.displayRect.left, closeTo(0, 0.01));
      // Right half starts at the image midpoint; left half starts at zero.
      expect(rightHalf.imageRect.left, closeTo(-390, 0.01));
      expect(leftHalf.sourceRect, const Rect.fromLTWH(0, 0, 0.5, 1));
      expect(leftHalf.imageRect.left, closeTo(0, 0.01));

      final cropped = comicPageGeometry(
        imageSize: imageSize,
        boxSize: const Size(100, 100),
        fit: ComicImageFit.contain,
        naturalSize: false,
        crop: const Rect.fromLTRB(0.1, 0.1, 0.9, 0.9),
      );
      expect(cropped.sourceRect, const Rect.fromLTRB(0.1, 0.1, 0.9, 0.9));
      // 160x80 source inside 100x100 box: width-limited at 0.625x.
      expect(cropped.displayRect.width, closeTo(100, 0.01));
      expect(cropped.displayRect.height, closeTo(50, 0.01));
      expect(cropped.displayRect.top, closeTo(25, 0.01));
      expect(cropped.imageRect.left, closeTo(-12.5, 0.01));
      expect(cropped.imageRect.top, closeTo(18.75, 0.01));
    });
  });

  group('detectComicContentRect', () {
    test('trims white margins on all sides and stays within safety caps', () {
      // 100x100 with 10px white border (10% per edge, under the 18% cap).
      final rgba = _framed(
        width: 100,
        height: 100,
        left: 10,
        top: 10,
        right: 10,
        bottom: 10,
      );
      final rect = detectComicContentRect(rgba, 100, 100);
      expect(rect.left, closeTo(0.10, 0.001));
      expect(rect.top, closeTo(0.10, 0.001));
      expect(rect.right, closeTo(0.90, 0.001));
      expect(rect.bottom, closeTo(0.90, 0.001));
    });

    test('trims black margins on all sides', () {
      final rgba = _framed(
        width: 100,
        height: 100,
        left: 5,
        top: 8,
        right: 5,
        bottom: 8,
        border: const [0, 0, 0],
        content: const [200, 200, 200],
      );
      final rect = detectComicContentRect(rgba, 100, 100);
      expect(rect.left, closeTo(0.05, 0.001));
      expect(rect.top, closeTo(0.08, 0.001));
      expect(rect.right, closeTo(0.95, 0.001));
      expect(rect.bottom, closeTo(0.92, 0.001));
    });

    test('trims a single-side margin only', () {
      final rgba = _framed(
        width: 100,
        height: 100,
        left: 0,
        top: 12,
        right: 0,
        bottom: 0,
      );
      final rect = detectComicContentRect(rgba, 100, 100);
      expect(rect.left, 0);
      expect(rect.right, closeTo(1, 0.001));
      expect(rect.top, closeTo(0.12, 0.001));
      expect(rect.bottom, closeTo(1, 0.001));
    });

    test('full content returns the full rect', () {
      final rgba = _solid(20, 20, 120, 130, 140);
      expect(
        detectComicContentRect(rgba, 20, 20),
        const Rect.fromLTRB(0, 0, 1, 1),
      );
    });

    test('all-white and all-black pages fall back to full rect', () {
      final white = _solid(40, 40, 255, 255, 255);
      final black = _solid(40, 40, 0, 0, 0);
      expect(
        detectComicContentRect(white, 40, 40),
        const Rect.fromLTRB(0, 0, 1, 1),
      );
      expect(
        detectComicContentRect(black, 40, 40),
        const Rect.fromLTRB(0, 0, 1, 1),
      );
    });

    test('per-edge cap (18%) and minimum remaining size (60%)', () {
      // Tiny content in the center: margins far exceed the caps.
      final rgba = _framed(
        width: 100,
        height: 100,
        left: 30,
        top: 30,
        right: 30,
        bottom: 30,
      );
      final rect = detectComicContentRect(rgba, 100, 100);
      expect(rect.left, closeTo(0.18, 0.001));
      expect(rect.top, closeTo(0.18, 0.001));
      expect(rect.right, closeTo(0.82, 0.001));
      expect(rect.bottom, closeTo(0.82, 0.001));

      // Left margin 18% and right margin 15% would keep only 67%; fine.
      // Simulate both sides at 18%: remaining 64% >= 60%.
      final both = _framed(
        width: 100,
        height: 100,
        left: 18,
        top: 0,
        right: 18,
        bottom: 0,
      );
      final bothRect = detectComicContentRect(both, 100, 100);
      expect(bothRect.width, closeTo(0.64, 0.001));
    });

    test('tolerates a few noisy pixels at the 1% tolerance', () {
      // 100px tall columns: a 100x100 framed image where one pixel on the
      // left margin is dark is still treated as margin (1%).
      final rgba = _framed(
        width: 100,
        height: 100,
        left: 10,
        top: 0,
        right: 0,
        bottom: 0,
      );
      // Corrupt one pixel in the left-most column with a dark value.
      rgba[(50 * 100 + 0) * 4] = 0;
      rgba[(50 * 100 + 0) * 4 + 1] = 0;
      rgba[(50 * 100 + 0) * 4 + 2] = 0;
      final rect = detectComicContentRect(rgba, 100, 100);
      expect(rect.left, closeTo(0.10, 0.001));

      // Too many dirty pixels (well above 1%) stop trimming immediately.
      final dirty = _framed(
        width: 100,
        height: 100,
        left: 10,
        top: 0,
        right: 0,
        bottom: 0,
      );
      for (var y = 0; y < 10; y++) {
        final o = (y * 100 + 0) * 4;
        dirty[o] = dirty[o + 1] = dirty[o + 2] = 50;
      }
      expect(
        detectComicContentRect(dirty, 100, 100),
        const Rect.fromLTRB(0, 0, 1, 1),
      );
    });

    test('degenerate input falls back to full rect', () {
      const full = Rect.fromLTRB(0, 0, 1, 1);
      expect(detectComicContentRect(Uint8List(0), 0, 10), full);
      expect(detectComicContentRect(Uint8List(0), 10, 0), full);
      expect(detectComicContentRect(Uint8List(4), 1, 1), full);
      expect(detectComicContentRect(Uint8List(8), 10, 10), full);
    });
  });

  group('ComicCropCache', () {
    test(
      'bounded LRU evicts oldest entries and refreshes on resolve',
      () async {
        final cache = ComicCropCache(maxEntries: 3);
        final rects = [
          const Rect.fromLTWH(0.1, 0, 0.8, 1),
          const Rect.fromLTWH(0.2, 0, 0.8, 1),
          const Rect.fromLTWH(0.3, 0, 0.8, 1),
          const Rect.fromLTWH(0.4, 0, 0.8, 1),
        ];
        cache.put('a', rects[0]);
        cache.put('b', rects[1]);
        cache.put('c', rects[2]);
        // A cached resolve touches the entry, so 'b' becomes the oldest.
        var detectorCalls = 0;
        final touched = await cache.resolve('a', () async {
          detectorCalls++;
          return const Rect.fromLTWH(0, 0, 1, 1);
        });
        expect(touched, rects[0]);
        expect(detectorCalls, 0);
        cache.put('d', rects[3]);
        expect(cache.length, 3);
        expect(cache.peek('b'), isNull);
        expect(cache.peek('a'), rects[0]);
        expect(cache.peek('d'), rects[3]);
      },
    );

    test('resolve dedupes concurrent callers and caches results', () async {
      final cache = ComicCropCache(maxEntries: 4);
      var calls = 0;
      final completer = Completer<Rect>();
      final first = cache.resolve('u', () {
        calls++;
        return completer.future;
      });
      final second = cache.resolve('u', () {
        calls++;
        return completer.future;
      });
      completer.complete(const Rect.fromLTWH(0.1, 0.1, 0.8, 0.8));
      final results = await Future.wait([first, second]);
      expect(calls, 1);
      expect(results[0], results[1]);
      final cached = await cache.resolve('u', () async {
        calls++;
        return const Rect.fromLTWH(0, 0, 1, 1);
      });
      expect(calls, 1);
      expect(cached, const Rect.fromLTWH(0.1, 0.1, 0.8, 0.8));
    });
  });

  group('detectComicContentRectFromBytes', () {
    test('detects white border from encoded PNG bytes', () async {
      // Build a 160x160 PNG: white background with a dark center square.
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 160, 160),
        Paint()..color = const Color(0xFFFFFFFF),
      );
      canvas.drawRect(
        const Rect.fromLTWH(16, 16, 128, 128),
        Paint()..color = const Color(0xFF604040),
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(160, 160);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      picture.dispose();
      final rect = await detectComicContentRectFromBytes(
        data!.buffer.asUint8List(),
      );
      expect(rect.left, closeTo(0.10, 0.02));
      expect(rect.top, closeTo(0.10, 0.02));
      expect(rect.right, closeTo(0.90, 0.02));
      expect(rect.bottom, closeTo(0.90, 0.02));
    });

    test('invalid bytes fall back to full rect', () async {
      final rect = await detectComicContentRectFromBytes(
        Uint8List.fromList([1, 2, 3, 4]),
      );
      expect(rect, const Rect.fromLTRB(0, 0, 1, 1));
    });
  });

  group('loupe geometry', () {
    test('center sits above focus and clamps inside the visible rect', () {
      const visible = Rect.fromLTWH(0, 0, 390, 844);
      final center = comicLoupeCenter(
        focus: const Offset(195, 400),
        visibleRect: visible,
      );
      expect(center.dx, 195);
      expect(center.dy, lessThan(400));

      final nearTop = comicLoupeCenter(
        focus: const Offset(5, 5),
        visibleRect: visible,
      );
      expect(nearTop.dx, greaterThanOrEqualTo(8 + 76));
      expect(nearTop.dy, greaterThanOrEqualTo(8 + 76));

      final nearRight = comicLoupeCenter(
        focus: const Offset(389, 843),
        visibleRect: visible,
      );
      expect(nearRight.dx, lessThanOrEqualTo(390 - 8 - 76));
      expect(nearRight.dy, lessThanOrEqualTo(844 - 8 - 76));
    });
  });

  group('ComicReaderView enhancements', () {
    final narrowPng = _png;
    late Uint8List widePng;
    late Uint8List tallPng;

    setUpAll(() async {
      // 200x100 -> ratio 2.0 (wide spread); 80x160 -> tall page.
      widePng = await _solidPng(200, 100, 120, 60, 60);
      tallPng = await _solidPng(40, 80, 60, 60, 120);
    });

    ComicPageSequence sequence(int count) => ComicPageSequence([
      for (var i = 0; i < count; i++)
        ComicReaderPage(
          url: _localUrl(i),
          chapterIndex: 0,
          chapterId: 301,
          paragraph: i,
        ),
    ]);

    /// 16x16 PNG with a white border and a dark center so border detection
    /// trims it down to roughly [inner].
    Future<Uint8List> borderedPng() async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 100, 100),
        Paint()..color = const Color(0xFFFFFFFF),
      );
      canvas.drawRect(
        const Rect.fromLTWH(10, 10, 80, 80),
        Paint()..color = const Color(0xFF406040),
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(100, 100);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      picture.dispose();
      return data!.buffer.asUint8List();
    }

    Future<void> pumpView(
      WidgetTester tester, {
      required ComicPageSequence pages,
      ComicReaderPreferences prefs = const ComicReaderPreferences(),
      ValueChanged<ComicReaderPreferences>? onPrefs,
      ComicPageLoader? loader,
      Size? Function(String url)? sizeResolver,
      ComicCropCache? cropCache,
      int initialIndex = 0,
      Size size = const Size(390, 844),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var selected = prefs;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, rebuild) => ComicReaderView(
              title: '增强测试',
              pages: pages,
              initialIndex: initialIndex,
              preferences: selected,
              onPreferencesChanged: (next) {
                rebuild(() => selected = next);
                onPrefs?.call(next);
              },
              onPageChanged: (_) {},
              onExit: () {},
              loader: loader ?? (url) async => narrowPng,
              cache: ReaderIllustrationCache(),
              sizeResolver: sizeResolver,
              cropCache: cropCache,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets(
      'ordinary page uses viewport resolution and zoom requests detail',
      (tester) async {
        var reads = 0;
        await pumpView(
          tester,
          pages: sequence(1),
          loader: (_) async {
            reads++;
            return narrowPng;
          },
          sizeResolver: (_) => const Size(2400, 3600),
        );
        final image = find.byKey(ValueKey('comic-image-${_localUrl(0)}'));
        int? width() =>
            (tester.widget<Image>(image).image as ResizeImage).width;
        expect(width(), 390);
        final center = tester.getCenter(
          find.byKey(const ValueKey('comic-zoom-0')),
        );
        await tester.tapAt(center);
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tapAt(center);
        await tester.pump(const Duration(milliseconds: 100));
        expect(width(), 780);
        expect(reads, 1);
      },
    );

    testWidgets('settings sheet exposes spread, crop and loupe options', (
      tester,
    ) async {
      final changes = <ComicReaderPreferences>[];
      await pumpView(
        tester,
        pages: sequence(3),
        onPrefs: changes.add,
        size: const Size(360, 640),
      );
      // Reveal chrome.
      await tester.tapAt(const Offset(180, 320));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('comic-chrome-settings')));
      await tester.pumpAndSettle();
      expect(find.text('跨页宽图'), findsOneWidget);
      expect(find.text('自动裁白边'), findsOneWidget);
      expect(find.text('长按放大镜'), findsOneWidget);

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

      // scrollUntilVisible only pumps; the sheet's visibility can lag a frame.
      await tester.pump(const Duration(milliseconds: 100));
      await tapKey('comic-reader-spread-ComicSpreadMode.splitRtl');
      expect(changes.last.spreadMode, ComicSpreadMode.splitRtl);
      await tapKey('comic-reader-crop-true');
      expect(changes.last.cropBorders, isTrue);
      expect(find.textContaining('固定画框'), findsOneWidget);
      await tapKey('comic-reader-loupe-false');
      expect(changes.last.loupeEnabled, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'splitRtl: wide spread turns right then left with original page index',
      (tester) async {
        final reported = <int>[];
        final sizes = {_localUrl(0): const Size(200, 100)};
        await pumpView(
          tester,
          pages: sequence(3),
          sizeResolver: (url) => sizes[url],
          loader: (url) => url == _localUrl(0)
              ? Future.value(widePng)
              : Future.value(tallPng),
          prefs: const ComicReaderPreferences(
            spreadMode: ComicSpreadMode.splitRtl,
          ),
        );
        // Replace onPageChanged tracking through state to verify callbacks.
        final view = tester.widget<ComicReaderView>(
          find.byType(ComicReaderView),
        );
        expect(view.preferences.spreadMode, ComicSpreadMode.splitRtl);
        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderView(
              title: '增强测试',
              pages: sequence(3),
              initialIndex: 0,
              preferences: const ComicReaderPreferences(
                spreadMode: ComicSpreadMode.splitRtl,
              ),
              onPreferencesChanged: (_) {},
              onPageChanged: reported.add,
              onExit: () {},
              loader: (url) => url == _localUrl(0)
                  ? Future.value(widePng)
                  : Future.value(tallPng),
              cache: ReaderIllustrationCache(),
              sizeResolver: (url) => sizes[url],
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final pager = tester.widget<PageView>(
          find.byKey(const ValueKey('comic-pager')),
        );
        // 4 slots: [0:right, 0:left, 1:full, 2:full].
        expect(pager.childrenDelegate.estimatedChildCount, 4);
        final state = tester.state<ComicReaderState>(
          find.byType(ComicReaderView),
        );
        expect(state.currentSlot.half, ComicSpreadHalf.right);
        expect(state.currentIndex, 0);
        expect(
          find.byKey(const ValueKey('comic-zoom-0-right')),
          findsOneWidget,
        );

        // Center tap opens chrome; indicator shows the half.
        await tester.tapAt(const Offset(195, 422));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        expect(find.text('1 / 3 · 右'), findsOneWidget);
        // Close chrome again before turning.
        await tester.tapAt(const Offset(195, 422));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();

        // RTL next is the left tap zone: moves to the left half of page 1.
        await tester.tapAt(const Offset(390 / 6, 422));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(state.currentSlot.half, ComicSpreadHalf.left);
        expect(state.currentIndex, 0);
        // Same original page: no onPageChanged for the half turn.
        expect(reported, isEmpty);
        await tester.tapAt(const Offset(195, 422));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        expect(find.text('1 / 3 · 左'), findsOneWidget);
        await tester.tapAt(const Offset(195, 422));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();

        // Next turn leaves the page and reports the original index 1.
        await tester.tapAt(const Offset(390 / 6, 422));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(reported, [1]);
        expect(state.currentIndex, 1);
        expect(state.currentSlot.half, ComicSpreadHalf.full);
        await tester.tapAt(const Offset(195, 422));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        expect(find.text('2 / 3'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('splitLtr shows left half first', (tester) async {
      final sizes = {_localUrl(0): const Size(200, 100)};
      await pumpView(
        tester,
        pages: sequence(1),
        sizeResolver: (url) => sizes[url],
        loader: (url) async => widePng,
        prefs: const ComicReaderPreferences(
          mode: ComicReadingMode.ltr,
          spreadMode: ComicSpreadMode.splitLtr,
        ),
      );
      final state = tester.state<ComicReaderState>(
        find.byType(ComicReaderView),
      );
      expect(state.currentSlot, (pageIndex: 0, half: ComicSpreadHalf.left));
      final pager = tester.widget<PageView>(
        find.byKey(const ValueKey('comic-pager')),
      );
      expect(pager.reverse, isFalse);
      expect(pager.childrenDelegate.estimatedChildCount, 2);
      expect(find.byKey(const ValueKey('comic-zoom-0-left')), findsOneWidget);
    });

    testWidgets('different crops preserve one frame and contain all artwork', (
      tester,
    ) async {
      final crops = ComicCropCache();
      final first = _localUrl(0);
      final second = _localUrl(1);
      crops.put(first, const Rect.fromLTRB(.1, .05, .9, .95));
      crops.put(second, const Rect.fromLTRB(.05, .1, .95, .9));
      await pumpView(
        tester,
        pages: sequence(2),
        cropCache: crops,
        sizeResolver: (url) =>
            url == first ? const Size(800, 1600) : const Size(1200, 900),
        prefs: const ComicReaderPreferences(
          mode: ComicReadingMode.ltr,
          cropBorders: true,
        ),
      );
      Rect frame(String url) =>
          tester.getRect(find.byKey(ValueKey('comic-page-frame-$url')));
      Rect art(String url) =>
          tester.getRect(find.byKey(ValueKey('comic-page-canvas-$url')));
      final bounds = frame(first);
      expect(art(first).width / art(first).height, closeTo(640 / 1440, .001));
      expect((art(first).center - bounds.center).distance, lessThan(.01));
      expect(art(first).height, closeTo(bounds.height, .01));
      await tester.tapAt(const Offset(370, 320));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(frame(second), bounds);
      expect(art(second).width / art(second).height, closeTo(1080 / 720, .001));
      expect(art(second).width, closeTo(bounds.width, .01));
      expect((art(second).center - bounds.center).distance, lessThan(.01));
      expect(tester.takeException(), isNull);
    });

    testWidgets('border crop applies as async overlay clip', (tester) async {
      final cache = ComicCropCache(maxEntries: 8);
      final url = _localUrl(0);
      // Real dart:ui encoding/decoding must run outside the fake async zone.
      final bordered = (await tester.runAsync(borderedPng))!;
      final detected = await tester.runAsync(
        () => detectComicContentRectFromBytes(bordered),
      );
      expect(detected, isNotNull);
      expect(detected!.left, closeTo(0.10, 0.02));
      cache.put(url, detected);
      await pumpView(
        tester,
        pages: sequence(1),
        cropCache: cache,
        loader: (u) async => bordered,
        prefs: const ComicReaderPreferences(cropBorders: true),
        sizeResolver: (u) => u == url ? const Size(100, 100) : null,
      );
      // Loaded bytes arrive through a microtask; give the page a frame.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      // The page surface is clipped to the detected content rect: an 80x80
      // content square fits the 390px-wide viewport as a 390x390 square.
      final canvas = find.byKey(ValueKey('comic-page-canvas-$url'));
      expect(canvas, findsOneWidget);
      final size = tester.getSize(canvas);
      expect(size.width, closeTo(390, 0.5));
      expect(size.height, closeTo(390, 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('long press shows the loupe, drag moves it, release hides it', (
      tester,
    ) async {
      await pumpView(tester, pages: sequence(1), size: const Size(360, 640));
      final state = tester.state<ComicReaderState>(
        find.byType(ComicReaderView),
      );
      final loupe = find.byKey(const ValueKey('comic-loupe'));

      final gesture = await tester.startGesture(const Offset(180, 360));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump();
      expect(loupe, findsOneWidget);
      expect(find.byType(ComicLoupe), findsOneWidget);
      final startCenter = tester.getCenter(loupe);

      await gesture.moveBy(const Offset(-40, 20));
      await tester.pump();
      final movedCenter = tester.getCenter(loupe);
      expect(movedCenter, isNot(startCenter));
      // Loupe stays inside the 360px wide viewport.
      final rect = tester.getRect(loupe);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(360));
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.bottom, lessThanOrEqualTo(640));

      await gesture.up();
      await tester.pump();
      expect(loupe, findsNothing);
      // Release does not trigger a tap-zone page turn or open chrome.
      expect(state.currentIndex, 0);
      expect(state.chromeVisible, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('loupe disabled when preference is off', (tester) async {
      await pumpView(
        tester,
        pages: sequence(2),
        prefs: const ComicReaderPreferences(loupeEnabled: false),
      );
      final gesture = await tester.startGesture(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump();
      expect(find.byKey(const ValueKey('comic-loupe')), findsNothing);
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
    });

    testWidgets('loupe also works in vertical scroll mode', (tester) async {
      await pumpView(
        tester,
        pages: sequence(3),
        prefs: const ComicReaderPreferences(
          mode: ComicReadingMode.verticalScroll,
        ),
      );
      final gesture = await tester.startGesture(const Offset(195, 300));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump();
      expect(find.byKey(const ValueKey('comic-loupe')), findsOneWidget);
      await gesture.up();
      await tester.pump();
      expect(find.byKey(const ValueKey('comic-loupe')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('incremental page insertion (silent remap)', () {
    ComicReaderPage page(int chapterIndex, int chapterId, int paragraph) =>
        ComicReaderPage(
          url: _localUrl(chapterId * 100 + paragraph),
          chapterIndex: chapterIndex,
          chapterId: chapterId,
          paragraph: paragraph,
        );

    ComicPageSequence basePages() => ComicPageSequence([
      page(1, 401, 0),
      page(1, 401, 1),
      page(2, 402, 0),
      page(2, 402, 1),
    ]);

    ComicPageSequence insertedPages() => ComicPageSequence([
      page(0, 400, 0),
      page(0, 400, 1),
      page(0, 400, 2),
      ...basePages().pages,
    ]);

    Future<void> doubleTap(WidgetTester tester, Offset center) async {
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 120));
    }

    testWidgets(
      'paged: inserting a chapter before keeps the current coordinate and zoom, and both turn directions still work',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final reported = <int>[];
        var pages = basePages();
        late StateSetter update;
        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return ComicReaderView(
                  title: '增量测试',
                  pages: pages,
                  initialIndex: 2,
                  preferences: const ComicReaderPreferences(
                    mode: ComicReadingMode.ltr,
                  ),
                  onPreferencesChanged: (_) {},
                  onPageChanged: reported.add,
                  onExit: () {},
                  loader: (_) async => _png,
                  cache: ReaderIllustrationCache(),
                  prefetchRadius: 0,
                );
              },
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        final state = tester.state<ComicReaderState>(
          find.byType(ComicReaderView),
        );
        expect(state.currentIndex, 2);
        expect(pages[2]!.chapterId, 402);
        await doubleTap(tester, const Offset(195, 422));
        expect(state.isZoomed, isTrue);
        expect(state.currentScale, closeTo(2, .01));

        update(() => pages = insertedPages());
        await tester.pump();
        await tester.pumpAndSettle();
        expect(reported, isEmpty, reason: 'remap is silent');
        expect(state.currentIndex, 5);
        expect(pages[state.currentIndex]!.chapterId, 402);
        expect(pages[state.currentIndex]!.paragraph, 0);
        expect(state.isZoomed, isTrue, reason: 'zoom survives insertion');
        expect(state.currentScale, closeTo(2, .01));
        final view = tester.widget<ComicReaderView>(
          find.byType(ComicReaderView),
        );
        expect(view.pages[5]!.chapterId, 402);
        expect(
          find.byKey(ValueKey('comic-image-${_localUrl(40200)}')),
          findsOneWidget,
        );
        // Unzoom then turn both ways on the new global numbering.
        await doubleTap(tester, const Offset(195, 422));
        expect(state.isZoomed, isFalse);
        await tester.tapAt(const Offset(325, 422)); // LTR right = next
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        expect(state.currentIndex, 6);
        expect(reported.last, 6);
        await tester.tapAt(const Offset(65, 422)); // LTR left = previous
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        expect(state.currentIndex, 5);
        expect(reported.last, 5);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'split spread keeps the same page half after an earlier and later chapter insert',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final sizes = <String, Size>{page(1, 401, 0).url: const Size(200, 100)};
        var pages = ComicPageSequence([page(1, 401, 0), page(1, 401, 1)]);
        late StateSetter update;
        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return ComicReaderView(
                  title: '分屏测试',
                  pages: pages,
                  initialIndex: 0,
                  preferences: const ComicReaderPreferences(
                    spreadMode: ComicSpreadMode.splitRtl,
                  ),
                  onPreferencesChanged: (_) {},
                  onPageChanged: (_) {},
                  onExit: () {},
                  loader: (_) async => _png,
                  sizeResolver: (url) => sizes[url],
                  cache: ReaderIllustrationCache(),
                  prefetchRadius: 0,
                );
              },
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        final state = tester.state<ComicReaderState>(
          find.byType(ComicReaderView),
        );
        expect(state.currentIndex, 0);
        expect(state.currentSlot.half, ComicSpreadHalf.right);
        expect(
          find.byKey(const ValueKey('comic-zoom-0-right')),
          findsOneWidget,
        );

        update(
          () => pages = ComicPageSequence([
            page(0, 400, 0),
            page(0, 400, 1),
            ...pages.pages,
          ]),
        );
        await tester.pump();
        await tester.pumpAndSettle();
        expect(state.currentIndex, 2);
        expect(state.currentSlot.half, ComicSpreadHalf.right);
        expect(
          find.byKey(const ValueKey('comic-zoom-2-right')),
          findsOneWidget,
        );
        final pager = tester.widget<PageView>(
          find.byKey(const ValueKey('comic-pager')),
        );
        expect(pager.childrenDelegate.estimatedChildCount, 5);

        // Turning once moves to the left half of the same original page.
        await tester.tapAt(const Offset(65, 422));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(state.currentIndex, 2);
        expect(state.currentSlot.half, ComicSpreadHalf.left);
        expect(find.byKey(const ValueKey('comic-zoom-2-left')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'vertical scroll keeps the visible page and zoom when earlier pages are inserted',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final reported = <int>[];
        var pages = basePages();
        late StateSetter update;
        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return ComicReaderView(
                  title: '滚动测试',
                  pages: pages,
                  initialIndex: 2,
                  preferences: const ComicReaderPreferences(
                    mode: ComicReadingMode.verticalScroll,
                  ),
                  onPreferencesChanged: (_) {},
                  onPageChanged: reported.add,
                  onExit: () {},
                  loader: (_) async => _png,
                  cache: ReaderIllustrationCache(),
                  prefetchRadius: 0,
                );
              },
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        final state = tester.state<ComicReaderState>(
          find.byType(ComicReaderView),
        );
        expect(state.currentIndex, 2);
        // Scroll slightly so the current page is settled in the scroll view.
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -200));
        await tester.pumpAndSettle();
        final before = state.currentIndex;
        final beforePage = pages[before]!;
        await doubleTap(tester, const Offset(195, 422));
        expect(state.isZoomed, isTrue);

        update(() => pages = insertedPages());
        await tester.pump();
        await tester.pumpAndSettle();
        expect(state.currentIndex, before + 3);
        expect(pages[state.currentIndex]!.chapterId, beforePage.chapterId);
        expect(pages[state.currentIndex]!.paragraph, beforePage.paragraph);
        expect(state.isZoomed, isTrue);
        expect(state.currentScale, closeTo(2, .01));
        expect(reported, isEmpty);
        final rect = tester.getRect(
          find.byKey(ValueKey('comic-zoom-${state.currentIndex}')),
        );
        expect(rect.contains(const Offset(195, 422)), isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
