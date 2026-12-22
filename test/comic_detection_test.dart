import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wenku8_flutter/catalog.dart';
import 'package:wenku8_flutter/comic_detection.dart';
import 'package:wenku8_flutter/comic_reader_preferences.dart';
import 'package:wenku8_flutter/epub_rich_text.dart';
import 'package:wenku8_flutter/library_backup.dart';
import 'package:wenku8_flutter/library_state.dart';
import 'package:wenku8_flutter/local_books.dart';
import 'package:wenku8_flutter/local_epub_markup.dart';
import 'package:wenku8_flutter/local_library_preferences.dart';
import 'package:wenku8_flutter/local_text_reference.dart';
import 'package:wenku8_flutter/reader_rich_content.dart';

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
  String? pageDirection,
  String extraMetadata = '',
  List<String> subjects = const [],
  String? toc,
}) {
  final files = <String, List<int>>{
    'META-INF/container.xml': utf8.encode(
      '<?xml version="1.0"?>'
      '<container version="1.0" '
      'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
      '<rootfiles><rootfile full-path="OEBPS/content.opf" '
      'media-type="application/oebps-package+xml"/></rootfiles>'
      '</container>',
    ),
  };
  final manifest = StringBuffer();
  final spine = StringBuffer();
  if (toc != null) {
    manifest.writeln(
      '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',
    );
    files['OEBPS/toc.ncx'] = utf8.encode(toc);
  }
  for (var i = 0; i < docs.length; i++) {
    manifest.writeln(
      '<item id="d$i" href="${docs[i].href}" '
      'media-type="application/xhtml+xml"/>',
    );
    spine.writeln('<itemref idref="d$i"/>');
    files['OEBPS/${docs[i].href}'] = utf8.encode(
      '<?xml version="1.0" encoding="utf-8"?>'
      '<html xmlns="http://www.w3.org/1999/xhtml">'
      '<head><title></title></head><body>${docs[i].body}</body></html>',
    );
  }
  var index = 0;
  for (final entry in images.entries) {
    manifest.writeln(
      '<item id="img${index++}" href="${entry.key}" media-type="image/png"/>',
    );
    files['OEBPS/${entry.key}'] = entry.value;
  }
  final metadata = StringBuffer();
  for (final subject in subjects) {
    metadata.writeln('<dc:subject>$subject</dc:subject>');
  }
  if (renditionLayout != null) {
    metadata.writeln(
      '<meta property="rendition:layout">$renditionLayout</meta>',
    );
  }
  metadata.write(extraMetadata);
  final direction = pageDirection == null
      ? ''
      : ' page-progression-direction="$pageDirection"';
  files['OEBPS/content.opf'] = utf8.encode(
    '<?xml version="1.0" encoding="utf-8"?>'
    '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
    'unique-identifier="id">'
    '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
    '<dc:identifier id="id">test</dc:identifier>'
    '<dc:title>$title</dc:title><dc:creator>测试作者</dc:creator>'
    '$metadata</metadata>'
    '<manifest>$manifest</manifest>'
    '<spine${toc == null ? '' : ' toc="ncx"'}$direction>$spine</spine>'
    '</package>',
  );
  return _zip(files);
}

/// One image per spine document with its own TOC entry, like a typical
/// page-per-file manga EPUB imported as one chapter per page.
Uint8List _pagedComicEpub(int pages) {
  final images = <String, List<int>>{};
  final docs = <_Doc>[];
  final navPoints = StringBuffer();
  for (var i = 1; i <= pages; i++) {
    images['images/p$i.png'] = _png;
    docs.add((
      href: 'text/p$i.xhtml',
      body: '<div><img src="../images/p$i.png"/></div>',
    ));
    navPoints.write(
      '<navPoint id="n$i" playOrder="$i"><navLabel>'
      '<text>第 $i 页</text></navLabel><content src="text/p$i.xhtml"/>'
      '</navPoint>',
    );
  }
  return _epub(
    title: '逐页漫画',
    docs: docs,
    images: images,
    toc:
        '<?xml version="1.0" encoding="utf-8"?>'
        '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
        '<head/><docTitle><text>逐页漫画</text></docTitle>'
        '<navMap>$navPoints</navMap></ncx>',
  );
}

/// A single spine document holding a whole volume of images, like a merged
/// "illustrations" chapter.
Uint8List _singleChapterComicEpub(int pages) {
  final images = <String, List<int>>{};
  final body = StringBuffer();
  for (var i = 1; i <= pages; i++) {
    images['images/p$i.png'] = _png;
    body.write('<img src="../images/p$i.png"/>');
  }
  return _epub(
    title: '整卷单章漫画',
    docs: [(href: 'text/volume.xhtml', body: body.toString())],
    images: images,
  );
}

Uint8List _lightNovelEpub() {
  final images = <String, List<int>>{};
  final docs = <_Doc>[];
  for (var i = 1; i <= 12; i++) {
    images['images/color$i.png'] = _png;
    docs.add((
      href: 'text/color$i.xhtml',
      body: '<div><img src="../images/color$i.png"/></div>',
    ));
  }
  for (var chapter = 1; chapter <= 5; chapter++) {
    final paragraphs = List.generate(
      8,
      (_) => '<p>${'这是轻小说的正文段落。' * 10}</p>',
    ).join();
    docs.add((href: 'text/ch$chapter.xhtml', body: paragraphs));
  }
  return _epub(title: '轻小说', docs: docs, images: images);
}

