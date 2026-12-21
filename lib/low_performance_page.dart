import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_interactions.dart';
import 'app_ui.dart';
import 'library_state.dart';
import 'performance_preferences.dart';

class LowPerformancePage extends StatefulWidget {
  const LowPerformancePage({super.key, required this.state});
  final LibraryState state;
  @override
  State<LowPerformancePage> createState() => _LowPerformancePageState();
}

class _LowPerformancePageState extends State<LowPerformancePage> {
  bool _saving = false;

  Future<void> _save(PerformancePreferences preferences) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.state.setPerformance(preferences);
    } catch (_) {
      if (mounted) showNovelFeedback(context, '性能设置保存失败，请重试');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.state.settingsChanges,
    builder: (context, _) {
      final preferences = widget.state.performance;
      return Scaffold(
        body: Atmosphere(
          child: GlassHeaderLayout(
            header: ArchiveHeaderBar(
              leading: GlassIconButton(
                icon: CupertinoIcons.back,
                label: '返回设置',
                onPressed: () => Navigator.pop(context),
              ),
              title: const ArchiveRouteTitle(
                title: '低性能设备模式',
                code: 'SYSTEM / PERFORMANCE',
              ),
            ),
            body: ListView(
              key: const ValueKey('performance-options-scroll'),
              padding: EdgeInsets.fromLTRB(
                24 + MediaQuery.paddingOf(context).left,
                MediaQuery.paddingOf(context).top +
                    FrostedHeader.toolbarHeight +
                    20,
                24 + MediaQuery.paddingOf(context).right,
                MediaQuery.paddingOf(context).bottom + 32,
              ),
              children: [
                ContentPanel(
                  child: _option(
                    title: '低性能设备模式',
                    description: preferences.enabled
                        ? '轻量预设已启用，可按需要保留下面的效果。'
                        : '一键减少图形开销；关闭后恢复原来的外观。',
                    value: preferences.enabled,
                    switchKey: 'low-performance-mode',
                    onChanged: _saving
                        ? null
                        : (value) => _save(preferences.withEnabled(value)),
                  ),
                ),
                const SizedBox(height: 24),
                AppText(
                  '保留的效果',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                AppText(
                  '开启的效果越少，图形开销越低。正文、书签、缓存和听书功能保持不变。',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 16),
                for (final group in const [
                  (
                    '玻璃与模糊',
                    [
                      PerformanceEffect.glass,
                      PerformanceEffect.blur,
                      PerformanceEffect.edgeBlur,
                    ],
                  ),
                  (
                    '交互动效',
                    [PerformanceEffect.motion, PerformanceEffect.animatedIcons],
                  ),
                  ('书架呈现', [PerformanceEffect.shelf3d]),
                ]) ...[
                  AppText(
                    group.$1,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 12),
                  ContentPanel(
                    child: Column(
                      children: [
                        for (final effect in group.$2) ...[
                          if (effect != group.$2.first)
                            const Divider(height: 28),
                          _option(
                            title: effect.label,
                            description: effect.description,
                            value: preferences.allows(effect),
                            switchKey: effect.preferenceKey,
                            onChanged: !preferences.enabled || _saving
                                ? null
                                : (value) => _save(
                                    preferences.withEffect(effect, value),
                                  ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                ],
                const SizedBox(height: 16),
                GlassTextButton(
                  key: const ValueKey('performance-light-preset'),
                  onPressed: _saving || !preferences.enabled
                      ? null
                      : () => _save(
                          PerformancePreferences(
                            enabled: true,
                            options: preferences.options,
                          ),
                        ),
                  child: const AppText('恢复轻量预设'),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _option({
    required String title,
    required String description,
    required bool value,
    required String switchKey,
    required ValueChanged<bool>? onChanged,
  }) => ArchivePart(
    start: .18,
    end: .84,
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppText(
                title,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              AppText(
                description,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Semantics(
          label: title,
          child: AppControls.toggle(
            context,
            key: ValueKey(switchKey),
            value: value,
            onChanged: onChanged,
          ),
        ),
      ],
    ),
  );
}

class VisualControls extends StatefulWidget {
  const VisualControls({super.key, required this.state});
  final LibraryState state;
  @override
  State<VisualControls> createState() => _VisualControlsState();
}

class _VisualControlsState extends State<VisualControls> {
  bool _saving = false;
  Future<void> _save(PerformancePreferences value) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.state.setPerformance(value);
    } catch (_) {
      if (mounted) showNovelFeedback(context, '视觉设置保存失败，请重试');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = widget.state.performance;
    final disabled = _saving || prefs.enabled;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('界面材质', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          children: [
            for (final mode in SurfaceMode.values)
              ChoiceChip(
                label: Text(mode.label),
                selected: prefs.material == mode,
                onSelected: disabled
                    ? null
                    : (_) => _save(prefs.withMaterial(mode)),
              ),
          ],
        ),
        Text(
          prefs.enabled
              ? '低性能模式已接管视觉效果，退出后恢复下列偏好。'
              : switch (prefs.material) {
                  SurfaceMode.liquid => '保留玻璃折射，模糊度用于菜单等浮层。',
                  SurfaceMode.frosted => '菜单与底栏使用高斯模糊，强度上限为 12。小按钮不额外模糊。',
                  SurfaceMode.solid => '使用不透明底色，暂停背景和滚动边缘模糊。',
                },
          style: Theme.of(context).textTheme.bodySmall,
        ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('动效细节'),
          subtitle: MediaQuery.disableAnimationsOf(context)
              ? const Text('已减少动态效果')
              : null,
          children: [
            for (final (option, label) in const [
              (VisualOption.noPress, '按钮与卡片按压缩放'),
              (VisualOption.quickPress, '快速按压回弹'),
              (VisualOption.noDockMotion, '导航底栏滑动与伸缩'),
              (VisualOption.noFlight, '进入书籍时的封面飞入'),
              (VisualOption.noIcons, '动态图标'),
              (VisualOption.noEdgeBlur, '滚动边缘模糊'),
            ])
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(label),
                value:
                    prefs.options.contains(option) ==
                    (option == VisualOption.quickPress),
                onChanged:
                    disabled ||
                        (option == VisualOption.quickPress && !prefs.press) ||
                        (option == VisualOption.noEdgeBlur &&
                            prefs.material == SurfaceMode.solid)
                    ? null
                    : (v) => _save(
                        prefs.withOption(
                          option,
                          option == VisualOption.quickPress ? v : !v,
                        ),
                      ),
              ),
          ],
        ),
        const Divider(height: 22),
      ],
    );
  }
}
