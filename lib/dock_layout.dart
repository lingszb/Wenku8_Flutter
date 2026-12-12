import 'package:flutter/widgets.dart';

/// One geometry for the capsule, its gesture gutter and scroll clearance.
abstract final class DockLayout {
  static const itemWidth = 184 / 3;
  static const horizontalInset = 6.0;
  static const iconSize = 20.0;
  static const labelFontSize = 11.0;
  static const labelGap = 3.0;
  static const actionMaxWidth = 620.0;
  static const actionGap = 10.0;
  static const actionSideInset = 24.0;
  static const edgeShadeOpacity = .085;
  static const topEdgeShadeOpacity = .055;
  static double widthFor(int items) => itemWidth * items + horizontalInset * 2;
  static double get height => 54;
  static bool compactOf(BuildContext context) => false;

  /// The visible capsule height for the current orientation.
  static double heightOf(BuildContext context) =>
      compactOf(context) ? 44 : height;

  static double underlayExtentOf(
    BuildContext context, {
    double? contentHeight,
  }) =>
      bottomPaddingOf(context, viewPadding: true) +
      (contentHeight ?? heightOf(context));

  /// iOS reuses the home-indicator gutter instead of adding spacing twice.
  static double bottomPaddingOf(
    BuildContext context, {
    bool viewPadding = false,
  }) {
    final safe = viewPadding
        ? MediaQuery.viewPaddingOf(context).bottom
        : MediaQuery.paddingOf(context).bottom;
    return safe + 12;
  }

  /// Clearance leaves the last row above the dock while preserving Android.
  static double scrollPaddingOf(BuildContext context) => MediaQuery.paddingOf(context).bottom + 120;
}
