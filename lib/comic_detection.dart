import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show immutable;

import 'reader_content.dart' show readerIllustrationUrl;
import 'reader_rich_content.dart' show ReaderRichBody;

/// Reading direction declared by the EPUB spine
/// (`page-progression-direction`). It is an auxiliary comic signal and never
/// classifies a book by itself.
enum ComicPageDirection {
  rtl('从右向左'),
  ltr('从左向右');

  const ComicPageDirection(this.label);
  final String label;

  static ComicPageDirection? parse(Object? value) {
    if (value is! String) return null;
    return switch (value.trim().toLowerCase()) {
      'rtl' => ComicPageDirection.rtl,
      'ltr' => ComicPageDirection.ltr,
      _ => null,
    };
  }
}

/// OPF `rendition:layout` is a strong fixed-layout signal only when it equals
/// `pre-paginated`. Missing, `reflowable` or unexpected values stay false.
bool comicPrePaginatedLayout(Object? value) =>
    value is String && value.trim().toLowerCase() == 'pre-paginated';

/// Per-book comic/novel override stored next to the automatic detection result.
/// `auto` follows the heuristic, while `comic`/`novel` always win.
enum ComicModeOverride {
  auto('自动'),
  comic('漫画'),
  novel('小说');

  const ComicModeOverride(this.label);
  final String label;

  static ComicModeOverride parse(Object? value) => value is String
      ? ComicModeOverride.values.firstWhere(
          (mode) => mode.name == value,
          orElse: () => ComicModeOverride.auto,
        )
      : ComicModeOverride.auto;
}

/// Global threshold record and per-book override records stored in the
/// existing SharedPreferences backup/restore allowlist. Overrides use JSON
/// string values (`"comic"` / `"novel"`) like other book records.
const comicThresholdsPreferenceKey = 'comicDetectionThresholds.v1';
const comicModePreferencePrefix = 'comic_mode_';

String? comicModePreferenceKey(int bookId) => bookId > 0 && bookId <= 0x7fffffff
    ? '$comicModePreferencePrefix$bookId'
    : null;

String encodeComicModePreference(ComicModeOverride mode) =>
    jsonEncode(mode.name);

ComicModeOverride decodeComicModePreference(Object? value) {
  if (value is! String) return ComicModeOverride.auto;
  try {
    final decoded = jsonDecode(value);
    return decoded is String && decoded != ComicModeOverride.auto.name
        ? ComicModeOverride.parse(decoded)
        : ComicModeOverride.auto;
  } on FormatException {
    return ComicModeOverride.auto;
  }
}

/// Resolves the effective mode after applying [override] to [detection].
bool resolveComicMode({
  required ComicDetectionResult detection,
  ComicModeOverride override = ComicModeOverride.auto,
}) => switch (override) {
  ComicModeOverride.comic => true,
  ComicModeOverride.novel => false,
  ComicModeOverride.auto => detection.isComic,
};

/// Structured comic indicators derived from logical content units.
///
/// A unit is either a non-empty text paragraph or a standalone image paragraph.
/// Chapters are never used as a unit: one chapter may contain a whole volume of
/// images (for example a merged "illustrations" chapter).
@immutable
class ComicProfile {
  const ComicProfile({
    this.imagePages = 0,
    this.missingImages = 0,
    this.totalUnits = 0,
    this.bodyChars = 0,
    this.prePaginated = false,
    this.pageDirection,
  });

  /// Pure-image logical units.
  final int imagePages;

  /// Missing illustration markers still inform detection but have no image.
  final int missingImages;
  int get imageCount => imagePages - missingImages;

  /// All logical units: non-empty text paragraphs plus [imagePages].
  final int totalUnits;

  /// Non-whitespace characters in text paragraphs, image markers excluded.
  final int bodyChars;

  /// Strong OPF `rendition:layout=pre-paginated` signal.
  final bool prePaginated;

  /// Auxiliary OPF spine direction; it never crosses thresholds by itself.
  final ComicPageDirection? pageDirection;

  double get imageRatio => totalUnits <= 0 ? 0 : imagePages / totalUnits;

  double get averageCharsPerImage =>
      imagePages <= 0 ? double.infinity : bodyChars / imagePages;

  bool get isEmpty => totalUnits <= 0;

  /// Returns a copy that carries the layout signals persisted with the book.
  ComicProfile withSignals({
    required bool prePaginated,
    ComicPageDirection? pageDirection,
  }) => ComicProfile(
    imagePages: imagePages,
    missingImages: missingImages,
    totalUnits: totalUnits,
    bodyChars: bodyChars,
    prePaginated: prePaginated,
    pageDirection: pageDirection,
  );

