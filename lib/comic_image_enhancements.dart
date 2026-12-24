import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'comic_reader_preferences.dart';

// Limit decoded RGBA storage per page to roughly 32 MiB. Keep two physical
// screen widths for zoom, accounting for the visible fraction of a spread.
int? comicDecodeWidth(
  Size size,
  double physicalWidth, {
  double fraction = 1,
  bool detail = true,
}) {
  if (size.width <= 0 || size.height <= 0 || physicalWidth <= 0) return null;
  final pixelLimit = math.sqrt(8 * 1024 * 1024 * size.width / size.height);
  final target = math.max(
    1,
    math.min(pixelLimit, (detail ? 2 : 1) * physicalWidth / fraction).floor(),
  );
  return target < size.width ? target : null;
}

/// Minimum aspect ratio (width / height) for a page to be treated as a
/// two-page wide spread. Slightly wide rectangles are not split.
const double comicWideSpreadAspectThreshold = 1.15;

/// Whether [size] is a wide two-page spread.
bool isComicWideSpread(Size size) =>
    size.height > 0 &&
    size.width > size.height * comicWideSpreadAspectThreshold;

/// Which part of a comic image one paged display slot shows.
enum ComicSpreadHalf { full, right, left }

/// One virtual display slot in a paged comic view. [pageIndex] is always the
/// original page index; split halves never create new progress or bookmark
/// coordinates.
typedef ComicDisplaySlot = ({int pageIndex, ComicSpreadHalf half});

/// Virtual display slots for [pageCount] pages. Only pages with a known wide
/// spread size are split. Split halves keep the original [pageIndex] and put
/// the first half first: RTL reads right then left, LTR reads left then right.
List<ComicDisplaySlot> comicDisplaySlots({
  required int pageCount,
  required Map<int, Size> pageSizes,
  required ComicSpreadMode mode,
}) {
  final slots = <ComicDisplaySlot>[];
  final splitRtl = mode == ComicSpreadMode.splitRtl;
  final splitLtr = mode == ComicSpreadMode.splitLtr;
  for (var index = 0; index < pageCount; index++) {
    final size = pageSizes[index];
    if ((splitRtl || splitLtr) && size != null && isComicWideSpread(size)) {
      slots.add((
        pageIndex: index,
        half: splitRtl ? ComicSpreadHalf.right : ComicSpreadHalf.left,
      ));
      slots.add((
        pageIndex: index,
        half: splitRtl ? ComicSpreadHalf.left : ComicSpreadHalf.right,
      ));
    } else {
      slots.add((pageIndex: index, half: ComicSpreadHalf.full));
    }
  }
  return slots;
}

/// Index of the first slot showing [pageIndex] in [slots].
int comicSlotForPage(
  List<ComicDisplaySlot> slots,
  int pageIndex, {
  int fallback = 0,
}) {
  if (slots.isEmpty) return 0;
  for (var i = 0; i < slots.length; i++) {
    if (slots[i].pageIndex == pageIndex) return i;
  }
  return fallback.clamp(0, slots.length - 1);
}

/// Normalized source rect shown by [half].
Rect comicSpreadHalfRect(ComicSpreadHalf half) => switch (half) {
  ComicSpreadHalf.full => const Rect.fromLTWH(0, 0, 1, 1),
  ComicSpreadHalf.right => const Rect.fromLTWH(0.5, 0, 0.5, 1),
  ComicSpreadHalf.left => const Rect.fromLTWH(0, 0, 0.5, 1),
};

/// Intersects two normalized (0..1) rects, falling back to [a] when the
/// intersection is empty.
Rect intersectNormalizedRects(Rect a, Rect b) {
  final left = math.max(a.left, b.left);
  final top = math.max(a.top, b.top);
  final right = math.min(a.right, b.right);
  final bottom = math.min(a.bottom, b.bottom);
  if (right <= left || bottom <= top) return a;
  return Rect.fromLTRB(left, top, right, bottom);
}

// ---- Border cropping -------------------------------------------------------

/// Maximum fraction a single edge may be cropped.
const double comicCropMaxEdgeFraction = 0.18;

/// Minimum fraction of width and height that must remain after cropping.
const double comicCropMinRemainingFraction = 0.60;

