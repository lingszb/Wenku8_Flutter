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
const _comicReader = '新增漫画阅读模式，支持从左到右、从右到左翻页和上下滚动，可缩放查看细节。';
const _pageTools = '支持拆分跨页、裁剪白边和放大镜，可通过底部缩略图或全卷总览跳转、标记页面。';
const _bookTypes = '导入时自动识别漫画与小说，书架显示类型图标，也可手动切换书籍类型。';
const _loading = '打开漫画时优先加载上次阅读的位置，跳转后优先加载目标章节和前后章节，减少等待。';
const _readingFixes = '优化漫画阅读进度恢复和偏好备份，修复全卷总览顶部重复横条及切换翻页方向时的闪烁问题。';
const _changes = [
  _comicReader,
  _pageTools,
  _bookTypes,
  _loading,
  _readingFixes,
];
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

- $_comicReader
- $_pageTools
- $_bookTypes
- $_loading
- $_readingFixes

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
