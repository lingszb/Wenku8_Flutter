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
import 'package:wenku8_flutter/local_book_media.dart';
import 'package:wenku8_flutter/local_books.dart';
import 'package:wenku8_flutter/local_library_preferences.dart';
import 'package:wenku8_flutter/local_library_page.dart';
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

const _cacheBookId = 0x60000301;

Future<({Directory root, int bookId})> _comicCacheFixture({
  int chapterCount = 3,
  Map<int, String>? bodies,
}) async {
  final previousRoot = LocalBookMedia.root;
  addTearDown(() => LocalBookMedia.root = previousRoot);
  final temp = await Directory('.tmp/verification').create(recursive: true);
  final root = await temp.createTemp('comic-page-cache-');
  final chapters = [
    for (var i = 0; i < chapterCount; i++)
      NovelChapter('第${i + 1}页', '', id: 500 + i),
  ];
  final novel = Novel(
    id: _cacheBookId,
    title: '缓存测试漫画',
    author: '作者',
    genre: '',
    summary: '',
    colors: const [],
    chapters: chapters,
  );
  final folder = Directory('${root.path}/$_cacheBookId');
  await folder.create(recursive: true);
  await File('${folder.path}/book.json').writeAsString(
    jsonEncode({
      'version': 1,
      'novel': novel.toSnapshot(),
      'source': {
        'name': 'comic.txt',
        'digest': 'a' * 64,
        'parser': 2,
        'richText': 1,
        'importedAt': 1,
      },
      'chapters': [
        for (final chapter in chapters)
          {
            'id': chapter.id,
            'title': chapter.title,
            'volumeId': 0,
            'volumeTitle': '',
          },
      ],
    }),
    flush: true,
  );
  for (var i = 0; i < chapterCount; i++) {
    await File('${folder.path}/c${chapters[i].id}.txt').writeAsString(
      bodies?[i] ?? _imageParagraph(_localUrl(i + 1)),
      flush: true,
    );
  }
  return (root: root, bookId: _cacheBookId);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('comicReaderPages', () {
    test(
      'bounded reads keep source order despite failures and reversed completion',
      () async {
        final gates = List.generate(4, (_) => Completer<String>());
        final reads = <int>[];
        final pending = buildComicPageSequence(
          novel: _book(
            List.generate(12, (i) => NovelChapter('$i', '', id: 100 + i)),
          ),
          concurrentReads: 4,
          loadBody: (i, _) async {
            reads.add(i);
            if (i < 4) return gates[i].future;
            return _imageParagraph(_localUrl(i));
          },
        );
        expect(reads, [0, 1, 2, 3]);
        for (var i = 3; i >= 0; i--) {
          if (i == 2) {
            gates[i].completeError(const FormatException('damaged'));
          } else {
            gates[i].complete(_imageParagraph(_localUrl(i)));
          }
        }
        final result = await pending;
        expect(result.unreadableChapters, 1);
        expect(result.pages.map((p) => p.chapterIndex), [
          0,
          1,
          3,
          4,
          5,
          6,
          7,
          8,
          9,
          10,
          11,
        ]);
        expect(reads.length, 12);
      },
    );

    test('cancelled readers stop dispatching queued local files', () async {
      final gate = Completer<String>();
      var reads = 0;
      var cancelled = false;
      final pending = buildComicPageSequence(
        novel: _book(
          List.generate(100, (i) => NovelChapter('$i', '', id: 100 + i)),
        ),
        concurrentReads: 4,
        cancelled: () => cancelled,
        loadBody: (i, _) {
          reads++;
          return gate.future;
        },
      );
      expect(reads, 4);
      cancelled = true;
      gate.complete(_imageParagraph(_localUrl(1)));
      expect((await pending).isEmpty, isTrue);
      expect(reads, 4);
    });
    test(
      'small partially scanned book previews target before remaining reads',
      () async {
        final novel = _book(
          List.generate(3, (i) => NovelChapter('$i', '', id: 1000 + i)),
        );
        final reads = <int>[];
        var shown = false;
        await buildComicPageSequence(
          novel: novel,
          priorityChapterId: 1002,
          scanned: const {0: []},
          loadBody: (i, _) async {
            reads.add(i);
            return _imageParagraph(_localUrl(i));
          },
          onPreview: (_) {
            expect(reads, [2]);
            shown = true;
          },
        );
        expect(shown, isTrue);
        expect(reads, [2, 1]);
      },
    );
    test(
      '1000 chapters: priority page first, one read each, source order preserved',
      () async {
        final novel = _book(
          List.generate(1000, (i) => NovelChapter('$i', '', id: 1000 + i)),
        );
        final reads = <int>[];
        var previewAt = 0;
        final sequence = await buildComicPageSequence(
          novel: novel,
          priorityChapterId: 1875,
          loadBody: (i, _) async {
            reads.add(i);
            return _imageParagraph(_localUrl(i));
          },
          onPreview: (preview) {
            previewAt = reads.length;
            expect(preview[0]!.chapterIndex, 875);
          },
        );
        expect(previewAt, 1);
        expect(reads.first, 875);
        expect(reads.toSet().length, 1000);
        expect(reads.length, 1000);
        expect(sequence[875]!.chapterId, 1875);
        expect(sequence.length, 1000);
      },
    );

    test(
      'cancelled scan neither reads more chapters nor publishes a preview',
      () async {
        var reads = 0;
        final result = await buildComicPageSequence(
          novel: _book(
            List.generate(100, (i) => NovelChapter('$i', '', id: 100 + i)),
          ),
          priorityChapterId: 140,
          cancelled: () => reads > 0,
          onPreview: (_) => fail('stale preview'),
          loadBody: (i, _) async {
            reads++;
            return _imageParagraph(_localUrl(i));
          },
        );
        expect(reads, 1);
        expect(result.isEmpty, isTrue);
      },
    );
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

  group('ComicIncrementalSequence', () {
    Novel bookOf(int count) => _book(
      List.generate(count, (i) => NovelChapter('第${i + 1}章', '', id: 100 + i)),
    );

    Future<void> flushMicrotasks() async {
      for (var i = 0; i < 8; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    test(
      'target chapter loads first alone, then outward c+1/c-1 order with bounded concurrency',
      () async {
        final novel = bookOf(12);
        final started = <int>[];
        final gates = List.generate(12, (_) => Completer<String>());
        final snapshots = <int>[];
        final settled = <int>[];
        final manager = ComicIncrementalSequence(
          novel: novel,
          loadBody: (index, _) {
            started.add(index);
            return gates[index].future;
          },
          targetChapterId: 105,
          targetParagraph: 0,
          concurrency: 99, // clamped to 4
          onChanged: (sequence) {
            snapshots.add(sequence.snapshot?.length ?? -1);
          },
          onSettled: (sequence) => settled.add(sequence.failedChapters),
        );
        manager.start();
        expect(started, [5], reason: 'target chapter is read alone first');
        expect(manager.snapshot, isNull);
        expect(manager.chapters[5].status, ComicChapterStatus.loading);
        expect(manager.chapters[0].status, ComicChapterStatus.pending);

        gates[5].complete(_imageParagraph(_localUrl(5)));
        await flushMicrotasks();
        expect(manager.snapshot!.length, 1, reason: 'only known pages count');
        expect(manager.snapshot![0]!.chapterId, 105);
        expect(manager.chapters[5].pageCount, 1);
        expect(manager.chapters[0].pageCount, 0);
        expect(started, [
          5,
          6,
          4,
          7,
          3,
        ], reason: 'target first, then c+1, c-1, c+2, c-2 (four concurrent)');
        // Four active background reads stay bounded; no extra start occurs.
        await flushMicrotasks();
        expect(started, [5, 6, 4, 7, 3]);

        // A newly loaded earlier chapter inserts before the target in source
        // order and updates the real known page count.
        gates[4].complete(
          _richBody([
            _imageParagraph(_localUrl(40)),
            _imageParagraph(_localUrl(41)),
          ]),
        );
        await flushMicrotasks();
        expect(
          manager.snapshot!.pages.map((p) => (p.chapterIndex, p.paragraph)),
          [(4, 0), (4, 1), (5, 0)],
        );
        expect(manager.chapters[4].pageCount, 2);
        expect(started, [5, 6, 4, 7, 3, 8]);
        expect(snapshots, isNotEmpty);
        expect(snapshots.every((length) => length >= 0), isTrue);

        for (var i = 0; i < 12; i++) {
          if (i == 5 || i == 4) continue;
          gates[i].complete(_imageParagraph(_localUrl(i)));
        }
        await flushMicrotasks();
        expect(manager.isComplete, isTrue);
        expect(manager.failedChapters, 0);
        expect(manager.snapshot!.length, 13);
        expect(manager.snapshot!.pages.map((p) => p.chapterIndex).toSet(), {
          for (var i = 0; i < 12; i++) i,
        });
        expect(settled, [0]);
      },
    );

    test(
      'reuses scanned chapters and keeps concurrency 1 order for linked reads',
      () async {
        final novel = bookOf(5);
        final started = <int>[];
        final gates = {
          for (final index in [4, 2, 1]) index: Completer<String>(),
        };
        final scanned = {
          0: [
            ComicReaderPage(
              url: _localUrl(0),
              chapterIndex: 0,
              chapterId: 100,
              paragraph: 0,
            ),
          ],
          3: [
            ComicReaderPage(
              url: _localUrl(3),
              chapterIndex: 3,
              chapterId: 103,
              paragraph: 0,
            ),
          ],
        };
        final manager = ComicIncrementalSequence(
          novel: novel,
          loadBody: (index, _) {
            started.add(index);
            return gates[index]!.future;
          },
          targetChapterId: 103,
          concurrency: 1,
          scanned: scanned,
        );
        manager.start();
        expect(manager.snapshot!.pages.map((p) => p.chapterIndex), [0, 3]);
        expect(started, [4], reason: 'scanned target and chapter 0 not reread');
        gates[4]!.complete(_imageParagraph(_localUrl(4)));
        await flushMicrotasks();
        expect(started, [4, 2]);
        gates[2]!.complete(_imageParagraph(_localUrl(2)));
        await flushMicrotasks();
        expect(started, [4, 2, 1]);
        gates[1]!.complete(_imageParagraph(_localUrl(1)));
        await flushMicrotasks();
        expect(manager.isComplete, isTrue);
        expect(manager.snapshot!.length, 5);
        expect(manager.snapshot!.pages.map((p) => p.chapterIndex), [
          0,
          1,
          2,
          3,
          4,
        ]);
      },
    );

    test(
      'scanned pages wait for the target chapter before first publish',
      () async {
        final novel = bookOf(4);
        final gates = {
          for (final index in [2, 3, 1]) index: Completer<String>(),
        };
        final scanned = {
          0: [
            ComicReaderPage(
              url: _localUrl(0),
              chapterIndex: 0,
              chapterId: 100,
              paragraph: 0,
            ),
          ],
        };
        final manager = ComicIncrementalSequence(
          novel: novel,
          loadBody: (index, _) => gates[index]!.future,
          targetChapterId: 102,
          concurrency: 3,
          scanned: scanned,
        );
        manager.start();
        expect(manager.snapshot, isNull);
        gates[2]!.complete(
          _richBody([
            _imageParagraph(_localUrl(20)),
            _imageParagraph(_localUrl(21)),
          ]),
        );
        await flushMicrotasks();
        expect(
          manager.snapshot!.pages.map((p) => (p.chapterIndex, p.paragraph)),
          [(0, 0), (2, 0), (2, 1)],
        );
        expect(manager.chapters[1].status, ComicChapterStatus.loading);
        expect(manager.chapters[3].status, ComicChapterStatus.loading);
      },
    );

    test(
      'failed target falls back to previous chapter before later pages; empty chapters add no pages',
      () async {
        final novel = bookOf(3);
        final gates = {
          for (final i in [1, 2, 0]) i: Completer<String>(),
        };
        final manager = ComicIncrementalSequence(
          novel: novel,
          loadBody: (index, _) => gates[index]!.future,
          targetChapterId: 101,
          concurrency: 3,
        );
        manager.start();
        expect(manager.chapters[1].status, ComicChapterStatus.loading);
        gates[1]!.completeError(const FormatException('damaged'));
        await flushMicrotasks();
        expect(
          manager.snapshot,
          isNull,
          reason: 'previous anchor not known yet',
        );
        expect(manager.chapters[1].status, ComicChapterStatus.failed);
        // Later chapter completes first: still wait for the previous chapter.
        gates[2]!.complete(_imageParagraph(_localUrl(2)));
        await flushMicrotasks();
        expect(manager.snapshot, isNull);
        // Previous chapter is empty: fallback uses the later real page.
        gates[0]!.complete('仅文字，无图片');
        await flushMicrotasks();
        expect(manager.snapshot!.pages.map((p) => p.chapterIndex), [2]);
        expect(manager.chapters[0].pageCount, 0);
        expect(manager.chapters[0].status, ComicChapterStatus.loaded);
        expect(manager.isComplete, isTrue);
        expect(manager.failedChapters, 1);
      },
    );

    test('empty book settles without fabricating pages', () async {
      var settled = 0;
      final manager = ComicIncrementalSequence(
        novel: _book(const []),
        loadBody: (_, _) async => throw StateError('never read'),
        targetChapterId: 0,
        onSettled: (_) => settled++,
      );
      manager.start();
      await flushMicrotasks();
      expect(manager.isComplete, isTrue);
      expect(manager.snapshot!.isEmpty, isTrue);
      expect(manager.failedChapters, 0);
      expect(settled, 1);
    });

    test('failed chapters retry without re-reading loaded chapters', () async {
      final novel = bookOf(3);
      var healthy = false;
      final reads = <int>[];
      var settled = 0;
      final manager = ComicIncrementalSequence(
        novel: novel,
        loadBody: (index, _) async {
          reads.add(index);
          if (!healthy) throw StateError('unreadable');
          return _imageParagraph(_localUrl(index));
        },
        targetChapterId: 101,
        concurrency: 1,
        onSettled: (_) => settled++,
      );
      manager.start();
      await flushMicrotasks();
      expect(manager.isComplete, isTrue);
      expect(manager.failedChapters, 3);
      expect(manager.snapshot!.isEmpty, isTrue);
      expect(reads, [1, 2, 0]);
      expect(settled, 1);
      healthy = true;
      reads.clear();
      expect(manager.retryFailed(), isTrue);
      await flushMicrotasks();
      expect(manager.isComplete, isTrue);
      expect(manager.failedChapters, 0);
      expect(manager.snapshot!.length, 3);
      expect(reads, [1, 2, 0], reason: 'retried target first, then outward');
      expect(settled, 2);
      expect(manager.retryFailed(), isFalse);
    });

    test(
      'latest distant seek reads both neighbors before stale previews',
      () async {
        final gate = Completer<String>();
        final started = <int>[];
        final settled = Completer<void>();
        final manager = ComicIncrementalSequence(
          novel: bookOf(176),
          targetChapterId: 100,
          concurrency: 1,
          loadBody: (index, _) async {
            started.add(index);
            if (index == 0) return gate.future;
            return _imageParagraph(_localUrl(index));
          },
          onSettled: (_) => settled.complete(),
        );
        manager.start();
        manager.prioritizeChapter(60);
        manager.prioritizeChapter(151);
        gate.complete(_imageParagraph(_localUrl(0)));
        await settled.future;
        expect(started.length, 176);
        expect(started.toSet().length, 176);
        expect(
          started.take(4),
          [0, 151, 152, 150],
          reason:
              'neighbor read positions: ${started.indexOf(152) + 1}, ${started.indexOf(150) + 1}',
        );
        expect(manager.snapshot![151]!.chapterIndex, 151);
      },
    );

    test(
      'prioritizeChapter jumps the queue and retries a failed chapter',
      () async {
        final novel = bookOf(10);
        final gates = List.generate(10, (_) => Completer<String>());
        final retryGate = Completer<String>();
        final started = <int>[];
        final manager = ComicIncrementalSequence(
          novel: novel,
          loadBody: (index, _) {
            started.add(index);
            if (index == 5 && started.where((i) => i == 5).length > 1) {
              return retryGate.future;
            }
            return gates[index].future;
          },
          targetChapterId: 100,
          concurrency: 1,
        );
        manager.start();
        expect(started, [0]);
        expect(manager.prioritizeChapter(7), isTrue);
        expect(started, [0]);
        gates[0].complete(_imageParagraph(_localUrl(0)));
        await flushMicrotasks();
        expect(started, [0, 7], reason: 'boosted far chapter precedes c+1');
        manager.prioritizeChapter(5);
        gates[7].complete(_imageParagraph(_localUrl(7)));
        await flushMicrotasks();
        expect(started, [0, 7, 5]);
        gates[5].completeError(const FormatException('bad'));
        await flushMicrotasks();
        expect(manager.chapters[5].status, ComicChapterStatus.failed);
        expect(started, [0, 7, 5, 6]);
        expect(manager.prioritizeChapter(5), isTrue);
        expect(manager.chapters[5].status, ComicChapterStatus.pending);
        gates[6].complete(_imageParagraph(_localUrl(6)));
        await flushMicrotasks();
        expect(
          started.last,
          5,
          reason: 'failed boosted chapter is retried next',
        );
        expect(manager.chapters[5].status, ComicChapterStatus.loading);
        retryGate.complete(_imageParagraph(_localUrl(5)));
        await flushMicrotasks();
        expect(manager.chapters[5].status, ComicChapterStatus.loaded);
        expect(manager.prioritizeChapter(0), isFalse);
      },
    );

    test('cancel ignores in-flight results and stops dispatching', () async {
      final novel = bookOf(20);
      final gate = Completer<String>();
      var started = 0;
      var changed = 0;
      var settled = 0;
      final manager = ComicIncrementalSequence(
        novel: novel,
        loadBody: (index, _) {
          started++;
          return gate.future;
        },
        targetChapterId: 105,
        concurrency: 4,
        onChanged: (_) => changed++,
        onSettled: (_) => settled++,
      );
      manager.start();
      expect(started, 1);
      manager.cancel();
      gate.complete(_imageParagraph(_localUrl(5)));
      await flushMicrotasks();
      expect(started, 1);
      expect(changed, 0);
      expect(settled, 0);
      expect(manager.snapshot, isNull);
      expect(manager.chapters[5].status, ComicChapterStatus.loading);
    });
  });

  group('comic page cache', () {
    test(
      'persists pages in the book folder and reuses them after cold start',
      () async {
        final fixture = await _comicCacheFixture(
          chapterCount: 3,
          bodies: {
            0: _richBody([
              _imageParagraph(_localUrl(1)),
              'caption',
              _imageParagraph(_localUrl(2)),
            ]),
            1: _imageParagraph(_localUrl(3)),
            2: '纯文字无图',
          },
        );
        addTearDown(() async {
          if (await fixture.root.exists()) {
            await fixture.root.delete(recursive: true);
          }
        });
        LocalBookStore? store = LocalBookStore(fixture.root);
        addTearDown(() => store?.dispose());
        await store.load();
        expect(await store.readComicPageCache(fixture.bookId), isEmpty);
        await store.writeComicPageChapters(fixture.bookId, {
          0: comicPagesFromParagraphs(
            paragraphs: [
              _imageParagraph(_localUrl(1)),
              'caption',
              _imageParagraph(_localUrl(2)),
            ],
            chapterIndex: 0,
            chapterId: 500,
          ),
          1: comicPagesFromParagraphs(
            paragraphs: [_imageParagraph(_localUrl(3))],
            chapterIndex: 1,
            chapterId: 501,
          ),
          2: comicPagesFromParagraphs(
            paragraphs: ['纯文字无图'],
            chapterIndex: 2,
            chapterId: 502,
          ),
        });
        expect(
          File(
            '${fixture.root.path}/${fixture.bookId}/comic-pages.jsonl',
          ).existsSync(),
          isTrue,
        );
        store.dispose();
        store = LocalBookStore(fixture.root);
        await store.load();
        final opened = await store.openComicPageCache(
          fixture.bookId,
          priorityChapterId: 501,
        );
        expect(opened.pages.keys, [1]);
        final ready = Completer<void>();
        final reads = <int>[];
        final sequence = ComicIncrementalSequence(
          novel: store.book(fixture.bookId)!,
          targetChapterId: 501,
          cached: opened.pages,
          remainingCache: opened.remaining,
          loadBody: (index, _) async {
            reads.add(index);
            return '';
          },
          onSettled: (_) => ready.complete(),
        )..start();
        expect(sequence.snapshot!.pages.single.chapterId, 501);
        expect(sequence.isComplete, isFalse);
        await ready.future;
        expect(sequence.snapshot!.pages.map((page) => page.chapterId), [
          500,
          500,
          501,
        ]);
        expect(reads, isEmpty);
        final resumed = await store.openComicPageCache(
          fixture.bookId,
          priorityChapterId: 501,
        );
        expect(resumed.remaining, isNull);
        expect(resumed.pages.keys.toSet(), {0, 1, 2});
        expect(resumed.pages[1], same(opened.pages[1]));
        // Reopening again should retain all the validated chapters.
        final cached = await store.readComicPageCache(fixture.bookId);
        expect(cached.keys.toSet(), {0, 1, 2});
        expect(
          cached[0]!.map(
            (p) => (p.chapterIndex, p.chapterId, p.paragraph, p.url),
          ),
          [(0, 500, 0, _localUrl(1)), (0, 500, 2, _localUrl(2))],
        );
        expect(cached[1]!.single.url, _localUrl(3));
        expect(cached[2], isEmpty);
      },
    );

    test(
      'invalidates changed chapters, stale source revisions and corrupt cache',
      () async {
        final fixture = await _comicCacheFixture(chapterCount: 2);
        addTearDown(() async {
          if (await fixture.root.exists()) {
            await fixture.root.delete(recursive: true);
          }
        });
        LocalBookStore? store = LocalBookStore(fixture.root);
        addTearDown(() => store?.dispose());
        await store.load();
        List<ComicReaderPage> page(int index, String url) => [
          ComicReaderPage(
            url: url,
            chapterIndex: index,
            chapterId: 500 + index,
            paragraph: 0,
          ),
        ];
        await store.writeComicPageChapters(fixture.bookId, {
          0: page(0, _localUrl(1)),
          1: page(1, _localUrl(2)),
        });
        final folder = '${fixture.root.path}/${fixture.bookId}';
        final changed = File('$folder/c501.txt');
        await changed.writeAsString(
          _richBody([_imageParagraph(_localUrl(99)), 'changed']),
          flush: true,
        );
        await changed.setLastModified(
          DateTime.now().add(const Duration(seconds: 5)),
        );
        final partial = await store.readComicPageCache(fixture.bookId);
        expect(partial.keys, [0]);
        expect(partial[0]!.single.url, _localUrl(1));
        await store.writeComicPageChapters(fixture.bookId, {
          1: page(1, _localUrl(99)),
        });
        final refreshed = await store.readComicPageCache(fixture.bookId);
        expect(refreshed.keys.toSet(), {0, 1});
        expect(refreshed[1]!.single.url, _localUrl(99));

        await File(
          '$folder/comic-pages.jsonl',
        ).writeAsString('{broken\nnot json', flush: true);
        store.dispose();
        store = LocalBookStore(fixture.root);
        await store.load();
        expect(await store.readComicPageCache(fixture.bookId), isEmpty);
        await store.writeComicPageChapters(fixture.bookId, {
          0: page(0, _localUrl(1)),
        });
        final rebuilt = await store.readComicPageCache(fixture.bookId);
        expect(rebuilt.keys, [0]);

        final record =
            jsonDecode(await File('$folder/book.json').readAsString())
                as Map<String, dynamic>;
        (record['source'] as Map<String, dynamic>)['parser'] = 3;
        await File(
          '$folder/book.json',
        ).writeAsString(jsonEncode(record), flush: true);
        store.dispose();
        store = LocalBookStore(fixture.root);
        await store.load();
        expect(await store.readComicPageCache(fixture.bookId), isEmpty);
      },
    );

    test('damaged chapters stay uncached and recover on retry', () async {
      final fixture = await _comicCacheFixture(
        chapterCount: 3,
        bodies: {
          0: _imageParagraph(_localUrl(1)),
          1: 'image\n\n<!--reader-rich-v1:!!!-->',
          2: _imageParagraph(_localUrl(3)),
        },
      );
      addTearDown(() async {
        if (await fixture.root.exists()) {
          await fixture.root.delete(recursive: true);
        }
      });
      final store = LocalBookStore(fixture.root);
      addTearDown(store.dispose);
      await store.load();
      final book = store.book(fixture.bookId)!;
      final firstSettled = Completer<void>();
      final first = ComicIncrementalSequence(
        novel: book,
        loadBody: (_, chapter) => store.chapterContent(fixture.bookId, chapter),
        cached: await store.readComicPageCache(fixture.bookId),
        onChapterLoaded: (index, pages) =>
            store.writeComicPageChapters(fixture.bookId, {index: pages}),
        targetChapterId: 500,
        concurrency: 2,
        onSettled: (_) {
          if (!firstSettled.isCompleted) firstSettled.complete();
        },
      );
      first.start();
      await firstSettled.future;
      expect(first.failedChapters, 1);
      expect(first.snapshot!.pages.map((p) => p.chapterId), [500, 502]);
      expect((await store.readComicPageCache(fixture.bookId)).keys.toSet(), {
        0,
        2,
      });

      final repaired = File('${fixture.root.path}/${fixture.bookId}/c501.txt');
      await repaired.writeAsString(_imageParagraph(_localUrl(51)), flush: true);
      await repaired.setLastModified(
        DateTime.now().add(const Duration(seconds: 5)),
      );
      final reads = <int>[];
      final retrySettled = Completer<void>();
      final retry = ComicIncrementalSequence(
        novel: book,
        loadBody: (index, chapter) {
          reads.add(index);
          return store.chapterContent(fixture.bookId, chapter);
        },
        cached: await store.readComicPageCache(fixture.bookId),
        onChapterLoaded: (index, pages) =>
            store.writeComicPageChapters(fixture.bookId, {index: pages}),
        targetChapterId: 501,
        concurrency: 2,
        onSettled: (_) {
          if (!retrySettled.isCompleted) retrySettled.complete();
        },
      );
      retry.start();
      await retrySettled.future;
      expect(reads, [1], reason: 'cached healthy chapters are not reread');
      expect(retry.failedChapters, 0);
      final after = await store.readComicPageCache(fixture.bookId);
      expect(after.keys.toSet(), {0, 1, 2});
      expect(after[1]!.single.url, _localUrl(51));
    });

    test(
      'streams multi-chunk journal, picks latest valid target entry and skips corrupt lines',
      () async {
        // Enough chapters/URLs to cross multiple 64 KiB read chunks.
        final chapterCount = 120;
        final fixture = await _comicCacheFixture(chapterCount: chapterCount);
        addTearDown(() async {
          if (await fixture.root.exists()) {
            await fixture.root.delete(recursive: true);
          }
        });
        LocalBookStore? store = LocalBookStore(fixture.root);
        addTearDown(() => store?.dispose());
        await store.load();
        final expected = <int, List<ComicReaderPage>>{
          for (var i = 0; i < chapterCount; i++)
            i: [
              for (var p = 0; p < 25; p++)
                ComicReaderPage(
                  url: _localUrl(i * 100 + p + 1),
                  chapterIndex: i,
                  chapterId: 500 + i,
                  paragraph: p * 2,
                ),
            ],
        };
        await store.writeComicPageChapters(fixture.bookId, expected);
        final cacheFile = File(
          '${fixture.root.path}/${fixture.bookId}/comic-pages.jsonl',
        );
        final originalBytes = await cacheFile.readAsBytes();
        expect(
          originalBytes.length,
          greaterThan(128 * 1024),
          reason: 'journal should span multiple 64 KiB streaming chunks',
        );
        // Append a valid newer entry for chapter 10 followed by a corrupt JSON
        // line for chapter 10 and invalid UTF-8 bytes inside the journal body.
        final book = store.book(fixture.bookId)!;
        final ch10File = File(
          '${fixture.root.path}/${fixture.bookId}/c510.txt',
        );
        final ch10Stat = await ch10File.stat();
        final ch10Stamp =
            'p:${ch10Stat.size}:${ch10Stat.modified.microsecondsSinceEpoch}';
        final updatedUrl = _localUrl(999999);
        final updatedLine = jsonEncode({
          'i': 10,
          'id': book.chapters[10].id,
          's': ch10Stamp,
          'p': [
            [0, updatedUrl],
          ],
        });
        await cacheFile.writeAsBytes([
          ...originalBytes,
          ...utf8.encode('$updatedLine\n'),
          ...utf8.encode('{"i":10,"id":510,"s":"broken\n'),
          0xff,
          0xfe,
          0x0a,
        ], flush: true);

        store.dispose();
        store = LocalBookStore(fixture.root);
        await store.load();
        final opened = await store.openComicPageCache(
          fixture.bookId,
          priorityChapterId: 510,
        );
        expect(opened.pages.keys, [10]);
        expect(opened.pages[10]!.single.url, updatedUrl);
        final rest = await opened.remaining!;
        expect(rest.length, chapterCount - 1);
        expect(rest.containsKey(10), isFalse);
        expect(rest[0]!.length, 25);
        expect(rest[chapterCount - 1]!.last.url, _localUrl(11925));

        // One journal row spans several chunks, including a final row
        // without a newline. A later non-target row must not mask it.
        final longRow = jsonEncode({
          'i': 10,
          'id': 510,
          's': ch10Stamp,
          'p': [
            for (var i = 0; i < 5000; i++) [i, _localUrl(i)],
          ],
        });
        await cacheFile.writeAsString(
          '\n$longRow\n${" " * 140000}{}',
          mode: FileMode.append,
          flush: true,
        );
        store.dispose();
        store = LocalBookStore(fixture.root);
        await store.load();
        final longRead = await store.openComicPageCache(
          fixture.bookId,
          priorityChapterId: 510,
        );
        expect(longRead.pages[10]!.length, 5000);
        expect(longRead.pages[10]!.last.url, _localUrl(4999));
        expect((await longRead.remaining!).length, chapterCount - 1);

        // Corrupt UTF-8 header must discard the cache safely.
        await cacheFile.writeAsBytes([0xff, 0xfe, 0x0a], flush: true);
        store.dispose();
        store = LocalBookStore(fixture.root);
        await store.load();
        expect(await store.readComicPageCache(fixture.bookId), isEmpty);
      },
    );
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
    testWidgets(
      'a warmed page paints its pixels on the first build without rereading',
      (tester) async {
        var reads = 0;
        final cache = ReaderIllustrationCache(
          offlineReader: (_) async {
            reads++;
            return _png;
          },
        );
        const url = 'cached-image:comic-page';
        await tester.pumpWidget(const MaterialApp(home: Scaffold()));
        await tester.runAsync(
          () => cache.prefetch(
            [url],
            context: tester.element(find.byType(Scaffold)),
            available: const Size(390, 844),
            current: () => true,
            comicWidth: (_) => null,
          ),
        );
        await tester.pump();
        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderView(
              title: '漫画',
              cache: cache,
              pages: ComicPageSequence(const [
                ComicReaderPage(
                  url: url,
                  chapterIndex: 0,
                  chapterId: 91,
                  paragraph: 0,
                ),
              ]),
              initialIndex: 0,
              preferences: const ComicReaderPreferences(),
              onPreferencesChanged: (_) {},
              onPageChanged: (_) {},
            ),
          ),
        );
        expect(find.byKey(const ValueKey('comic-page-loading')), findsNothing);
        final pixels = find.descendant(
          of: find.byKey(const ValueKey('comic-image-$url')),
          matching: find.byType(RawImage),
        );
        expect(tester.widget<RawImage>(pixels).image, isNotNull);
        expect(reads, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        cache.clearMemory();
      },
    );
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

    for (final direction in [ComicReadingMode.rtl, ComicReadingMode.ltr]) {
      for (final fit in ComicImageFit.values) {
        testWidgets(
          '$direction to vertical keeps visible pixels on frame one ($fit)',
          (tester) async {
            tester.view.physicalSize = const Size(390, 844);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            final cache = ReaderIllustrationCache();
            var reads = 0;
            Future<Uint8List?> load(String url) async {
              if (url == _localUrl(5)) reads++;
              return _png;
            }

            Widget reader(ComicReadingMode mode) => MaterialApp(
              home: ComicReaderView(
                title: '漫画',
                pages: sequence,
                initialIndex: 4,
                preferences: ComicReaderPreferences(mode: mode, imageFit: fit),
                loader: load,
                cache: cache,
                prefetchRadius: 0,
                onPreferencesChanged: (_) {},
                onPageChanged: reported.add,
              ),
            );
            await tester.pumpWidget(const MaterialApp(home: Scaffold()));
            await tester.runAsync(
              () => precacheImage(
                MemoryImage(_png),
                tester.element(find.byType(Scaffold)),
              ),
            );
            await tester.pumpWidget(reader(direction));
            await tester.pump();
            final image = find.byKey(ValueKey('comic-image-${_localUrl(5)}'));
            void checkFrame() {
              expect(image, findsOneWidget);
              expect(
                tester.getRect(image).contains(const Offset(195, 422)),
                isTrue,
              );
              final raw = find.descendant(
                of: image,
                matching: find.byType(RawImage),
              );
              expect(tester.widget<RawImage>(raw).image, isNotNull);
              expect(reported, isEmpty);
            }

            checkFrame();
            await tester.pumpWidget(reader(ComicReadingMode.verticalScroll));
            checkFrame();
            await tester.pump(const Duration(milliseconds: 16));
            checkFrame();
            expect(reads, 1);
          },
        );
      }
    }

    testWidgets(
      'vertical re-entry starts at the latest page after scrolling back',
      (tester) async {
        final keys = StreamController<int>.broadcast(sync: true);
        addTearDown(keys.close);
        Widget reader(ComicReadingMode mode) => MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: ComicReaderView(
              title: '漫画',
              pages: sequence,
              initialIndex: 4,
              preferences: ComicReaderPreferences(mode: mode),
              loader: _okLoader,
              pageKeys: keys.stream,
              onPreferencesChanged: (_) {},
              onPageChanged: reported.add,
            ),
          ),
        );
        await tester.pumpWidget(reader(ComicReadingMode.verticalScroll));
        await tester.pumpAndSettle();
        keys.add(-1);
        await tester.pumpAndSettle();
        expect(reported.last, 3);
        await tester.pumpWidget(reader(ComicReadingMode.ltr));
        await tester.pumpAndSettle();
        keys.add(-1);
        await tester.pumpAndSettle();
        expect(reported.last, 2);
        reported.clear();
        await tester.pumpWidget(reader(ComicReadingMode.verticalScroll));
        final target = find.byKey(const ValueKey('comic-zoom-2'));
        expect(tester.getCenter(target), const Offset(400, 300));
        await tester.pumpAndSettle();
        expect(tester.getCenter(target), const Offset(400, 300));
        expect(reported, isEmpty);
        keys.add(1);
        await tester.pumpAndSettle();
        expect(reported.last, 3);
      },
    );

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
      expect(find.byType(CustomScrollView), findsOneWidget);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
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
      final invert = find.byKey(const ValueKey('comic-reader-tap-zones-true'));
      await tester.ensureVisible(invert);
      await tester.pumpAndSettle();
      await tester.tap(invert);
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

    Novel routingBook(
      List<NovelChapter> chapters, {
      int id = comicBookId,
      bool prePaginated = false,
    }) => Novel(
      id: id,
      title: '路由测试书',
      author: '作者',
      genre: '',
      summary: '',
      colors: const [],
      chapters: chapters,
      prePaginated: prePaginated,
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
      Map<int, Completer<void>>? chapterGates,
      bool omnibus = false,
      bool cachePages = false,
      Map<int, List<ComicReaderPage>>? pageCache,
      Future<Map<int, List<ComicReaderPage>>>? validation,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final raw = await SharedPreferences.getInstance();
      state = LibraryState(raw);
      addTearDown(state.dispose);
      store = _FakeLocalStore(book, bodies: bodies ?? const {});
      store.chapterGates = chapterGates ?? const {};
      store.omnibus = omnibus;
      store.usePageCache = cachePages;
      store.validation = validation;
      if (pageCache != null) store.cachedPages.addAll(pageCache);
      addTearDown(store.dispose);
      final cacheRoot = Directory('.tmp/verification')
        ..createSync(recursive: true);
      final cacheDir = cacheRoot.createTempSync('comic-router-');
      final repo =
          repository ??
          _QuietOfflineRepository(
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
      if (chapterGates == null) await tester.pumpAndSettle();
    }

    Future<void> pumpComic(WidgetTester tester, [int rounds = 6]) async {
      for (var i = 0; i < rounds; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    Future<void> settleComicStore(WidgetTester tester) async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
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

    testWidgets(
      'lazy loading shows the target chapter first, keeps reading interactive and remaps silently',
      (tester) async {
        final gates = {for (var i = 0; i < 20; i++) 500 + i: Completer<void>()};
        await boot(
          tester,
          book: routingBook(List.generate(20, chapter)),
          override: ComicModeOverride.comic,
          bodies: {
            ...imageBodies(20),
            515: _richBody([
              _imageParagraph(_localUrl(16)),
              'caption',
              _imageParagraph(_localUrl(21)),
            ]),
          },
          seedPosition: (chapter: 15, paragraph: 0),
          chapterGates: gates,
        );
        // Only the target chapter is read first; the opening spinner waits
        // for it without reading the whole book.
        expect(store.readOrder, [515]);
        expect(find.byType(ComicReaderView), findsNothing);
        expect(
          find.byKey(const ValueKey('comic-pages-loading')),
          findsOneWidget,
        );
        gates[515]!.complete();
        await pumpComic(tester);
        final view = tester.widget<ComicReaderView>(
          find.byType(ComicReaderView),
        );
        final comicState = tester.state<ComicReaderState>(
          find.byType(ComicReaderView),
        );
        expect(view.pages.length, 2, reason: 'only real known pages count');
        expect(view.pages.pages.map((p) => p.chapterId).toSet(), {515});
        expect(view.initialIndex, 0);
        expect(comicState.currentIndex, 0);
        expect(
          find.byKey(const ValueKey('comic-loading-hint')),
          findsOneWidget,
        );
        expect(store.readOrder, [
          515,
          516,
          514,
          517,
          513,
        ], reason: 'background order is target, c+1, c-1, c+2, c-2');
        expect(store.maxActiveReads, 4);

        // Turn a page and save progress while other chapters are blocked.
        await tester.tapAt(const Offset(65, 422));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 50));
        expect(comicState.currentIndex, 1);
        await settleComicStore(tester);
        final saved = state.positionFor(comicBookId)!;
        expect(saved.chapterId, 515);
        expect(saved.paragraphIndex, 2);
        expect(saved.chapterPage, 2);
        expect(saved.chapterPages, 2);

        // An earlier chapter finishes: pages are inserted before the current
        // one, the global index shifts silently and the current page stays.
        gates[514]!.complete();
        await pumpComic(tester);
        final updated = tester.widget<ComicReaderView>(
          find.byType(ComicReaderView),
        );
        expect(updated.pages.length, 3);
        expect(updated.pages.pages.map((p) => (p.chapterId, p.paragraph)), [
          (514, 0),
          (515, 0),
          (515, 2),
        ]);
        expect(comicState.currentIndex, 2);
        expect(updated.pages[2]!.chapterId, 515);
        expect(updated.pages[2]!.paragraph, 2);
        expect(state.positionFor(comicBookId)!.chapterId, 515);
        expect(state.positionFor(comicBookId)!.paragraphIndex, 2);

        // Finishing the remaining chapters updates the real page count.
        for (final gate in gates.values) {
          if (!gate.isCompleted) gate.complete();
        }
        await pumpComic(tester, 40);
        await tester.pumpAndSettle();
        final full = tester.widget<ComicReaderView>(
          find.byType(ComicReaderView),
        );
        expect(full.pages.length, 21);
        expect(comicState.currentIndex, 16);
        expect(full.pages[16]!.chapterId, 515);
        expect(full.pages[16]!.paragraph, 2);
        expect(find.byKey(const ValueKey('comic-loading-hint')), findsNothing);
        expect(state.positionFor(comicBookId)!.chapterId, 515);
        expect(state.positionFor(comicBookId)!.paragraphIndex, 2);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'recent comic on shelf paints pixels on first ReaderPage frame',
      (tester) async {
        final book = routingBook(List.generate(2, chapter));
        final store = _FakeLocalStore(book, bodies: const {})
          ..usePageCache = true;
        const url = 'cached-image:shelf-resume';
        store.cachedPages[1] = const [
          ComicReaderPage(
            url: url,
            chapterIndex: 1,
            chapterId: 501,
            paragraph: 2,
          ),
        ];
        final cache = ReaderIllustrationCache.shared;
        final old = cache.offlineReader;
        var reads = 0;
        cache.offlineReader = (_) async {
          reads++;
          return _png;
        };
        SharedPreferences.setMockInitialValues({});
        final state = LibraryState(await SharedPreferences.getInstance());
        final dir = Directory('.tmp/verification')..createSync(recursive: true);
        final root = dir.createTempSync('shelf-warm-');
        final repo = _QuietOfflineRepository(
          cache: OfflineCacheStore(root),
          local: store,
        );
        addTearDown(() {
          cache.offlineReader = old;
          cache.evict(url);
          repo.dispose();
          store.dispose();
          state.dispose();
          root.deleteSync(recursive: true);
        });
        await state.organization.setComicModeOverride(
          book.id,
          ComicModeOverride.comic,
        );
        await state.savePosition(
          novel: book,
          chapter: 1,
          offset: 0,
          maximum: 1,
          width: 390,
          paragraphIndex: 2,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LocalLibraryPage(
                books: store,
                state: state,
                repository: repo,
                showcase: true,
                onOpen: (_, _) {},
              ),
            ),
          ),
        );
        await tester.pump();
        expect(state.lastReadAt(book.id), greaterThan(0));
        expect(reads, 1);
        for (var i = 0; i < 20; i++) {
          if (PaintingBinding.instance.imageCache
              .statusForKey(MemoryImage(_png))
              .keepAlive) {
            break;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(cache.peek(url), isNotNull);
        final recent = find.byKey(ValueKey('shelf-recent-${book.id}'));
        await tester.ensureVisible(recent);
        await tester.pump();
        await tester.tap(recent);
        await tester.pump();
        expect(
          find.byType(ReaderLoaderPage, skipOffstage: false),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey('comic-pages-loading'),
            skipOffstage: false,
          ),
          findsNothing,
        );
        final pixels = find.descendant(
          of: find.byKey(
            const ValueKey('comic-image-$url'),
            skipOffstage: false,
          ),
          matching: find.byType(RawImage, skipOffstage: false),
          skipOffstage: false,
        );
        expect(tester.widget<RawImage>(pixels).image, isNotNull);
        // The navigator initially lays out the incoming route offstage.
        // Check the next visible frame too, with normal finder visibility.
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.byType(ReaderLoaderPage), findsOneWidget);
        final visible = find.descendant(
          of: find.byKey(const ValueKey('comic-image-$url')),
          matching: find.byType(RawImage),
        );
        expect(tester.widget<RawImage>(visible).image, isNotNull);
        expect(reads, 1);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('validating an indexed comic never flashes the chapter hint', (
      tester,
    ) async {
      final check = Completer<Map<int, List<ComicReaderPage>>>();
      List<ComicReaderPage> cached(int index) => [
        ComicReaderPage(
          url: _localUrl(index),
          chapterIndex: index,
          chapterId: 500 + index,
          paragraph: 0,
        ),
      ];
      await boot(
        tester,
        book: routingBook(List.generate(3, chapter)),
        override: ComicModeOverride.comic,
        cachePages: true,
        pageCache: {0: cached(0)},
        validation: check.future,
        chapterGates: const {},
      );
      final hint = find.byKey(const ValueKey('comic-loading-hint'));
      expect(find.byType(ComicReaderView), findsOneWidget);
      expect(hint, findsNothing);
      check.complete({1: cached(1), 2: cached(2)});
      await tester.pump();
      expect(hint, findsNothing);
      await tester.pumpAndSettle();
      expect(hint, findsNothing);
      expect(store.readOrder, isEmpty);
      expect(
        tester
            .widget<ComicReaderView>(find.byType(ComicReaderView))
            .pages
            .length,
        3,
      );
    });

    testWidgets(
      'reopening uses the local page index without rereading chapters',
      (tester) async {
        final book = routingBook(List.generate(6, chapter));
        await boot(
          tester,
          book: book,
          override: ComicModeOverride.comic,
          bodies: imageBodies(6),
          seedPosition: (chapter: 3, paragraph: 0),
          cachePages: true,
        );
        expect(store.readOrder.length, 6);
        expect(store.cachedPages.length, 6);
        final cached = {
          for (final entry in store.cachedPages.entries)
            entry.key: List<ComicReaderPage>.from(entry.value),
        };
        await boot(
          tester,
          book: book,
          override: ComicModeOverride.comic,
          bodies: const {},
          seedPosition: (chapter: 3, paragraph: 0),
          cachePages: true,
          pageCache: cached,
        );
        expect(store.readOrder, isEmpty);
        final view = tester.widget<ComicReaderView>(
          find.byType(ComicReaderView),
        );
        expect(view.pages.length, 6);
        expect(view.initialIndex, 3);
        expect(view.pages[3]!.chapterId, 503);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'linked and omnibus books keep comic chapter reads at concurrency 1',
      (tester) async {
        await boot(
          tester,
          book: routingBook(List.generate(8, chapter)),
          override: ComicModeOverride.comic,
          bodies: imageBodies(8),
          seedPosition: (chapter: 3, paragraph: 0),
          omnibus: true,
        );
        expect(store.maxActiveReads, 1);
        expect(store.readOrder, [503, 504, 502, 505, 501, 506, 500, 507]);
        final view = tester.widget<ComicReaderView>(
          find.byType(ComicReaderView),
        );
        expect(view.pages.length, 8);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'pre-paginated auto route opens the comic directly without waiting for detection',
      (tester) async {
        var detected = false;
        await boot(
          tester,
          book: routingBook([chapter(0), chapter(1)], prePaginated: true),
          bodies: imageBodies(2),
          comicDetector: (id) async {
            detected = true;
            return false;
          },
        );
        expect(
          detected,
          isFalse,
          reason: 'strong layout signal opens directly',
        );
        expect(find.byType(ComicReaderView), findsOneWidget);
        expect(textReaderShown(), isFalse);
      },
    );

    testWidgets(
      'manual novel override wins over a pre-paginated layout signal',
      (tester) async {
        var detected = false;
        await boot(
          tester,
          book: routingBook([chapter(0), chapter(1)], prePaginated: true),
          override: ComicModeOverride.novel,
          bodies: imageBodies(2),
          comicDetector: (id) async {
            detected = true;
            return true;
          },
        );
        expect(detected, isFalse);
        expect(find.byType(ComicReaderView), findsNothing);
        expect(textReaderShown(), isTrue);
      },
    );

    testWidgets('switching to novel cancels pending background chapter reads', (
      tester,
    ) async {
      final gates = {for (var i = 0; i < 8; i++) 500 + i: Completer<void>()};
      await boot(
        tester,
        book: routingBook(List.generate(8, chapter)),
        override: ComicModeOverride.comic,
        bodies: imageBodies(8),
        seedPosition: (chapter: 1, paragraph: 0),
        chapterGates: gates,
        showChrome: true,
      );
      expect(store.readOrder, [501]);
      gates[501]!.complete();
      await pumpComic(tester);
      expect(find.byType(ComicReaderView), findsOneWidget);
      expect(store.readOrder, [501, 502, 500, 503, 504]);
      expect(store.readOrder.length, 5);
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 300));
      await pumpComic(tester);
      await tester.tap(find.byKey(const ValueKey('comic-switch-novel')));
      await pumpComic(tester);
      await tester.pumpAndSettle();
      expect(find.byType(ComicReaderView), findsNothing);
      expect(textReaderShown(), isTrue);
      // Completing in-flight reads after cancellation neither dispatches
      // more chapters nor throws.
      for (final gate in gates.values) {
        if (!gate.isCompleted) gate.complete();
      }
      await pumpComic(tester);
      expect(store.readOrder.length, 5);
      expect(tester.takeException(), isNull);
    });

    testWidgets('disposing the reader ignores late chapter results', (
      tester,
    ) async {
      final gates = {for (var i = 0; i < 6; i++) 500 + i: Completer<void>()};
      await boot(
        tester,
        book: routingBook(List.generate(6, chapter)),
        override: ComicModeOverride.comic,
        bodies: imageBodies(6),
        seedPosition: (chapter: 2, paragraph: 0),
        chapterGates: gates,
      );
      expect(store.readOrder, [502]);
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      gates[502]!.complete();
      await pumpComic(tester);
      expect(store.readOrder, [502]);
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

class _QuietOfflineRepository extends OfflineNovelRepository {
  _QuietOfflineRepository({required super.cache, super.local});

  @override
  Future<String> chapterContent(int novelId, NovelChapter chapter) async =>
      chapter.content;
}

class _FakeLocalStore extends LocalBookStore {
  _FakeLocalStore(this._book, {required this.bodies})
    : super(Directory('.tmp/verification/comic-router-unused'));

  final Novel _book;
  final Map<int, String> bodies;
  Map<int, Completer<void>> chapterGates = const {};
  bool omnibus = false;
  final List<int> readOrder = [];
  int activeReads = 0;
  int maxActiveReads = 0;
  bool usePageCache = false;
  Future<Map<int, List<ComicReaderPage>>>? validation;
  final Map<int, List<ComicReaderPage>> cachedPages = {};

  @override
  List<ComicReaderPage>? peekComicChapter(int id, int chapterId) =>
      cachedPages[_book.chapters.indexWhere((c) => c.id == chapterId)];

  @override
  bool isOmnibus(int id) => omnibus || super.isOmnibus(id);

  @override
  Future<Map<int, List<ComicReaderPage>>> readComicPageCache(
    int id, {
    bool Function()? cancelled,
  }) async {
    if (!usePageCache || id != _book.id) return const {};
    return {
      for (final entry in cachedPages.entries)
        entry.key: List<ComicReaderPage>.unmodifiable(entry.value),
    };
  }

  @override
  Future<
    ({
      Map<int, List<ComicReaderPage>> pages,
      Future<Map<int, List<ComicReaderPage>>>? remaining,
    })
  >
  openComicPageCache(
    int id, {
    int? priorityChapterId,
    bool Function()? cancelled,
  }) async => (
    pages: await readComicPageCache(id, cancelled: cancelled),
    remaining: validation,
  );

  @override
  Future<void> writeComicPageChapters(
    int id,
    Map<int, List<ComicReaderPage>> chapters,
  ) async {
    if (!usePageCache || id != _book.id) return;
    cachedPages.addAll(chapters);
  }

  @override
  List<Novel> get books => [_book];

  @override
  List<Novel> get originals => [_book];

  @override
  Novel? book(int id) => id == _book.id ? _book : null;

  @override
  bool contains(int id) => id == _book.id;

  @override
  Future<String> chapterContent(int id, NovelChapter chapter) async {
    readOrder.add(chapter.id);
    activeReads++;
    if (activeReads > maxActiveReads) maxActiveReads = activeReads;
    try {
      final gate = chapterGates[chapter.id];
      if (gate != null) await gate.future;
      return bodies[chapter.id] ?? chapter.content;
    } finally {
      activeReads--;
    }
  }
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