/// Fraction of pixels in a border line allowed to deviate from the margin
/// tone (white or black).
const double comicCropNoiseTolerance = 0.01;

/// Target width used when decoding encoded bytes for border detection.
const int comicCropDecodeWidth = 160;

const Rect _fullRect = Rect.fromLTWH(0, 0, 1, 1);

/// Returns the normalized content rect (0..1) of RGBA [rgba] pixels after
/// trimming contiguous pure white (RGB >= 238) or pure black (RGB <= 18)
/// margins with an alpha of at least 128. A line is a margin when the matching
/// tone covers all but [comicCropNoiseTolerance] of its pixels. Each edge is
/// capped at [comicCropMaxEdgeFraction] and the remaining area never drops
/// below [comicCropMinRemainingFraction], so all-white, all-black and narrow
/// pages fail safely. Invalid input returns the full rect.
Rect detectComicContentRect(Uint8List rgba, int width, int height) {
  if (width < 2 || height < 2) return _fullRect;
  if (rgba.length < width * height * 4) return _fullRect;

  bool isOpaque(int offset) => rgba[offset + 3] >= 128;
  bool isWhite(int offset) =>
      isOpaque(offset) &&
      rgba[offset] >= 238 &&
      rgba[offset + 1] >= 238 &&
      rgba[offset + 2] >= 238;
  bool isBlack(int offset) =>
      isOpaque(offset) &&
      rgba[offset] <= 18 &&
      rgba[offset + 1] <= 18 &&
      rgba[offset + 2] <= 18;

  bool rowIsMargin(int y) {
    var white = 0;
    var black = 0;
    final rowOffset = y * width * 4;
    for (var x = 0; x < width; x++) {
      final o = rowOffset + x * 4;
      if (isWhite(o)) {
        white++;
      } else if (isBlack(o)) {
        black++;
      }
    }
    final allowed = (width * comicCropNoiseTolerance).floor();
    return white >= width - allowed || black >= width - allowed;
  }

  bool columnIsMargin(int x) {
    var white = 0;
    var black = 0;
    for (var y = 0; y < height; y++) {
      final o = (y * width + x) * 4;
      if (isWhite(o)) {
        white++;
      } else if (isBlack(o)) {
        black++;
      }
    }
    final allowed = (height * comicCropNoiseTolerance).floor();
    return white >= height - allowed || black >= height - allowed;
  }

  var top = 0;
  while (top < height && rowIsMargin(top)) {
    top++;
  }
  var bottom = height - 1;
  while (bottom >= top && rowIsMargin(bottom)) {
    bottom--;
  }
  var left = 0;
  while (left < width && columnIsMargin(left)) {
    left++;
  }
  var right = width - 1;
  while (right >= left && columnIsMargin(right)) {
    right--;
  }

  // A fully uniform image has no content to keep.
  if (top > bottom || left > right) return _fullRect;
  final topTrim = top;
  final bottomTrim = height - 1 - bottom;
  final leftTrim = left;
  final rightTrim = width - 1 - right;
  if (topTrim == 0 && bottomTrim == 0 && leftTrim == 0 && rightTrim == 0) {
    return _fullRect;
  }

  final maxTrimX = (width * comicCropMaxEdgeFraction).floor();
  final maxTrimY = (height * comicCropMaxEdgeFraction).floor();
  var l = math.min(leftTrim, maxTrimX);
  var r = math.min(rightTrim, maxTrimX);
  var t = math.min(topTrim, maxTrimY);
  var b = math.min(bottomTrim, maxTrimY);

  final minWidth = width * comicCropMinRemainingFraction;
  final keepX = width - l - r;
  if (keepX < minWidth) {
    final excess = (minWidth - keepX).ceil();
    final trimL = (excess + 1) ~/ 2;
    final trimR = excess - trimL;
    l = math.max(0, l - trimL);
    r = math.max(0, r - trimR);
  }
  final minHeight = height * comicCropMinRemainingFraction;
  final keepY = height - t - b;
  if (keepY < minHeight) {
    final excess = (minHeight - keepY).ceil();
    final trimT = (excess + 1) ~/ 2;
    final trimB = excess - trimT;
    t = math.max(0, t - trimT);
    b = math.max(0, b - trimB);
  }
  if (l == 0 && r == 0 && t == 0 && b == 0) return _fullRect;
  return Rect.fromLTRB(
    l / width,
    t / height,
    (width - r) / width,
    (height - b) / height,
  );
}

