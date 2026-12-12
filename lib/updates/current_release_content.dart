import 'release_notices.dart';

class ReleaseSection {
  const ReleaseSection(this.title, this.items);
  final String title;
  final List<String> items;
}

const releaseFreeNotice = '**本项目完全免费，请勿购买所谓付费版、激活码或解锁服务。**';
const releaseProjectNotice =
    '纸间是一款本地优先的独立阅读应用，不连接任何在线书库。本地书籍由用户自行导入，安装包不附带小说文件。';
const releaseRightsNotice =
    '小说、封面和插图归各自权利人所有。请仅使用有权访问的内容，遵守来源网站规则，不得绕过访问限制、破解 DRM，或未经许可传播、出售内容。';
const releaseReadingNotice = '**书籍目录、正文、封面和插图从本地导入文件或已有历史缓存读取。**';
const releaseMaintenanceNotice = '项目以稳定维护为主，后续非必要不再发版。';
const _startup = '启动时直接进入首页或继续阅读，优化系统启动画面过渡，取消单独的书库等待页。';
const _import = '优化 TXT 分章、EPUB 写入和批量导入，优先加载当前页插图并预读相邻图片。';
const _paper = '改善纸页翻动中断和回弹时的闪烁，细化卷曲、阴影与翻页手感。';
const _shelf = '立体书架增加书脊、封板和页边细节，快速滑动时复用封面，进入阅读后释放缩略图。';
const _actions = '统一分类新建、封面选择、移除和图片导出操作，删除本机文件需再次确认。';
const _merge = '书籍配置和批量整理均可按书名正则匹配番外与外传，核对分卷顺序后保存。';
const _report = '阅读报告合并日期入口，新增热力说明、四种配色和可选签名，支持保存及分享 PNG。';
const _volume = '新增阅读页数和字数，按前台停留的可见内容统计，历史记录不补算。';
const _platform = '仅维护 Android 版本。';
const _changes = [_startup, _import, _paper, _shelf, _actions, _merge, _report, _volume, _platform];
const _androidInstall = '**Android ARM64**：已安装同签名正式版的用户可直接覆盖更新。';
const _backup = '升级、整理存储或同步前，请先备份重要书籍和阅读记录。';
const publicReleaseNotes =
    '''
### 免费使用，请勿付费

$releaseFreeNotice

$releaseProjectNotice

$releaseRightsNotice

$releaseReadingNotice

**$currentReleaseSourcePolicy**

### 本次更新

- $_startup
- $_import
- $_paper
- $_shelf
- $_actions
- $_merge
- $_report
- $_volume
- $_platform

### 后续维护

$releaseMaintenanceNotice

### 安装说明

- $_androidInstall

$_backup
''';
const currentReleaseNotes = publicReleaseNotes;
const currentReleaseSummary = [
  releaseFreeNotice,
  releaseReadingNotice,
  currentReleaseSourcePolicy,
  ..._changes,
  releaseMaintenanceNotice,
];
const currentReleaseSections = [
  ReleaseSection('重要说明 · 请务必阅读', [
    releaseFreeNotice,
    releaseProjectNotice,
    releaseRightsNotice,
    releaseReadingNotice,
    currentReleaseSourcePolicy,
  ]),
  ReleaseSection('本次更新与后续维护', [
    ..._changes,
    releaseMaintenanceNotice,
    _androidInstall,
    _backup,
  ]),
];