  Map<String, Object?> toJson() => {
    'imagePages': imagePages,
    if (missingImages > 0) 'missingImages': missingImages,
    'totalUnits': totalUnits,
    'bodyChars': bodyChars,
    if (prePaginated) 'prePaginated': true,
    if (pageDirection != null) 'pageDirection': pageDirection!.name,
  };

  /// Missing fields default to zero/false so older or partial records load.
  factory ComicProfile.fromJson(Object? value) {
    if (value is! Map) return const ComicProfile();
    int count(String key) {
      final raw = value[key];
      return raw is int && raw >= 0 ? raw : 0;
    }

    final imagePages = count('imagePages');
    return ComicProfile(
      imagePages: imagePages,
      missingImages: math.min(imagePages, count('missingImages')),
      totalUnits: math.max(count('totalUnits'), imagePages),
      bodyChars: count('bodyChars'),
      prePaginated: value['prePaginated'] == true,
      pageDirection: ComicPageDirection.parse(value['pageDirection']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ComicProfile &&
      other.imagePages == imagePages &&
      other.missingImages == missingImages &&
      other.totalUnits == totalUnits &&
      other.bodyChars == bodyChars &&
      other.prePaginated == prePaginated &&
      other.pageDirection == pageDirection;

  @override
  int get hashCode => Object.hash(
    imagePages,
    missingImages,
    totalUnits,
    bodyChars,
    prePaginated,
    pageDirection,
  );

  @override
  String toString() =>
      'ComicProfile(imagePages: $imagePages, totalUnits: $totalUnits, '
      'bodyChars: $bodyChars, prePaginated: $prePaginated, '
      'pageDirection: ${pageDirection?.name})';
}

const _missingIllustrationPlaceholder = '[插图]';
const _illustrationMarker = '<!--image-->';

// Matches the ECMAScript `\s` set plus the full-width spaces, without
// allocating a stripped copy of every paragraph during import or scans.
bool _isWhitespace(int unit) =>
    unit == 0x20 ||
    unit == 0x09 ||
    unit == 0x0A ||
    unit == 0x0B ||
    unit == 0x0C ||
    unit == 0x0D ||
    (unit >= 0x2000 && unit <= 0x200A) ||
    unit == 0xA0 ||
    unit == 0x1680 ||
    unit == 0x2028 ||
    unit == 0x2029 ||
    unit == 0x202F ||
    unit == 0x205F ||
    unit == 0x3000 ||
    unit == 0xFEFF;

int _nonWhitespaceChars(String text) {
  var count = 0;
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit >= 0xD800 && unit <= 0xDBFF && i + 1 < text.length) {
      final next = text.codeUnitAt(i + 1);
      if (next >= 0xDC00 && next <= 0xDFFF) i++;
    }
    if (!_isWhitespace(unit)) count++;
  }
  return count;
}

/// Incrementally counts logical units per chapter body so callers can stream
/// large books without holding every chapter in memory at once.
class ComicProfileBuilder {
  int _imagePages = 0;
  int _missingImages = 0;
  int _textUnits = 0;
  int _bodyChars = 0;

  /// Adds one stored chapter body. [body] may be encoded rich text or legacy
  /// plain text. A malformed body is ignored so one damaged chapter cannot
  /// fail or clear the rest of the book.
  void addBody(String body) {
    addBodyChecked(body);
  }

  /// Like [addBody], but reports whether [body] decoded cleanly. Scans use the
  /// result to keep damaged or partial books out of the persistent cache.
  bool addBodyChecked(String body) {
    final List<String> paragraphs;
    try {
      paragraphs = ReaderRichBody.decode(body).paragraphs;
    } catch (_) {
      return false;
    }
    addParagraphs(paragraphs);
    return true;
  }

  void addParagraphs(List<String> paragraphs) {
    for (final paragraph in paragraphs) {
      final text = paragraph.trim();
      if (text.isEmpty) continue;
      if (text == _missingIllustrationPlaceholder) {
        _missingImages++;
        _imagePages++;
        continue;
      }
      if (text.startsWith(_illustrationMarker) &&
          readerIllustrationUrl(text) != null) {
        _imagePages++;
        continue;
      }
      _textUnits++;
      _bodyChars += _nonWhitespaceChars(text);
    }
  }