/// Decodes [encodedBytes] downsampled to [comicCropDecodeWidth] and detects
/// the content rect. Never throws: failures return the full rect.
Future<Rect> detectComicContentRectFromBytes(Uint8List encodedBytes) async {
  ui.Codec? codec;
  ui.Image? image;
  try {
    codec = await ui.instantiateImageCodec(
      encodedBytes,
      targetWidth: comicCropDecodeWidth,
    );
    final frame = await codec.getNextFrame();
    image = frame.image;
    final width = image.width;
    final height = image.height;
    if (width < 2 || height < 2) return _fullRect;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return _fullRect;
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    return detectComicContentRect(bytes, width, height);
  } catch (_) {
    return _fullRect;
  } finally {
    image?.dispose();
    codec?.dispose();
  }
}

/// Decodes only the header of [encodedBytes] to get its pixel size. Returns
/// null on invalid or unreadable data.
Future<Size?> decodeComicImageSize(Uint8List encodedBytes) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(encodedBytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    if (descriptor.width <= 0 || descriptor.height <= 0) return null;
    return Size(descriptor.width.toDouble(), descriptor.height.toDouble());
  } catch (_) {
    return null;
  } finally {
    descriptor?.dispose();
    buffer?.dispose();
  }
}

/// Bounded LRU cache of normalized content rects keyed by page URL. Stores
/// only small rects, never pixel data.
class ComicCropCache {
  ComicCropCache({this.maxEntries = 256});

  final int maxEntries;
  final _entries = <String, Rect>{};
  final _pending = <String, Future<Rect>>{};

  int get length => _entries.length;

  /// Cached rect for [url] without starting detection.
  Rect? peek(String url) => _entries[url];

  void put(String url, Rect rect) {
    if (maxEntries <= 0) return;
    _entries.remove(url);
    _entries[url] = rect;
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  /// Cached rect for [url], or runs [detector] once per URL and dedupes
  /// concurrent callers. The result, including the full rect, is cached.
  Future<Rect> resolve(String url, Future<Rect> Function() detector) {
    final cached = _entries[url];
    if (cached != null) {
      // Refresh recency for the LRU order.
      put(url, cached);
      return Future.value(cached);
    }
    final existing = _pending[url];
    if (existing != null) return existing;
    final future = detector()
        .then((rect) {
          put(url, rect);
          return rect;
        })
        .whenComplete(() {
          _pending.remove(url);
        });
    _pending[url] = future;
    return future;
  }

  void clear() {
    _entries.clear();
    _pending.clear();
  }
}

/// Shared crop cache used by the comic reader view.
final ComicCropCache comicCropCache = ComicCropCache();

// ---- Display geometry ------------------------------------------------------

/// Layout of one comic page inside its surface box. All rects use box
/// coordinates (pixels).
@immutable
class ComicPageGeometry {
  const ComicPageGeometry({
    required this.sourceRect,
    required this.displayRect,
    required this.imageRect,
  });

  /// Normalized (0..1) portion of the source image that is visible.
  final Rect sourceRect;

  /// Where [sourceRect] is drawn inside the box.
  final Rect displayRect;

