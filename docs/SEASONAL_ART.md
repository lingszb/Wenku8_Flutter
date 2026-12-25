# 四季纪念背景维护

纪念、摘录和桌面小组件按记录日期切换四季风景。八种主题沿用原有 ID、别名、布局与颜色。背景由项目内绘制代码和 Android 矢量资源提供，无需加载四季 PNG 或 WebP 文件。

| 月份 | 绘制标识 | 画面 |
| --- | --- | --- |
| 3–5 月 | `season:spring` | 春樱与远山 |
| 6–8 月 | `season:summer` | 夏夜星空 |
| 9–11 月 | `season:autumn` | 秋山满月 |
| 12–2 月 | `season:winter` | 初雪与山峰 |

## 日期与绘制

- `lib/reading_export_theme.dart` 选择季节。纪念使用 `earnedAt`，摘录优先采用 `recordedAt`，无日期时固定本次创作的 `artAt`。桌面小组件使用快照的 `localDay`。
- `lib/reading_artwork.dart` 中的 `SeasonLandscape` 在 960 × 640 的逻辑画布上绘制。纪念预览与离屏导出共用绘制器，摘录按 1080 × 720 绘制一次并复用。可选的外部背景仍保留损坏或缺失时的纸面回退。
- `lib/reading_widget_reference.dart` 在目标区域直接绘制背景。Android 原生小组件通过 `ReadingWidgetDesignViews.kt` 引用 `res/drawable/widget_season_*.xml`。调整构图或配色时同步检查两端。
- 保留书籍、日期、统计、隐私选项和备份格式。预览、离屏 PNG、设备相册保存和系统分享需分别验证。

原有图片的来源和选择记录见[历史审计](archive/2026-11-06-seasonal-art-audit.md)及[历史提示词](seasonal-art-prompts.json)。
