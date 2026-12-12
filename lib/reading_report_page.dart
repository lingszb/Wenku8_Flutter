import 'reading_report_options.dart';

import 'package:flutter/material.dart';

import 'app_ui.dart';
import 'feature_pages.dart';
import 'library_state.dart';
import 'catalog.dart';
import 'app_interactions.dart';
import 'gallery_save_button.dart';
import 'local_platform.dart';
import 'reading_moment_export.dart';
import 'reading_report_range.dart';
import 'reading_statistics_data.dart';

class ReadingReportPage extends StatefulWidget {
  const ReadingReportPage({
    super.key,
    required this.state,
    required this.repository,
    required this.now,
    required this.initialRange,
  });

  final LibraryState state;
  final NovelRepository repository;
  final DateTime? now;
  final ReadingReportRange? initialRange;

  @override
  State<ReadingReportPage> createState() => _ReadingReportPageState();
}

class _ReadingReportPageState extends State<ReadingReportPage> {
  late ReadingReportRange _range =
      widget.initialRange ?? const ReadingReportRange();

  DateTime get _now => widget.now ?? DateTime.now();

  ReadingReportOptions _options = const ReadingReportOptions();
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    ReadingReportOptions.load().then((value) {
      if (mounted)
        setState(() {
          _options = value;
          _loaded = true;
        });
    });
  }

  Future<void> _customize() async {
    var draft = _options;
    final updated = await showJellySheet<ReadingReportOptions>(
      context: context,
      reduceMotion: widget.state.reduceMotion,
      builder: (sheet) => StatefulBuilder(
        builder: (context, change) {
          return ListView(
            padding: const EdgeInsets.all(24),
            children: [
              const ArchiveSection(title: '配色与签名', code: 'REPORT / STYLE'),
              Wrap(
                spacing: 8,
                children: [
                  for (final palette in ReadingReportPalette.values)
                    ChoiceChip(
                      avatar: CircleAvatar(backgroundColor: _ink(palette)),
                      label: Text(palette.label),
                      selected: draft.palette == palette,
                      onSelected: (_) => change(
                        () => draft = draft.copyWith(palette: palette),
                      ),
                    ),
                ],
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('在报告和导出图片上显示签名'),
                value: draft.signature,
                onChanged: (value) =>
                    change(() => draft = draft.copyWith(signature: value)),
              ),
              TextFormField(
                initialValue: draft.nickname,
                enabled: draft.signature,
                maxLength: 24,
                decoration: const InputDecoration(
                  labelText: '签名',
                  hintText: '留空使用「纸间」',
                ),
                onChanged: (value) =>
                    draft = draft.copyWith(nickname: value.trim()),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(sheet, draft),
                child: const Text('应用到报告'),
              ),
            ],
          );
        },
      ),
    );
    if (updated == null || !mounted) return;
    setState(() => _options = updated);
    try {
      await updated.save();
    } catch (_) {
      if (mounted) showNovelFeedback(context, '本次已应用，设置未能保存');
    }
  }

  bool _busy = false;
  String? _error;

  Future<void> _export(
    ReadingReportCard card, {
    bool share = false,
    String? token,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final bytes = await renderReadingCardPng(context, card);
      if (!mounted) return;
      final name =
          '阅读报告-${_date(card.data.dates.first)}-${_date(card.data.dates.last)}.png';
      if (share) {
        await LocalPlatform.shareImage(bytes, name);
      } else {
        await LocalPlatform.saveImageToGallery(
          bytes,
          name,
          authorizationToken: token,
        );
        if (mounted) showNovelFeedback(context, '已保存到相册');
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = share ? '分享未完成，请重试' : gallerySaveFailureMessage(error),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickRange() async {
    final period = await pickReadingPeriod(
      context,
      _range,
      _date(_range.from ?? _now) + ' — ' + _date(_range.endAt(_now)),
      widget.state.reduceMotion,
    );
    if (!mounted || period == null) return;
    if (period > 0) {
      setState(() => _range = ReadingReportRange(period: period));
      return;
    }
    final picked = await pickReadingReportRange(
      context,
      now: _now,
      range: _range,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _range = ReadingReportRange(
        period: _range.period,
        from: picked.start,
        until: picked.end,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final now = _now;
    final data = ReadingStatisticsData(
      state: widget.state,
      repository: widget.repository,
      now: _range.endAt(now),
      snapshotAt: now,
      period: _range.daysAt(now),
    );
    final card = ReadingReportCard(data, options: _options);
    final colors = Theme.of(context).colorScheme;
    return ArchiveFeaturePage(
      title: '阅读报告',
      code: 'READING / REPORT',
      child: ListView(
        padding: featurePadding(context),
        children: [
          GlassTextButton(
            key: const ValueKey('reading-report-range'),
            onPressed: _busy ? null : _pickRange,
            child: Row(
              children: [
                const Icon(Icons.date_range_outlined, size: 20),
                const SizedBox(width: 10),
                Expanded(child: Text(card.rangeLabel)),
                const Icon(Icons.expand_more),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              icon: const Icon(Icons.palette_outlined),
              onPressed: _loaded && !_busy ? _customize : null,
              label: const Text('配色与签名'),
            ),
          ),
          ClipRRect(
            borderRadius: BorderRadius.circular(22),
            child: ReadingReportCard(
              data,
              options: _options,
              showHeading: false,
            ),
          ),
          const SizedBox(height: 16),
          ImageExportActions(
            busy: _busy,
            ready: _loaded,
            saveKey: const ValueKey('report-save'),
            shareKey: const ValueKey('report-share'),
            onSave: (token) => _export(card, token: token),
            onShare: () => _export(card, share: true),
            onError: (error) =>
                setState(() => _error = gallerySaveFailureMessage(error)),
          ),
          if (_error case final message?)
            Text(message, style: TextStyle(color: colors.error)),
          const SizedBox(height: 12),
          Text(
            '图片含日期、汇总、热力图及已启用的签名，不含书名、摘录原文或笔记。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (data.activeDays > 0) ...[
            const SizedBox(height: 24),
            const ArchiveSection(title: '每日记录', code: 'DAILY'),
            for (var i = data.dates.length - 1; i >= 0; i--)
              if ((data.seconds[i] ?? 0) > 0)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    children: [
                      Text(_date(data.dates[i])),
                      Text(_duration(data.seconds[i]!)),
                    ],
                  ),
                ),
          ],
        ],
      ),
    );
  }
}

String _date(DateTime date) =>
    '${date.year}.${date.month.toString().padLeft(2, '0')}.${date.day.toString().padLeft(2, '0')}';

String _duration(int seconds) {
  if (seconds < 60) return '$seconds 秒';
  final minutes = seconds ~/ 60;
  if (minutes < 60) return '$minutes 分钟';
  return '${minutes ~/ 60} 小时 ${minutes % 60} 分';
}

Color _ink(ReadingReportPalette palette) => switch (palette) {
  ReadingReportPalette.pine => const Color(0xff25685a),
  ReadingReportPalette.vermilion => const Color(0xffac4333),
  ReadingReportPalette.blue => const Color(0xff355897),
  ReadingReportPalette.plum => const Color(0xff795181),
};

/// The export uses only this aggregate snapshot, never the surrounding controls.
class ReadingReportCard extends StatelessWidget {
  const ReadingReportCard(
    this.data, {
    this.showHeading = true,
    this.options = const ReadingReportOptions(),
    super.key,
  });
  final ReadingStatisticsData data;
  final bool showHeading;
  final ReadingReportOptions options;
  String get rangeLabel =>
      '${_date(data.dates.first)} — ${_date(data.dates.last)}';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ColorScheme.fromSeed(
      seedColor: _ink(options.palette),
      brightness: theme.brightness,
    );
    final marks = data.analysis.marks;
    final peak = data.peakDate;
    final facts = [
      (
        '阅读页数',
        data.analysis.pagesRead == null
            ? '未记录'
            : '${data.analysis.pagesRead} 页',
      ),
      (
        '阅读字数',
        data.analysis.wordsRead == null
            ? '未记录'
            : '${data.analysis.wordsRead} 字',
      ),
      ('活跃天数', '${data.activeDays} 天'),
      ('阅读书目', '${data.periodBooks} 本'),
      ('读完书籍', '${data.analysis.completedBooks.length} 本'),
      (
        '书签与摘录',
        '${marks.items.where((m) => m.isBookmark || m.isExcerpt).length} 条',
      ),
    ];
    Widget section(String title) => Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 6),
      child: Text(
        title,
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.bold,
        ),
      ),
    );
    return ColoredBox(
      color: colors.surface,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showHeading) ...[
              Text('纸间  /  阅读报告', style: theme.textTheme.titleMedium),
              Text(rangeLabel),
              const SizedBox(height: 24),
            ],
            Text(
              '累计阅读 · ${data.dates.length} 天',
              style: theme.textTheme.labelLarge,
            ),
            Text(
              _duration(data.periodSeconds),
              style: theme.textTheme.headlineMedium?.copyWith(
                color: colors.primary,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 18),
            LayoutBuilder(
              builder: (context, box) {
                final wide =
                    box.maxWidth >=
                    MediaQuery.textScalerOf(context).scale(14) * 16;
                return Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final (label, value) in facts)
                      Container(
                        width: wide ? (box.maxWidth - 10) / 2 : box.maxWidth,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: colors.surfaceContainer,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(label, style: theme.textTheme.bodySmall),
                            Text(value, style: theme.textTheme.titleLarge),
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: 10),
            Text(
              '活跃日指有阅读时长的日期。书目按书去重，读完和标记只统计区间内有日期的记录。',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 6),
            Text(
              '停留 1 秒后计入，滚动模式按屏计。单次打开内只累计新显示的正文字符，不含空白。旧记录不补算。',
              style: theme.textTheme.bodySmall,
            ),
            section('阅读节奏'),
            Text(
              data.observedDays == 0
                  ? '这段时间还没有可用记录。'
                  : '从有记录起，区间内共 ${data.observedDays} 天，日均 ${_duration(data.averageSeconds)}，含未阅读的日子。',
            ),
            if (peak != null)
              Text('阅读最多的一天是 ${_date(peak)}，共 ${_duration(data.peakSeconds)}。'),
            section('阅读热力'),
            Text(
              '从左到右、从上到下，每格一天。颜色越明显，当天阅读越久。空心表示没有记录，灰色表示零时长。',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, box) {
                final columns = data.seconds.length <= 14 ? 7 : 21;
                final pitch = (box.maxWidth / columns).clamp(1.0, 22.0);
                return CustomPaint(
                  size: Size(
                    box.maxWidth,
                    (data.seconds.length / columns).ceil() * pitch,
                  ),
                  painter: _Heatmap(data, colors, columns, pitch),
                );
              },
            ),
            section('当前藏书'),
            Text('本地 ${data.localBooks} 本 · 收藏 ${data.onlineBooks} 本'),
            Text('按当前书库统计，不随日期范围变化。', style: theme.textTheme.bodySmall),
            if (options.signature) ...[
              const Divider(height: 30),
              Text(
                options.nickname.isEmpty ? '纸间' : options.nickname,
                textAlign: TextAlign.end,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: colors.primary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Heatmap extends CustomPainter {
  _Heatmap(this.data, this.colors, this.columns, this.pitch);
  final ReadingStatisticsData data;
  final ColorScheme colors;
  final int columns;
  final double pitch;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    for (var i = 0; i < data.seconds.length; i++) {
      final value = data.seconds[i];
      paint.style = value == null ? PaintingStyle.stroke : PaintingStyle.fill;
      paint.color = value == null
          ? colors.outlineVariant
          : value == 0
          ? colors.surfaceContainerHighest
          : Color.lerp(
              colors.surface,
              colors.primary,
              .32 + .68 * value / data.peakSeconds,
            )!;
      final cell = Rect.fromLTWH(
        (i % columns) * pitch,
        (i ~/ columns) * pitch,
        pitch,
        pitch,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(cell.deflate(1.5), const Radius.circular(2)),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_Heatmap old) =>
      old.data != data ||
      old.colors != colors ||
      old.columns != columns ||
      old.pitch != pitch;
}
