import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wenku8_flutter/catalog.dart';
import 'package:wenku8_flutter/comic_reader_pages.dart';
import 'package:wenku8_flutter/epub_image_styles.dart';
import 'package:wenku8_flutter/library_state.dart';
import 'package:wenku8_flutter/local_books.dart';
import 'package:wenku8_flutter/local_text_import.dart';
import 'package:wenku8_flutter/local_text_storage.dart';
import 'package:wenku8_flutter/local_document_reference.dart';
import 'package:wenku8_flutter/offline_cache.dart';
import 'package:wenku8_flutter/offline_repository.dart';
import 'package:wenku8_flutter/pages.dart';
import 'package:wenku8_flutter/reader_content.dart';
import 'package:wenku8_flutter/reader_pagination.dart';
import 'package:wenku8_flutter/reader_preferences.dart';
import 'package:wenku8_flutter/reader_rich_content.dart';

Uint8List _zip(Map<String, String> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    final bytes = utf8.encode(entry.value);
    archive.addFile(ArchiveFile(entry.key, bytes.length, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Map<String, String> _sampleFiles() => {
  'META-INF/container.xml': '''<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''',
  'OEBPS/content.opf': '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf"
         xmlns:opf="http://www.idpf.org/2007/opf"
         version="3.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="id">sample</dc:identifier>
    <dc:title id="t1">原名</dc:title>
    <dc:title id="t2">主标题</dc:title>
    <dc:title id="t3">副标题</dc:title>
    <meta refines="#t2" property="title-type">main</meta>
    <meta refines="#t3" property="title-type">subtitle</meta>
    <dc:creator id="c1" opf:role="ill">插画师</dc:creator>
    <dc:creator id="c2" opf:role="aut">作者</dc:creator>
    <dc:creator id="c3">译者</dc:creator>
    <meta refines="#c3" property="role">trl</meta>
    <dc:subject>喜剧</dc:subject>
    <dc:subject>轻小说</dc:subject>
    <dc:description>&lt;p&gt;第一段&lt;/p&gt;&lt;p&gt;第二段 &amp;amp; 说明&lt;/p&gt;</dc:description>
    <dc:publisher>测试出版社</dc:publisher>
    <dc:date>2024-05-06T00:00:00Z</dc:date>
    <dc:language>zh</dc:language>
  </metadata>
  <manifest>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
  </spine>
</package>''',
  'OEBPS/ch1.xhtml': '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>sample</title></head>
<body>
  <h5>小标题</h5>
  <ol>
    <li>First<ol><li>Inner</li></ol></li>
    <li value="5">Fifth</li>
  </ol>
  <ul>
    <li>Bullet</li>
    <li style="list-style-type: square">Squared</li>
  </ul>
  <p>H<sub>2</sub>O and x<sup>2</sup> and <del>old</del></p>
  <pre>  line1

line2</pre>
after   pre
  <figure><figcaption>图注</figcaption></figure>
</body>
</html>''',
};

ImportedBook _sample() =>
    parseLocalBook(LocalBookInput('sample.epub', _zip(_sampleFiles())));

final _comicPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

Uint8List _binaryZip(Map<String, List<int>> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _testEpub({
  required String title,
  required List<({String href, String body, String? label})> docs,
  Map<String, List<int>> images = const {},
  bool prePaginated = false,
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
  final navPoints = StringBuffer();
  var playOrder = 0;
  for (var i = 0; i < docs.length; i++) {
    final doc = docs[i];
    manifest.writeln(
      '<item id="d$i" href="${doc.href}" media-type="application/xhtml+xml"/>',
    );
    spine.writeln('<itemref idref="d$i"/>');
    files['OEBPS/${doc.href}'] = utf8.encode(
      '<?xml version="1.0" encoding="utf-8"?>'
      '<html xmlns="http://www.w3.org/1999/xhtml">'
      '<head><title></title></head><body>${doc.body}</body></html>',
    );
    if (doc.label != null) {
      playOrder++;
      navPoints.write(
        '<navPoint id="n$playOrder" playOrder="$playOrder"><navLabel>'
        '<text>${doc.label}</text></navLabel>'
        '<content src="${doc.href}"/></navPoint>',
      );
    }
  }
  final hasNav = playOrder > 0;
  if (hasNav) {
    manifest.writeln(
      '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',
    );
    files['OEBPS/toc.ncx'] = utf8.encode(
      '<?xml version="1.0" encoding="utf-8"?>'
      '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
      '<head/><docTitle><text>$title</text></docTitle>'
      '<navMap>$navPoints</navMap></ncx>',
    );
  }
  var imageIndex = 0;
  for (final entry in images.entries) {
    manifest.writeln(
      '<item id="img${imageIndex++}" href="${entry.key}" '
      'media-type="image/png"/>',
    );
    files['OEBPS/${entry.key}'] = entry.value;
  }
  files['OEBPS/content.opf'] = utf8.encode(
    '<?xml version="1.0" encoding="utf-8"?>'
    '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
    'unique-identifier="id">'
    '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
    '<dc:identifier id="id">test</dc:identifier>'
    '<dc:title>$title</dc:title><dc:creator>测试作者</dc:creator>'
    '${prePaginated ? '<meta property="rendition:layout">pre-paginated</meta>' : ''}'
    '</metadata><manifest>$manifest</manifest>'
    '<spine${hasNav ? ' toc="ncx"' : ''} page-progression-direction="rtl">'
    '$spine</spine></package>',
  );
  return _binaryZip(files);
}

Uint8List _comicImportEpub() => _testEpub(
  title: '导入漫画',
  docs: [
    (
      href: 'text/cover.xhtml',
      body: '<div><img src="../images/p0.png"/></div>',
      label: null,
    ),
    (
      href: 'text/ch1.xhtml',
      body:
          '<div><img src="../images/p1.png"/>'
          '<p>图注</p><img src="../images/p2.png"/></div>',
      label: '第一话',
    ),
    (
      href: 'text/plate.xhtml',
      body: '<div><img src="../images/p3.png"/></div>',
      label: null,
    ),
    (
      href: 'text/ch2.xhtml',
      body:
          '<p>开场文字</p>'
          '<div><img src="../images/p4.png"/></div>'
          '<p>结束文字</p>',
      label: '第二话',
    ),
  ],
  images: {for (var i = 0; i < 5; i++) 'images/p$i.png': _comicPng},
  prePaginated: true,
);

Uint8List _illustratedNovelEpub() => _testEpub(
  title: '插画小说',
  docs: [
    (
      href: 'text/ch1.xhtml',
      body:
          '<p>${'这是小说正文段落。' * 40}</p>'
          '<img src="../images/p0.png"/>'
          '<p>${'后续正文段落。' * 40}</p>',
      label: '第一章',
    ),
    (href: 'text/ch2.xhtml', body: '<p>${'第二章正文。' * 80}</p>', label: '第二章'),
  ],
  images: {'images/p0.png': _comicPng},
);

class _CountingStore extends LocalBookStore {
  _CountingStore(Directory root) : super(root);
  final checked = <int>[];
  int? incomplete;
  @override
  bool isIncompleteBook(int id) {
    checked.add(id);
    return id == incomplete;
  }
}

void main() {
  test('streaming TXT keeps BOM, CRLF and split surrogate offsets', () async {
    final text = '\uFEFF书\r\n${'字' * 3999}🌙尾';
    final lines = await localTextLines(
      Stream.fromIterable([text.substring(0, 3), text.substring(3)]),
    ).toList();
    expect(lines.map((line) => (line.start, line.end)), [
      (1, 2),
      (3, 3),
      (4, 4003),
      (4003, 4006),
    ]);
    expect(lines.last.text, '🌙尾');
    expect(lines.last.heading, isFalse);
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'applies screen and supports rules while ignoring print-only styles',
    () {
      final document = html.parse('''
<html><head><style>
  p { text-align: center; color: red; }
  @media screen { p { text-align: right; } }
  @media print { p { text-align: left; } }
  @supports (display: grid) { p { font-weight: bold; } }
  @media screen and (max-width: 600px) { p { opacity: .5; } }
  @supports not (display: grid) { p { text-align: left; } }
</style></head><body><p>x</p></body></html>
''');
      final styles = epubStyleProperties(document, (_) => null);
      final paragraph = document.querySelector('p')!;
      expect(styles[paragraph]!['text-align'], 'right');
      expect(styles[paragraph]!['font-weight'], 'bold');
      expect(styles[paragraph]!['opacity'], '.5');
    },
  );

  test('keeps text when a CSS visibility condition is unknown on import', () {
    final files = _sampleFiles()
      ..['OEBPS/ch1.xhtml'] = '''
<html><head><style>
@media screen and (max-width: 600px) { #narrow { display: none; } }
@supports (display: grid) {
  @media screen { #grid { display: none; } }
}
@media screen { #screen { display: none; } }
#always { display: none; }
</style></head><body>
<p id="narrow">Keep narrow text</p><p id="grid">Keep grid text</p>
<p id="screen">Hide screen text</p><p id="always">Hide unconditional text</p>
</body></html>
''';
    final book = parseLocalBook(LocalBookInput('sample.epub', _zip(files)));
    final body = ReaderRichBody.decode(book.bodies.first);
    expect(body.paragraphs, ['Keep narrow text', 'Keep grid text']);
  });

  test('preserves preformatted scope across an image and an empty pre', () {
    final files = _sampleFiles()
      ..['OEBPS/ch1.xhtml'] = '''
<html><body><pre>First<img />  Second</pre><pre></pre>   Normal   text
<ol reversed><li>Third</li><li>Second item</li><li value="10">Reset</li></ol>
</body></html>
''';
    final book = parseLocalBook(LocalBookInput('sample.epub', _zip(files)));
    final body = ReaderRichBody.decode(book.bodies.first);
    final pre = body.paragraphs.indexOf('  Second');
    expect(pre, isNonNegative);
    expect(body.formats[pre]?.preformatted, isTrue);
    final normal = body.paragraphs.indexOf('Normal text');
    expect(normal, isNonNegative);
    expect(body.formats[normal]?.preformatted ?? false, isFalse);
    for (final (text, marker) in [
      ('Third', '3.'),
      ('Second item', '2.'),
      ('Reset', '10.'),
    ]) {
      expect(
        body.formats[body.paragraphs.indexOf(text)]?.marker,
        '$marker\u00a0',
      );
    }
  });

  test('advances ordered list counters for nested-only items', () {
    final files = _sampleFiles()
      ..['OEBPS/ch1.xhtml'] = '''
<html><body>
<ol><li value="5"><ul><li>Nested</li></ul></li><li>Next</li></ol>
</body></html>
''';
    final book = parseLocalBook(LocalBookInput('sample.epub', _zip(files)));
    final body = ReaderRichBody.decode(book.bodies.first);

    expect(body.formats[body.paragraphs.indexOf('Nested')]?.marker, '• ');
    expect(body.formats[body.paragraphs.indexOf('Next')]?.marker, '6. ');
  });

  test('reads list style type from declarations and shorthand', () {
    final document = html.parse('''
<html><head><style>
  ol { list-style: upper-roman inside; }
  ul { list-style-type: none; }
</style></head><body>
  <ol><li>a</li></ol>
  <ul><li>b</li></ul>
</body></html>
''');
    final styles = epubStyleProperties(document, (_) => null);
    expect(
      styles[document.querySelector('ol')]!['list-style-type'],
      'upper-roman',
    );
    expect(styles[document.querySelector('ul')]!['list-style-type'], 'none');
  });

  test('imports package metadata without mistaking contributors', () {
    final book = _sample();
    expect(book.novel.title, '主标题');
    expect(book.novel.subtitle, '副标题');
    expect(book.novel.author, '作者');
    expect(book.novel.illustrator, '插画师');
    expect(book.novel.publisher, '测试出版社');
    expect(book.novel.publishedDate, '2024-05-06');
    expect(book.novel.summary, contains('第一段'));
    expect(book.novel.summary, contains('第二段 & 说明'));
    expect(book.novel.summary, isNot(contains('<p>')));
    expect(book.novel.tags, contains('喜剧'));
    expect(book.novel.tags, isNot(contains('轻小说')));

    final snapshot = Novel.fromSnapshot(book.novel.toSnapshot());
    expect(snapshot.subtitle, '副标题');
    expect(snapshot.illustrator, '插画师');
    expect(snapshot.publisher, '测试出版社');
    expect(snapshot.publishedDate, '2024-05-06');
  });

  test('keeps list markers, sup/sub, line-through and preformatted text', () {
    final body = ReaderRichBody.decode(_sample().bodies.first);
    int index(String text) =>
        body.paragraphs.indexWhere((paragraph) => paragraph == text);

    final first = index('First');
    expect(first, isNot(-1));
    expect(body.formats[first]!.marker, '1. ');
    final inner = index('Inner');
    expect(inner, isNot(-1));
    expect(body.formats[inner]!.marker, '1. ');
    final fifth = index('Fifth');
    expect(body.formats[fifth]!.marker, '5. ');
    final bullet = index('Bullet');
    expect(body.formats[bullet]!.marker, '• ');
    final squared = index('Squared');
    expect(body.formats[squared]!.marker, '▪ ');

    final heading = index('小标题');
    expect(body.formats[heading]!.emphasisAt(0) & 1, 1);

    final chemistry = body.paragraphs.indexWhere(
      (paragraph) => paragraph.startsWith('H2O'),
    );
    final format = body.formats[chemistry]!;
    expect(format.emphasisAt(1) & 32, 32);
    expect(
      format.emphasisAt(body.paragraphs[chemistry].indexOf('x2') + 1) & 16,
      16,
    );
    expect(format.emphasisAt(body.paragraphs[chemistry].indexOf('old')) & 8, 8);

    final pre = body.paragraphs.indexWhere(
      (paragraph) => paragraph.contains('line1'),
    );
    expect(pre, isNot(-1));
    expect(body.formats[pre]!.preformatted, isTrue);
    expect(body.paragraphs[pre], contains('  line1\n\nline2'));

    final afterPre = index('after pre');
    expect(afterPre, isNot(-1));
    expect(body.formats[afterPre]?.preformatted ?? false, isFalse);

    expect(body.paragraphs, contains('图注'));
  });

  test(
    'horizontal pagination keeps list markers outside source offsets',
    () async {
      const text = 'One two three four five six seven eight nine ten.';
      final pagination = await paginateReader(
        content: const ReaderContent(
          [text],
          formats: {0: ReaderRichParagraph(marker: '12.\u00a0')},
        ),
        size: const Size(96, 48),
        style: const TextStyle(fontSize: 16, height: 1.5),
        preferences: const ReaderPreferences(mode: ReaderMode.paged),
        scaler: TextScaler.noScaling,
        current: () => true,
      );
      final fragments = pagination!.pages
          .expand((page) => page.fragments)
          .toList();
      expect(fragments.length, greaterThan(1));
      expect(fragments.map((fragment) => fragment.text).join(), text);
      var offset = 0;
      for (final fragment in fragments) {
        expect(fragment.start, offset);
        expect(fragment.text, text.substring(fragment.start, fragment.end));
        offset = fragment.end;
      }
      expect(offset, text.length);
    },
  );

  test(
    'TXT chapter boundaries survive multiple line batches and chunks',
    () async {
      final lines = List.generate(385, (i) => '第 $i 行 🌙');
      final input = '第一章 起点\r\n${lines.join('\n')}\n第二章 终点\n最后一段';
      final bodies = <String>[];
      final index = await indexTextChapters(
        Stream.fromIterable([input.substring(0, 1777), input.substring(1777)]),
        'test.txt',
        save: (_, body) => bodies.add(body),
      );
      expect(bodies, [lines.join('\n\n'), '最后一段']);
      expect(index.chapters.map((c) => c.id), [1, 2]);
      expect(index.ranges.first, [
        input.indexOf(lines.first),
        input.indexOf('\n第二章'),
      ]);
      expect(index.ranges.last, [input.indexOf('最后一段'), input.length]);
    },
  );

  test('linked EPUB staging preserves the exact parsed chapter', () async {
    final root = await Directory.systemTemp.createTemp('epub-staging-');
    final store = LocalBookStore(root);
    try {
      final files = _sampleFiles();
      files['OEBPS/ch1.xhtml'] =
          '<html><body><p>${'书页' * 1400}</p></body></html>';
      final bytes = _zip(files);
      final expected = parseLocalBook(LocalBookInput('book.epub', bytes));
      final file = await File('${root.path}/input.epub').writeAsBytes(bytes);
      final book = await store.importDerivedDocument(
        'book.epub',
        file.path,
        originalName: 'book.epub',
        original: LocalDocumentSource(
          reference: 'test',
          size: bytes.length,
          modified: 1,
          digest: expected.digest,
        ),
      );
      final body = File('${root.path}/${book.id}/c1.txt');
      expect(await File('${body.path}.gz').exists(), isTrue);
      expect(await readLocalText(body), expected.bodies.single);
      expect(await file.readAsBytes(), bytes);
    } finally {
      store.dispose();
      await root.delete(recursive: true);
    }
  });

  test(
    'decoded TXT preserves original identity and checks only duplicates',
    () async {
      final root = await Directory.systemTemp.createTemp('decoded-book-');
      final store = _CountingStore(root);
      try {
        final raw = Uint8List.fromList([0xd6, 0xd0, 0xce, 0xc4]);
        final source = await File('${root.path}/source.txt').writeAsBytes(raw);
        const text = '第一章 出发\n中文正文';
        final input = LocalBookInput('source.txt', raw, text: text);
        final imported = await store.importFile(
          input.name,
          source.path,
          text: text,
        );
        expect(imported.id, parseLocalBook(input).novel.id);
        expect(
          await store.chapterContent(imported.id, imported.chapters.first),
          contains('中文正文'),
        );
        expect(await source.readAsBytes(), raw);
        store.checked.clear();
        await store.import(LocalBookInput('new.txt', utf8.encode('另一本正文')));
        expect(store.checked, isEmpty);
        store.incomplete = imported.id;
        await expectLater(store.import(input), throwsFormatException);
        expect(store.checked, [imported.id]);
      } finally {
        store.dispose();
        await root.delete(recursive: true);
      }
    },
  );

  test('backfills new metadata for an already imported book', () async {
    final root = await Directory.systemTemp.createTemp('epub-metadata-');
    LocalBookStore? store;
    try {
      store = LocalBookStore(root);
      final imported = await store.import(
        LocalBookInput('sample.epub', _zip(_sampleFiles())),
      );
      final bookFile = File('${root.path}/${imported.id}/book.json');
      final record =
          jsonDecode(await bookFile.readAsString()) as Map<String, dynamic>;
      final novel = Map<String, dynamic>.from(record['novel'] as Map);
      novel
        ..remove('subtitle')
        ..remove('illustrator')
        ..remove('publisher')
        ..remove('publishedDate')
        ..['title'] = '我的自定义书名'
        ..['author'] = '插画师'
        ..['genre'] = '本地导入'
        ..['summary'] = '已保存到本地书库，可离线阅读。';
      final source = Map<String, dynamic>.from(record['source'] as Map)
        ..['metadata'] = 1
        ..['userMetadata'] = {'title': '我的自定义书名'};
      await bookFile.writeAsString(
        jsonEncode({...record, 'novel': novel, 'source': source}),
      );
      store.dispose();
      store = LocalBookStore(root);
      await store.load();

      final deadline = DateTime.now().add(const Duration(seconds: 10));
      Novel? updated;
      while (DateTime.now().isBefore(deadline)) {
        updated = store.book(imported.id);
        if (updated?.publisher == '测试出版社') break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(updated?.title, '我的自定义书名');
      expect(updated?.author, '作者');
      expect(updated?.tags, contains('喜剧'));
      expect(updated?.subtitle, '副标题');
      expect(updated?.illustrator, '插画师');
      expect(updated?.publisher, '测试出版社');
      expect(updated?.publishedDate, '2024-05-06');
      expect(updated?.summary, contains('第一段'));
      final restored =
          jsonDecode(await bookFile.readAsString()) as Map<String, dynamic>;
      expect((restored['source'] as Map)['metadata'], epubMetadataVersion);
    } finally {
      store?.dispose();
      await root.delete(recursive: true);
    }
  });

  test(
    'keeps a near-limit book record readable after metadata backfill',
    () async {
      final root = await Directory.systemTemp.createTemp('epub-record-limit-');
      var store = LocalBookStore(root);
      addTearDown(() async {
        store.dispose();
        await root.delete(recursive: true);
      });
      final imported = await store.import(
        LocalBookInput('sample.epub', _zip(_sampleFiles())),
      );
      final file = File('${root.path}/${imported.id}/book.json');
      final record = jsonDecode(await file.readAsString()) as Map;
      (record['source'] as Map).remove('metadata');
      (record['novel'] as Map).remove('publisher');
      record['padding'] = '';
      final remaining =
          4 * 1024 * 1024 - utf8.encode(jsonEncode(record)).length;
      record['padding'] = 'x' * remaining;
      final saved = jsonEncode(record);
      await file.writeAsString(saved);
      store.dispose();
      store = LocalBookStore(root);
      await store.load();
      expect(store.book(imported.id), isNotNull);
      // Navigation waits behind the queued metadata backfill.
      await store.ensureNavigation(imported.id);
      expect(await file.readAsString(), saved);
      store.dispose();
      store = LocalBookStore(root);
      await store.load();
      expect(store.book(imported.id), isNotNull);
      await store.ensureNavigation(imported.id);
    },
  );

  test(
    'upgrades v2 reading coordinates and keeps internal link targets',
    () async {
      final root = await Directory.systemTemp.createTemp('epub-layout-');
      final files = _sampleFiles()
        ..['OEBPS/ch1.xhtml'] =
            '<html><body>'
            '<p><a href="#target">Jump</a></p>'
            '<pre>  First\nSecond</pre><h5 id="target">Target</h5>'
            '<p>End</p></body></html>';
      final bytes = _zip(files);
      var store = LocalBookStore(root);
      addTearDown(() async {
        store.dispose();
        await root.delete(recursive: true);
      });
      final imported = await store.import(LocalBookInput('sample.epub', bytes));
      final chapter = imported.chapters.single;
      final folder = Directory('${root.path}/${imported.id}');
      final metadata = File('${folder.path}/book.json');
      final record = jsonDecode(await metadata.readAsString()) as Map;
      final source = record['source'] as Map;
      source['richText'] = 2;
      final chapterFile = File('${folder.path}/c${chapter.id}.txt');
      await chapterFile.writeAsString(
        const ReaderRichBody([
          'Jump',
          'First SecondTarget',
          'End',
        ], revision: 'epub-rich-v2').encode(),
      );
      await metadata.writeAsString(jsonEncode(record));
      store.dispose();
      store = LocalBookStore(root);
      await store.load();

      final result = await store.maintain(
        imported.id,
        LocalMaintenanceTask.layout,
      );
      expect(result.changed, isTrue);
      final book = await store.ensureNavigation(imported.id);
      expect(book.chapters.single.id, chapter.id);
      final body = ReaderRichBody.decode(
        await store.chapterContent(book.id, chapter),
      );
      final resolved = await store.resolveReadingCoordinates(book.id, {
        'chapterId': chapter.id,
        'paragraphIndex': 1,
        'textOffset': 13,
        'contentRevision': 'epub-rich-v2',
      });
      expect(resolved['contentRevision'], 'epub-rich-v3');
      expect(body.paragraphs[resolved['paragraphIndex'] as int], 'Target');
      expect(resolved['textOffset'], 1);
      final reference = body.formats[0]!.references.single.id;
      final target = store.navigationTarget(
        book.id,
        chapter.id,
        reference.substring('epub-link:'.length),
      )!;
      expect(body.paragraphs[target.paragraph], 'Target');
      expect(target.offset, 0);
      expect(await File('${folder.path}/original').readAsBytes(), bytes);
    },
  );

  testWidgets('detail page shows imported package metadata', (tester) async {
    late final Directory root;
    late final LocalBookStore store;
    late final Novel imported;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('epub-detail-');
      store = LocalBookStore(root);
      imported = await store.import(
        LocalBookInput('sample.epub', _zip(_sampleFiles())),
      );
    });
    addTearDown(() async {
      store.dispose();
      await root.delete(recursive: true);
    });
    SharedPreferences.setMockInitialValues({});
    final library = LibraryState(await SharedPreferences.getInstance());
    addTearDown(library.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: DetailPage(
          novel: store.book(imported.id)!,
          state: library,
          repository: OfflineNovelRepository(
            cache: OfflineCacheStore(root),
            local: store,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('副标题'), findsOneWidget);
    expect(find.text('插画 · 插画师'), findsOneWidget);
    expect(find.text('测试出版社 · 2024-05-06'), findsOneWidget);
    expect(tester.takeException(), isNull);
    // Let the detail page's lazy comic detection finish reading chapters
    // before the store directory is removed.
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    await tester.pumpWidget(const SizedBox());
  });

  test(
    'EPUB import writes a comic page index without rereading bodies',
    () async {
      final temp = await Directory('.tmp/verification').create(recursive: true);
      final root = await temp.createTemp('epub-comic-index-');
      var store = LocalBookStore(root);
      addTearDown(() async {
        store.dispose();
        await root.delete(recursive: true);
      });
      final imported = await store.import(
        LocalBookInput('comic.epub', _comicImportEpub()),
      );
      expect(imported.chapters.map((chapter) => chapter.id), [1, 2]);
      final cacheFile = File('${root.path}/${imported.id}/comic-pages.jsonl');
      expect(await cacheFile.exists(), isTrue);
      final lines = (await cacheFile.readAsString()).trim().split('\n');
      expect(lines, hasLength(3));
      final header = jsonDecode(lines[0]) as Map<String, dynamic>;
      expect(header['v'], 1);
      expect(header['count'], imported.chapters.length);
      expect(
        RegExp(r'^[a-f0-9]{64}$').hasMatch(header['revision'] as String),
        isTrue,
      );
      expect(
        RegExp(r'^[a-f0-9]{64}$').hasMatch(header['chapters'] as String),
        isTrue,
      );
      final entries = {
        for (final line in lines.skip(1))
          ((jsonDecode(line) as Map<String, dynamic>)['i'] as int):
              jsonDecode(line) as Map<String, dynamic>,
      };
      expect(entries[0]!['id'], imported.chapters[0].id);
      expect(entries[1]!['id'], imported.chapters[1].id);
      expect(
        [for (final page in entries[0]!['p'] as List) page[0]],
        [0, 1, 3, 4],
      );
      expect([for (final page in entries[1]!['p'] as List) page[0]], [1]);

      final folder = '${root.path}/${imported.id}';
      store.dispose();
      store = LocalBookStore(root);
      await store.load();
      final current = store.book(imported.id)!;
      final warming = store.warmComicChapter(current, 1);
      final opening = store.openComicPageCache(
        imported.id,
        priorityChapterId: current.chapters[1].id,
      );
      final opened = await opening;
      expect(await warming, same(opened.pages[1]));
      await opened.remaining;
      final expected = <int, List<ComicReaderPage>>{};
      for (var i = 0; i < imported.chapters.length; i++) {
        final chapter = imported.chapters[i];
        final pages = comicPagesFromParagraphs(
          paragraphs: ReaderRichBody.decode(
            await store.chapterContent(imported.id, chapter),
          ).paragraphs,
          chapterIndex: i,
          chapterId: chapter.id,
        );
        expected[i] = pages;
      }
      final cached = await store.readComicPageCache(imported.id);
      expect(cached.keys.toSet(), expected.keys.toSet());
      for (final index in expected.keys) {
        expect(cached[index], expected[index]);
        expect(
          store.peekComicChapter(imported.id, imported.chapters[index].id),
          expected[index],
        );
      }
      expect(Directory(folder).existsSync(), isTrue);
    },
  );

  test(
    'imported comic page index invalidates changed chapters and corrupt cache',
    () async {
      final temp = await Directory('.tmp/verification').create(recursive: true);
      final root = await temp.createTemp('epub-comic-stale-');
      var store = LocalBookStore(root);
      addTearDown(() async {
        store.dispose();
        await root.delete(recursive: true);
      });
      final imported = await store.import(
        LocalBookInput('comic.epub', _comicImportEpub()),
      );
      final folder = '${root.path}/${imported.id}';

      // A changed chapter file drops only its entry.
      final changed = File('$folder/c${imported.chapters[1].id}.txt');
      await changed.writeAsString('changed', flush: true);
      await changed.setLastModified(
        DateTime.now().add(const Duration(seconds: 5)),
      );
      store.dispose();
      store = LocalBookStore(root);
      await store.load();
      final partial = await store.readComicPageCache(imported.id);
      expect(partial.keys, [0]);
      expect(partial[0], hasLength(4));

      // A damaged journal never hides readable chapters.
      await File(
        '$folder/comic-pages.jsonl',
      ).writeAsString('{"v":1,"revision":', flush: true);
      store.dispose();
      store = LocalBookStore(root);
      await store.load();
      expect(await store.readComicPageCache(imported.id), isEmpty);
      final body = ReaderRichBody.decode(
        await store.chapterContent(imported.id, imported.chapters[1]),
      );
      expect(body.paragraphs, isNotEmpty);

      // A different source revision invalidates the whole index.
      store.dispose();
      final metadata = File('$folder/book.json');
      final record =
          jsonDecode(await metadata.readAsString()) as Map<String, dynamic>;
      final source = Map<String, dynamic>.from(record['source'] as Map)
        ..['publisherSpacing'] = 0;
      await metadata.writeAsString(jsonEncode({...record, 'source': source}));
      store = LocalBookStore(root);
      await store.load();
      expect(await store.readComicPageCache(imported.id), isEmpty);
      await store.writeComicPageChapters(imported.id, {
        0: [
          ComicReaderPage(
            url: 'wenku-local://${imported.id}/img-0.png',
            chapterIndex: 0,
            chapterId: imported.chapters[0].id,
            paragraph: 0,
          ),
        ],
      });
      final rebuilt = await store.readComicPageCache(imported.id);
      expect(rebuilt.keys, [0]);
    },
  );

  test(
    'ordinary illustrated novel import skips the comic page index',
    () async {
      final temp = await Directory('.tmp/verification').create(recursive: true);
      final root = await temp.createTemp('epub-novel-index-');
      var store = LocalBookStore(root);
      addTearDown(() async {
        store.dispose();
        await root.delete(recursive: true);
      });
      final imported = await store.import(
        LocalBookInput('novel.epub', _illustratedNovelEpub()),
      );
      expect(
        await File('${root.path}/${imported.id}/comic-pages.jsonl').exists(),
        isFalse,
      );
      expect(await store.readComicPageCache(imported.id), isEmpty);
    },
  );
}
