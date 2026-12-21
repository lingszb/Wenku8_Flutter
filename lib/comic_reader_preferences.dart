import 'dart:convert';

import 'package:flutter/foundation.dart' show immutable;

/// Page-turn direction of the comic reader.
enum ComicReadingMode {
  rtl('从右向左'),
  ltr('从左向右'),
  verticalScroll('上下连续');

  const ComicReadingMode(this.label);
  final String label;

  static ComicReadingMode? parse(Object? value) {
    if (value is! String) return null;
    for (final mode in values) {
      if (mode.name == value) return mode;
    }
    return null;
  }
}

/// Canvas color behind comic pages. [system] follows the app theme.
enum ComicBackgroundColor {
  black('纯黑'),
  darkGray('深灰'),
  milk('米白'),
  system('跟随主题');

  const ComicBackgroundColor(this.label);
  final String label;

  static ComicBackgroundColor? parse(Object? value) {
    if (value is! String) return null;
    for (final color in values) {
      if (color.name == value) return color;
    }
    return null;
  }
}

/// How a comic page is fitted into the viewport.
enum ComicImageFit {
  contain('适应屏幕'),
  fitWidth('适应宽度');

  const ComicImageFit(this.label);
  final String label;

  static ComicImageFit? parse(Object? value) {
    if (value is! String) return null;
    for (final fit in values) {
      if (fit.name == value) return fit;
    }
    return null;
  }
}

const comicReaderPreferencesKey = 'comicReaderPreferences.v1';

/// Device-wide comic reading preferences. Missing, malformed or unknown
/// fields always fall back to the defaults, so older or partial records stay
/// readable.
@immutable
class ComicReaderPreferences {
  const ComicReaderPreferences({
    this.mode = ComicReadingMode.rtl,
    this.backgroundColor = ComicBackgroundColor.black,
    this.imageFit = ComicImageFit.contain,
    this.invertTapZones = false,
  });

  final ComicReadingMode mode;
  final ComicBackgroundColor backgroundColor;
  final ComicImageFit imageFit;
  final bool invertTapZones;

  ComicReaderPreferences copyWith({
    ComicReadingMode? mode,
    ComicBackgroundColor? backgroundColor,
    ComicImageFit? imageFit,
    bool? invertTapZones,
  }) => ComicReaderPreferences(
    mode: mode ?? this.mode,
    backgroundColor: backgroundColor ?? this.backgroundColor,
    imageFit: imageFit ?? this.imageFit,
    invertTapZones: invertTapZones ?? this.invertTapZones,
  );

  Map<String, Object> toJson() => {
    'mode': mode.name,
    'backgroundColor': backgroundColor.name,
    'imageFit': imageFit.name,
    'invertTapZones': invertTapZones,
  };

  factory ComicReaderPreferences.fromJson(Object? value) {
    if (value is! Map) return const ComicReaderPreferences();
    return ComicReaderPreferences(
      mode: ComicReadingMode.parse(value['mode']) ?? ComicReadingMode.rtl,
      backgroundColor:
          ComicBackgroundColor.parse(value['backgroundColor']) ??
          ComicBackgroundColor.black,
      imageFit: ComicImageFit.parse(value['imageFit']) ?? ComicImageFit.contain,
      invertTapZones: value['invertTapZones'] == true,
    );
  }

  String encode() => jsonEncode(toJson());

  static ComicReaderPreferences decode(String? value) {
    if (value == null || value.isEmpty) return const ComicReaderPreferences();
    try {
      return ComicReaderPreferences.fromJson(jsonDecode(value));
    } on FormatException {
      return const ComicReaderPreferences();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is ComicReaderPreferences &&
      other.mode == mode &&
      other.backgroundColor == backgroundColor &&
      other.imageFit == imageFit &&
      other.invertTapZones == invertTapZones;

  @override
  int get hashCode =>
      Object.hash(mode, backgroundColor, imageFit, invertTapZones);

  @override
  String toString() =>
      'ComicReaderPreferences(mode: ${mode.name}, '
      'backgroundColor: ${backgroundColor.name}, imageFit: ${imageFit.name}, '
      'invertTapZones: $invertTapZones)';
}
