part of 'local_books.dart';

enum LocalMaintenanceTask { layout, covers, storage }

ReaderRichBody _decodeCoordinateBody(String text) =>
    ReaderRichBody.decode(text);

class LocalMaintenanceResult {
  const LocalMaintenanceResult(
    this.message, {
    this.changed = false,
    this.freedBytes = 0,
  });
  final String message;
  final bool changed;
  final int freedBytes;
}

Future<void> _maintenanceRecord(File target, Object record) async {
  final next = File('${target.path}.maintenance-next');
  try {
    await next.writeAsString(jsonEncode(record), flush: true);
    await next.rename(target.path);
  } finally {
    if (await next.exists()) await next.delete();
  }
}

String _sizingIndependent(String body) => ReaderRichBody.decode(body).paragraphs
    .map((p) {
      final image = readerIllustrationUrl(p);
      return image == null ? p : '<!--image-->$image<!--image-->';
    })
    .join('\n\n');

/// All work is file-backed on a worker isolate. One metadata rename commits the
/// new body generation; until then the complete old generation stays readable.
Future<Map<String, dynamic>> _upgradeStoredEpub(
  ({String root, int id, LocalImportOptions options}) job,
) async {
  final folder = Directory('${job.root}/${job.id}');
  final metadata = File('${folder.path}/book.json');
  final record =
      jsonDecode(await metadata.readAsString()) as Map<String, dynamic>;
  final source = Map<String, dynamic>.from(record['source']);
  final oldVersion = source['richText'] as int? ?? 0;
  if (oldVersion >= epubRichTextVersion) return source;
  final oldPrefix =
      {
        'layout-rich-v1',
        'layout-rich-v2',
        'layout-rich-v3',
        'layout-markup-v1',
      }.contains(source['layoutFolder'])
      ? '${source['layoutFolder']}/'
      : '';
  final staging = Directory('${folder.path}/.layout-rich-next');
  if (await staging.exists()) await staging.delete(recursive: true);
  await staging.create();
  final stream = InputFileStream('${folder.path}/original');
  try {
    final archive = readLocalBookArchive(stream, maxSize: 1024 * 1024 * 1024);
    final names = <String, String>{};
    final old = _epub(
      LocalBookInput(source['name'], Uint8List(0)),
      job.id,
      source['digest'],
      archive: archive,
      normalizeMarkup: source['epubMarkup'] == epubMarkupVersion,
      preserveRichText: oldVersion >= 1,
      richLayoutLevel: max(1, oldVersion),
      autoTitles: job.options.autoTitles,
      mergeUnlistedIllustrations: job.options.inlineEpubImages,
      saveBody: (i, body) =>
          File('${staging.path}/old-$i.txt').writeAsStringSync(body),
      appendBody: (i, body) => File(
        '${staging.path}/old-$i.txt',
      ).writeAsStringSync(body, mode: FileMode.append),
      saveImage: (name, file) => names[file.name] = name,
    );
    final chapters = record['chapters'] as List;
    if (old.novel.chapters.length != chapters.length ||
        old.origins.toSet().length != old.origins.length) {
      throw const FormatException('旧目录与原书不一致，已保留原书和阅读记录');
    }
    for (var i = 0; i < chapters.length; i++) {
      final before = await readLocalText(
        File('${folder.path}/${oldPrefix}c${chapters[i]['id']}.txt'),
      );
      final restored = await File(
        '${staging.path}/old-${i + 1}.txt',
      ).readAsString();
      if (_sizingIndependent(before) != _sizingIndependent(restored)) {
        throw const FormatException('旧正文与原书不一致，未改写正文或阅读记录');
      }
    }
    final rich = _epub(
      LocalBookInput(source['name'], Uint8List(0)),
      job.id,
      source['digest'],
      archive: archive,
      normalizeMarkup: source['epubMarkup'] == epubMarkupVersion,
      autoTitles: job.options.autoTitles,
      mergeUnlistedIllustrations: job.options.inlineEpubImages,
      imageNames: names,
      saveBody: (i, body) =>
          File('${staging.path}/new-$i.txt').writeAsStringSync(body),
      appendBody: (i, body) => File(
        '${staging.path}/new-$i.txt',
      ).writeAsStringSync(body, mode: FileMode.append),
      saveImage: (name, file) => names.putIfAbsent(file.name, () => name),
    );
    final targets = {
      for (final (i, origin) in rich.origins.indexed) origin: i + 1,
    };
    final novel = Map<String, dynamic>.from(record['novel']);
    final navigation = novel['navigation'] == null
        ? const BookNavigation([])
        : BookNavigation.fromJson(novel['navigation']);
    final oldTargets = <int, Set<BookReadingTarget>>{};
    for (final target in [
      ...navigation.targets.values,
      ...navigation.entries.map((entry) => entry.target),
    ]) {
      oldTargets.putIfAbsent(target.chapterId, () => {}).add(target);
    }
    final remapped = <BookReadingTarget, BookReadingTarget>{};
    final chapterIds = <int, int>{};
    for (var i = 0; i < chapters.length; i++) {
      final id = chapters[i]['id'] as int;
      final before = ReaderRichBody.decode(
        await readLocalText(File('${folder.path}/${oldPrefix}c$id.txt')),
      );
      final index = targets[old.origins[i]];
      // Standalone notes keep their existing chapter slot.
      if (index != null) chapterIds[index] = id;
      final next = index == null
          ? before
          : ReaderRichBody.decode(
              await File('${staging.path}/new-$index.txt').readAsString(),
            );
      final oldRevision = before.revision.isEmpty && oldVersion >= 1
          ? 'epub-rich-v$oldVersion'
          : before.revision;
      final coordinates = ReaderCoordinateMap.between(
        before.paragraphs,
        next.paragraphs,
        sourceRevision: oldRevision,
        previous: before.coordinateMap,
      );
      for (final target in oldTargets[id] ?? const <BookReadingTarget>{}) {
        final at = coordinates.resolve(
          paragraphs: next.paragraphs,
          paragraph: target.paragraph,
          offset: target.offset,
          revision: oldRevision,
        );
        remapped[target] = BookReadingTarget(
          id,
          paragraph: at.paragraph,
          offset: at.offset,
        );
      }
      final body = ReaderRichBody(
        next.paragraphs,
        formats: next.formats,
        notes: next.notes,
        revision: 'epub-rich-v$epubRichTextVersion',
        coordinateMap: coordinates,
      ).encode();
      ReaderRichBody.decode(body);
      await File('${staging.path}/c$id.txt').writeAsString(body, flush: true);
    }
    final freshNavigation = rich.novel.navigation;
    novel['navigation'] = BookNavigation(
      [
        for (final entry in navigation.entries)
          BookNavigationEntry(
            entry.title,
            remapped[entry.target] ?? entry.target,
            depth: entry.depth,
          ),
        if (navigation.entries.isEmpty && freshNavigation != null)
          for (final entry in freshNavigation.entries)
            if (chapterIds[entry.target.chapterId] case final id?)
              BookNavigationEntry(
                entry.title,
                entry.target.inChapter(id),
                depth: entry.depth,
              ),
      ],
      targets: {
        for (final entry in navigation.targets.entries)
          entry.key: remapped[entry.value] ?? entry.value,
        if (freshNavigation != null)
          for (final entry in freshNavigation.targets.entries)
            if (chapterIds[entry.value.chapterId] case final id?)
              entry.key: entry.value.inChapter(id),
      },
    ).toJson();
    await for (final file in staging.list()) {
      if (file is File &&
          RegExp(
            r'^(old|new)-[0-9]+\.txt$',
          ).hasMatch(file.uri.pathSegments.last)) {
        await file.delete();
      }
    }
    final mediaFile = File('${folder.path}/media.json');
    final entries = <String, dynamic>{};
    final mediaRecord = <String, dynamic>{'version': 1};
    if (await mediaFile.exists()) {
      final media = jsonDecode(await mediaFile.readAsString());
      if (media is! Map || media['version'] != 1 || media['entries'] is! Map) {
        throw const FormatException('旧插图索引需要修复，已保留原书');
      }
      mediaRecord.addAll(Map<String, dynamic>.from(media));
      entries.addAll(Map<String, dynamic>.from(media['entries']));
    }
    for (final entry in names.entries) {
      if (entries[entry.value] != null && entries[entry.value] != entry.key) {
        throw const FormatException('旧插图索引与原书不一致，未改写');
      }
      entries[entry.value] = entry.key;
    }
    await _maintenanceRecord(mediaFile, {...mediaRecord, 'entries': entries});
    final target = Directory('${folder.path}/layout-rich-v3');
    if (await target.exists()) await target.delete(recursive: true);
    await staging.rename(target.path);
    final changed = {
      ...source,
      'richText': epubRichTextVersion,
      'layoutFolder': 'layout-rich-v3',
      'publisherSpacing': 1,
      'publisherLanguages': epubPublisherLanguageVersion,
      'imageSizing': 1,
    };
    final nextRecord = {...record, 'novel': novel, 'source': changed};
    if (utf8.encode(jsonEncode(nextRecord)).length > _maxBookRecordBytes) {
      throw const FormatException('排版目录超过 4 MiB，已保留现有排版');
    }
    await _maintenanceRecord(metadata, nextRecord);
    return changed;
  } finally {
    stream.closeSync();
    if (await staging.exists()) await staging.delete(recursive: true);
  }
}

