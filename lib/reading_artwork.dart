import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

// A single vector scene for thumbnails, keepsakes, excerpts and widget cards.
// The light left margin leaves room for the reading statistics.
class SeasonLandscape extends CustomPainter {
  const SeasonLandscape(this.season);
  final String season;

  @override
  void paint(Canvas canvas, Size size) {
    final (sky, sun, far, near) = switch (season) {
      'season:summer' => (0xffcadfdc, 0xfffff6cd, 0xff80aaa7, 0xff406d77),
      'season:autumn' => (0xfff2dfbc, 0xfffff6d8, 0xffcc9168, 0xff8f4f42),
      'season:winter' => (0xffdde7ed, 0xfffffcf4, 0xffa6becd, 0xff557589),
      _ => (0xfff4dfe1, 0xfffff6e9, 0xffc18994, 0xff7e5366),
    };
    final ink = Paint();
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final scale = size.width / 960 > size.height / 640
        ? size.width / 960
        : size.height / 640;
    canvas.translate(
      (size.width - 960 * scale) / 2,
      (size.height - 640 * scale) / 2,
    );
    canvas.scale(scale);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 960, 640),
      ink..color = Color(sky),
    );
    canvas.drawCircle(
      const Offset(628, 225),
      season == 'season:autumn' ? 96 : 68,
      ink..color = Color(sun),
    );
    final ridge = Path()
      ..moveTo(0, 394)
      ..quadraticBezierTo(153, 292, 320, 365)
      ..lineTo(502, 243)
      ..lineTo(638, 345)
      ..quadraticBezierTo(795, 220, 960, 300)
      ..lineTo(960, 640)
      ..lineTo(0, 640)
      ..close();
    canvas.drawPath(ridge, ink..color = Color(far));
    if (season == 'season:winter') {
      canvas.drawPath(
        Path()
          ..moveTo(424, 295)
          ..lineTo(502, 243)
          ..lineTo(584, 305)
          ..lineTo(523, 284)
          ..lineTo(502, 304)
          ..lineTo(482, 279)
          ..close(),
        ink..color = Colors.white,
      );
    }
    final shore = Path()
      ..moveTo(0, 325)
      ..cubicTo(222, 281, 445, 530, 697, 398)
      ..quadraticBezierTo(828, 328, 960, 365)
      ..lineTo(960, 640)
      ..lineTo(0, 640)
      ..close();
    canvas.drawPath(shore, ink..color = Color(near));
    final lake = Path()
      ..moveTo(0, 493)
      ..quadraticBezierTo(236, 430, 485, 486)
      ..quadraticBezierTo(726, 544, 960, 467)
      ..lineTo(960, 640)
      ..lineTo(0, 640)
      ..close();
    canvas.drawPath(lake, ink..color = Color(sky));
    ink
      ..color = Color(sun)
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 8; i++) {
      final y = 522.0 + 11 * i;
      final span = 16.0 + ((i * i * 17 + 31 * i) % 72);
      canvas.drawLine(Offset(628 - span, y), Offset(628 + span, y), ink);
    }
    final leaves = season == 'season:spring' || season == 'season:autumn';
    if (leaves) {
      canvas.drawPath(
        Path()
          ..moveTo(960, 60)
          ..quadraticBezierTo(835, 125, 710, 112)
          ..quadraticBezierTo(818, 142, 960, 84)
          ..close(),
        ink..color = Color(near),
      );
    }
    for (var i = 0; i < (leaves ? 30 : 56); i++) {
      final x = leaves
          ? 714.0 + (i * 71 + i * i * 17) % 248
          : 12.0 + i * 113 % 934;
      final y = leaves
          ? 112.0 - (x - 714) * .16 + (i * 43 + i * i * 11) % 68 - 31
          : 14.0 +
                (i * 79 + i * i * 13) % (season == 'season:winter' ? 460 : 210);
      ink.color = leaves && i % 3 != 0 ? Color(far) : Color(sun);
      if (season == 'season:autumn') {
        canvas.drawPath(
          Path()
            ..moveTo(x - 12, y + 9)
            ..quadraticBezierTo(x - 10, y - 12, x + 15, y - 10)
            ..quadraticBezierTo(x + 9, y + 10, x - 12, y + 9)
            ..close(),
          ink,
        );
      } else {
        canvas.drawCircle(
          Offset(x, y),
          leaves ? 7.0 + i % 9 : 2.0 + i % 4,
          ink,
        );
      }
      if (season == 'season:summer' && i % 7 == 0) {
        canvas.drawLine(Offset(x, y - 9), Offset(x, y + 9), ink);
        canvas.drawLine(Offset(x - 7, y), Offset(x + 7, y), ink);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(SeasonLandscape oldDelegate) =>
      oldDelegate.season != season;
}

typedef ReadingArtwork = ({Uint8List bytes, bool fallback});

/// One optional-art decision shared by previews and image exports.
Future<ReadingArtwork> loadReadingArtwork(
  String asset, {
  AssetBundle? bundle,
}) async {
  try {
    final data = await (bundle ?? rootBundle).load(asset);
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    if (bytes.isEmpty || bytes.length > 16 * 1024 * 1024) {
      throw const FormatException('背景图片大小无效');
    }
    // Decode a tiny sample so corrupt bytes use the same fallback everywhere.
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 4);
    try {
      final frame = await codec.getNextFrame();
      frame.image.dispose();
    } finally {
      codec.dispose();
    }
    return (bytes: bytes, fallback: false);
  } catch (_) {
    return (bytes: await _paperFallback(asset), fallback: true);
  }
}