Uint8List _settingBookEpub() {
  final images = <String, List<int>>{};
  final docs = <_Doc>[];
  for (var i = 1; i <= 30; i++) {
    images['images/art$i.png'] = _png;
    docs.add((
      href: 'text/art$i.xhtml',
      body: '<div><img src="../images/art$i.png"/></div>',
    ));
  }
  for (var i = 1; i <= 5; i++) {
    docs.add((href: 'text/note$i.xhtml', body: '<p>${'设定说明' * 50}</p>'));
  }
  return _epub(title: '图文设定集', docs: docs, images: images);
}

Uint8List _prePaginatedEpub({
  int pages = 3,
  String layout = 'pre-paginated',
  String? pageDirection = 'rtl',
  String extraMetadata = '',
}) {
  final images = <String, List<int>>{};
  final docs = <_Doc>[];
  for (var i = 1; i <= pages; i++) {
    images['images/p$i.png'] = _png;
    docs.add((
      href: 'text/p$i.xhtml',
      body: '<div><img src="../images/p$i.png"/></div>',
    ));
  }
  return _epub(
    title: '固定版式',
    docs: docs,
    images: images,
    renditionLayout: layout,
    pageDirection: pageDirection,
    extraMetadata: extraMetadata,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('(a) page-per-image EPUB with 190 chapters is detected as comic', () {
    final parsed = parseLocalBook(
      LocalBookInput('paged.epub', _pagedComicEpub(190)),
    );
    expect(parsed.novel.chapters.length, 190);
    final profile = analyzeComicBodies(
      parsed.bodies,
      prePaginated: parsed.novel.prePaginated,
      pageDirection: parsed.novel.pageDirection,
    );
    expect(profile.imagePages, 190);
    expect(profile.totalUnits, 190);
    expect(profile.bodyChars, 0);
    expect(profile.imageRatio, 1);
    expect(profile.averageCharsPerImage, 0);
    final result = detectComic(profile);
    expect(result.isComic, isTrue);
    expect(result.reasons, [
      ComicDetectionReason.imageRatio,
      ComicDetectionReason.imagePages,
      ComicDetectionReason.charsPerImage,
    ]);
    expect(result.missed, isEmpty);
  });

  test('(b) single chapter holding 190 images is counted by units', () {
    final parsed = parseLocalBook(
      LocalBookInput('volume.epub', _singleChapterComicEpub(190)),
    );
    expect(parsed.novel.chapters.length, 1);
    final profile = analyzeComicBodies(parsed.bodies);
    expect(profile.imagePages, 190);
    expect(profile.totalUnits, 190);
    expect(profile.bodyChars, 0);
    expect(detectComic(profile).isComic, isTrue);
  });

  test('(c) light novel with color plates and prose is not comic', () {
    final parsed = parseLocalBook(
      LocalBookInput('novel.epub', _lightNovelEpub()),
    );
    final profile = analyzeComicBodies(parsed.bodies);
    expect(profile.imagePages, 12);
    expect(profile.imageRatio, lessThan(0.75));
    final result = detectComic(profile);
    expect(result.isComic, isFalse);
    expect(result.missed, contains(ComicDetectionReason.fewImagePages));
    expect(result.missed, contains(ComicDetectionReason.lowImageRatio));
    expect(result.missed, contains(ComicDetectionReason.highCharsPerImage));
  });

  test('(d) text-heavy art book is not comic despite image ratio', () {
    final parsed = parseLocalBook(
      LocalBookInput('artbook.epub', _settingBookEpub()),
    );
    final profile = analyzeComicBodies(parsed.bodies);
    expect(profile.imagePages, 30);
    expect(profile.imageRatio, greaterThanOrEqualTo(0.75));
    expect(profile.averageCharsPerImage, greaterThan(25));
    final result = detectComic(profile);
    expect(result.isComic, isFalse);
    expect(
      result.reasons,
      containsAll([
        ComicDetectionReason.imageRatio,
        ComicDetectionReason.imagePages,
      ]),
    );
    expect(result.missed, [ComicDetectionReason.highCharsPerImage]);
  });

  test('(e) pre-paginated OPF strong signal wins with few pages', () {
    final parsed = parseLocalBook(
      LocalBookInput('fixed.epub', _prePaginatedEpub(pages: 3)),
    );
    expect(parsed.novel.prePaginated, isTrue);
    expect(parsed.novel.pageDirection, ComicPageDirection.rtl);
    final profile = analyzeComicBodies(
      parsed.bodies,
      prePaginated: parsed.novel.prePaginated,
      pageDirection: parsed.novel.pageDirection,
    );
    expect(profile.imagePages, 3);
    final result = detectComic(profile);
    expect(result.isComic, isTrue);
    expect(result.reasons, [ComicDetectionReason.prePaginated]);
    expect(result.missed, isEmpty);
  });

  test('(f) thresholds and three-state overrides change the decision', () {
    const borderline = ComicProfile(
      imagePages: 30,
      totalUnits: 40,
      bodyChars: 600,
    );
    expect(borderline.imageRatio, 0.75);
    expect(borderline.averageCharsPerImage, 20);
    expect(detectComic(borderline).isComic, isTrue);

    expect(
      detectComic(
        borderline,
        thresholds: const ComicDetectionThresholds(minImageRatio: 0.80),
      ).isComic,
      isFalse,
    );
    expect(
      detectComic(
        borderline,
        thresholds: const ComicDetectionThresholds(minImagePages: 40),
      ).missed,
      contains(ComicDetectionReason.fewImagePages),
    );
    expect(
      detectComic(
        borderline,
        thresholds: const ComicDetectionThresholds(maxCharsPerImage: 10),
      ).missed,
      contains(ComicDetectionReason.highCharsPerImage),
    );

    expect(
      const ComicDetectionThresholds(minImageRatio: 0.2).clamped.minImageRatio,
      ComicDetectionThresholds.minImageRatioLimit,
    );
    expect(
      const ComicDetectionThresholds(minImageRatio: 1.2).clamped.minImageRatio,
      ComicDetectionThresholds.maxImageRatioLimit,
    );
    expect(
      const ComicDetectionThresholds(
        minImagePages: 0,
        maxCharsPerImage: -5,
      ).clamped,
      const ComicDetectionThresholds(minImagePages: 1, maxCharsPerImage: 0),
    );
    // Out-of-range thresholds are clamped before classification.
    expect(
      detectComic(
        borderline,
        thresholds: const ComicDetectionThresholds(minImageRatio: 0.10),
      ).isComic,
      isTrue,
    );

    const novel = ComicProfile(imagePages: 2, totalUnits: 500, bodyChars: 5000);
    final comicResult = detectComic(borderline);
    final novelResult = detectComic(novel);
    expect(comicResult.isComic, isTrue);
    expect(novelResult.isComic, isFalse);
    expect(
      resolveComicMode(
        detection: novelResult,
        override: ComicModeOverride.comic,
      ),
      isTrue,
    );
    expect(
      resolveComicMode(
        detection: comicResult,
        override: ComicModeOverride.novel,
      ),
      isFalse,
    );
    expect(
      resolveComicMode(
        detection: novelResult,
        override: ComicModeOverride.auto,
      ),
      isFalse,
    );
    expect(
      resolveComicMode(
        detection: comicResult,
        override: ComicModeOverride.auto,
      ),
      isTrue,
    );
    final tuned = detectComic(
      borderline,
      thresholds: const ComicDetectionThresholds(minImageRatio: 0.9),
    );
    expect(tuned.isComic, isFalse);
    expect(
      resolveComicMode(detection: tuned, override: ComicModeOverride.auto),
      isFalse,
    );
  });

  test(
    '(g) JSON round-trip and old records missing fields stay compatible',
    () async {
      const thresholds = ComicDetectionThresholds(
        minImageRatio: 0.8,
        minImagePages: 30,
        maxCharsPerImage: 40,
      );
      expect(
        ComicDetectionThresholds.fromJson(thresholds.toJson()),
        thresholds,
      );
      expect(ComicDetectionThresholds.decode(thresholds.encode()), thresholds);
      expect(
        ComicDetectionThresholds.fromJson(null),
        const ComicDetectionThresholds(),
      );
      expect(
        ComicDetectionThresholds.fromJson({'minImageRatio': 0.9}).minImagePages,
        ComicDetectionThresholds.defaultMinImagePages,
      );
      expect(
        ComicDetectionThresholds.fromJson({
          'minImageRatio': 'broken',
          'minImagePages': null,
          'maxCharsPerImage': 9999,
        }),
        const ComicDetectionThresholds(
          maxCharsPerImage: ComicDetectionThresholds.maxCharsPerImageLimit,
        ),
      );
      expect(
        ComicDetectionThresholds.decode('not json'),
        const ComicDetectionThresholds(),
      );
      expect(
        ComicDetectionThresholds.tryParse(thresholds.encode()),
        thresholds,
      );
      expect(
        ComicDetectionThresholds.tryParse('{}'),
        const ComicDetectionThresholds(),
      );
      expect(ComicDetectionThresholds.tryParse('not json'), isNull);
      expect(
        ComicDetectionThresholds.tryParse(
          jsonEncode({...thresholds.toJson(), 'minImageRatio': 0.1}),
        ),
        isNull,
      );
      expect(
        ComicDetectionThresholds.tryParse(
          jsonEncode({...thresholds.toJson(), 'minImagePages': '20'}),
        ),
        isNull,
      );

      const profile = ComicProfile(
        imagePages: 30,
        totalUnits: 40,
        bodyChars: 600,
        prePaginated: true,
        pageDirection: ComicPageDirection.rtl,
      );
      expect(ComicProfile.fromJson(profile.toJson()), profile);
      expect(ComicProfile.fromJson(null), const ComicProfile());
      expect(
        ComicProfile.fromJson({'imagePages': 2}),
        const ComicProfile(imagePages: 2, totalUnits: 2),
      );

      // Existing preference records without comic keys stay valid.
      SharedPreferences.setMockInitialValues({
        LocalLibraryPreferences.key: jsonEncode({
          'version': 1,
          'organization': {'version': 1, 'groups': {}, 'assignments': {}},
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      final old = LocalLibraryPreferences(prefs)..load();
      expect(old.comicThresholds, const ComicDetectionThresholds());
      expect(old.comicModeOverride(42), ComicModeOverride.auto);
      expect(old.comicModeOverrides, isEmpty);

      await old.setComicThresholds(thresholds);
      await old.setComicModeOverride(42, ComicModeOverride.comic);
      await old.setComicModeOverride(43, ComicModeOverride.novel);
      await old.setComicModeOverride(43, ComicModeOverride.auto);
      var reloaded = LocalLibraryPreferences(prefs)..load();
      expect(reloaded.comicThresholds, thresholds);
      expect(reloaded.comicModeOverride(42), ComicModeOverride.comic);
      expect(reloaded.comicModeOverride(43), ComicModeOverride.auto);
      expect(reloaded.comicModeOverrides, {42: ComicModeOverride.comic});
      expect(prefs.containsKey('comic_mode_43'), isFalse);

      // Existing classification edits must keep saved comic settings.
      await reloaded.assign(7, LocalLibraryPreferences.unfiled);
      reloaded = LocalLibraryPreferences(prefs)..load();
      expect(reloaded.comicThresholds, thresholds);
      expect(reloaded.comicModeOverride(42), ComicModeOverride.comic);

      // Out-of-range input is clamped before persisting.
      await reloaded.setComicThresholds(
        const ComicDetectionThresholds(minImageRatio: 0.99),
      );
      expect(
        (LocalLibraryPreferences(prefs)..load()).comicThresholds.minImageRatio,
        ComicDetectionThresholds.maxImageRatioLimit,
      );
      await expectLater(
        reloaded.setComicModeOverride(0, ComicModeOverride.comic),
        throwsFormatException,
      );

      // Damaged or unknown stored values fall back to auto/defaults.
      SharedPreferences.setMockInitialValues({
        comicThresholdsPreferenceKey: '{broken',
        'comic_mode_44': jsonEncode('novel'),
        'comic_mode_45': 'novel',
        'comic_mode_46': jsonEncode('auto'),
        'comic_mode_47': jsonEncode('other'),
        'comic_mode_x': jsonEncode('comic'),
        'comic_mode_-1': jsonEncode('comic'),
      });
      final damaged = await SharedPreferences.getInstance();
      final safe = LocalLibraryPreferences(damaged)..load();
      expect(safe.comicThresholds, const ComicDetectionThresholds());
      expect(safe.comicModeOverride(44), ComicModeOverride.novel);
      expect(safe.comicModeOverride(45), ComicModeOverride.auto);
      expect(safe.comicModeOverride(46), ComicModeOverride.auto);
      expect(safe.comicModeOverride(47), ComicModeOverride.auto);
      expect(safe.comicModeOverrides, {44: ComicModeOverride.novel});
    },
  );

  test(
    '(h) detection never rewrites genre or manual tags and backups accept overrides',
    () async {
      final root = await Directory.systemTemp.createTemp('comic-detection-');
      var store = LocalBookStore(root);
      addTearDown(() async {
        store.dispose();
        await root.delete(recursive: true);
      });
      final imported = await store.import(
        LocalBookInput('comic.epub', _singleChapterComicEpub(190)),
      );
      final id = imported.id;
      expect(store.book(id)!.genre, '本地导入');
      expect(store.book(id)!.tags, isEmpty);

      final result = await store.comicDetection(id);
      expect(result?.isComic, isTrue);
      expect(store.book(id)!.genre, '本地导入');
      expect(store.book(id)!.tags, isEmpty);

      await store.updateMetadata(
        id,
        title: store.book(id)!.title,
        author: store.book(id)!.author,
        summary: store.book(id)!.summary,
        tags: const ['手动标签'],
      );
      final recordBefore = await File(
        '${root.path}/$id/book.json',
      ).readAsString();
      final genreBefore = store.book(id)!.genre;
      expect(genreBefore, contains('手动标签'));
      final afterManual = await store.comicDetection(id);
      expect(afterManual?.isComic, isTrue);
      expect(store.book(id)!.genre, genreBefore);
      expect(store.book(id)!.tags, contains('手动标签'));
      expect(
        await File('${root.path}/$id/book.json').readAsString(),
        recordBefore,
      );

      final backup = await LibraryBackup.fromRecords({
        'comic_mode_42': jsonEncode('comic'),
        'comic_mode_43': jsonEncode('novel'),
        comicThresholdsPreferenceKey: const ComicDetectionThresholds(
          minImageRatio: 0.8,
        ).encode(),
      });
      expect(backup.records['comic_mode_42'], jsonEncode('comic'));
      expect(backup.records['comic_mode_43'], jsonEncode('novel'));
      expect(
        ComicDetectionThresholds.decode(
          backup.records[comicThresholdsPreferenceKey] as String,
        ).minImageRatio,
        0.8,
      );
      for (final invalid in [
        {'comic_mode_42': 'comic'},
        {'comic_mode_42': jsonEncode('auto')},
        {'comic_mode_0': jsonEncode('comic')},
        {comicThresholdsPreferenceKey: 'not json'},
        {
          comicThresholdsPreferenceKey: jsonEncode({'minImageRatio': 0.1}),
        },
        {
          comicThresholdsPreferenceKey: jsonEncode({'minImagePages': '20'}),
        },
      ]) {
        await expectLater(
          LibraryBackup.fromRecords(invalid),
          throwsFormatException,
        );
      }

      final novel = Novel.fromSnapshot({
        'id': 5,
        'title': '固定版式',
        'author': '作者',
        'genre': '本地导入',
        'summary': '简介',
        'prePaginated': true,
        'pageDirection': 'rtl',
      });
      final novelBackup = await LibraryBackup.fromRecords({
        'novel_meta_5': jsonEncode(novel.toSnapshot()),
      });
      final restoredNovel =
          jsonDecode(novelBackup.records['novel_meta_5'] as String) as Map;
      expect(restoredNovel['prePaginated'], isTrue);
      expect(restoredNovel['pageDirection'], 'rtl');
      await expectLater(
        LibraryBackup.fromRecords({
          'novel_meta_5': jsonEncode({
            ...novel.toSnapshot(),
            'pageDirection': 'sideways',
          }),
        }),
        throwsFormatException,
      );
    },
  );

  test(
    'manual backup round-trips all comic preferences only on opt-in',
    () async {
      SharedPreferences.setMockInitialValues({});
      final source = LibraryState(await SharedPreferences.getInstance());
      addTearDown(source.dispose);
      const reader = ComicReaderPreferences(
        mode: ComicReadingMode.ltr,
        backgroundColor: ComicBackgroundColor.milk,
        imageFit: ComicImageFit.fitWidth,
        invertTapZones: true,
        spreadMode: ComicSpreadMode.splitLtr,
        cropBorders: true,
        loupeEnabled: false,
      );
      await source.organization.setComicReaderPreferences(reader);
      await source.organization.setComicThresholds(
        const ComicDetectionThresholds(minImageRatio: 0.82),
      );
      await source.organization.setComicModeOverride(
        42,
        ComicModeOverride.comic,
      );
      final backup = await LibraryBackup.parse(
        await (await source.createBackup()).encode(),
      );
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final target = LibraryState(prefs);
      addTearDown(target.dispose);
      final org = target.organization;
      await target.restoreBackup(backup);
      expect(org.comicReaderPreferences, const ComicReaderPreferences());
      expect(org.comicModeOverride(42), ComicModeOverride.auto);
      await target.restoreBackup(backup, importPreferences: true);
      expect(org.comicReaderPreferences, reader);
      expect(org.comicModeOverride(42), ComicModeOverride.comic);
      expect(org.comicThresholds.minImageRatio, 0.82);
      final reloaded = LibraryState(prefs);
      addTearDown(reloaded.dispose);
      expect(reloaded.organization.comicReaderPreferences, reader);
      await target.restoreBackup(
        await LibraryBackup.fromRecords({}),
        importPreferences: true,
      );
      expect(org.comicReaderPreferences, reader);
    },
  );

  test(
    'comic backup accepts partial preferences and rejects corrupt fields',
    () async {
      await LibraryBackup.fromRecords({
        comicReaderPreferencesKey: '{"mode":"ltr"}',
      });
      for (final invalid in [
        '{',
        '[]',
        '{}',
        '{"mode":"bad"}',
        '{"cropBorders":1}',
        '{"unknown":null}',
      ]) {
        await expectLater(
          LibraryBackup.fromRecords({comicReaderPreferencesKey: invalid}),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'backup restore carries thresholds and per-book comic overrides',
    () async {
      SharedPreferences.setMockInitialValues({
        comicThresholdsPreferenceKey: const ComicDetectionThresholds(
          minImageRatio: 0.6,
          minImagePages: 10,
          maxCharsPerImage: 5,
        ).encode(),
        'comic_mode_41': jsonEncode('novel'),
      });
      final prefs = await SharedPreferences.getInstance();
      final state = LibraryState(prefs);
      addTearDown(state.dispose);
      expect(state.organization.comicThresholds.minImageRatio, 0.6);
      expect(state.organization.comicModeOverride(41), ComicModeOverride.novel);

      final backup = await LibraryBackup.fromRecords({
        'comic_mode_42': jsonEncode('comic'),
        'comic_mode_41': jsonEncode('comic'),
        comicThresholdsPreferenceKey: const ComicDetectionThresholds(
          minImageRatio: 0.85,
        ).encode(),
      });
      // Restoring record-only backups never notifies or changes comic settings.
      var notifications = 0;
      state.organization.addListener(() => notifications++);
      await state.restoreBackup(backup, importPreferences: false);
      expect(state.organization.comicModeOverride(42), ComicModeOverride.auto);
      expect(state.organization.comicThresholds.minImageRatio, 0.6);
      expect(notifications, 0);

      await state.restoreBackup(backup, importPreferences: true);
      expect(notifications, 1);
      expect(state.organization.comicThresholds.minImageRatio, 0.85);
      expect(state.organization.comicThresholds.minImagePages, 20);
      expect(state.organization.comicModeOverride(42), ComicModeOverride.comic);
      expect(state.organization.comicModeOverride(41), ComicModeOverride.comic);
      final reloaded = LibraryState(prefs);
      addTearDown(reloaded.dispose);
      expect(
        reloaded.organization.comicModeOverride(42),
        ComicModeOverride.comic,
      );
      expect(reloaded.organization.comicThresholds.minImageRatio, 0.85);
    },
  );

  test(
    'loadComicPreferences only notifies when explicitly requested',
    () async {
      SharedPreferences.setMockInitialValues({
        'comic_mode_42': jsonEncode('comic'),
      });
      final prefs = await SharedPreferences.getInstance();
      final organization = LocalLibraryPreferences(prefs);
      addTearDown(organization.dispose);
      var notifications = 0;
      organization.addListener(() => notifications++);

      organization.loadComicPreferences();
      expect(notifications, 0);
      expect(organization.comicModeOverride(42), ComicModeOverride.comic);

      // Plain load() initialization stays silent as well.
      organization.load();
      expect(notifications, 0);

      organization.loadComicPreferences(notify: true);
      expect(notifications, 1);
    },
  );

  test('(i) OPF parsing reads rendition:layout and spine direction', () {
    final rtl = parseLocalBook(
      LocalBookInput(
        'rtl.epub',
        _epub(
          title: 'rtl',
          docs: [(href: 'text/ch.xhtml', body: '<p>正文</p>')],
          pageDirection: ' RTL ',
        ),
      ),
    );
    expect(rtl.novel.prePaginated, isFalse);
    expect(rtl.novel.pageDirection, ComicPageDirection.rtl);

    final ltr = parseLocalBook(
      LocalBookInput(
        'ltr.epub',
        _epub(
          title: 'ltr',
          docs: [(href: 'text/ch.xhtml', body: '<p>正文</p>')],
          pageDirection: 'ltr',
        ),
      ),
    );
    expect(ltr.novel.pageDirection, ComicPageDirection.ltr);

    final missing = parseLocalBook(
      LocalBookInput(
        'missing.epub',
        _epub(
          title: 'missing',
          docs: [(href: 'text/ch.xhtml', body: '<p>正文</p>')],
        ),
      ),
    );
    expect(missing.novel.prePaginated, isFalse);
    expect(missing.novel.pageDirection, isNull);

    final prePaginated = parseLocalBook(
      LocalBookInput(
        'fixed.epub',
        _epub(
          title: 'fixed',
          docs: [(href: 'text/ch.xhtml', body: '<p>正文</p>')],
          renditionLayout: '  Pre-Paginated ',
        ),
      ),
    );
    expect(prePaginated.novel.prePaginated, isTrue);
    expect(prePaginated.novel.pageDirection, isNull);

    final reflowable = parseLocalBook(
      LocalBookInput(
        'reflowable.epub',
        _epub(
          title: 'reflowable',
          docs: [(href: 'text/ch.xhtml', body: '<p>正文</p>')],
          renditionLayout: 'reflowable',
        ),
      ),
    );
    expect(reflowable.novel.prePaginated, isFalse);

    final contentAttribute = parseLocalBook(
      LocalBookInput(
        'content-attr.epub',
        _epub(
          title: 'content-attr',
          docs: [(href: 'text/ch.xhtml', body: '<p>正文</p>')],
          extraMetadata:
              '<meta property="rendition:layout" content="pre-paginated"/>',
        ),
      ),
    );
    expect(contentAttribute.novel.prePaginated, isTrue);
  });

  test(
    'Novel snapshots keep old records compatible and round-trip signals',
    () {
      final old = Novel.fromSnapshot({
        'id': 9,
        'title': '旧书',
        'author': '作者',
        'genre': '本地导入',
        'summary': '简介',
      });
      expect(old.prePaginated, isFalse);
      expect(old.pageDirection, isNull);
      expect(old.toSnapshot().containsKey('prePaginated'), isFalse);
      expect(old.toSnapshot().containsKey('pageDirection'), isFalse);

      final comic = Novel.fromSnapshot({
        ...old.toSnapshot(),
        'prePaginated': true,
        'pageDirection': 'rtl',
      });
      expect(comic.prePaginated, isTrue);
      expect(comic.pageDirection, ComicPageDirection.rtl);
      expect(comic.withChapters(old.chapters).prePaginated, isTrue);
      expect(comic.withGenre('新分类').pageDirection, ComicPageDirection.rtl);
      expect(
        Novel.fromSnapshot({
          ...comic.toSnapshot(),
          'pageDirection': 'sideways',
        }).pageDirection,
        isNull,
      );
    },
  );

  test('merged series profile aggregates volume units and signals', () async {
    final root = await Directory.systemTemp.createTemp('comic-series-');
    var store = LocalBookStore(root);
    addTearDown(() async {
      store.dispose();
      await root.delete(recursive: true);
    });
    final first = await store.import(
      LocalBookInput('single.epub', _singleChapterComicEpub(90)),
    );
    final second = await store.import(
      LocalBookInput('paged.epub', _pagedComicEpub(100)),
    );
    final series = await store.saveSeries(
      title: '合订漫画',
      volumes: [
        (bookId: first.id, title: '第一卷'),
        (bookId: second.id, title: '第二卷'),
      ],
    );
    final volumeProfile = await store.comicProfile(first.id);
    expect(volumeProfile?.imagePages, 90);
    final merged = await store.comicProfile(series.id);
    expect(merged?.imagePages, 190);
    expect(merged?.totalUnits, 190);
    final detection = await store.comicDetection(series.id);
    expect(detection?.isComic, isTrue);
    expect(
      store.book(series.id)!.chapters.length,
      store.book(first.id)!.chapters.length +
          store.book(second.id)!.chapters.length,
    );
    expect(store.book(series.id)!.genre, contains('本地合订本'));
  });

  test(
    'profile cache is invalidated by layout, cover and navigation updates',
    () async {
      final root = await Directory.systemTemp.createTemp('comic-cache-');
      var store = LocalBookStore(root);
      addTearDown(() async {
        store.dispose();
        await root.delete(recursive: true);
      });
      final bytes = _epub(
        title: '可维护漫画',
        docs: [
          (
            href: 'text/volume.xhtml',
            body: [
              for (var i = 1; i <= 25; i++) '<img src="../images/p$i.png"/>',
            ].join(),
          ),
        ],
        images: {for (var i = 1; i <= 25; i++) 'images/p$i.png': _png},
        extraMetadata: '<meta name="cover" content="img0"/>',
      );
      final imported = await store.import(LocalBookInput('cache.epub', bytes));
      final id = imported.id;

      // Simulate an older rich-text generation so layout maintenance rewrites.
      final recordPath = '${root.path}/$id/book.json';
      final record = jsonDecode(await File(recordPath).readAsString()) as Map;
      final source = Map<String, dynamic>.from(record['source'] as Map)
        ..['richText'] = 2
        ..['metadata'] = epubMetadataVersion;
      await File(
        recordPath,
      ).writeAsString(jsonEncode({...record, 'source': source}));
      store.dispose();
      store = LocalBookStore(root);
      await store.load();

      final before = await store.comicProfile(id);
      expect(before!.imagePages, 25);
      final upgraded = await store.maintain(id, LocalMaintenanceTask.layout);
      expect(upgraded.changed, isTrue);
      final layoutBody = File('${root.path}/$id/layout-rich-v3/c1.txt');
      await layoutBody.writeAsString(ReaderRichBody(const ['纯文本']).encode());
      final afterLayout = await store.comicProfile(id);
      expect(afterLayout!.imagePages, 0);
      expect(afterLayout.totalUnits, 1);

      // Cover maintenance also invalidates the cached counts.
      await layoutBody.writeAsString(
        '<!--image-->wenku-local://$id/img-0.png<!--image-->\n\n'
        '<!--image-->wenku-local://$id/img-1.png<!--image-->',
      );
      final cover = await store.maintain(id, LocalMaintenanceTask.covers);
      expect(cover.changed, isTrue);
      final afterCover = await store.comicProfile(id);
      expect(afterCover!.imagePages, 2);
      expect(afterCover.totalUnits, 2);
    },
  );

  test('profile cache is invalidated by navigation restore', () async {
    final root = await Directory.systemTemp.createTemp('comic-nav-cache-');
    var store = LocalBookStore(root);
    addTearDown(() async {
      store.dispose();
      await root.delete(recursive: true);
    });
    final imported = await store.import(
      LocalBookInput('nav.epub', _singleChapterComicEpub(25)),
    );
    final id = imported.id;
    final recordPath = '${root.path}/$id/book.json';
    final cached = await store.comicProfile(id);
    expect(cached!.imagePages, 25);

    // Simulate an older record that still needs its navigation restored.
    final record = jsonDecode(await File(recordPath).readAsString()) as Map;
    final source = Map<String, dynamic>.from(record['source'] as Map)
      ..remove('epubNavigation');
    await File(
      recordPath,
    ).writeAsString(jsonEncode({...record, 'source': source}));
    store.dispose();
    store = LocalBookStore(root);
    await store.load();
    await store.ensureNavigation(id);
    expect(
      (jsonDecode(await File(recordPath).readAsString()) as Map)['source']
          as Map,
      containsPair('epubNavigation', 1),
    );

    // The old cached counts must not survive the navigation update.
    final chapter = store.book(id)!.chapters.single;
    await File(
      '${root.path}/$id/c${chapter.id}.txt',
    ).writeAsString(ReaderRichBody(const ['导航后正文']).encode());
    final afterNavigation = await store.comicProfile(id);
    expect(afterNavigation!.imagePages, 0);
    expect(afterNavigation.totalUnits, 1);
  });

  test('mid-scan replacement discards the stale profile', () async {
    final root = await Directory.systemTemp.createTemp('comic-race-');
    var store = LocalBookStore(root);
    addTearDown(() async {
      store.dispose();
      await root.delete(recursive: true);
    });
    final book = await store.import(
      LocalBookInput('paged.epub', _pagedComicEpub(25)),
    );
    final id = book.id;
    final record =
        jsonDecode(await File('${root.path}/$id/book.json').readAsString())
            as Map;
    final content = '第一章 开始\n第一段正文\n第二段正文\n第二章 继续\n第三章 结束';
    final source = LocalTextSource(
      reference: 'ref-1',
      encoding: 'utf8',
      size: utf8.encode(content).length,
      modified: 1,
      digest: 'a' * 64,
    );
    final index = LocalTextIndex(
      source,
      const [
        [0, 0],
      ],
      [
        [0, content.length],
      ],
    );
    final linkedSource = <String, dynamic>{
      'name': 'paged.epub',
      'digest': '$id-race',
      'encoding': 'utf8',
      'parser': 2,
      'importedAt': 1,
      'metadata': epubMetadataVersion,
      'richText': epubRichTextVersion,
      'epubNavigation': 1,
      'epubMarkup': epubMarkupVersion,
      'publisherSpacing': 1,
      'publisherLanguages': epubPublisherLanguageVersion,
      'imageSizing': 1,
      'linkedText': index.toJson(),
    };
    await File(
      '${root.path}/$id/book.json',
    ).writeAsString(jsonEncode({...record, 'source': linkedSource}));
    store.dispose();

    final controller = StreamController<List<int>>();
    final access = _ControlledTextAccess(
      controller.stream,
      '字' * content.length,
    );
    store = LocalBookStore(root, textAccess: access);
    await store.load();
    expect(store.isLinkedText(id), isTrue);
    expect(store.book(id)!.chapters.length, 25);

    // The scan is suspended on the chapter block. While it is pending, a
    // metadata update replaces the book instance in memory.
    final pending = store.comicProfile(id);
    await access.started.future;
    controller.add(Uint8List.fromList(utf8.encode(content)));
    await controller.close();
    await access.loaded.future;
    final updated = await store.updateMetadata(
      id,
      title: '扫描期间更新的书名',
      author: store.book(id)!.author,
      summary: store.book(id)!.summary,
    );
    expect(updated.title, '扫描期间更新的书名');
    access.resume.complete();
    final during = await pending;
    expect(during!.imagePages, 0);
    expect(during.totalUnits, 5);

    // The stale instance's scan is discarded, so the next query rescans the
    // current book (one replacement paragraph) instead of caching 5 units.
    final next = await store.comicProfile(id);
    expect(next!.imagePages, 0);
    expect(next.totalUnits, 1);
    expect(access.calls, 2);
  });

  test('analyzer counts rich and plain bodies and skips malformed ones', () {
    final rich = ReaderRichBody(
      ['<!--image-->https://example.com/a.png<!--image-->', '封面说明', '第二段', ''],
      formats: {0: const ReaderRichParagraph()},
    ).encode();
    final profile = analyzeComicBodies([
      rich,
      'plain text\n\nmore',
      '\n\n<!--reader-rich-v1:!!!-->',
    ]);
    expect(profile.imagePages, 1);
    expect(profile.totalUnits, 5);
    expect(profile.bodyChars, 4 + 3 + 9 + 4);
  });

  test('lazy profile scan is read-only, cached and survives damage', () async {
    final root = await Directory.systemTemp.createTemp('comic-profile-');
    var store = LocalBookStore(root);
    addTearDown(() async {
      store.dispose();
      await root.delete(recursive: true);
    });
    final imported = await store.import(
      LocalBookInput('paged.epub', _pagedComicEpub(25)),
    );
    final id = imported.id;
    final chapters = store.book(id)!.chapters;
    expect(chapters.length, 25);
    final chapterIds = chapters.map((c) => c.id).toList();
    final recordPath = '${root.path}/$id/book.json';
    final recordBefore = await File(recordPath).readAsString();

    // Missing one chapter and corrupting another must not fail the book.
    final c5 = File('${root.path}/$id/c5.txt');
    final c6 = File('${root.path}/$id/c6.txt');
    final c5Body = await c5.readAsString();
    final c6Body = await c6.readAsString();
    await c5.delete();
    await c6.writeAsString('\n\n<!--reader-rich-v1:!!!-->');
    final profile = await store.comicProfile(id);
    expect(profile, isNotNull);
    expect(profile!.imagePages, 23);
    expect(profile.totalUnits, 23);
    expect(detectComic(profile).isComic, isTrue);
    expect(store.book(id)!.chapters.map((c) => c.id), chapterIds);
    expect(store.contains(id), isTrue);
    expect(
      await store.chapterContent(id, chapters[6]),
      contains('<!--image-->'),
    );
    expect(await File(recordPath).readAsString(), recordBefore);

    // The incomplete scan is never cached: once the files are readable
    // again, the next query recalculates the full profile automatically.
    await c5.writeAsString(c5Body);
    await c6.writeAsString(c6Body);
    final recovered = await store.comicProfile(id);
    expect(recovered!.imagePages, 25);
    expect(recovered.totalUnits, 25);

    // A complete scan is cached for this store instance until invalidated.
    final c7 = File('${root.path}/$id/c7.txt');
    await c7.writeAsString(ReaderRichBody(const ['纯文本']).encode());
    final cached = await store.comicProfile(id);
    expect(cached!.imagePages, 25);
    expect(await File(recordPath).readAsString(), recordBefore);

    store.dispose();
    store = LocalBookStore(root);
    await store.load();
    expect(store.book(id)!.chapters.map((c) => c.id), chapterIds);
    final rescanned = await store.comicDetection(id);
    expect(rescanned?.profile.imagePages, 24);
    expect(rescanned?.profile.totalUnits, 25);
  });

  test(
    'stored fixed-layout book keeps signals across reload and backfill',
    () async {
      final root = await Directory.systemTemp.createTemp('comic-backfill-');
      var store = LocalBookStore(root);
      addTearDown(() async {
        store.dispose();
        await root.delete(recursive: true);
      });
      final imported = await store.import(
        LocalBookInput('fixed.epub', _prePaginatedEpub(pages: 3)),
      );
      final id = imported.id;
      expect(store.book(id)!.prePaginated, isTrue);
      expect(store.book(id)!.pageDirection, ComicPageDirection.rtl);
      final detection = await store.comicDetection(id);
      expect(detection?.isComic, isTrue);
      expect(detection?.reasons, [ComicDetectionReason.prePaginated]);

      // Simulate an older record that predates the fixed-layout fields.
      final file = File('${root.path}/$id/book.json');
      final record = jsonDecode(await file.readAsString()) as Map;
      final novel = Map<String, dynamic>.from(record['novel'] as Map)
        ..remove('prePaginated')
        ..remove('pageDirection');
      final source = Map<String, dynamic>.from(record['source'] as Map)
        ..['metadata'] = 2;
      await file.writeAsString(
        jsonEncode({...record, 'novel': novel, 'source': source}),
      );

      store.dispose();
      store = LocalBookStore(root);
      await store.load();
      expect(store.book(id)!.prePaginated, isFalse);
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (DateTime.now().isBefore(deadline) &&
          store.book(id)?.prePaginated != true) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(store.book(id)!.prePaginated, isTrue);
      expect(store.book(id)!.pageDirection, ComicPageDirection.rtl);
      final backfilled = await store.comicDetection(id);
      expect(backfilled?.reasons, [ComicDetectionReason.prePaginated]);
    },
  );
}

class _ControlledTextAccess implements LocalTextAccess {
  _ControlledTextAccess(this._stream, this._replacementText);
  final Stream<List<int>> _stream;
  final String _replacementText;
  final started = Completer<void>();
  final loaded = Completer<void>();
  final resume = Completer<void>();
  var _calls = 0;

  int get calls => _calls;

  @override
  Future<LocalTextBlock> block(LocalTextSource source, int offset) async {
    if (offset != 0) return const (text: '', next: 0);
    _calls++;
    if (_calls == 1) {
      if (!started.isCompleted) started.complete();
      final text = await _stream.transform(utf8.decoder).join();
      if (!loaded.isCompleted) loaded.complete();
      await resume.future;
      return (text: text, next: source.size);
    }
    return (text: _replacementText, next: source.size);
  }

  @override
  Stream<List<int>> bytes(LocalTextSource source) => _stream;

  @override
  Future<LocalTextSource> inspect(
    String reference, {
    String encoding = 'auto',
  }) => throw UnimplementedError();

  @override
  Future<void> release(String reference) async {}
}