Future<String?> _rebuildStoredCover(
  ({String root, int id, LocalDocumentInput original}) job,
) async {
  final folder = Directory('${job.root}/${job.id}');
  final metadata = File('${folder.path}/book.json');
  final record =
      jsonDecode(await metadata.readAsString()) as Map<String, dynamic>;
  final source = record['source'] as Map;
  final buffer = job.original.open();
  try {
    final parsed = _epub(
      LocalBookInput(source['name'], Uint8List(0)),
      job.id,
      source['digest'],
      archive: readLocalBookArchive(buffer.stream, maxSize: 1024 * 1024 * 1024),
      coverOnly: true,
    );
    if (parsed.novel.coverUrl == null || parsed.images.isEmpty) return null;
    final image = parsed.images.entries.first;
    final target = File('${folder.path}/${image.key}');
    final next = File('${target.path}.maintenance-next');
    try {
      await next.writeAsBytes(image.value, flush: true);
      await next.rename(target.path);
    } finally {
      if (await next.exists()) await next.delete();
    }
    await _maintenanceRecord(metadata, {
      ...record,
      'novel': {...record['novel'] as Map, 'coverUrl': parsed.novel.coverUrl},
    });
    return parsed.novel.coverUrl;
  } finally {
    buffer.close();
  }
}

