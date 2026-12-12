# 纸间 v0.1.5 · 液态玻璃与 Material 3 的取舍

2026-12-12 · 基于 [v0.1.4 / d816f56](https://github.com/lingszb/Wenku8_Flutter/tree/d816f561e7eae2fc7ba60c0c39f5f9fb7ce40f34) · 研究建议，未改应用 · [总览](V015_RESEARCH.md) · [三方案离线对照](V015_GLASS_LAB.html)

**建议保留浮动 Dock 和菜单外壳的玻璃，把阅读内容、密集操作和确认界面交给稳定的实色表面。** 最优先的改动是让读者能看出按没按下、选中了什么。然后才评估背景折射的收益。保留纸间自己的书架材质和纸页卷曲。

证据分为源码可确认、参数计算、待设备验证。本文没有在手机上观察 Android 合成帧。HTML 近似用色、层级和交互节奏，不具备 Flutter 着色器的光学效果。以下涉及视觉强弱、疲劳与速度感的判断均为评审假设。

## 1　从设置一路追到像素

| 层级 | 当前实现 | 能确认的表现与边界 |
| --- | --- | --- |
| Material 3 主题 | [novelTheme](../lib/app_ui.dart#L142) 开启 useMaterial3，支持原色、系统与自定义色，设置 InkRipple 和 Cupertino 主题。阅读页[单独映射纸张色与墨色](../lib/reader_appearance.dart#L55) | 主题、输入框、部分按钮等使用 M3 基础。自定义控件自己实现手势和按压。没有发现整套 M3 Expressive 动效接入，不能按原生 Compose 预期推断时长 |
| 玻璃入口 | [LiquidGlass](../lib/app_ui.dart#L707) → [NativeBackdrop](../lib/native_effects.dart#L504) → [EasyGlassSurface](../lib/easy_glass.dart#L45)。EASY_LIQUID_GLASS 默认开，依赖仓内 liquid_glass_easy 5.0.0 | 一般按钮未传 blur 时为 0。板面仍能有底色与折射，模糊和折射可独立存在。高对比、非透明普通面板走实色。开关、分段与滑杆走另一套 [AppControls](../lib/app_ui.dart#L216)，不能套用同一光学数值 |
| 设备差异 | [镜片选择](../third_party/liquid_glass_easy/lib/src/widgets/lens/liquid_glass_lens.dart#L575) 检查 shader filter、lite、加载状态及上级 View | 支持时可直接走 Impeller 背景滤镜。无支持且无捕获宿主时使用 Lite，未发现应用主动构建 LiquidGlassView。Lite 仍可能[执行背景模糊](../third_party/liquid_glass_easy/lib/src/widgets/components/liquid_glass_lite.dart#L225)。仅凭 Android 版本无法断言有完整折射 |
| 材质强度 | [GlassOptics](../lib/glass_optics.dart#L11) 传 1.33，Easy 层转换为 1 + (1.33 − 1) × 0.055 + activation × 0.006。高光、光晕、色散为 0 | 普通面板传给镜片的折射率约 1.01815，满激活 1.02415。AppControls 另设 1.03。强度刻意克制，纯色纸面缺少折射参照，差异更可能来自底色、边缘和位移。参数并非像素位移或性能读数 |
| 设置 | [模糊度 0–24，默认 8；不透明度 0–100%，默认 87%](../lib/pages.dart#L3279)。[浮层](../lib/app_ui.dart#L2116) 上限 12。[阅读边缘](../lib/reader_chrome.dart#L45) 按显示进度调节。AppControls 小镜片常用固定 10% alpha，底板另算 | 调 12 到 24 时，普通浮层自身模糊已封顶，边缘仍可变化。Dock 自身默认 blur 为 0，背后的边缘层仍会影响观感。不能把滑块理解为全界面相同强度 |
| 轻量模式 | [独立偏好](../lib/performance_preferences.dart#L21) 涵盖折射、背景模糊、边缘模糊、过渡、动态图标和 3D 书架。未启用模式时全部允许，首次启用且无已保存例外时全部关闭 | 关闭折射仍可能保留轻量板的 [BackdropFilter](../lib/native_effects.dart#L518)。关闭背景模糊也不代表滚动边缘关闭。开关只表示允许，最终还受设备、高对比与减动效设置影响 |

### 使用范围抽查

在 302 份 lib Dart 文件中按构造器/调用名加左括号检索，GlassTextButton 232 处 / 66 文件，GlassIconButton 94 / 39，ContentPanel 55 / 27，AppControls.toggle 27 / 20，AppControls.segments 12 / 10，ChoiceChip 4 / 4。含同名默认构造器定义，不含命名构造器；不是可见控件数、背景读取次数或耗时占比。

- [报告自定义](../lib/reading_report_page.dart#L70) 同时使用 ChoiceChip、SwitchListTile、TextFormField 和 FilledButton；[日期](../lib/reading_report_range.dart#L110) 使用玻璃分段；主页面另有 GlassTextButton 与 TextButton.icon。可在同一任务遇到三种选择反馈。
- [GlassChoiceGroup](../lib/glass_choices.dart#L59) 为每个选项生成 GlassTextButton。选中态向动作色混合 10%，语义有 selected。长列表收益更可能来自减少重复镜片，而不是给每项再叠阴影。现有批处理能共享部分背景，不能将 10 个按钮等同于 10 次全屏采样。
- [ContentPanel](../lib/app_ui.dart#L1391) 本身已是实色 Material 加描边。书架、书库不需要整页换肤；最先改共用操作层，保留已有纸张色、字体和封面。

## 2　当前动效究竟做了什么

| 场景 | 源码可确认 | 优化实验 |
| --- | --- | --- |
| 底部 Dock | [触摸](../lib/glass_dock.dart#L242) 按下立即响应，拖动每个事件跟进剩余距离的 80%，按速度拉伸，抬手弹簧吸附。[前景](../lib/glass_dock.dart#L499) 按接近程度变色，选中标签加粗。松手提交，无需等动画结束 | 保留跟手与取消。增加一个仅绘制的淡色选中底，选中图标保留实心或强调态。拖动预览与最终选中分开。先不增加第二层实时玻璃 |
| 普通按钮 | [按压](../lib/app_ui.dart#L723) 缩到 97%。ContentPanel 为 97.5%。[时长](../lib/motion_ui.dart#L17) 按下 120 ms、回弹 420 ms，和页面进入共用 enter | 首试 90–110 ms / 180–220 ms。点击同步提交，滚动抢占立即取消。不要直接全局缩短 enter，否则菜单、路由、分段一起变化 |
| 分段、滑杆 | 分段胶囊 420 ms。[滑杆](../lib/glass_controls.dart#L239) 有独立形变与减动效分支。快速切换时 420 ms 可能让上次运动和下一次操作相遇 | 短距离分段 180–240 ms，连续点选从当前位置重定向。滑杆手指位置和数值同步，抬手再收尾。不对数值本身做弹性插值 |
| 菜单、选区 | [菜单形变](../lib/app_ui.dart#L2155) 保留光学厚度并从来源展开；进入 420、退出 320 ms。选区悬浮层也有独立光学处理 | 小菜单 220–280 / 160–200 ms。只让外层变形，内文用不超调的淡入。保留选区、输入焦点和软键盘状态 |
| 书封转详情 | [有 coverHeroTag 才开启](../lib/pages.dart#L1065) 的纸页飞行动画为 1,000 / 840 ms，普通路由 420 / 320 ms。阅读器内翻页另有逻辑 | 保留特色，试 520–650 / 360–480 ms。实测“首次可操作”和“视觉结束”两条时间线；不能把动画时长直接称为打开耗时 |
| 图标和正文 | [图标](../lib/archive_icon_motion.dart#L7) 手势时长 640 ms、形态变化 380 ms。正文已有独立纸页和阅读工具栏 | 同一事件限一个主要空间变化，图标完成态立刻可判读。正文翻动时不额外加玻璃扫光，隐藏工具栏不持续刷新背景 |

### 四处值得先修的细节

1. **减动效时保留按下反馈。** [LiquidGlass](../lib/app_ui.dart#L767) 禁用水波与高亮，减少动态时缩放归一；[ContentPanel](../lib/app_ui.dart#L1405) 也禁用水波与高亮。触觉另有开关，普通文本按钮仅靠很弱的发光变化可能难辨。按住时给瞬时状态色，取消立即撤下，文本和触控区不动。全局开启 InkRipple 无法覆盖显式 NoSplash。
2. **清理无效或不对等的参数。** Dock 传 touchPosition，默认 [Easy 分支](../lib/native_effects.dart#L583) 没有传递这个位置，只有[旧路径](../lib/native_effects.dart#L984)写入 shader。DockSelectionLens 仅找到定义。LiquidGlass 的 elevated、shadowStrength 有字段和传参，在其 build 中未见消费。不能说整个 Dock 不跟手。先把触点用于平面选中指示，再决定删除旧参数还是接入镜片，不对外宣传局部追光。
3. **让视觉设置能看见实际作用。** 把“模糊度”改为“菜单与边缘模糊”，同屏放一块跨封面与文字的固定样例，旁注菜单上限 12。低性能关闭特效时写“当前轻量模式已关闭此效果”，保留正常模式偏好。不要把未启用状态伪装成滑杆无效。
4. **收窄设置预览的更新范围。** [拖动](../lib/pages.dart#L3287) 已在松手时才持久化，但[每次值变化](../lib/library_state.dart#L3710) 仍会依次通知 glassChanges、appearance、settings 与总监听。调用四个通知不等于发生四次整页重绘。先采样重建与布局，再试将预览值限制于当前面板，每帧最多合并一次，抬手才提交全局，取消还原。

## 3　比较与决定

| 场景 | A 延续现状 | B 推荐的分层混合 | C 实色基准 |
| --- | --- | --- | --- |
| 立体书架 | 浮动胶囊跟随书封底色 | 保留单层 Dock，实色选中标记；高速滑动先收远景阴影，不改书架停靠手感 | 固定色导航条，保留 3D 书架以隔离变量 |
| 本地、批量、设置 | 多个独立玻璃选项 | 实色分组、选中底色与对勾，主操作统一 FilledButton 语义，危险动作独立 | 全部同一实色表面，验证操作效率 |
| 阅读器 | 渐变边缘、工具层、纸页动画 | 正文与插图不加滤镜；工具栏出现时才启用外壳。漫画高频背景优先实底，选区菜单只保留一层 | 工具栏实底，保留原翻页方式 |
| 报告、分享 | 玻璃日期与标准表单混用 | 日期、选项、确认共用同一状态规范。报告及 PNG 使用确定底色，预览不随底下封面变化 | 报告表单全实色，数据与 B 一致 |

**建议按操作统一组件，不要求所有页面长得一样。** 一项开关用同一布尔适配器，短且互斥的 2–4 项用分段，长选项用可换行单选组；多选必须区分单选语义。共用 disabled、pressed、selected、focus 和触觉规则。实现上将材质选择放到外层，控件内部保留语义、键盘、手势和 48 dp 点击区。M3 的位置变化可用弹簧，色彩和透明度用不超调曲线。不要同时使用强按压缩放、水波和第二次触觉。

无障碍优先于风格。系统或应用明确减动效时关闭弹性、位移与飞行，保留即时状态。高对比时底色不透，选中不只靠色相。低性能与减动效分别测试，保持 [main.dart 的显式偏好边界](../lib/main.dart#L746)。首版不新增三套全局皮肤，A/B/C 仅用于对照。

## 4　可以量化的部分

本轮直接运行参数模型，使用仓库常量和 Flutter 3.47.9 的欠阻尼解。结果可以复算，不含触摸到显示的延迟、GPU 时间、真实像素或用户感受。

| 项目 | 模型与结果 | 解释 |
| --- | --- | --- |
| 吸附 | 质量 0.64、刚度 270、阻尼 19，静止起步走一格。首峰约 221.29 ms，超调 3.74%，以 1 ms 步进在 288 ms 后保持在目标 ±2% | 初始值已有轻微回弹。真实松手速度限在 ±5，目标距离可变；288 ms 不是控制器停止时间。先不增加阻尼或弹性 |
| 跟手 | 假设持续向前拖动、未触边、每秒 600 逻辑像素，位置每个事件跟进 80%。60 / 90 / 120 次输入每秒的稳态位置差约为 2.50 / 1.67 / 1.25 逻辑像素 | 每次输入固定插值导致手感随事件频率变化，事件率与屏幕刷新率不是同一量。选中颜色可直接跟手，拉伸独立保留缓动。若真机可见不一致，试用 1 − 0.2^(Δt / 16.67 ms) 并处理第一帧与异常时间差 |
| 透明度 | 假设浅色 #FEFDF8 板覆盖纯黑，#181818 字，sRGB 通道简单混合。板 alpha 0.25、0.40、0.50、0.60、0.87 对比度依次为 1.69、3.05、4.40、6.13、12.95 | 普通字以 4.5:1 为设计检查线。默认示例留有余量，50% 在这个极端样例已不足。不能据此全局钳制到 60%。深色、用户调色、真实滤镜、二级字和漫画须对最终合成结果单独采样 |

### 性能验证顺序

1. **先辨认渲染路径。** 在性能构建记录 GPU、系统、Flutter 版本、刷新率、明暗主题和六个偏好。GLASS_RENDER_DIAGNOSTIC 只报告 shader filter 支持，需补记实际镜片模式、缓存/加载状态和 fallback。不要将 EASY_LIQUID_GLASS=false 当作关闭玻璃，它选择旧实现；对照组须真正关闭折射、背景模糊和边缘模糊，并保留 3D、过渡和图标。
2. **先分离成本再评估风格。** 同机固定 500 本与同一张高频漫画，逐项切换折射、面板模糊、边缘模糊，完整组合共 8 组。先做快速筛查，再对 A/B/C 交替跑 10 轮。单独比较减少动态与高对比。若同时关掉书架或改掉转场时间，不得把速度提升归给滤镜。
3. **覆盖五个压力点。** 冷启动到真实首页；快速甩动书架后立刻切 Dock；阅读器展开与收起工具栏各 20 次；连续拖模糊和不透明度 10 秒；设置列表和弹窗重叠时滚动。每轮记录 UI / raster P50、P95、P99、实际超时帧比、最长连续超时、首反馈时间、错触与峰值 PSS。细则见[性能协议](V015_PERFORMANCE.md)。
4. **先验证后优化。** [启动](../lib/main.dart#L95) 并行等待字体、书库、音频和特效，[默认预热](../lib/native_effects.dart#L62) 包含 shader 加载与 32×32 离屏输出。记录各任务完成时间，仅当它经常成为最后完成项才试延后非首屏特效。不能为缩短纸面启动时间造成先实色后玻璃的闪变。观察 [EasyGlassSurface](../lib/easy_glass.dart#L66) 的批处理和独立 morph，保留输入焦点。边缘使用独立 mask，不合并相交的背景滤镜。
5. **推荐放行线。** B 在默认 10 本、500 本和漫画场景均不能出现错位、重影或丢触。相对 A，至少一个压力场景 raster P95 降 15% 或超时帧比相对降 20%，其他场景 P95 不增加超过 5%。若已接近零，改报绝对差值。对 5 位试用者随机改变展示顺序，记录能否辨认选中分类、能否中断返回、是否误触和偏好。改善不明显则保留简单实现。上述数字为建议目标，当前没有真机成绩。

### 交付次序

- P0，小改可独立验收。补齐减动效按压状态、分类选中标识、玻璃设置预览说明；统一报告与批量页的选项语义。新增 Widget 测试覆盖按下、取消、禁用、TalkBack 选中、高对比和 2 倍字号。
- P1，先对照再合入。分离短反馈与路由时长，卡片不继承整页 420 ms。选中背景先用单层绘制。限制高频设置通知范围，验证中断后无旧值回写。
- P2，取决于渲染证据。进一步优化镜片批处理、曝光区域与预热，验证真机后决定是否要增加触点局部折射。任何失败保留原玻璃开关与配置，不能要求重建书库。

### 参考与限制

- [Flutter ThemeData.useMaterial3](https://api.flutter.dev/flutter/material/ThemeData/useMaterial3.html) 用于界定默认 Material 组件的影响范围。[Android MotionScheme](https://developer.android.com/reference/kotlin/androidx/compose/material3/MotionScheme) 提供空间与效果分类思路。建议时长由本项目试验决定，没有照搬 Compose。
- [Apple Materials](https://developer.apple.com/design/human-interface-guidelines/materials) 的导航层和内容层区分可借鉴，但纸间仍使用 Android 输入、返回与无障碍约定。
- [Flutter BackdropFilter](https://api.flutter.dev/flutter/widgets/BackdropFilter-class.html)、[Impeller](https://docs.flutter.dev/perf/impeller)、[WCAG 对比度](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html) 分别用于渲染边界、设备分组和文本对比度检查。
- 环境中 Flutter 依赖的离线缓存不完整，未跑应用或 Android 渲染测试。离线 HTML 以 CSS 近似三组方案，暗色简化为固定底色。模拟 DOM 检查只验证状态同步，未验证真实浏览器与设备视觉。

### 附录 · 在仓库根目录用 Python 3 复算

```python
import math,re
from pathlib import Path
s=Path('lib/motion_ui.dart').read_text()
m,k,c=[float(re.search(n+r': ([.0-9]+)',s)[1]) for n in ['mass','stiffness','damping']]
r=c/(2*m)
w=math.sqrt(k/m-r*r)
def value(t):
    return 1-math.exp(-r*t)*(math.cos(w*t)+r/w*math.sin(w*t))
print('peak ms / overshoot %',round(math.pi/w*1000,2),round((value(math.pi/w)-1)*100,2))
print('last sample outside 2% in ms',max(i for i in range(1001) if abs(value(i/1000)-1)>.02))
for hz in (60,90,120):
    lag=flow=0
    for _ in range(hz):
        lag=(lag+600/hz)*(1-.8)
        flow+=(min(24,600*.028)-flow)*.55
    print(hz,round(lag,3),round(flow,2))
def L(rgb):
    def f(u):return u/12.92 if u<=.04045 else ((u+.055)/1.055)**2.4
    return sum(a*f(b/255) for a,b in zip([.2126,.7152,.0722],rgb))
for alpha in (0,.25,.4,.5,.6,.87,1):
    bg=L([alpha*v for v in (254,253,248)])
    fg=L([24]*3)
    print(alpha,round((max(bg,fg)+.05)/(min(bg,fg)+.05),2))
```
