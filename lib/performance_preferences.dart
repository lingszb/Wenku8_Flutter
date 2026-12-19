import 'package:flutter/widgets.dart';

enum PerformanceEffect {
  glass('performanceGlass', '液态玻璃折射', '关闭后使用奶白色轻量底板'),
  blur('performanceBlur', '背景模糊', '玻璃底板和封面背景的实时模糊'),
  edgeBlur('performanceEdgeBlur', '滚动边缘模糊', '页面顶部、底部和阅读器边缘的渐变模糊'),
  motion('performanceMotion', '过渡动效', '页面切换、菜单伸展和内容切入动效'),
  animatedIcons(
    'performanceAnimatedIcons',
    '动态图标',
    '图标入场、点按与状态变化的局部动作，可独立于过渡动效开启',
  ),
  shelf3d('performanceShelf3d', '立体书架', '关闭后改为平面封面轮播，保留书架浏览设置');

  const PerformanceEffect(this.preferenceKey, this.label, this.description);
  final String preferenceKey, label, description;
}

enum SurfaceMode {
  liquid('液态玻璃'),
  frosted('高斯磨砂'),
  solid('实色');

  const SurfaceMode(this.label);
  final String label;
}

enum VisualOption {
  frost,
  opaque,
  noEdgeBlur,
  noPress,
  quickPress,
  noDockMotion,
  noFlight,
  noIcons;

  String get key => 'visualOption_$name';
}

/// The lightweight preset is separate from the normal appearance preferences.
/// Switching it off restores those preferences without rewriting them.
@immutable
class PerformancePreferences {
  const PerformancePreferences({
    this.enabled = false,
    this.effects = const {},
    this.options = const {},
  });
  static const modeKey = 'lowPerformanceMode';
  final bool enabled;
  final Set<VisualOption> options;
  SurfaceMode get material => options.contains(VisualOption.opaque)
      ? SurfaceMode.solid
      : options.contains(VisualOption.frost)
      ? SurfaceMode.frosted
      : SurfaceMode.liquid;
  bool get frosted => !enabled && material == SurfaceMode.frosted;
  bool get press => enabled || !options.contains(VisualOption.noPress);
  bool get quickPress => !enabled && options.contains(VisualOption.quickPress);
  bool get dockMotion =>
      enabled || !options.contains(VisualOption.noDockMotion);
  bool get flight =>
      motion && (enabled || !options.contains(VisualOption.noFlight));

  PerformancePreferences withOption(VisualOption option, bool value) =>
      PerformancePreferences(
        enabled: enabled,
        effects: effects,
        options: Set.unmodifiable({
          ...options.where((item) => item != option),
          if (value) option,
        }),
      );

  PerformancePreferences withMaterial(SurfaceMode mode) => withOption(
    VisualOption.frost,
    mode == SurfaceMode.frosted,
  ).withOption(VisualOption.opaque, mode == SurfaceMode.solid);
  final Set<PerformanceEffect> effects;

  factory PerformancePreferences.fromRecords(Map<String, Object?> records) =>
      PerformancePreferences(
        enabled: records[modeKey] == true,
        options: Set.unmodifiable({
          for (final option in VisualOption.values)
            if (records[option.key] == true) option,
        }),
        effects: Set.unmodifiable({
          for (final effect in PerformanceEffect.values)
            if (records[effect.preferenceKey] == true) effect,
        }),
      );

  bool allows(PerformanceEffect effect) => !enabled || effects.contains(effect);
  bool get glass => enabled
      ? allows(PerformanceEffect.glass)
      : material == SurfaceMode.liquid;
  bool get blur =>
      enabled ? allows(PerformanceEffect.blur) : material != SurfaceMode.solid;
  bool get edgeBlur => enabled
      ? allows(PerformanceEffect.edgeBlur)
      : blur && !options.contains(VisualOption.noEdgeBlur);
  bool get motion => allows(PerformanceEffect.motion);
  bool get animatedIcons => enabled
      ? allows(PerformanceEffect.animatedIcons)
      : !options.contains(VisualOption.noIcons);
  bool get shelf3d => allows(PerformanceEffect.shelf3d);
  bool get needsRuntimeEffects => glass || edgeBlur;

  PerformancePreferences withEnabled(bool value) => PerformancePreferences(
    enabled: value,
    effects: effects,
    options: options,
  );

  PerformancePreferences withEffect(PerformanceEffect effect, bool value) =>
      PerformancePreferences(
        enabled: enabled,
        options: options,
        effects: Set.unmodifiable({
          ...effects.where((item) => item != effect),
          if (value) effect,
        }),
      );

  Map<String, bool> toRecords() => {
    modeKey: enabled,
    for (final option in VisualOption.values)
      option.key: options.contains(option),
    for (final effect in PerformanceEffect.values)
      effect.preferenceKey: effects.contains(effect),
  };

  @override
  bool operator ==(Object other) =>
      other is PerformancePreferences &&
      other.enabled == enabled &&
      other.options.length == options.length &&
      other.options.containsAll(options) &&
      other.effects.length == effects.length &&
      other.effects.containsAll(effects);
  @override
  int get hashCode => Object.hash(
    enabled,
    Object.hashAllUnordered(options),
    Object.hashAllUnordered(effects),
  );
}

class PerformanceScope extends InheritedWidget {
  const PerformanceScope({
    super.key,
    required this.preferences,
    this.explicitReduceMotion,
    required super.child,
  });
  final PerformancePreferences preferences;

  /// The app/system accessibility choice before a performance preset makes
  /// MediaQuery.disableAnimations true for page transitions. Null preserves
  /// the existing MediaQuery contract for isolated widgets and other hosts.
  final bool? explicitReduceMotion;

  static bool reduceMotionOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<PerformanceScope>()
          ?.explicitReduceMotion ??
      MediaQuery.disableAnimationsOf(context);
  static PerformancePreferences of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<PerformanceScope>()
          ?.preferences ??
      const PerformancePreferences();
  @override
  bool updateShouldNotify(PerformanceScope oldWidget) =>
      preferences != oldWidget.preferences ||
      explicitReduceMotion != oldWidget.explicitReduceMotion;
}