Future<int> _compactStoredEpub(
  ({String root, int id, LocalImportOptions options}) job,
) async {
  final folder = Directory('${job.root}/${job.id}');
  final metadata =
      jsonDecode(await File('${folder.path}/book.json').readAsString())
          as Map<String, dynamic>;
  final source = metadata['source'] as Map;
  final stream = InputFileStream('${folder.path}/original');
  var freed = 0;
  try {
    final archive = readLocalBookArchive(stream, maxSize: 1024 * 1024 * 1024);
    final entries = <String, String>{};
    final index = File('${folder.path}/media.json');
    if (await index.exists()) {
      final value = jsonDecode(await index.readAsString());
      if (value is! Map || value['version'] != 1 || value['entries'] is! Map) {
        throw const FormatException('插图索引有误，未清理原书资源');
      }
      entries.addAll(Map<String, String>.from(value['entries']));
    } else {
      _epub(
        LocalBookInput(source['name'], Uint8List(0)),
        job.id,
        source['digest'],
        archive: archive,
        autoTitles: job.options.autoTitles,
        preserveRichText: (source['richText'] as int? ?? 0) >= 1,
        richLayoutLevel: source['richText'] as int? ?? 1,
        mergeUnlistedIllustrations: job.options.inlineEpubImages,
        saveBody: (_, _) {},
        appendBody: (_, _) {},
        saveImage: (name, file) => entries[name] = file.name,
      );
      await _maintenanceRecord(index, {'version': 1, 'entries': entries});
    }
    // Only exact, recoverable duplicate images are removed. Covers retain their
    // fast local path; damaged originals or unmatched files remain untouched.
    for (final entry in entries.entries) {
      if (!RegExp(
        r'^img-[0-9]+\.(png|jpg|jpeg|webp|gif)$',
      ).hasMatch(entry.key)) {
        continue;
      }
      final file = File('${folder.path}/${entry.key}'),
          original = archive.findFile(entry.value);
      if (!await file.exists() ||
          original == null ||
          !original.isFile ||
          original.size > 8 * 1024 * 1024 ||
          await file.length() != original.size) {
        continue;
      }
      if (!listEquals(await file.readAsBytes(), original.readBytes())) continue;
      final length = await file.length();
      await file.delete();
      freed += length;
    }
    if ({
      'layout-rich-v1',
      'layout-rich-v2',
      'layout-rich-v3',
      'layout-markup-v1',
    }.contains(source['layoutFolder'])) {
      final chapters = metadata['chapters'] as List;
      for (final chapter in chapters) {
        final active = File(
          '${folder.path}/${source['layoutFolder']}/c${chapter['id']}.txt',
        );
        if (!await active.exists()) {
          throw const FormatException('升级正文不完整，旧正文已保留');
        }
        final body = ReaderRichBody.decode(await active.readAsString());
        if (body.coordinateMap == null || body.paragraphs.isEmpty) {
          throw const FormatException('定位数据不完整，旧正文已保留');
        }
      }
      for (final chapter in chapters) {
        final obsolete = File('${folder.path}/c${chapter['id']}.txt');
        if (await obsolete.exists()) {
          final size = await obsolete.length();
          await obsolete.delete();
          freed += size;
        }
      }
      // Older rich generations are also recoverable after all active
      // chapters and chained coordinate maps have been validated.
      for (final name in switch (source['layoutFolder']) {
        'layout-rich-v2' => const ['layout-rich-v1'],
        'layout-rich-v3' => const ['layout-rich-v2', 'layout-rich-v1'],
        _ => const <String>[],
      }) {
        final previous = Directory('${folder.path}/$name');
        if (!await previous.exists()) continue;
        for (final chapter in chapters) {
          final file = File('${previous.path}/c${chapter['id']}.txt');
          if (await file.exists()) {
            final size = await file.length();
            await file.delete();
            freed += size;
          }
        }
        if (await previous.list().isEmpty) await previous.delete();
      }
    }
    return freed;
  } finally {
    stream.closeSync();
  }
}

extension LocalBookMaintenance on LocalBookStore {
  /// Lazily derives comic indicators from stored chapter bodies. Imported
  /// books already carry raw counts from parsing, so a valid cache only needs
  /// cheap source/chapter checks instead of reading every chapter again. The
  /// scan is read-only: originals, chapter IDs, reading progress and bookmarks
  /// are never rewritten. A missing, damaged or unauthorized chapter is skipped
  /// so one bad file cannot fail the book or clear the library, and such a
  /// partial scan is never stored in memory or in `book.json`. Layout signals
  /// are always read from current metadata.
  Future<ComicProfile?> comicProfile(
    int id, {
    bool Function()? cancelled,
    void Function(int index, int chapterId, List<String> paragraphs)? onChapter,
  }) async {
    if (_books[id] case final novel?) {
      return _originalComicProfile(
        id,
        novel,
        cancelled: cancelled,
        onChapter: onChapter,
      );
    }
    final series = _series[id];
    if (series == null || !_seriesBooks.containsKey(id)) return null;
    if (!await _comicSerialGate.acquire(cancelled)) return null;
    try {
      final profiles = <ComicProfile>[];
      for (final volume in series.volumes) {
        final novel = _books[volume.bookId];
        if (novel == null) continue;
        if (cancelled?.call() == true) return null;
        // Volume ids are not the synthetic chapter ids of the combined book.
        profiles.add(
          await _originalComicProfile(
            volume.bookId,
            novel,
            cancelled: cancelled,
            skipSerialGate: true,
          ),
        );
      }
      return _mergeComicProfiles(profiles);
    } finally {
      _comicSerialGate.release();
    }
  }

