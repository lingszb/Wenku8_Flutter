import 'dart:convert';

/// Featured shelf limits never limit the collection or remove books from it.
class BookShelfPreferences {
  const BookShelfPreferences.defaults()
    : minimumBooks = 1,
      maximumBooks = 10,
      repeatFill = true,
      useAvailableCount = false;

  factory BookShelfPreferences({
    int minimumBooks = 1,
    int maximumBooks = 10,
    bool repeatFill = true,
    bool useAvailableCount = false,
  }) {
    if (!_validCount(minimumBooks) || !_validCount(maximumBooks)) {
      throw const FormatException('立体书架数量须为 1–100 本');
    }
    return BookShelfPreferences._(
      minimumBooks,
      maximumBooks,
      repeatFill,
      useAvailableCount,
    );
  }

  const BookShelfPreferences._(
    this.minimumBooks,
    this.maximumBooks,
    this.repeatFill,
    this.useAvailableCount,
  );

  static const maximum = 100;
  final int minimumBooks;
  final int maximumBooks;
  final bool repeatFill;
  final bool useAvailableCount;

  bool get shouldRepeatFill => !useAvailableCount && repeatFill;

  int featuredCount(int available) {
    if (useAvailableCount) return available;
    return available < minimumBooks ? 0 : available.clamp(0, maximumBooks);
  }

  BookShelfPreferences copyWith({
    int? minimumBooks,
    int? maximumBooks,
    bool? repeatFill,
    bool? useAvailableCount,
  }) => BookShelfPreferences(
    minimumBooks: minimumBooks ?? this.minimumBooks,
    maximumBooks: maximumBooks ?? this.maximumBooks,
    repeatFill: repeatFill ?? this.repeatFill,
    useAvailableCount: useAvailableCount ?? this.useAvailableCount,
  );

  Map<String, Object> toJson() => {
    'minimumBooks': minimumBooks,
    'maximumBooks': maximumBooks,
    'repeatFill': repeatFill,
    if (useAvailableCount) 'useAvailableCount': true,
  };

  String get record => jsonEncode(toJson());

  static bool _validCount(Object? value) =>
      value is int && value >= 1 && value <= maximum;

  static BookShelfPreferences? tryParse(Object? value) {
    if (value is String) {
      try {
        value = jsonDecode(value);
      } on FormatException {
        return null;
      }
    }
    if (value is! Map ||
        !_validCount(value['minimumBooks']) ||
        !_validCount(value['maximumBooks']) ||
        (value.containsKey('repeatFill') && value['repeatFill'] is! bool) ||
        (value.containsKey('useAvailableCount') &&
            value['useAvailableCount'] is! bool)) {
      return null;
    }
    return BookShelfPreferences._(
      value['minimumBooks'] as int,
      value['maximumBooks'] as int,
      value['repeatFill'] as bool? ?? true,
      value['useAvailableCount'] as bool? ?? false,
    );
  }

  static BookShelfPreferences parseOrDefault(Object? value) =>
      tryParse(value) ?? const BookShelfPreferences.defaults();

  @override
  bool operator ==(Object other) =>
      other is BookShelfPreferences &&
      minimumBooks == other.minimumBooks &&
      maximumBooks == other.maximumBooks &&
      repeatFill == other.repeatFill &&
      useAvailableCount == other.useAvailableCount;

  @override
  int get hashCode =>
      Object.hash(minimumBooks, maximumBooks, repeatFill, useAvailableCount);
}
