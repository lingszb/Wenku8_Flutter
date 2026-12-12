# 纸间功能与组件审计

范围为阅读与书架探索分支的 Flutter 入口、状态写入、Android 平台实现及现有测试。静态扫描覆盖 lib 和 Android 主源码。下表列出能沿调用链核实的差异，不代表所有设备行为已验收。

## 同一操作在不同入口的差异

| 优先级 | 入口与证据 | 差异及处理 |
| --- | --- | --- |
| 已处理 | 单本配置、本地长按 `local_book_editor.dart`、`local_library_page.dart` → `local_book_removal.dart`，批量 `local_book_batch_page.dart` | 共用移出和删除选项，删除本机文件需二次确认。 |
| 已处理 | 单本配置、详情、批量移动 `book_categories.dart` | 旧批量页新建按钮在列表底部，独立输入框允许 160 字但存储只收 30 字。共用 chooseBookCategory，前置新建，保存分类后仍需点选目标。混合分类不预选 |
| 已处理 | 单本与批量的更换封面 | 共用封面来源面板与恢复原封面文案。批量另支持按序选图。 |
| 已处理 | 分类管理 `book_categories.dart` 和区域工具栏 `book_collection_region_toolbar.dart` | 统一自动分类顺序，保留分步与双列布局。 |
| 已处理 | 统计首页 `reading_statistics_page.dart` 与报告 `reading_report_page.dart` | 复用快捷区间与自定义日期。报告独立调整，统计首页保存偏好。 |
| 已处理 | 摘录 `quote_card.dart`、纪念 `reading_moments_ui.dart`、阅读报告 | 共用 ImageExportActions，摘录保留分页操作。 |
| 已处理 | `local_import_review.dart` 与 `local_series_editor.dart` | 共用书名正则匹配。单本仅展示与本书有关的组，选中后核对并保存。 |
| 已共用 | 本地与书架 `local_library_page.dart`、`pages.dart` | 已使用 BookCollectionViewOptions 和同一偏好，不重复设计新组件 |

## 未实现、占位和受限能力

| 能力 | 可复核证据 | 实际边界 |
| --- | --- | --- |
| 局域网续读 | `local_platform.dart`、`lan_reading_sync.dart`、`lan_reading_page.dart` | nearbyReading 固定关闭，初始化空操作，接收值恒空，解析会报不支持。与独立备份和云盘功能分开 |
| 听书声音增强 | `listening/enhancement.dart`、`enhancement_controls.dart` | 清晰、温暖和增益有数据模型，但配置与写入总是复位，无音效处理。系统与自定义朗读不受此结论影响 |
| 文档转换 | Android `BookArchiveImport.kt`、`portable_book_prepare.dart` | 原生入口只放行 TXT、EPUB。BookMarkupImport 无转换体，PDF 入口直接抛不支持。词典 MOBI 支持不等于可导入 MOBI 书籍 |
| 报告高级定制 | `reading_report_page.dart` | 已支持配色和可选签名，模板切换与模块排序仍未开放 |
| 阅读页数和字数 | `pages.dart`、`reading_activity.dart` | 自 0.1.6 起记录可见内容，历史缺失不回填。详见[阅读统计](READING_STATISTICS.md) |
| 在线文库功能 | [源码边界](SOURCE_BUILD.md) | 发现、账号、站点搜索、下载与在线续读按本地化方向移除。不是待恢复的占位项 |

扫描依据包括固定能力开关、空方法、固定返回值、显式报错和页面调用关系。平台通道未知方法的默认 notImplemented、普通空状态、模拟测试仓库和历史说明未单独作为缺失证据。
