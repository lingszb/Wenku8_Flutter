# 本地导入与回读

本指南覆盖探索分支的 TXT 和 EPUB。沿 `lib/local_book_importer.dart` 和 `lib/local_books.dart` 区分读取、解析、落盘、目录发布与阅读回读。复用既有身份和权限，失败不得删除源文件或覆盖可读旧书。

## 内容边界

- TXT 见 `lib/local_text_import.dart` 与 `lib/local_text_storage.dart`。默认以最多 128 行一批处理。用第 127、128、129 行的标题、跨块 CRLF、BOM、代理对和无尾换行样本核对章节、源偏移及末批刷新。批大小变化时相应移动边界样本。
- EPUB 按阅读顺序收集单章内容与尾部插图后写入。关联模式核对压缩正文回读、锚点、图片归属、目录和源文件失效提示。对超长单章额外测峰值内存，避免一次驻留整书。
- 混合批次加入重复书、坏包和中途失败。分别检查成功项可见、正文可读、重试不重复、原有书签与标注可定位。库内可见时间与整批完成时间分别记录。

## 整理与验收

显式系列和书名正则候选分开核对。无系列番外可进入候选，存在作者冲突时检查误匹配；预览、取消和重新筛选不能修改原书。合订必须由用户确认。

运行 `flutter test test/epub_parsing_test.dart test/local_book_batch_test.dart --no-pub`。涉及目录扫描时补跑 `test/local_scan_test.dart`。真实存储权限、撤权和重启需另行授权，吞吐按[性能对照](PERFORMANCE.md)记录。
