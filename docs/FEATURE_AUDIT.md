# 纸间功能与组件审计

范围为阅读与书架探索分支的 Flutter 入口、状态写入、Android 平台实现及现有测试。静态扫描覆盖 lib 和 Android 主源码。下表列出能沿调用链核实的差异，不代表所有设备行为已验收。

## 同一操作在不同入口的差异

| 优先级 | 入口与证据 | 差异及处理 |
| --- | --- | --- |
| P0 | 单本配置、本地长按 `local_book_editor.dart`、`local_library_page.dart` → `local_book_removal.dart`，批量 `local_book_batch_page.dart` | 单本选择函数固定 files，确认后删除受管理的副本；批量另有只移出和恢复。建议先统一选择层，默认保留文件，删除保留二次确认和听书停止逻辑。本轮未改删除语义 |
| 已处理 | 单本配置、详情、批量移动 `book_categories.dart` | 旧批量页新建按钮在列表底部，独立输入框允许 160 字但存储只收 30 字。共用 chooseBookCategory，前置新建，保存分类后仍需点选目标。混合分类不预选 |
| P1 | 单本与批量的更换封面 | 单本支持图片、本书插图、合订分卷封面；批量使用 SimpleDialog，仅共用或按序选择图片。恢复按钮分别叫“恢复封面”和“恢复原封面”。建议共用来源面板与反馈，按选择数量展示适用来源 |
| P1 | 分类管理 `book_categories.dart` 和区域工具栏 `book_collection_region_toolbar.dart` | 前者自动分类分两次选择，后者双列级联并确认。两处“系列”和“标签”顺序不同。建议共享排序与空状态，保留宽窄布局 |
| P1 | 统计首页 `reading_statistics_page.dart` 与报告 `reading_report_page.dart` | 两处共用日期滚轮。统计页另有近 7、30、90、365 天并持久化，报告继承初始范围、后续选择仅影响本页。可统一快捷项，避免静默改写统计偏好 |
| P1 | 摘录 `quote_card.dart`、纪念 `reading_moments_ui.dart`、阅读报告 | 共用 GallerySaveButton 与平台接口。摘录可分页，纪念和报告共用单张离屏渲染。按钮及失败反馈仍分散，可共用操作栏，保留单页和多页差异 |
| P2 | `local_import_review.dart` 与 `local_series_editor.dart` | 推荐页用于预览系列及可选正则候选，手动编辑器可调分卷顺序和合并目标。应明确“推荐合并”和“管理分卷”用途，避免候选自动落库 |
| 已共用 | 本地与书架 `local_library_page.dart`、`pages.dart` | 已使用 BookCollectionViewOptions 和同一偏好，不重复设计新组件 |

## 未实现、占位和受限能力

| 能力 | 可复核证据 | 实际边界 |
| --- | --- | --- |
| 局域网续读 | `local_platform.dart`、`lan_reading_sync.dart`、`lan_reading_page.dart` | nearbyReading 固定关闭，初始化空操作，接收值恒空，解析会报不支持。与独立备份和云盘功能分开 |
| 听书声音增强 | `listening/enhancement.dart`、`enhancement_controls.dart` | 清晰、温暖和增益有数据模型，但配置与写入总是复位，无音效处理。系统与自定义朗读不受此结论影响 |
| 文档转换 | Android `BookArchiveImport.kt`、`portable_book_prepare.dart` | 原生入口只放行 TXT、EPUB。BookMarkupImport 无转换体，PDF 入口直接抛不支持。词典 MOBI 支持不等于可导入 MOBI 书籍 |
| 报告高级定制 | `reading_report_options.dart`、`reading_report_page.dart` | 模板、配色、签名、模块排序等保留选项模型，当前报告使用一套汇总卡片。PNG 保存分享已接入，未提供完整多模板编辑器 |
| 阅读页数和字数 | `reading_statistics_analysis.dart` | pagesRead、wordsRead 返回空。缺乏可靠计量，不以章节进度估算或展示虚构数据 |
| Harmony 相册原生控件 | `harmony_gallery_save_button.dart` | 公开 Flutter 入口返回空，注释说明隔离构建替换。不能据此判断其他发行包，Android 使用独立实现 |
| 在线文库功能 | [源码边界](SOURCE_BUILD.md) | 发现、账号、站点搜索、下载与在线续读按本地化方向移除。不是待恢复的占位项 |

扫描依据包括固定能力开关、空方法、固定返回值、显式报错和页面调用关系。平台通道未知方法的默认 notImplemented、普通空状态、模拟测试仓库和历史说明未单独作为缺失证据。