  /// Classifies the stored book without persisting the classification or
  /// touching `book.genre`, tags or any other user metadata.
  Future<ComicDetectionResult?> comicDetection(
    int id, {
    ComicDetectionThresholds thresholds = const ComicDetectionThresholds(),
    bool Function()? cancelled,
    void Function(int index, int chapterId, List<String> paragraphs)? onChapter,
  }) async {
    final profile = await comicProfile(
      id,
      cancelled: cancelled,
      onChapter: onChapter,
    );
    if (cancelled?.call() == true) return null;
    return profile == null
        ? null
        : detectComic(profile, thresholds: thresholds);
  }

  Future<ComicProfile> _originalComicProfile(
    int id,
    Novel novel, {
    bool Function()? cancelled,
    void Function(int index, int chapterId, List<String> paragraphs)? onChapter,
    bool skipSerialGate = false,
  }) async {
    // onChapter observes cache misses only. A reader opening a cached book
    // must be free to start its own target-first queue without a body scan.
    if (_comicProfiles[id] case final cached?) {
      return _comicWithSignals(novel, cached);
    }
    final initialSource = _sources[id];
    final serial =
        initialSource == null ||
        initialSource['linkedText'] is Map ||
        initialSource['linkedOriginal'] is Map;
    final gate = serial ? _comicSerialGate : _comicLocalGate;
    // A combined book already holds the serial slot; its ordinary local
    // volumes still share the four-slot local limit, while linked volumes
    // must not re-acquire the same serial slot.
    final acquireGate = serial ? !skipSerialGate : true;
    final acquired = !acquireGate || await gate.acquire(cancelled);
    if (!acquired) return _comicWithSignals(novel, const ComicProfile());
    // One slot is already held. Never block while reserving extra workers:
    // several simultaneous shelf queries may already own the other slots.
    var workers = 1;
    if (!serial && !skipSerialGate && !isOmnibus(id)) {
      while (workers < novel.chapters.length && gate.tryAcquire()) {
        workers++;
      }
    }
    ComicProfile result;
    _StoredComicProfile? cacheRecord;
    try {
      if (cancelled?.call() == true) {
        return _comicWithSignals(novel, const ComicProfile());
      }
      // Another query may have completed while this one waited for a slot.
      if (_comicProfiles[id] case final ready?) {
        return _comicWithSignals(novel, ready);
      }
      final startSource = _sources[id];
      if (startSource != null && identical(_books[id], novel)) {
        final stored = _storedComicProfiles[id];
        final revision = _comicSourceRevision(startSource);
        if (stored != null &&
            !isIncompleteBook(id) &&
            stored.revision == revision &&
            stored.chapterCount == novel.chapters.length) {
          final signature = await _comicChapterSignature(
            id,
            novel,
            startSource,
            cancelled,
            workers,
          );
          if (cancelled?.call() == true) {
            return _comicWithSignals(novel, const ComicProfile());
          }
          final latestSource = _sources[id];
          if (signature != null &&
              signature == stored.chapterSignature &&
              identical(_books[id], novel) &&
              latestSource != null &&
              _comicSourceRevision(latestSource) == revision) {
            _comicProfiles[id] = stored.profile;
            return _comicWithSignals(novel, stored.profile);
          }
        }
      }
      if (cancelled?.call() == true) {
        return _comicWithSignals(novel, const ComicProfile());
      }
      final scan = await _scanComicProfile(
        id,
        novel,
        startSource,
        cancelled,
        onChapter,
        workers,
      );
      result = _comicWithSignals(novel, scan.profile);
      final currentSource = _sources[id];
      final sameBook = identical(_books[id], novel);
      final sameSource =
          currentSource != null &&
          startSource != null &&
          _comicSourceRevision(currentSource) ==
              _comicSourceRevision(startSource);
      if (scan.complete &&
          scan.chapterSignature != null &&
          cancelled?.call() != true &&
          sameBook &&
          sameSource) {
        // Confirm the chapter files/source stayed unchanged through the scan
        // before caching, so an edit during scanning cannot leave a stale
        // profile behind.
        final signature = await _comicChapterSignature(
          id,
          novel,
          startSource,
          cancelled,
          workers,
        );
        final latestSource = _sources[id];
        if (signature == scan.chapterSignature &&
            cancelled?.call() != true &&
            identical(_books[id], novel) &&
            latestSource != null &&
            _comicSourceRevision(latestSource) ==
                _comicSourceRevision(startSource)) {
          // Only a complete scan of the same book instance and source revision
          // is cached. A replaced or removed book, a changed source or a
          // partial scan (missing/changed grant, damaged chapter) is retried
          // next query.
          _comicProfiles[id] = scan.profile;
          if (!isIncompleteBook(id)) {
            final stored = _StoredComicProfile(
              revision: _comicSourceRevision(latestSource),
              chapterCount: novel.chapters.length,
              chapterSignature: signature!,
              profile: scan.profile,
            );
            _storedComicProfiles[id] = stored;
            cacheRecord = stored;
          }
        }
      }
    } finally {
      if (acquireGate) {
        for (var i = 0; i < workers; i++) {
          gate.release();
        }
      }
    }
    if (cacheRecord != null) {
      await _persistComicProfile(id, novel, cacheRecord);
    }
    return result;
  }