  /// Where the whole source image would be drawn at the same scale; its
  /// top-left usually lies outside [displayRect] when cropped.
  final Rect imageRect;
}

/// Computes the box layout for a page given its intrinsic [imageSize], the
/// surface [boxSize], the fit preference, an optional normalized [crop] and
/// the spread [half]. The original image bytes are never modified.
ComicPageGeometry comicPageGeometry({
  required Size imageSize,
  required Size boxSize,
  required ComicImageFit fit,
  required bool naturalSize,
  Rect crop = _fullRect,
  ComicSpreadHalf half = ComicSpreadHalf.full,
}) {
  if (imageSize.width <= 0 ||
      imageSize.height <= 0 ||
      boxSize.width <= 0 ||
      boxSize.height <= 0) {
    return ComicPageGeometry(
      sourceRect: _fullRect,
      displayRect: Offset.zero & boxSize,
      imageRect: Offset.zero & boxSize,
    );
  }
  var source = intersectNormalizedRects(crop, _fullRect);
  if (half != ComicSpreadHalf.full) {
    source = intersectNormalizedRects(source, comicSpreadHalfRect(half));
  }
  final sourceWidth = imageSize.width * source.width;
  final sourceHeight = imageSize.height * source.height;
  final double scale;
  if (naturalSize) {
    scale = boxSize.width / sourceWidth;
  } else if (fit == ComicImageFit.contain) {
    scale = math.min(
      boxSize.width / sourceWidth,
      boxSize.height / sourceHeight,
    );
  } else {
    scale = boxSize.width / sourceWidth;
  }
  final displayWidth = sourceWidth * scale;
  final displayHeight = sourceHeight * scale;
  final displayLeft = (boxSize.width - displayWidth) / 2;
  final displayTop = (boxSize.height - displayHeight) / 2;
  final displayRect = Rect.fromLTWH(
    displayLeft,
    displayTop,
    displayWidth,
    displayHeight,
  );
  final fullWidth = imageSize.width * scale;
  final fullHeight = imageSize.height * scale;
  final imageRect = Rect.fromLTWH(
    displayLeft - source.left * fullWidth,
    displayTop - source.top * fullHeight,
    fullWidth,
    fullHeight,
  );
  return ComicPageGeometry(
    sourceRect: source,
    displayRect: displayRect,
    imageRect: imageRect,
  );
}

// ---- Balloon loupe ---------------------------------------------------------

/// Center of the loupe above [focus], clamped inside [visibleRect].
Offset comicLoupeCenter({
  required Offset focus,
  required Rect visibleRect,
  double diameter = ComicLoupe.defaultDiameter,
  double gap = 20,
  double margin = 8,
}) {
  final radius = diameter / 2;
  final minX = visibleRect.left + margin + radius;
  final maxX = visibleRect.right - margin - radius;
  final minY = visibleRect.top + margin + radius;
  final maxY = visibleRect.bottom - margin - radius;
  final desiredX = focus.dx;
  final desiredY = focus.dy - radius - gap;
  final x = maxX >= minX ? desiredX.clamp(minX, maxX) : visibleRect.center.dx;
  final y = maxY >= minY ? desiredY.clamp(minY, maxY) : visibleRect.center.dy;
  return Offset(x, y);
}

/// Circular floating magnifier showing the page area around [focus] at
/// [magnification]. It reuses the already loaded page [child] widget; no
/// second image cache or decode is created.
class ComicLoupe extends StatelessWidget {
  const ComicLoupe({
    super.key,
    required this.focus,
    required this.surfaceSize,
    required this.child,
    this.diameter = ComicLoupe.defaultDiameter,
    this.magnification = ComicLoupe.defaultMagnification,
    this.borderColor,
    this.shadowColor,
  });

  static const double defaultDiameter = 152;
  static const double defaultMagnification = 2.2;

  /// Point on the page surface to magnify, in surface coordinates.
  final Offset focus;

  /// Size of the page surface [focus] uses.
  final Size surfaceSize;

  /// Page content laid out at [surfaceSize].
  final Widget child;

  final double diameter;
  final double magnification;
  final Color? borderColor;
  final Color? shadowColor;

  @override
  Widget build(BuildContext context) {
    final radius = diameter / 2;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final border =
        borderColor ??
        (dark
            ? Colors.white.withValues(alpha: .72)
            : Colors.black.withValues(alpha: .35));
    final shadow =
        shadowColor ?? Colors.black.withValues(alpha: dark ? .55 : .28);
    final transform = Matrix4.identity()
      ..translateByDouble(radius, radius, 0, 1)
      ..scaleByDouble(magnification, magnification, 1, 1)
      ..translateByDouble(-focus.dx, -focus.dy, 0, 1);
    return Semantics(
      label: '局部放大镜',
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.black,
          border: Border.all(color: border, width: 1.5),
          boxShadow: [
            BoxShadow(
              color: shadow,
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.all(1.5),
          child: ClipOval(
            child: Transform(
              alignment: Alignment.topLeft,
              transform: transform,
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minWidth: 0,
                maxWidth: double.infinity,
                minHeight: 0,
                maxHeight: double.infinity,
                child: SizedBox(
                  width: surfaceSize.width,
                  height: surfaceSize.height,
                  child: child,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
