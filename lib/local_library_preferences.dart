import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'catalog.dart';
import 'book_search.dart';
import 'book_text_encoding.dart';
import 'local_import_options.dart';
import 'local_text_rules.dart';
import 'book_grid_density.dart';
import 'book_collection_mode.dart';
import 'book_shelf_preferences.dart';
import 'book_shelf_content_preferences.dart';
import 'book_tag_catalog.dart';
import 'local_book_series.dart';
import 'comic_detection.dart';
import 'comic_reader_preferences.dart';

enum LocalLibraryView { shelf, list, grid, shelfGrid }

enum BookProgressDisplay { percentage, pages }

enum LocalLibrarySort { recentAdded, recentRead, title }

typedef _AssignmentState = ({String group, int at, bool available});

/// Device layout stays local; named groups and timestamped assignments can be
/// merged with the original books. Deletion tombstones prevent resurrection.
class LocalLibraryPreferences extends ChangeNotifier {
  LocalLibraryPreferences(this.preferences);
  static const key = 'localLibraryView.v1';
  static const all = '_all', unfiled = '_unfiled';
  static const _authorPrefix = '_author:';
  static const _tagPrefix = '_tag:', _seriesPrefix = '_series:';
  static const noTag = '_tag_unassigned';
  static const noSeries = '_series_unassigned';

  static String tagCategory(String tag) =>
      '$_tagPrefix${Uri.encodeComponent(bookTagKey(tag))}';
  static String seriesCategory(String key) =>
      '$_seriesPrefix${Uri.encodeComponent(seriesTitleKey(key))}';

  static String? _dynamicValue(String category, String prefix) {
    if (!category.startsWith(prefix)) return null;
    try {
      final value = Uri.decodeComponent(
        category.substring(prefix.length),
      ).trim();
      return value.isEmpty ? null : value;
    } on FormatException {
      return null;
    }
  }

  static String? categoryTag(String category) =>
      _dynamicValue(category, _tagPrefix);
  static String? categorySeries(String category) =>
      _dynamicValue(category, _seriesPrefix);

  static bool dynamicCategory(String category) =>
      categoryAuthor(category) != null ||
      categoryTag(category) != null ||
      categorySeries(category) != null ||
      category == noTag ||
      category == noSeries;

  static String authorName(String value) {
    final name = value.trim().replaceAll(RegExp(r'\s+'), ' ');
    return name.isEmpty || name == '本地书籍' ? '未知作者' : name;
  }

  static String authorCategory(String author) =>
      '$_authorPrefix${Uri.encodeComponent(authorName(author))}';
  static String? categoryAuthor(String category) {
    if (!category.startsWith(_authorPrefix)) return null;
    try {
      final name = Uri.decodeComponent(
        category.substring(_authorPrefix.length),
      );
      return name.isNotEmpty ? name : null;
    } on FormatException {
      return null;
    }
  }

  /// Dynamic queries are read-only views; only named groups own assignments.
  bool matchesCategory(Novel book, String category, {String? seriesKey}) {
    if (categoryAuthor(category) case final author?) {
      return authorName(book.author) == author;
    }
    if (category == noTag) return normalizeBookTags([book.genre]).isEmpty;
    if (categoryTag(category) case final tag?) {
      return normalizeBookTags([
        book.genre,
      ]).any((value) => bookTagKey(value) == tag);
    }
    final currentSeries = seriesKey ?? inferLocalSeries(book.title)?.key;
    if (category == noSeries) {
      return currentSeries == null || currentSeries.isEmpty;
    }
    if (categorySeries(category) case final series?) {
      return currentSeries == series;
    }
    return category == all || groupOf(book.id) == category;
  }