  Future<({ComicProfile profile, bool complete, String? chapterSignature})>
  _scanComicProfile(
    int id,
    Novel novel,
    Map<String, dynamic>? source,
    bool Function()? cancelled,
    void Function(int index, int chapterId, List<String> paragraphs)? onChapter,
    int workers,
  ) async {
    final builder = ComicProfileBuilder();
    final layout = source?['layoutFolder'];
    final prefix = _richLayoutFolders.contains(layout) ? '$layout/' : '';
    final linkedText = source?['linkedText'] is Map;
    final linkedOriginal = source?['linkedOriginal'] is Map;
    final stamps = List.filled(novel.chapters.length, '');
    var complete = true;
    await _readComicChapters(novel.chapters.length, workers, cancelled, (
      index,
    ) async {
      final chapter = novel.chapters[index];
      final file = File('${directory.path}/$id/${prefix}c${chapter.id}.txt');
      try {
        if (!linkedText) {
          final stamp = await _comicChapterStamp(file);
          if (cancelled?.call() == true) return;
          if (stamp == null) {
            complete = false;
          } else {
            stamps[index] = '${chapter.id}:$stamp';
          }
        }
        if (onChapter != null && !linkedText && !linkedOriginal) {
          final body = await chapterContent(id, chapter);
          if (cancelled?.call() == true) return;
          final paragraphs = ReaderRichBody.decode(body).paragraphs;
          builder.addParagraphs(paragraphs);
          onChapter(index, chapter.id, paragraphs);
        } else {
          final body = linkedText
              ? await _linkedIndex(id).body(textAccess, index)
              : await readLocalText(file);
          if (cancelled?.call() == true) return;
          if (!builder.addBodyChecked(body)) complete = false;
        }
      } catch (_) {
        // A damaged chapter must not turn partial evidence into a cached result.
        complete = false;
      }
    });
    if (cancelled?.call() == true) complete = false;
    if (!complete) {
      return (
        profile: builder.build(),
        complete: false,
        chapterSignature: null,
      );
    }
    final String? signature;
    if (linkedText) {
      signature = _linkedComicSignature(novel.chapters, source?['linkedText']);
    } else {
      signature = _hashComicChapterStamps(stamps);
    }
    return (
      profile: builder.build(),
      complete: signature != null,
      chapterSignature: signature,
    );
  }

  Future<String?> _comicChapterSignature(
    int id,
    Novel novel,
    Map<String, dynamic> source,
    bool Function()? cancelled,
    int workers,
  ) async {
    if (source['linkedText'] is Map) {
      return _linkedComicSignature(novel.chapters, source['linkedText']);
    }
    final layout = source['layoutFolder'];
    final prefix = _richLayoutFolders.contains(layout) ? '$layout/' : '';
    final stamps = List.filled(novel.chapters.length, '');
    await _readComicChapters(novel.chapters.length, workers, cancelled, (
      index,
    ) async {
      final chapter = novel.chapters[index];
      final stamp = await _comicChapterStamp(
        File('${directory.path}/$id/${prefix}c${chapter.id}.txt'),
      );
      if (stamp != null) stamps[index] = '${chapter.id}:$stamp';
    });
    if (cancelled?.call() == true || stamps.contains('')) return null;
    return _hashComicChapterStamps(stamps);
  }

  Future<void> _persistComicProfile(
    int id,
    Novel novel,
    _StoredComicProfile stored,
  ) async {
    final work = _writes.catchError((Object _) {}).then((_) async {
      if (_disposed) return;
      final source = _sources[id];
      if (source == null || !identical(_books[id], novel)) return;
      if (_comicSourceRevision(source) != stored.revision) return;
      final target = File('${directory.path}/$id/book.json');
      final Map<String, dynamic> record;
      try {
        record =
            jsonDecode(await target.readAsString()) as Map<String, dynamic>;
      } catch (_) {
        return;
      }
      final diskSource = record['source'];
      if (diskSource is! Map ||
          _comicSourceRevision(Map<String, dynamic>.from(diskSource)) !=
              stored.revision) {
        return;
      }
      final diskChapters = record['chapters'];
      if (diskChapters is! List ||
          diskChapters.length != novel.chapters.length) {
        return;
      }
      for (var i = 0; i < diskChapters.length; i++) {
        final chapter = diskChapters[i];
        if (chapter is! Map || chapter['id'] != novel.chapters[i].id) return;
      }
      final existing = _decodeStoredComicProfile(record['comicProfile']);
      if (existing != null && existing.sameAs(stored)) return;
      final encoded = jsonEncode({...record, 'comicProfile': stored.toJson()});
      if (utf8.encode(encoded).length > _maxBookRecordBytes) return;
      final next = File('${target.path}.comic-next');
      try {
        await next.writeAsString(encoded, flush: true);
        await next.rename(target.path);
      } catch (_) {
        return;
      } finally {
        try {
          if (await next.exists()) await next.delete();
        } catch (_) {
          /* A failed optional cache cleanup never affects detection. */
        }
      }
    });
    _writes = work.catchError((Object _) {});
    try {
      await work;
    } catch (_) {
      /* Detection still succeeds when the optional cache cannot be written. */
    }
  }

