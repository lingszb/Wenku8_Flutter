---
name: bookshelf-rendering
description: 修改立体书架书脊、页面厚度、透视、滑动聚焦、封面缓存和进出阅读动效时使用。
---

# 立体书架渲染

遵守[共享规则](../../PROJECT_GUIDE.md)。

1. 按[书架指南](../../../docs/BOOKSHELF.md)从布局、绘制或图片生命周期入手。先检查 `lib/archive_shelf_geometry.dart` 和 `lib/archive_wave.dart`，书名排版检查 `lib/archive_spine_title.dart`。
2. 正反向跨越循环边界，核对遮挡、焦点、触控命中、抽出和还原端点。改变书脊宽度时同时核对长标题、空封面与窄屏。
3. 验证滑出焦点仍驻留、阅读时仅释放书架缩略图、返回重新挂载。额外覆盖快速返回、换书和损坏封面，不扩大为全书库预解码。
4. 运行 `flutter test test/book_display_test.dart --no-pub`。涉及首帧或无障碍时结合 [UI 回归](../flutter-ui-regression/SKILL.md)，帧耗时与内存取证结合[性能测量](../performance-profiling/SKILL.md)。