  final SharedPreferences preferences;
  LocalLibraryView view = LocalLibraryView.shelf;
  BookGridDensity gridDensity = const BookGridDensity.auto();
  BookShelfPreferences shelfPreferences = const BookShelfPreferences.defaults();
  BookShelfContentPreferences shelfContent =
      const BookShelfContentPreferences.defaults();
  bool showProgressBar = true;
  bool showSeries = true;
  BookProgressDisplay progressDisplay = BookProgressDisplay.percentage;
  LocalLibrarySort sort = LocalLibrarySort.recentAdded;
  String selected = all;
  String readingFilter = 'all';
  String contentFilter = 'all';
  static const contentFilters = {'all', 'comic', 'novel'};
  String shelfSelected = all;
  final Map<String, Map<String, dynamic>> _groups = {};
  final Map<int, Map<String, dynamic>> _assignments = {};
  final Map<int, ComicModeOverride> _comicModes = {};
  ComicDetectionThresholds comicThresholds = const ComicDetectionThresholds();
  ComicReaderPreferences comicReaderPreferences =
      const ComicReaderPreferences();
  final _assignmentRevisions = <int, int>{};
  int _nextAssignmentRevision = 0;
  int _clock = 0;
  Future<void> _writes = Future.value();
  bool _disposed = false;

  Map<String, String> get groups {
    final entries = _groups.entries
        .where((entry) => entry.value['deleted'] != true)
        .toList();
    final original = {
      for (final (index, entry) in entries.indexed) entry.key: index,
    };
    entries.sort((a, b) {
      final order = ((a.value['order'] as int?) ?? original[a.key]!).compareTo(
        (b.value['order'] as int?) ?? original[b.key]!,
      );
      return order != 0 ? order : a.key.compareTo(b.key);
    });
    return {
      for (final entry in entries) entry.key: entry.value['name'] as String,
    };
  }

  bool _hasGroup(String id) {
    final group = _groups[id];
    return group != null && group['deleted'] != true;
  }

  String groupOf(int id) {
    final value = _assignments[id]?['group'];
    return value is String && _hasGroup(value) ? value : unfiled;
  }

  /// Per-book three-state override; books without a record stay automatic.
  ComicModeOverride comicModeOverride(int id) =>
      _comicModes[id] ?? ComicModeOverride.auto;

  Map<int, ComicModeOverride> get comicModeOverrides =>
      Map.unmodifiable(_comicModes);

  /// Comic settings live under their own keys so the existing backup and
  /// restore path can carry them without touching the classification record.
  /// [notify] is for callers that restore records after construction; plain
  /// [load] initialization stays silent.
  void loadComicPreferences({bool notify = false}) {
    final stored = preferences.get(comicThresholdsPreferenceKey);
    comicThresholds = ComicDetectionThresholds.decode(
      stored is String ? stored : null,
    );
    final storedReader = preferences.get(comicReaderPreferencesKey);
    comicReaderPreferences = ComicReaderPreferences.decode(
      storedReader is String ? storedReader : null,
    );
    _comicModes.clear();
    for (final key in preferences.getKeys()) {
      if (!key.startsWith(comicModePreferencePrefix)) continue;
      final id = int.tryParse(key.substring(comicModePreferencePrefix.length));
      if (id == null || id <= 0 || id > 0x7fffffff) continue;
      final mode = decodeComicModePreference(preferences.get(key));
      if (mode != ComicModeOverride.auto) _comicModes[id] = mode;
    }
    if (notify && !_disposed) notifyListeners();
  }

  /// An in-memory guard for delayed edits, not a value to persist or synchronize.
  /// Explicit assignments advance it even when their visible group stays equal.
  int assignmentRevision(int id) => _assignmentRevisions[id] ?? 0;

  void _assignmentChanged(int id) {
    _assignmentRevisions[id] = ++_nextAssignmentRevision;
  }

  Map<int, _AssignmentState> _assignmentState() => {
    for (final entry in _assignments.entries)
      entry.key: (
        group: entry.value['group'] as String,
        at: entry.value['at'] as int,
        available: _hasGroup(entry.value['group'] as String),
      ),
  };

  String nameOf(String id) => id == all
      ? '全部书籍'
      : id == unfiled
      ? '未分类'
      : categoryAuthor(id) != null
      ? '作者 · ${categoryAuthor(id)}'
      : id == noTag
      ? '未标注标签'
      : categoryTag(id) != null
      ? '标签 · ${categoryTag(id)}'
      : id == noSeries
      ? '未归入系列'
      : categorySeries(id) != null
      ? '系列 · ${categorySeries(id)}'
      : _hasGroup(id)
      ? _groups[id]!['name'] as String
      : '全部书籍';
  BookCollectionMode get viewMode =>
      BookCollectionMode.parseOrDefault(view.name);
  bool showsShelf(int count) =>
      viewMode.hasShelf && shelfPreferences.featuredCount(count) > 0;
  void refresh() {
    load();
    if (!_disposed) notifyListeners();
  }