  bool canResolveCoordinates(int id, Map<String, dynamic> position) {
    final book = this.book(id);
    if (book == null || book.chapters.isEmpty) return false;
    final chapter = position['chapterId'] is int && position['chapterId'] > 0
        ? book.chapters.where((c) => c.id == position['chapterId']).firstOrNull
        : book.chapters.elementAtOrNull(position['chapter'] as int? ?? 0);
    if (chapter == null) return false;
    final base = _seriesChapters[id]?[chapter.id]?.bookId ?? id;
    final source = _sources[base];
    final version = source?['richText'] as int? ?? 0;
    if (source?['layoutFolder'] == 'layout-markup-v1') return true;
    return version >= 2 && position['contentRevision'] != 'epub-rich-v$version';
  }

  Future<Map<String, dynamic>> resolveReadingCoordinates(
    int id,
    Map<String, dynamic> position, {
    Map<int, Future<ReaderRichBody>>? chapterCache,
  }) async {
    if (!canResolveCoordinates(id, position)) return position;
    final novel = book(id);
    if (novel == null || novel.chapters.isEmpty) return position;
    final chapter = position['chapterId'] is int && position['chapterId'] > 0
        ? novel.chapters.where((c) => c.id == position['chapterId']).firstOrNull
        : novel.chapters.elementAtOrNull(position['chapter'] as int? ?? 0);
    if (chapter == null) return position;
    Future<ReaderRichBody> read() async {
      final text = await chapterContent(id, chapter);
      return text.length > 64 * 1024
          ? compute(_decodeCoordinateBody, text)
          : ReaderRichBody.decode(text);
    }

    final pending = chapterCache?.remove(chapter.id) ?? read();
    if (chapterCache != null) {
      chapterCache[chapter.id] = pending;
      if (chapterCache.length > 2) chapterCache.remove(chapterCache.keys.first);
    }
    final body = await pending;
    if (body.revision.isEmpty) return position;
    final coordinates = body.coordinateMap;
    if (coordinates == null) {
      return {...position, 'contentRevision': body.revision};
    }
    if (!coordinates.accepts(position['contentRevision'] as String? ?? '')) {
      return position;
    }
    final target = coordinates.resolve(
      paragraphs: body.paragraphs,
      paragraph: position['paragraphIndex'] as int?,
      offset: position['textOffset'] as int?,
      paragraphFraction: (position['paragraphFraction'] as num? ?? 0)
          .toDouble(),
      fraction: (position['fraction'] as num? ?? 0).toDouble(),
      revision: position['contentRevision'] as String? ?? '',
    );
    return {
      ...position,
      'contentRevision': body.revision,
      'paragraphIndex': target.paragraph,
      'textOffset': target.offset,
      'paragraphFraction': target.fraction,
      'offset': 0,
      'width': 0,
      'layout': '',
    };
  }

  Set<int> maintenanceOriginals(Iterable<int> ids) => {
    for (final id in ids)
      if (_books.containsKey(id))
        id
      else
        ...?_series[id]?.volumes.map((v) => v.bookId),
  };

  Future<LocalMaintenanceResult> maintain(
    int id,
    LocalMaintenanceTask task,
  ) async {
    late LocalMaintenanceResult result;
    final work = _writes.catchError((Object _) {}).then((_) async {
      final source = _sources[id], before = _books[id];
      if (source == null || before == null) {
        throw const FormatException('本地原书不存在');
      }
      if (isLinkedBook(id) && task == LocalMaintenanceTask.storage) {
        result = const LocalMaintenanceResult('已关联原文件，无重复原书需要清理；必要的排版缓存保留');
        return;
      }
      if ((source['name'] as String).toLowerCase().endsWith('.txt') &&
          task == LocalMaintenanceTask.storage) {
        final bytes = await compute(_compactStoredText, (
          root: directory.path,
          id: id,
        ));
        result = LocalMaintenanceResult(
          bytes > 0 ? '已压缩阅读副本，原书与阅读记录保留' : '无需清理',
          changed: bytes > 0,
          freedBytes: bytes,
        );
        return;
      }
      if (!(source['name'] as String).toLowerCase().endsWith('.epub')) {
        result = const LocalMaintenanceResult('此项用于 EPUB，原书保留');
        return;
      }
      switch (task) {
        case LocalMaintenanceTask.layout:
          if ((source['richText'] as int? ?? 0) >= epubRichTextVersion) {
            result = const LocalMaintenanceResult('已使用新版排版');
            break;
          }
          final next = await compute(_upgradeStoredEpub, (
            root: directory.path,
            id: id,
            options: importOptionsFor(id),
          ));
          _sources[id] = next;
          final record =
              jsonDecode(
                    await File(
                      '${directory.path}/$id/book.json',
                    ).readAsString(),
                  )
                  as Map<String, dynamic>;
          _books[id] = Novel.fromSnapshot(
            Map<String, dynamic>.from(record['novel']),
          ).withChapters(before.chapters);
          _comicProfiles.remove(id);
          await _refreshSeries(originals: {id});
          result = const LocalMaintenanceResult(
            '排版已升级，目录与旧定位保留',
            changed: true,
          );
        case LocalMaintenanceTask.covers:
          final cover = await _withOriginalInput(
            id,
            (path) => compute(_rebuildStoredCover, (
              root: directory.path,
              id: id,
              original: path,
            )),
          );
          if (cover == null) {
            result = const LocalMaintenanceResult('原书未提供封面');
            break;
          }
          _books[id] = Novel.fromSnapshot({
            ...before.toSnapshot(),
            'coverUrl': cover,
          }).withChapters(before.chapters);
          _comicProfiles.remove(id);
          LocalBookMedia.evict(id);
          _coveredBooks.remove(id);
          result = LocalMaintenanceResult(
            _coverOverrides.containsKey(id) ? '原书封面已重建，自选封面仍保留' : '原书封面已重建',
            changed: true,
          );
        case LocalMaintenanceTask.storage:
          final bytes = await compute(_compactStoredEpub, (
            root: directory.path,
            id: id,
            options: importOptionsFor(id),
          ));
          result = LocalMaintenanceResult(
            bytes > 0 ? '已整理重复资源' : '无需清理',
            changed: bytes > 0,
            freedBytes: bytes,
          );
      }
      // Layout and compaction keep chapter identities unchanged. Only a cover
      // rebuild needs affected first-volume series refreshed, not all chapters
      // of every merged book for every task in a 700-book batch.
      if (task == LocalMaintenanceTask.covers && result.changed) {
        await _refreshSeries(coverOriginals: {id});
      }
      if (!_disposed) notifyListeners();
    });
    _writes = work;
    await work;
    return result;
  }
}