  ComicProfile build({
    bool prePaginated = false,
    ComicPageDirection? pageDirection,
  }) => ComicProfile(
    imagePages: _imagePages,
    missingImages: _missingImages,
    totalUnits: _imagePages + _textUnits,
    bodyChars: _bodyChars,
    prePaginated: prePaginated,
    pageDirection: pageDirection,
  );
}

/// Aggregates logical content units across chapter bodies.
ComicProfile analyzeComicBodies(
  Iterable<String> bodies, {
  bool prePaginated = false,
  ComicPageDirection? pageDirection,
}) {
  final builder = ComicProfileBuilder();
  for (final body in bodies) {
    builder.addBody(body);
  }
  return builder.build(
    prePaginated: prePaginated,
    pageDirection: pageDirection,
  );
}

/// Global thresholds used by the heuristic comic classifier.
@immutable
class ComicDetectionThresholds {
  const ComicDetectionThresholds({
    this.minImageRatio = defaultMinImageRatio,
    this.minImagePages = defaultMinImagePages,
    this.maxCharsPerImage = defaultMaxCharsPerImage,
  });

  static const defaultMinImageRatio = 0.75;
  static const defaultMinImagePages = 20;
  static const defaultMaxCharsPerImage = 25;

  /// Inclusive configurable limits. Only [minImageRatio] is exposed as a ratio
  /// preference; the other bounds keep imported values sane.
  static const minImageRatioLimit = 0.50;
  static const maxImageRatioLimit = 0.95;
  static const minImagePagesLimit = 1;
  static const maxImagePagesLimit = 1000;
  static const minCharsPerImageLimit = 0;
  static const maxCharsPerImageLimit = 500;

  final double minImageRatio;
  final int minImagePages;
  final int maxCharsPerImage;

  /// Clamps every value into its supported range; non-finite ratios fall back
  /// to the default instead of poisoning comparisons.
  ComicDetectionThresholds get clamped => ComicDetectionThresholds(
    minImageRatio: minImageRatio.isFinite
        ? math
              .min(
                math.max(minImageRatio, minImageRatioLimit),
                maxImageRatioLimit,
              )
              .toDouble()
        : defaultMinImageRatio,
    minImagePages: math.min(
      math.max(minImagePages, minImagePagesLimit),
      maxImagePagesLimit,
    ),
    maxCharsPerImage: math.min(
      math.max(maxCharsPerImage, minCharsPerImageLimit),
      maxCharsPerImageLimit,
    ),
  );

  bool get isValid =>
      minImageRatio.isFinite &&
      minImageRatio >= minImageRatioLimit &&
      minImageRatio <= maxImageRatioLimit &&
      minImagePages >= minImagePagesLimit &&
      minImagePages <= maxImagePagesLimit &&
      maxCharsPerImage >= minCharsPerImageLimit &&
      maxCharsPerImage <= maxCharsPerImageLimit;

  Map<String, Object> toJson() => {
    'minImageRatio': minImageRatio,
    'minImagePages': minImagePages,
    'maxCharsPerImage': maxCharsPerImage,
  };

  /// Tolerant decode: missing, malformed or out-of-range fields fall back to
  /// defaults/clamped values so older preference records stay readable.
  factory ComicDetectionThresholds.fromJson(Object? value) {
    if (value is! Map) return const ComicDetectionThresholds();
    final rawRatio = value['minImageRatio'];
    final rawPages = value['minImagePages'];
    final rawChars = value['maxCharsPerImage'];
    final ratio = rawRatio is num && rawRatio.isFinite
        ? rawRatio.toDouble()
        : defaultMinImageRatio;
    final pages = rawPages is num && rawPages.isFinite
        ? rawPages.round()
        : defaultMinImagePages;
    final chars = rawChars is num && rawChars.isFinite
        ? rawChars.round()
        : defaultMaxCharsPerImage;
    return ComicDetectionThresholds(
      minImageRatio: ratio,
      minImagePages: pages,
      maxCharsPerImage: chars,
    ).clamped;
  }

  String encode() => jsonEncode(toJson());

  static ComicDetectionThresholds decode(String? value) {
    if (value == null) return const ComicDetectionThresholds();
    try {
      return ComicDetectionThresholds.fromJson(jsonDecode(value));
    } on FormatException {
      return const ComicDetectionThresholds();
    }
  }