  String get encoding {
    final value = preferences.getString('localTxtEncoding');
    return localTextEncodingOptions.containsKey(value) ? value! : 'auto';
  }

  Future<void> setEncoding(String value) async {
    if (!localTextEncodingOptions.containsKey(value)) {
      throw const FormatException('不支持的文本编码');
    }
    if (!await preferences.setString('localTxtEncoding', value)) {
      throw const FormatException('编码设置保存失败');
    }
    if (!_disposed) notifyListeners();
  }

  bool get linkLocalBooks =>
      preferences.getBool('linkLocalBooks.v1') ??
      preferences.getBool('linkLocalTxt.v1') ??
      true;
  bool get linkLocalText => linkLocalBooks;
  Future<void> setLinkLocalText(bool value) => setLinkLocalBooks(value);
  Future<void> setLinkLocalBooks(bool value) async {
    if (!await preferences.setBool('linkLocalBooks.v1', value)) {
      throw const FormatException('保存方式设置未保存，请重试');
    }
    if (!_disposed) notifyListeners();
  }

  LocalImportOptions get importOptions => LocalImportOptions.decode(
    preferences.getString(LocalImportOptions.preferenceKey),
  );
  Future<void> setImportOptions(LocalImportOptions value) async {
    final checked = LocalImportOptions.fromJson(value.toJson());
    final validation = await LocalTextRuleMatcher.start(checked);
    await validation.close();
    if (!await preferences.setString(
      LocalImportOptions.preferenceKey,
      checked.encode(),
    )) {
      throw const FormatException('导入目录设置保存失败');
    }
    if (!_disposed) notifyListeners();
  }

  void load() {
    loadComicPreferences();
    final text = preferences.getString(key);
    if (text == null) return;
    final raw = jsonDecode(text);
    if (raw is! Map || raw['version'] != 1) {
      throw const FormatException('本地分类记录格式有误');
    }
    view = LocalLibraryView.values.firstWhere(
      (v) => v.name == raw['view'],
      orElse: () => LocalLibraryView.shelf,
    );
    showProgressBar = raw['showProgressBar'] != false;
    showSeries = raw['showSeries'] != false;
    progressDisplay = raw['progressDisplay'] == 'pages'
        ? BookProgressDisplay.pages
        : BookProgressDisplay.percentage;
    gridDensity = BookGridDensity.parseOrAuto(raw['gridDensity']);
    shelfPreferences = BookShelfPreferences.parseOrDefault(
      raw['shelfPreferences'],
    );
    shelfContent = BookShelfContentPreferences.parseOrDefault(
      raw['shelfContent'],
    );
    sort = LocalLibrarySort.values.firstWhere(
      (v) => v.name == raw['sort'],
      orElse: () => LocalLibrarySort.recentAdded,
    );
    readingFilter =
        ['unread', 'reading', 'finished'].contains(raw['readingFilter'])
        ? raw['readingFilter'] as String
        : 'all';
    contentFilter = contentFilters.contains(raw['contentFilter'])
        ? raw['contentFilter'] as String
        : 'all';
    _accept(raw['organization']);
    selected = raw['selected'] is String ? raw['selected'] : all;
    if (selected != all &&
        selected != unfiled &&
        !dynamicCategory(selected) &&
        !groups.containsKey(selected)) {
      selected = all;
    }
    shelfSelected = raw['shelfSelected'] is String ? raw['shelfSelected'] : all;
    if (shelfSelected != all &&
        shelfSelected != unfiled &&
        !dynamicCategory(shelfSelected) &&
        !groups.containsKey(shelfSelected)) {
      shelfSelected = all;
    }
    shelfContent = _visibleShelfContent(shelfContent);
  }

  BookShelfContentPreferences _visibleShelfContent(
    BookShelfContentPreferences value,
  ) {
    final category = value.category;
    return category == all ||
            category == unfiled ||
            dynamicCategory(category) ||
            _hasGroup(category)
        ? value
        : value.copyWith(category: all);
  }

  int _stamp() {
    final now = DateTime.now().millisecondsSinceEpoch;
    return _clock = now > _clock ? now : _clock + 1;
  }

