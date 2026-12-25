import 'dart:convert';

import 'package:flutter/foundation.dart' show immutable;

import 'reader_preferences.dart' show ReaderPageEffect, ReaderPageSpeed;

export 'reader_preferences.dart' show ReaderPageEffect, ReaderPageSpeed;

/// Page-turn effects offered to comic paged reading. The novel reader's
/// paragraph-staggered motion has no comic equivalent and falls back to slide.
const comicPageEffects = <ReaderPageEffect>[
  ReaderPageEffect.none,
  ReaderPageEffect.slide,
  ReaderPageEffect.cover,
  ReaderPageEffect.paper,
  ReaderPageEffect.fade,
];

ReaderPageEffect _comicPageEffectFromJson(Object? value) {
  if (value is String) {
    for (final effect in comicPageEffects) {
      if (effect.name == value) return effect;
    }
  }
  return ReaderPageEffect.slide;
}

ReaderPageSpeed _comicPageSpeedFromJson(Object? value) {
  if (value is String) {
    for (final speed in ReaderPageSpeed.values) {
      if (speed.name == value) return speed;
    }
  }
  return ReaderPageSpeed.normal;
}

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

/// How a wide two-page spread is presented in paged modes. The original
/// bytes are never re-encoded; split halves are pure viewport clips.
enum ComicSpreadMode {
  fit('完整缩放'),
  splitRtl('右→左拆分'),
  splitLtr('左→右拆分');

  const ComicSpreadMode(this.label);
  final String label;

  static ComicSpreadMode? parse(Object? value) {
    if (value is! String) return null;
    for (final mode in values) {
      if (mode.name == value) return mode;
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
    this.spreadMode = ComicSpreadMode.fit,
    this.cropBorders = false,
    this.loupeEnabled = true,
    this.pageEffect = ReaderPageEffect.slide,
    this.pageSpeed = ReaderPageSpeed.normal,
  });

  final ComicReadingMode mode;
  final ComicBackgroundColor backgroundColor;
  final ComicImageFit imageFit;
  final bool invertTapZones;
  final ComicSpreadMode spreadMode;
  final bool cropBorders;
  final bool loupeEnabled;
  final ReaderPageEffect pageEffect;
  final ReaderPageSpeed pageSpeed;

  /// Effect actually used for comic paging. Staggered paragraph motion is a
  /// novel-reader effect; persisted or constructed values fall back to slide.
  ReaderPageEffect get effectivePageEffect =>
      pageEffect == ReaderPageEffect.staggered
      ? ReaderPageEffect.slide
      : pageEffect;

  ComicReaderPreferences copyWith({
    ComicReadingMode? mode,
    ComicBackgroundColor? backgroundColor,
    ComicImageFit? imageFit,
    bool? invertTapZones,
    ComicSpreadMode? spreadMode,
    bool? cropBorders,
    bool? loupeEnabled,
    ReaderPageEffect? pageEffect,
    ReaderPageSpeed? pageSpeed,
  }) => ComicReaderPreferences(
    mode: mode ?? this.mode,
    backgroundColor: backgroundColor ?? this.backgroundColor,
    imageFit: imageFit ?? this.imageFit,
    invertTapZones: invertTapZones ?? this.invertTapZones,
    spreadMode: spreadMode ?? this.spreadMode,
    cropBorders: cropBorders ?? this.cropBorders,
    loupeEnabled: loupeEnabled ?? this.loupeEnabled,
    pageEffect: pageEffect ?? this.pageEffect,
    pageSpeed: pageSpeed ?? this.pageSpeed,
  );

  Map<String, Object> toJson() => {
    'mode': mode.name,
    'backgroundColor': backgroundColor.name,
    'imageFit': imageFit.name,
    'invertTapZones': invertTapZones,
    'spreadMode': spreadMode.name,
    'cropBorders': cropBorders,
    'loupeEnabled': loupeEnabled,
    'pageEffect': pageEffect.name,
    'pageSpeed': pageSpeed.name,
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
      spreadMode:
          ComicSpreadMode.parse(value['spreadMode']) ?? ComicSpreadMode.fit,
      cropBorders: value['cropBorders'] == true,
      loupeEnabled: value['loupeEnabled'] != false,
      pageEffect: _comicPageEffectFromJson(value['pageEffect']),
      pageSpeed: _comicPageSpeedFromJson(value['pageSpeed']),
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
      other.invertTapZones == invertTapZones &&
      other.spreadMode == spreadMode &&
      other.cropBorders == cropBorders &&
      other.loupeEnabled == loupeEnabled &&
      other.pageEffect == pageEffect &&
      other.pageSpeed == pageSpeed;

  @override
  int get hashCode => Object.hash(
    mode,
    backgroundColor,
    imageFit,
    invertTapZones,
    spreadMode,
    cropBorders,
    loupeEnabled,
    pageEffect,
    pageSpeed,
  );

  @override
  String toString() =>
      'ComicReaderPreferences(mode: ${mode.name}, '
      'backgroundColor: ${backgroundColor.name}, imageFit: ${imageFit.name}, '
      'invertTapZones: $invertTapZones, spreadMode: ${spreadMode.name}, '
      'cropBorders: $cropBorders, loupeEnabled: $loupeEnabled, '
      'pageEffect: ${pageEffect.name}, pageSpeed: ${pageSpeed.name})';
}