  /// Strict decode for backup validation: malformed, non-numeric or
  /// out-of-range fields are rejected instead of silently clamped. Missing
  /// fields still mean defaults for forward compatibility.
  static ComicDetectionThresholds? tryParse(String? value) {
    if (value == null || value.length > 4096) return null;
    try {
      final raw = jsonDecode(value);
      if (raw is! Map || raw.length > 8) return null;
      var ratio = defaultMinImageRatio;
      var pages = defaultMinImagePages;
      var chars = defaultMaxCharsPerImage;
      if (raw.containsKey('minImageRatio')) {
        final v = raw['minImageRatio'];
        if (v is! num || !v.isFinite) return null;
        ratio = v.toDouble();
      }
      if (raw.containsKey('minImagePages')) {
        final v = raw['minImagePages'];
        if (v is! int) return null;
        pages = v;
      }
      if (raw.containsKey('maxCharsPerImage')) {
        final v = raw['maxCharsPerImage'];
        if (v is! int) return null;
        chars = v;
      }
      final thresholds = ComicDetectionThresholds(
        minImageRatio: ratio,
        minImagePages: pages,
        maxCharsPerImage: chars,
      );
      return thresholds.isValid ? thresholds : null;
    } on FormatException {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is ComicDetectionThresholds &&
      other.minImageRatio == minImageRatio &&
      other.minImagePages == minImagePages &&
      other.maxCharsPerImage == maxCharsPerImage;

  @override
  int get hashCode =>
      Object.hash(minImageRatio, minImagePages, maxCharsPerImage);

  @override
  String toString() =>
      'ComicDetectionThresholds(minImageRatio: $minImageRatio, '
      'minImagePages: $minImagePages, maxCharsPerImage: $maxCharsPerImage)';
}

/// Why a profile was or was not classified as a comic.
enum ComicDetectionReason {
  prePaginated('固定版式', '原书声明 rendition:layout=pre-paginated'),
  imageRatio('纯图占比达标', '纯图片内容单元占比达到阈值'),
  imagePages('图片页数量达标', '纯图片内容单元数量达到阈值'),
  charsPerImage('文字量低', '平均每张图片的正文文字不超过阈值'),
  fewImagePages('图片页数量不足', '纯图片内容单元数量低于阈值'),
  lowImageRatio('纯图占比不足', '纯图片内容单元占比低于阈值'),
  highCharsPerImage('文字量偏高', '平均每张图片的正文文字超过阈值'),
  empty('没有可判定内容', '没有可统计的非空内容单元');

  const ComicDetectionReason(this.label, this.description);
  final String label;
  final String description;
}

/// Heuristic classification result with human-readable reasons.
@immutable
class ComicDetectionResult {
  const ComicDetectionResult({
    required this.profile,
    required this.isComic,
    this.reasons = const [],
    this.missed = const [],
  });

  final ComicProfile profile;
  final bool isComic;

  /// Conditions that were satisfied (or the strong layout signal).
  final List<ComicDetectionReason> reasons;

  /// Heuristic conditions that were not met when [isComic] is false.
  final List<ComicDetectionReason> missed;

  String get summary => isComic
      ? '已识别为漫画：${reasons.map((r) => r.label).join('、')}'
      : '未识别为漫画：${missed.map((r) => r.label).join('、')}';
}

/// Classifies [profile] using the fixed-layout strong signal first and then
/// the three heuristic thresholds. `page-progression-direction` stays
/// informational and never flips a novel into a comic by itself.
ComicDetectionResult detectComic(
  ComicProfile profile, {
  ComicDetectionThresholds thresholds = const ComicDetectionThresholds(),
}) {
  final limits = thresholds.clamped;
  if (profile.prePaginated) {
    return ComicDetectionResult(
      profile: profile,
      isComic: true,
      reasons: const [ComicDetectionReason.prePaginated],
    );
  }
  if (profile.totalUnits <= 0) {
    return ComicDetectionResult(
      profile: profile,
      isComic: false,
      missed: const [ComicDetectionReason.empty],
    );
  }
  final matched = <ComicDetectionReason>[];
  final missed = <ComicDetectionReason>[];
  if (profile.imageRatio >= limits.minImageRatio) {
    matched.add(ComicDetectionReason.imageRatio);
  } else {
    missed.add(ComicDetectionReason.lowImageRatio);
  }
  if (profile.imagePages >= limits.minImagePages) {
    matched.add(ComicDetectionReason.imagePages);
  } else {
    missed.add(ComicDetectionReason.fewImagePages);
  }
  if (profile.averageCharsPerImage <= limits.maxCharsPerImage) {
    matched.add(ComicDetectionReason.charsPerImage);
  } else {
    missed.add(ComicDetectionReason.highCharsPerImage);
  }
  return ComicDetectionResult(
    profile: profile,
    isComic: missed.isEmpty,
    reasons: List.unmodifiable(matched),
    missed: List.unmodifiable(missed),
  );
}