  Map<String, Object> exportOrganization() => {
    'version': 1,
    'groups': {
      for (final e in _groups.entries)
        e.key: Map<String, dynamic>.from(e.value),
    },
    'assignments': {
      for (final e in _assignments.entries)
        '${e.key}': Map<String, dynamic>.from(e.value),
    },
  };

  static Map<String, dynamic> validateOrganization(Object? input) {
    if (input is! Map ||
        input['version'] != 1 ||
        input['groups'] is! Map ||
        input['assignments'] is! Map ||
        input['groups'].length > 1000 ||
        input['assignments'].length > 10000) {
      throw const FormatException('同步分类数据格式有误');
    }
    final result = <String, dynamic>{
      'version': 1,
      'groups': <String, dynamic>{},
      'assignments': <String, dynamic>{},
    };
    for (final e in (input['groups'] as Map).entries) {
      final v = e.value;
      if (e.key is! String ||
          e.key.length > 80 ||
          e.key.startsWith('_') ||
          v is! Map ||
          v['name'] is! String ||
          (v['name'] as String).trim().isEmpty ||
          v['name'].length > 30 ||
          v['at'] is! int ||
          v['at'] < 0 ||
          (v['deleted'] != null && v['deleted'] is! bool) ||
          (v.containsKey('order') &&
              (v['order'] is! int || v['order'] < 0 || v['order'] > 1000))) {
        throw const FormatException('同步分类数据格式有误');
      }
      result['groups'][e.key] = {
        'name': v['name'].trim(),
        'at': v['at'],
        'deleted': v['deleted'] == true,
        if (v.containsKey('order')) 'order': v['order'],
      };
    }
    for (final e in (input['assignments'] as Map).entries) {
      final id = e.key is String ? int.tryParse(e.key) : null, v = e.value;
      if (id == null ||
          id > 0x7fffffff ||
          id <= 0 ||
          v is! Map ||
          v['group'] is! String ||
          v['group'].length > 80 ||
          v['at'] is! int ||
          v['at'] < 0) {
        throw const FormatException('同步书籍分类格式有误');
      }
      result['assignments']['$id'] = {'group': v['group'], 'at': v['at']};
    }
    return result;
  }

  void _accept(Object? raw, {bool replace = false}) {
    final valid = validateOrganization(raw);
    final before = _assignmentState();
    if (replace) {
      _groups.clear();
      _assignments.clear();
    }
    void accept<K>(
      Map<K, Map<String, dynamic>> target,
      K key,
      Map<String, dynamic> incoming,
    ) {
      final previous = target[key];
      if (previous == null ||
          (incoming['at'] as int) > (previous['at'] as int) ||
          (incoming['at'] == previous['at'] &&
              jsonEncode(incoming).compareTo(jsonEncode(previous)) > 0)) {
        target[key] = incoming;
      }
      if (incoming['at'] > _clock) _clock = incoming['at'];
    }

    for (final e in (valid['groups'] as Map<String, dynamic>).entries) {
      accept(_groups, e.key, Map<String, dynamic>.from(e.value));
    }
    for (final e in (valid['assignments'] as Map<String, dynamic>).entries) {
      accept(
        _assignments,
        int.parse(e.key),
        Map<String, dynamic>.from(e.value),
      );
    }
    final after = _assignmentState();
    for (final id in {...before.keys, ...after.keys}) {
      if (before[id] != after[id]) _assignmentChanged(id);
    }
  }

  Future<T> _organize<T>(Future<T> Function() action) {
    final work = _writes.catchError((Object _) {}).then((_) => action());
    _writes = work.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return work;
  }

  Future<void> _replaceOrganization(Map<String, dynamic> valid) async {
    final record = jsonDecode(_record()) as Map<String, dynamic>;
    bool visible(String id) =>
        id == all ||
        id == unfiled ||
        dynamicCategory(id) ||
        valid['groups'][id] != null && valid['groups'][id]['deleted'] != true;
    record['organization'] = valid;
    record['selected'] = visible(selected) ? selected : all;
    record['shelfSelected'] = visible(shelfSelected) ? shelfSelected : all;
    final nextShelfContent = visible(shelfContent.category)
        ? shelfContent
        : shelfContent.copyWith(category: all);
    record['shelfContent'] = nextShelfContent.toJson();
    if (!await preferences.setString(key, jsonEncode(record))) {
      throw const FormatException('本地分类保存失败');
    }
    _accept(valid, replace: true);
    selected = record['selected'];
    shelfSelected = record['shelfSelected'];
    shelfContent = nextShelfContent;
    if (!_disposed) notifyListeners();
  }