Future<int> _compactStoredText(({String root, int id}) job) async {
  final folder = '${job.root}/${job.id}';
  final raw = jsonDecode(await File('$folder/book.json').readAsString()) as Map;
  // Only known derived files are candidates. Neither original nor unknown
  // files, chapter IDs, series definitions or reading coordinates are changed.
  var freed = 0;
  for (final chapter in raw['chapters'] as List) {
    final id = chapter['id'];
    if (id is! int || id <= 0) throw const FormatException('本地目录有误，未整理正文');
    final file = File('$folder/c$id.txt');
    if (!await localTextExists(file)) {
      throw const FormatException('本地正文不完整，请先恢复原书');
    }
    freed += await compactLocalText(file);
  }
  final decoded = File('$folder/decoded.txt');
  if (await decoded.exists()) {
    final original = File('$folder/original');
    if (await original.exists() &&
        await original.length() == await decoded.length() &&
        await sameLocalTextBytes(original.openRead(), decoded.openRead())) {
      final size = await decoded.length();
      await decoded.delete();
      freed += size;
    } else {
      freed += await compactLocalText(decoded);
    }
  }
  return freed;
}

const _richLayoutFolders = {
  'layout-rich-v1',
  'layout-rich-v2',
  'layout-rich-v3',
  'layout-markup-v1',
};

ComicProfile _mergeComicProfiles(Iterable<ComicProfile> profiles) {
  var missingImages = 0;
  var imagePages = 0, totalUnits = 0, bodyChars = 0, prePaginated = false;
  ComicPageDirection? direction;
  for (final profile in profiles) {
    imagePages += profile.imagePages;
    missingImages += profile.missingImages;
    totalUnits += profile.totalUnits;
    bodyChars += profile.bodyChars;
    prePaginated = prePaginated || profile.prePaginated;
    direction ??= profile.pageDirection;
  }
  return ComicProfile(
    imagePages: imagePages,
    missingImages: missingImages,
    totalUnits: totalUnits,
    bodyChars: bodyChars,
    prePaginated: prePaginated,
    pageDirection: direction,
  );
}

const _comicProfileCacheVersion = 1;
final _comicHashPattern = RegExp(r'^[a-f0-9]{64}$');

ComicProfile _comicWithSignals(Novel novel, ComicProfile profile) {
  return profile.withSignals(
    prePaginated: novel.prePaginated,
    pageDirection: novel.pageDirection,
  );
}

/// Immutable cache record stored next to `book.json` fields. It keeps raw
/// counts, a source-revision fingerprint, chapter count and a cheap chapter
/// change signature so a cold start can trust or discard it locally.
class _StoredComicProfile {
  const _StoredComicProfile({
    required this.revision,
    required this.chapterCount,
    required this.chapterSignature,
    required this.profile,
  });

  final String revision;
  final int chapterCount;
  final String chapterSignature;
  final ComicProfile profile;

  Map<String, Object?> toJson() => {
    'version': _comicProfileCacheVersion,
    'revision': revision,
    'chapterCount': chapterCount,
    'chapterSignature': chapterSignature,
    'profile': {
      'imagePages': profile.imagePages,
      if (profile.missingImages > 0) 'missingImages': profile.missingImages,
      'totalUnits': profile.totalUnits,
      'bodyChars': profile.bodyChars,
    },
  };

  bool sameAs(_StoredComicProfile other) =>
      revision == other.revision &&
      chapterCount == other.chapterCount &&
      chapterSignature == other.chapterSignature &&
      profile == other.profile;
}

