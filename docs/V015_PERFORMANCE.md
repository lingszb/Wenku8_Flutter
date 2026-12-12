# v0.1.5 · 性能证据、实验和放行条件

[研究总览](V015_RESEARCH.md) · [设计提案](V015_DESIGN.md) · 基线 d816f56

结论按来源分级。A 为本轮直接运行的 Dart 数据，B 为仓库历史 Widget 对照，C 为源码推断与待测目标。A 和 B 的单位相同，测试环境和测量对象不同，不能横比。没有 Android 端端到端实测结果。

## A　书库元数据检索

[BookSearch.matches](../lib/book_search.dart#L40) 每次调用都将全角字符归一、转小写并移除部分标点。多个查询会重复处理相同书目。实际入口见 [LocalLibraryPreferences.filter](../lib/local_library_preferences.dart#L735) 和 [LibrarySearchRepository](../lib/library_search_repository.dart#L97)。本次测量仅涵盖元数据匹配，排除分类查找、排序、视图重建、I/O 和正文搜索。

Dart 3.13.7 stable，Linux x64，JIT，单进程，固定生成中文书目。每种规模预热 12 轮，正式 60 轮，6 种查询等频，交替前后顺序，取第 30 和 57 个有序样本。每次查询含新建查询对象和结果 ID 列表。候选方案在内存保留预处理字段并直接做包含判断，同时省去部分临时列表，无法把全部收益归给缓存。每种规模和查询均比较完整 ID 顺序，共 24 组匹配。时间单位为毫秒，每格 P50 / P95。

| 书目 | 原实现 | 预处理后重复查找 | 全量建表 | 校验和 |
| ---: | ---: | ---: | ---: | ---: |
| 100 | 0.442 / 0.636 | 0.027 / 0.054 | 0.329 / 0.493 | 12528 |
| 500 | 2.188 / 2.630 | 0.070 / 0.140 | 1.785 / 2.228 | 63192 |
| 2000 | 8.477 / 10.022 | 0.256 / 0.568 | 6.924 / 7.663 | 254856 |
| 5000 | 22.353 / 24.616 | 0.689 / 1.247 | 19.039 / 21.581 | 633408 |

第二次独立进程从本文附录复跑，四组校验和相同。5,000 本时原查询、预处理查询、建表的 P95 分别为 35.298、1.515、29.232 ms。尾部耗时波动明显，故只将其视为值得在真机复测的候选。

**决策**。按需取字段，沿用已有空查询短路。较大书库仅在用户开始搜索后按需构造索引，先复用首轮匹配的规范化结果，后续按修改的 ID 局部失效。首帧禁止全量建表。5,000 本全量建表 P95 已达 21.581 ms，在 UI 线程同步做仍有卡顿风险。先测增量构造，再评估长寿命 isolate 的消息复制成本。小书库保留原方案作为对照。

**还没证明的部分**。没有测峰值内存、长简介、复杂标签、重复分类名或中文输入法组合态。原始全部字段以外的 ID 精确匹配、仅标签、空标签、分类变更、搜索中删除、合订卷、大小写与全角标点必须差分测试。防止旧异步返回覆盖新查询。目标为 2,000 本真机输入至结果 P95 下降至少 20%，100 本中位数不劣化超过 5%，结果和排序完全一致。未达标不默认启用。

## B　立体书架的历史对照

[历史原表与方法](READER_PERFORMANCE.md#L62) 及 [同作业记录](https://github.com/lingszb/Wenku8_Flutter/actions/runs/48938759148/job/150518360899)。每格为 jumpTo 至 pump 结束 P95 毫秒，240 个样本。

| 版本 | 10 本循环 | 500 本非循环 | 500 本循环 |
| --- | ---: | ---: | ---: |
| efea5e4 探索前 | 46.40 | 46.72 | 357.38 |
| 34199ae 封面驻留 | 77.78 | 52.38 | 46.31 |
| 36cb73f 第三轮 | 79.10 | 49.87 | 46.39 |
| 795fd51 第四轮 | 43.17 | 31.02 | 26.77 |

默认配置第四轮比探索前 P95 低 7.0%，但峰值 61.31 仍高于 60.96。第四轮相比第三轮默认场景中位数从 7.00 升到 7.52。500 本循环改善很大，不能用它代替默认场景，也不能把历史 795fd51 当作 d816f56 的实测。下一轮必须先在现基线复测，重点观察滑动跨窗口时的连续慢帧。

## C　分场景实验单

以下目标均为建议的立项门槛。先采集基线，再逐项改，拒绝用单次最佳值验收。

| 场景与假设 | 方案及控制变量 | 读数、建议目标和停止条件 |
| --- | --- | --- |
| 启动。[main.dart](../lib/main.dart#L53) 等待初始化后 runApp，仅空尺寸时 deferFirstFrame。窗口有尺寸不等于已有可读内容 | 关闭续读、续读纯文、续读漫画、失联引用各做冷暖启动。标记原生启动、偏好完成、首个非空书位或正文、首次可响应。暂未检出 reportFullyDrawn，接入前不宣称测到完整显示时间 | 冷启动每组 20 次，记录 TTID、内容可用时间、逐帧空白数和误跳页。目标空白 0，内容可用 P95 改善 10%，不靠延长启动画面；初始化失败可重试 |
| 导入。[批处理](../lib/local_import_batch.dart#L99) 两轮串行，先准备整批再开始导入。重书可能阻塞首本 | 对比现状、逐本准备并提交、最多预备下一本。原书检查、摘要去重、提交仍串行。文件授权和清理归属不变，扫描确认必须等分类写入成功。首本写入与用户能打开分开打点 | 1 / 20 / 100 文件，含 TXT、纯文 EPUB、漫画、重复和损坏，引用与复制分开测。首本可读 P95 降 20%，总耗时不得回退超 5%，失败重试无重复，临时空间峰值不能增加 |
| 漫画。[ReaderIllustrationCache](../lib/reader_illustrations.dart#L42) 有 32 MiB 编码缓存与 pending 复用，常规 / 全屏宽度上限 1600 / 2400，不能把编码预算当作进程总内存 | 保留当前页最高优先级。对比固定相邻预读与按方向预读。突然逆翻取消尚未开始的远端排队，已在读的按 revision 过滤。后台不主动清空全部缓存，系统内存压力先丢远页 | 300 页夹具，顺翻、逆翻、来回、后台 30 秒、长图放大。分开记录字节命中、解码命中、首次非占位绘制、RSS/PSS 与错误页。目标转页至清晰图 P95 降 15%，峰值 PSS 增幅不超 5%，错图 0 |
| 立体书架。[窗口步长 8](../lib/archive_wave.dart#L68) 和[进入阅读后按键逐出缩略图](../lib/archive_wave.dart#L1138) 已存在 | 10 / 500 本，循环与非循环，固定同一组真实封面。慢拖、快速甩动、连续反向各 10 次。先只改离焦绘制，再只改预读，最后组合，比较当前步长与候选步长 | UI / raster P50、P95、P99，实际帧超时占比、最长连续超时、缩略图解码次数。默认配置超时占比相对下降 15%，任一场景 P50 不增超 5%，不得以移动更短距离换好成绩 |
| 纸页与玻璃。[纸页快照](../lib/reader_spine_turn.dart#L131) 使用纹理和顶点，shouldRepaint 恒真，不能单凭此断言每帧都重绘。[玻璃](../lib/native_effects.dart#L531) 有背景滤镜 | 同书同页比较静止、连续翻 50 页、拖至 40% 回弹、未加载时反向和浮层开合。先在时间线上定位快照和离屏层，再试静态几何复用、收窄裁切或降级远层模糊 | 取消时锚点不变，成功只结算一次，黑白闪帧与双触发 0。静止时无持续重拍。无真实栅格收益则保留原实现，不直接把 shouldRepaint 改成 false |

### 采集与复核规范

1. 使用同一设备、相同系统与 Flutter 版本、相同编译模式、同一书库快照和固定刷新率。Flutter profile 看 UI / raster；Android 可分析的非 Debug 构建看实际调度。禁止用 Debug APK 给出发布版帧率。采样前记录电量、发热、运行顺序、是否冷缓存。真机操作另行授权。
2. 60 / 90 / 120 Hz 对应帧节奏约 16.67 / 11.11 / 8.33 ms。[现有采集器](../lib/ui_frame_capture.dart#L35) 的 120 Hz 常量只适用于该目标。可变刷新率分段，无法确认时只报耗时。UI 和 raster 流水并行，不能相加后倒推 FPS。Android 12 以上另看 FrameTimingMetric.frameOverrunMs 正值，缺失指标标记不可用。
3. A/B 交替运行，冷启动独立清进程，缓存冷热分组。每段至少 120 帧且未截断，每场景收集至少 1,000 帧再报帧 P99。启动 20 次只报中位数、P95 与最大值。按轮保留数据并检查异常，基线为零时报告绝对差。轻微差异若落在跨轮波动内，结论为不确定。
4. 记录字段为 commit、mode、设备与系统、Hz、场景、规模、轮次、耗时、峰值 PSS、失败数与备注。禁止记录私人书名、路径、正文、访问令牌。任何错书、锚点漂移、文件丢失或热力图隐私泄露直接阻止放行。

参考 [Flutter 性能实践](https://docs.flutter.dev/perf/best-practices)、[isolate 与传输开销](https://docs.flutter.dev/perf/isolates)、[ImageCache.clear 的边界](https://api.flutter.dev/flutter/painting/ImageCache/clear.html)、[Android Macrobenchmark 指标](https://developer.android.com/topic/performance/benchmarking/macrobenchmark-metrics)。上述百分比为项目建议，不来自平台保证。

## 附录　复跑 A

在基线仓库根目录，以 UTF-8 将下方代码原样附到 lib/book_search.dart 的临时副本末尾，用 dart 运行该副本。须在同一文件才能引用私有规范化方法。最后三组数为原始查询、预处理查询和建表的 P50/P95，单位微秒。JIT 与宿主调度导致不同次运行有差异。此夹具只用默认全部字段，标签字符串已包括模拟分类，简介为空。

```dart
typedef Row = ({String title, String author, String tag, String id});
Row row(int i) => (
  title: '《旅行笔记》第Ｖ卷 · 城市 ${i % 41}（$i）',
  author: '笔名${i % 29}',
  tag: i.isEven ? '奇幻 短篇' : '推理 长篇',
  id: '$i',
);
const queries = ['旅', '旅行笔记', '城市 15', '#奇幻 笔名2', '不存在', '１０２'];
void main() {
  for (final size in [100, 500, 2000, 5000]) {
    final rows = List.generate(size, row);
    List<Row> prepare() => [
      for (final b in rows)
        (title: BookSearch._normalize(b.title), author: BookSearch._normalize(b.author),
         tag: BookSearch._normalize(b.tag), id: b.id),
    ];
    final index = prepare();
    List<int> search(bool cached, String query) {
      final pattern = BookSearch(query);
      final source = cached ? index : rows;
      return [
        for (final b in source)
          if (cached ? pattern.terms.every((t) => t.text.isNotEmpty &&
            (b.tag.contains(t.text) || (!t.tag &&
             (b.title.contains(t.text) || b.author.contains(t.text) || b.id.contains(t.text)))))
            : pattern.matches(title:b.title, author:b.author, tags:b.tag, id:b.id))
            int.parse(b.id),
      ];
    }
    for (final q in queries) {
      if (search(false,q).join(',') != search(true,q).join(',')) throw StateError(q);
    }
    final samples = [<int>[], <int>[], <int>[]];
    int sum = 0;
    for (int r = -12; r < 60; r++) {
      final q = queries[r % queries.length];
      for (final k in (r.isEven ? [2,0,1] : [1,0,2])) {
        final sw = Stopwatch()..start();
        sum += k == 2 ? prepare().length : search(k == 1,q).length;
        sw.stop();
        if (r >= 0) samples[k].add(sw.elapsedMicroseconds);
      }
    }
    print('$size checksum=$sum ${samples.map((s) {s.sort(); return "${s[29]}/${s[56]}";}).join(" ")}');
  }
}
```