  Future<void> mergeOrganization(Object? raw) {
    final incoming = validateOrganization(raw);
    return _organize(() async {
      final next = validateOrganization(exportOrganization());
      for (final collection in ['groups', 'assignments']) {
        for (final e in (incoming[collection] as Map).entries) {
          final previous = next[collection][e.key] as Map?;
          final value = e.value as Map;
          if (previous == null ||
              value['at'] > previous['at'] ||
              value['at'] == previous['at'] &&
                  jsonEncode(value).compareTo(jsonEncode(previous)) > 0) {
            next[collection][e.key] = value;
          }
        }
      }
      await _replaceOrganization(next);
    });
  }

  Future<void> applySyncedOrganization(Object? raw, String expected) {
    final valid = validateOrganization(raw);
    return _organize(() async {
      if (jsonEncode(exportOrganization()) != expected) {
        throw const FormatException('本机分类已变化，将在下次同步合并');
      }
      await _replaceOrganization(valid);
    });
  }

  String _record({
    Map<int, Map<String, dynamic>>? assignments,
    BookShelfContentPreferences? content,
  }) => jsonEncode({
    'version': 1,
    'view': view.name,
    'gridDensity': gridDensity.value,
    'showProgressBar': showProgressBar,
    'showSeries': showSeries,
    'progressDisplay': progressDisplay.name,
    'shelfPreferences': shelfPreferences.toJson(),
    'shelfContent': (content ?? shelfContent).toJson(),
    'sort': sort.name,
    'readingFilter': readingFilter,
    'contentFilter': contentFilter,
    'selected': selected,
    'shelfSelected': shelfSelected,
    'organization': assignments == null
        ? exportOrganization()
        : {
            ...exportOrganization(),
            'assignments': {
              for (final e in assignments.entries) '${e.key}': e.value,
            },
          },
  });

  Future<void> _save() {
    final work = _writes.catchError((Object _) {}).then((_) async {
      if (!await preferences.setString(key, _record())) {
        throw const FormatException('本地分类保存失败');
      }
      if (!_disposed) notifyListeners();
    });
    _writes = work;
    return work;
  }

  Future<void> setView(LocalLibraryView value) {
    view = value;
    return _save();
  }

  Future<void> setViewMode(BookCollectionMode value) => setView(switch (value) {
    BookCollectionMode.list => LocalLibraryView.list,
    BookCollectionMode.shelfList => LocalLibraryView.shelf,
    BookCollectionMode.shelfGrid => LocalLibraryView.shelfGrid,
    BookCollectionMode.grid => LocalLibraryView.grid,
  });

  Future<void> setShowProgressBar(bool value) {
    showProgressBar = value;
    return _save();
  }

  Future<void> setShowSeries(bool value) {
    showSeries = value;
    return _save();
  }

  Future<void> setProgressDisplay(BookProgressDisplay value) {
    progressDisplay = value;
    return _save();
  }

  Future<void> setGridDensity(BookGridDensity value) {
    gridDensity = value;
    return _save();
  }

  Future<void> setShelfPreferences(BookShelfPreferences value) {
    shelfPreferences = value;
    return _save();
  }

  /// The featured region is independent of the existing lower collection.
  Future<void> setShelfContent(BookShelfContentPreferences value) =>
      restoreShelfContent(
        value,
        commit: (record) async {
          if (!await preferences.setString(key, record)) {
            throw const FormatException('本地分类保存失败');
          }
        },
      );

  /// Keeps a backup transaction on the same queue as classification edits.
  /// The record is built at commit time, so delayed restores cannot replace
  /// newer categories or assignments with an earlier organization snapshot.
  Future<void> restoreShelfContent(
    BookShelfContentPreferences value, {
    required Future<void> Function(String record) commit,
  }) => _organize(() async {
    final next = _visibleShelfContent(value);
    await commit(_record(content: next));
    shelfContent = next;
    if (!_disposed) notifyListeners();
  });