_StoredComicProfile? _decodeStoredComicProfile(Object? raw) {
  if (raw is! Map || raw['version'] != _comicProfileCacheVersion) return null;
  final revision = raw['revision'];
  final chapterCount = raw['chapterCount'];
  final signature = raw['chapterSignature'];
  final profile = raw['profile'];
  if (revision is! String || !_comicHashPattern.hasMatch(revision)) return null;
  if (chapterCount is! int || chapterCount < 1 || chapterCount > 100000) {
    return null;
  }
  if (signature is! String || !_comicHashPattern.hasMatch(signature)) {
    return null;
  }
  if (profile is! Map) return null;
  int? count(String key) {
    final value = profile[key];
    if (value == null) return 0;
    if (value is! int || value < 0) return null;
    return value;
  }

  final imagePages = count('imagePages');
  final missingImages = count('missingImages');
  final totalUnits = count('totalUnits');
  final bodyChars = count('bodyChars');
  if (imagePages == null ||
      missingImages == null ||
      totalUnits == null ||
      bodyChars == null ||
      missingImages > imagePages ||
      totalUnits < imagePages) {
    return null;
  }
  return _StoredComicProfile(
    revision: revision,
    chapterCount: chapterCount,
    chapterSignature: signature,
    profile: ComicProfile(
      imagePages: imagePages,
      missingImages: missingImages,
      totalUnits: totalUnits,
      bodyChars: bodyChars,
    ),
  );
}

/// Source fields that determine chapter bytes or how they are decoded. User
/// metadata, import timestamps and grant references are intentionally excluded
/// so ordinary edits and renewed grants keep a valid profile.
String _comicSourceRevision(Map<String, dynamic> source) {
  Object options;
  try {
    options = LocalImportOptions.fromJson(
      source['importOptions'],
    ).effective.toJson();
  } catch (_) {
    options = source['importOptions'];
  }
  final linked = source['linkedText'];
  final original = source['linkedOriginal'];
  return sha256
      .convert(
        utf8.encode(
          jsonEncode([
            source['digest'],
            source['name'],
            source['parser'] ?? 1,
            source['richText'] ?? 0,
            source['layoutFolder'] ?? '',
            source['imageSizing'] ?? 0,
            source['epubMarkup'] ?? 0,
            source['publisherSpacing'] ?? 0,
            source['publisherLanguages'] ?? 0,
            source['epubNavigation'] ?? 0,
            options,
            if (linked is Map) ...[
              'linkedText',
              linked['digest'],
              linked['encoding'],
              linked['size'],
            ],
            if (original is Map) ...[
              'linkedOriginal',
              original['digest'],
              original['size'],
            ],
          ]),
        ),
      )
      .toString();
}

Future<FileStat?> _comicFileStat(File file) async {
  try {
    final stat = await file.stat();
    return stat.type == FileSystemEntityType.file ? stat : null;
  } on FileSystemException {
    return null;
  }
}

Future<String?> _comicChapterStamp(File plain) async {
  final direct = await _comicFileStat(plain);
  if (direct != null) {
    return 'p:${direct.size}:${direct.modified.microsecondsSinceEpoch}';
  }
  final packed = await _comicFileStat(File('${plain.path}.gz'));
  if (packed != null) {
    return 'g:${packed.size}:${packed.modified.microsecondsSinceEpoch}';
  }
  return null;
}

String _hashComicChapterStamps(List<String> stamps) =>
    sha256.convert(utf8.encode(stamps.join('\n'))).toString();

String? _linkedComicSignature(List<NovelChapter> chapters, Object? linkedText) {
  if (linkedText is! Map) return null;
  final ranges = linkedText['ranges'];
  if (ranges is! List || ranges.length != chapters.length) return null;
  try {
    return sha256
        .convert(
          utf8.encode(
            jsonEncode([
              'linked-v1',
              [for (final chapter in chapters) chapter.id],
              ranges,
            ]),
          ),
        )
        .toString();
  } catch (_) {
    return null;
  }
}

Future<String?> _folderComicChapterSignature(
  String folder,
  List<NovelChapter> chapters,
) async {
  final stamps = <String>[];
  for (final chapter in chapters) {
    final stamp = await _comicChapterStamp(File('$folder/c${chapter.id}.txt'));
    if (stamp == null) return null;
    stamps.add('${chapter.id}:$stamp');
  }
  return _hashComicChapterStamps(stamps);
}

Future<void> _readComicChapters(
  int length,
  int workers,
  bool Function()? cancelled,
  Future<void> Function(int index) read,
) async {
  var next = 0;
  Future<void> worker() async {
    while (next < length && cancelled?.call() != true) {
      await read(next++);
    }
  }

  await Future.wait(List.generate(workers, (_) => worker()));
}

/// Limits concurrent chapter I/O for ordinary local books to four while linked
/// and combined books run one at a time. Waiting callers notice cancellation
/// without starting a scan or touching the cache.
class _ComicScanGate {
  _ComicScanGate(this.limit);
  final int limit;
  int _active = 0;
  final List<Completer<void>> _waiters = [];

  bool tryAcquire() {
    if (_active >= limit) return false;
    _active++;
    return true;
  }

  Future<bool> acquire(bool Function()? cancelled) async {
    if (cancelled?.call() == true) return false;
    while (true) {
      if (cancelled?.call() == true) return false;
      if (tryAcquire()) return true;
      final waiter = Completer<void>();
      _waiters.add(waiter);
      while (!waiter.isCompleted) {
        if (cancelled?.call() == true) {
          _waiters.remove(waiter);
          if (!waiter.isCompleted) waiter.complete();
          return false;
        }
        await Future.any([
          waiter.future,
          Future<void>.delayed(const Duration(milliseconds: 20)),
        ]);
      }
      if (cancelled?.call() == true) return false;
    }
  }

  void release() {
    if (_active > 0) _active--;
    while (_waiters.isNotEmpty) {
      final waiter = _waiters.removeAt(0);
      if (!waiter.isCompleted) {
        waiter.complete();
        break;
      }
    }
  }
}