/// A deliberately simple paper landscape, not a replacement photograph.
Future<Uint8List> _paperFallback(String asset) async {
  final tint = switch (asset) {
    final value when value.contains('summer') => const Color(0xff677e89),
    final value when value.contains('autumn') => const Color(0xff9a8869),
    final value when value.contains('winter') => const Color(0xff8b989b),
    _ => const Color(0xffa4868e),
  };
  const width = 960, height = 640;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  const paper = Color(0xfff2efe8);
  canvas.drawColor(paper, BlendMode.src);
  canvas.drawRect(
    const Rect.fromLTWH(0, 384, 960, 256),
    Paint()..color = tint.withValues(alpha: .12),
  );
  canvas.drawCircle(
    const Offset(width * .55, height * .34),
    53,
    Paint()..color = tint.withValues(alpha: .16),
  );
  final horizon = Path()
    ..moveTo(0, height * .72)
    ..quadraticBezierTo(width * .23, height * .53, width * .48, height * .72)
    ..quadraticBezierTo(
      width * .76,
      height * .52,
      width.toDouble(),
      height * .69,
    );
  canvas.drawPath(
    horizon,
    Paint()
      ..color = tint.withValues(alpha: .38)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2,
  );
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(width, height);
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      if (png == null) throw const FormatException('备用背景未能生成');
      return png.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

class ReadingArtworkImage extends StatefulWidget {
  const ReadingArtworkImage({
    super.key,
    required this.asset,
    this.artwork,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.cacheWidth,
  });

  final String asset;
  final ReadingArtwork? artwork;
  final double? width, height;
  final BoxFit fit;
  final Alignment alignment;
  final int? cacheWidth;

  @override
  State<ReadingArtworkImage> createState() => _ReadingArtworkImageState();
}

class _ReadingArtworkImageState extends State<ReadingArtworkImage> {
  AssetBundle? _bundle;
  Future<ReadingArtwork>? _loading;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bundle = DefaultAssetBundle.of(context);
    if (!identical(bundle, _bundle)) {
      _bundle = bundle;
      _load();
    }
  }

  @override
  void didUpdateWidget(ReadingArtworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.asset != oldWidget.asset ||
        !identical(widget.artwork, oldWidget.artwork)) {
      _load();
    }
  }

  void _load() {
    if (widget.asset.startsWith('season:') && widget.artwork == null) {
      _loading = null;
      return;
    }
    _loading = widget.artwork == null
        ? loadReadingArtwork(widget.asset, bundle: _bundle)
        : Future.value(widget.artwork!);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading == null) {
      return SizedBox(
        width: widget.width,
        height: widget.height,
        child: FittedBox(
          fit: widget.fit,
          alignment: widget.alignment,
          clipBehavior: Clip.hardEdge,
          child: CustomPaint(
            size: const Size(960, 640),
            painter: SeasonLandscape(widget.asset),
          ),
        ),
      );
    }
    return FutureBuilder<ReadingArtwork>(
      future: _loading,
      initialData: widget.artwork,
      builder: (context, snapshot) {
        final artwork = snapshot.data;
        if (artwork == null) {
          return SizedBox(
            width: widget.width,
            height: widget.height,
            child: ColoredBox(
              color: const Color(0xfff2efe8),
              child: snapshot.hasError
                  ? const Icon(
                      Icons.image_not_supported_outlined,
                      semanticLabel: '背景暂不可用',
                      color: Color(0xff817c6d),
                    )
                  : null,
            ),
          );
        }
        return Image.memory(
          artwork.bytes,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          alignment: widget.alignment,
          cacheWidth: widget.cacheWidth,
          excludeFromSemantics: true,
          filterQuality: FilterQuality.medium,
        );
      },
    );
  }
}