  Future<void> setComicThresholds(ComicDetectionThresholds value) {
    final checked = value.clamped;
    return _organize(() async {
      if (!await preferences.setString(
        comicThresholdsPreferenceKey,
        checked.encode(),
      )) {
        throw const FormatException('漫画识别阈值保存失败');
      }
      comicThresholds = checked;
      if (!_disposed) notifyListeners();
    });
  }

  /// Device-wide comic reading preferences (direction, background, fit and
  /// tap zones). Stored next to the existing comic settings; older records
  /// without the key decode to defaults.
  Future<void> setComicReaderPreferences(ComicReaderPreferences value) =>
      _organize(() async {
        if (!await preferences.setString(
          comicReaderPreferencesKey,
          value.encode(),
        )) {
          throw const FormatException('漫画阅读设置保存失败');
        }
        comicReaderPreferences = value;
        if (!_disposed) notifyListeners();
      });

  Future<void> setComicModeOverride(int bookId, ComicModeOverride value) =>
      _organize(() async {
        final recordKey = comicModePreferenceKey(bookId);
        if (recordKey == null) throw const FormatException('书籍标识无效');
        final next = {..._comicModes};
        if (value == ComicModeOverride.auto) {
          next.remove(bookId);
          if (!await preferences.remove(recordKey)) {
            throw const FormatException('漫画阅读方式保存失败');
          }
        } else {
          next[bookId] = value;
          if (!await preferences.setString(
            recordKey,
            encodeComicModePreference(value),
          )) {
            throw const FormatException('漫画阅读方式保存失败');
          }
        }
        _comicModes
          ..clear()
          ..addAll(next);
        if (!_disposed) notifyListeners();
      });

  Future<void> setSort(LocalLibrarySort value) {
    sort = value;
    return _save();
  }

  Future<void> setReadingFilter(String value) {
    if (!['all', 'unread', 'reading', 'finished'].contains(value)) {
      throw const FormatException('阅读状态无效');
    }
    readingFilter = value;
    return _save();
  }

  Future<void> setContentFilter(String value) {
    if (!contentFilters.contains(value)) {
      throw const FormatException('内容类型筛选无效');
    }
    contentFilter = value;
    return _save();
  }

  Future<void> select(String value, {bool shelf = false}) {
    if (value != all &&
        value != unfiled &&
        !dynamicCategory(value) &&
        !groups.containsKey(value)) {
      throw const FormatException('分类不存在');
    }
    if (shelf) {
      shelfSelected = value;
    } else {
      selected = value;
    }
    return _save();
  }

  Future<String> addGroup(String name) {
    name = name.trim();
    if (name.isEmpty || name.length > 30) {
      throw const FormatException('分类名称需要 1～30 个字');
    }
    return _organize(() async {
      if (groups.values.contains(name)) throw const FormatException('已有同名分类');
      if (groups.length >= 100 || _groups.length >= 1000) {
        throw const FormatException('分类记录已满，请合并现有分类');
      }
      final random = Random.secure();
      final at = _stamp(),
          id =
              'g${_clock.toRadixString(36)}-${random.nextInt(0x100000000).toRadixString(36)}${random.nextInt(0x100000000).toRadixString(36)}';
      final next = validateOrganization(exportOrganization());
      final lastOrder = _groups.values
          .where((group) => group['deleted'] != true)
          .fold<int>(
            groups.length - 1,
            (order, group) => max(order, group['order'] as int? ?? -1),
          );
      next['groups'][id] = {
        'name': name,
        'at': at,
        'deleted': false,
        'order': lastOrder + 1,
      };
      await _replaceOrganization(next);
      return id;
    });
  }

  Future<void> renameGroup(String id, String name) {
    name = name.trim();
    return _organize(() async {
      if (!groups.containsKey(id) || name.isEmpty || name.length > 30) {
        throw const FormatException('分类名称需要 1～30 个字');
      }
      if (groups.entries.any((e) => e.key != id && e.value == name)) {
        throw const FormatException('已有同名分类');
      }
      final next = validateOrganization(exportOrganization());
      next['groups'][id] = {
        ..._groups[id]!,
        'name': name,
        'at': _stamp(),
        'deleted': false,
      };
      await _replaceOrganization(next);
    });
  }

  /// Reorder only live custom groups; built-in and dynamic views stay fixed.
  /// Use the existing atomic organization write so failures preserve the order.
  Future<void> reorderGroups(List<String> ids) {
    final requested = List<String>.of(ids);
    return _organize(() async {
      final current = groups.keys.toList();
      if (requested.length != current.length ||
          requested.toSet().length != requested.length ||
          !requested.toSet().containsAll(current)) {
        throw const FormatException('分类已变化，请重新排序');
      }
      if (listEquals(requested, current)) return;
      final next = validateOrganization(exportOrganization());
      final at = _stamp();
      for (final (index, id) in requested.indexed) {
        next['groups'][id] = {...next['groups'][id], 'order': index, 'at': at};
      }
      await _replaceOrganization(next);
    });
  }

  Future<void> removeGroup(String id) {
    return _organize(() async {
      if (!groups.containsKey(id)) return;
      final next = validateOrganization(exportOrganization());
      next['groups'][id] = {..._groups[id]!, 'at': _stamp(), 'deleted': true};
      await _replaceOrganization(next);
    });
  }

  Future<void> assign(int book, String group) => assignMany([book], group);

  /// One durable record and one notification, even for a large selection.
  /// Failed writes leave every book in its previous category.
  /// [expectedRevisions] protects delayed operations: only IDs whose revision
  /// still matches are assigned; skipped IDs cause no write or notification.
  /// Existing callers omit it and retain unconditional explicit assignment.
  Future<void> assignMany(
    Iterable<int> books,
    String group, {
    Map<int, int>? expectedRevisions,
  }) {
    final ids = books.toSet();
    final expected = expectedRevisions == null
        ? null
        : Map<int, int>.of(expectedRevisions);
    final work = _writes.catchError((Object _) {}).then((_) async {
      if (ids.any((id) => id <= 0 || id > 0x7fffffff) ||
          (expected == null && group != unfiled && !_hasGroup(group))) {
        throw const FormatException('请选择有效分类');
      }
      final targets = expected == null
          ? ids
          : ids.where((id) => expected[id] == assignmentRevision(id)).toSet();
      if (targets.isEmpty) return;
      if (group != unfiled && !_hasGroup(group)) {
        throw const FormatException('请选择有效分类');
      }
      final at = _stamp();
      final next = {
        ..._assignments,
        for (final id in targets)
          id: <String, dynamic>{'group': group, 'at': at},
      };
      if (!await preferences.setString(key, _record(assignments: next))) {
        throw const FormatException('本地分类保存失败');
      }
      _assignments.addAll({for (final id in targets) id: next[id]!});
      for (final id in targets) {
        _assignmentChanged(id);
      }
      if (!_disposed) notifyListeners();
    });
    _writes = work;
    return work;
  }

  List<Novel> filter(
    Iterable<Novel> books, {
    String query = '',
    int Function(int)? readAt,
    int Function(int)? addedAt,
    String? Function(int)? seriesKeyFor,
  }) {
    final pattern = BookSearch(query);
    final result = books.where((book) {
      // Looking up one assignment must not materialize every category.
      // With no query/filter, the book metadata needs no matching work.
      if (selected == all && pattern.terms.isEmpty) return true;
      final group = groupOf(book.id);
      if (!matchesCategory(
        book,
        selected,
        seriesKey: seriesKeyFor?.call(book.id),
      )) {
        return false;
      }
      return pattern.terms.isEmpty ||
          pattern.matches(
            title: book.title,
            author: book.author,
            tags: book.genre,
            id: '${book.id}',
            classification: nameOf(group),
          );
    }).toList();
    result.sort((a, b) {
      final order = switch (sort) {
        LocalLibrarySort.title => a.title.compareTo(b.title),
        LocalLibrarySort.recentRead => (readAt?.call(b.id) ?? 0).compareTo(
          readAt?.call(a.id) ?? 0,
        ),
        LocalLibrarySort.recentAdded => (addedAt?.call(b.id) ?? 0).compareTo(
          addedAt?.call(a.id) ?? 0,
        ),
      };
      return order != 0 ? order : a.title.compareTo(b.title);
    });
    return result;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
