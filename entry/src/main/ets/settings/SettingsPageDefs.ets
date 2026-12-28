/**
 * 设置子页的配置定义（数据驱动）。
 *
 * 迁移来源：legado-with-MD3 的 MainRouteSettings* 系列（共 22 个路由）。
 * 上游每个子页都是独立的 Composable，但**形状高度同构**：分组标题 + 若干「开关 / 文本 /
 * 跳转 / 动作」行。本工程用「一份配置 + 一个通用壳」表达，避免 10 份 300 行的复制品，
 * 也让新增设置项变成纯数据改动。
 *
 * 值的持久化：统一走 utils/AppPrefs.ets，键前缀 `setting.`，例如 `setting.other.showLog`。
 * 这样既不改 DB schema，也不会因为进程重启丢设置。
 *
 * 诚实边界：本文件只声明**当前工程确实读得到**的设置项。上游有但本工程尚无消费方的项一律不写，
 * 避免出现「开关能拨但没有任何效果」的假设置。
 */

/** 一行设置的交互类型 */
export enum SettingKind {
  /** 开关（值 true/false） */
  SWITCH = 0,
  /** 文本输入 */
  TEXT = 1,
  /** 只读展示（版本、路径等） */
  INFO = 2,
  /** 点击跳转（route 必填） */
  NAV = 3
}

/** 一行设置 */
export class SettingItem {
  /** 持久化键（AppPrefs），INFO/NAV 类型可为空 */
  key: string = '';
  label: string = '';
  /** 副标题/说明 */
  subtitle: string = '';
  kind: SettingKind = SettingKind.SWITCH;
  /** SWITCH 的默认值 */
  defaultBool: boolean = false;
  /** TEXT 的默认值 */
  defaultValue: string = '';
  /** TEXT 的占位提示 */
  placeholder: string = '';
  /** NAV 的目标路由 */
  route: string = '';
  /**
   * 是否已有真实消费方。false = 原项目有这项、本工程还没接上，
   * UI 必须灰显并标「待实现」——不许给用户「拨了没反应」的假开关。
   */
  implemented: boolean = true;

  constructor(key: string, label: string, kind: SettingKind) {
    this.key = key;
    this.label = label;
    this.kind = kind;
  }

  /** 链式设置副标题 */
  desc(text: string): SettingItem {
    this.subtitle = text;
    return this;
  }

  /** 链式设置开关默认值 */
  on(def: boolean): SettingItem {
    this.defaultBool = def;
    return this;
  }

  /** 链式设置文本默认值与占位 */
  text(def: string, placeholder: string): SettingItem {
    this.defaultValue = def;
    this.placeholder = placeholder;
    return this;
  }

  /** 链式设置跳转目标 */
  to(route: string): SettingItem {
    this.route = route;
    return this;
  }

  /** 标记为「原项目有、本工程尚未实现」 */
  todo(): SettingItem {
    this.implemented = false;
    return this;
  }
}

/** 一个分组 */
export class SettingGroup {
  title: string = '';
  items: SettingItem[] = [];

  constructor(title: string, items: SettingItem[]) {
    this.title = title;
    this.items = items;
  }
}

/** 便捷构造 */
function sw(key: string, label: string, subtitle: string, def: boolean): SettingItem {
  return new SettingItem(key, label, SettingKind.SWITCH).desc(subtitle).on(def);
}

function txt(key: string, label: string, subtitle: string, def: string, placeholder: string): SettingItem {
  return new SettingItem(key, label, SettingKind.TEXT).desc(subtitle).text(def, placeholder);
}

function nav(label: string, subtitle: string, route: string): SettingItem {
  return new SettingItem('', label, SettingKind.NAV).desc(subtitle).to(route);
}

function info(label: string, subtitle: string): SettingItem {
  return new SettingItem('', label, SettingKind.INFO).desc(subtitle);
}

// ═══════════════════════════ 其它设置（MainRouteSettingsOther）═══════════════════════════

export const SETTINGS_OTHER_GROUPS: SettingGroup[] = [
  new SettingGroup('界面', [
    sw('setting.other.showBookIntro', '书详情显示简介', '关闭后书详情页不显示简介区块', true),
    sw('setting.other.showReadTime', '显示阅读时长', '任务列表与书架显示累计阅读时长', true),
    sw('setting.other.compactList', '紧凑列表', '列表项使用更小的行高，一屏显示更多', false),
  ]),
  new SettingGroup('阅读舒适度', [
    sw('reader.ruler', '阅读尺', '阅读时高亮当前阅读带、上下淡出；可在阅读页拖动色带', false),
    sw('reader.restReminder.enabled', '连续阅读休息提醒', '连续阅读达到设定时长后提醒休息与远眺', true),
    txt('reader.restReminder.minutes', '休息提醒间隔（分钟）', '范围 10–180 分钟，默认 40', '40', '40'),
  ]),
  new SettingGroup('行为', [
    sw('setting.other.confirmDelete', '删除前二次确认', '关闭后删除书籍不再弹确认框（不推荐，误删无法恢复）', true),
    sw('setting.other.keepScreenOn', '阅读时保持常亮', '阅读页不自动熄屏', true),
    sw('setting.other.volumeKeyPage', '音量键翻页', '用音量上/下键翻页，长按连续翻页', false),
    sw('setting.other.autoRefreshShelf', '启动时刷新书架', '进入应用自动检查书籍更新', false),
  ]),
  new SettingGroup('数据', [
    txt('setting.other.cacheDirName', '缓存目录名', '相对应用数据目录，改动后需重启生效', 'cache', 'cache'),
    nav('书源搜索质量统计', '查看连续失败降权与软熔断状态，可重置统计', 'pages/SourceQualityPage'),
    nav('同步管理', '进度、划线与设备清单跨设备同步，支持本地协同、WebDAV 与 KOSync', 'pages/SyncPage'),
  ]),
];

// ═══════════════════════════ 实验室（MainRouteSettingsLabConfig）═══════════════════════════

export const SETTINGS_LAB_GROUPS: SettingGroup[] = [
  new SettingGroup('实验性功能', [
    sw('setting.lab.enableJsEngine', 'JavaScript 引擎', '书源规则里的 @js 分支需要它；关闭可省内存', true),
    sw('setting.lab.strictRuleCheck', '规则严格校验', '导入书源时校验每条规则语法，更慢但更早发现问题', false),
    sw('setting.lab.xpathCache', 'XPath 缓存', '编译后的 XPath 缓存复用，长列表更快', true),
    sw('setting.lab.parallelParse', '并发解析', '章节并发解析（占用更多内存）', false),
  ]),
  new SettingGroup('调试', [
    sw('setting.lab.verboseLog', '详细日志', '把调试信息写入应用日志文件', false),
    sw('setting.lab.showPerfOverlay', '性能浮层', '在阅读页右上角显示帧率与耗时', false),
  ]),
];

// ═══════════════════════════ 翻译（MainRouteSettingsTranslation）═══════════════════════════

export const SETTINGS_TRANSLATION_GROUPS: SettingGroup[] = [
  new SettingGroup('翻译服务', [
    txt('setting.translate.endpoint', '翻译接口地址', '留空则使用内置默认接口', '', 'https://.../translate'),
    txt('setting.translate.apiKey', '接口密钥', '仅保存在本机，不上传', '', '可留空'),
    txt('setting.translate.targetLang', '目标语言', '如 zh / en / ja', 'zh', 'zh'),
  ]),
  new SettingGroup('翻译行为', [
    sw('setting.translate.autoTranslate', '打开时自动翻译', '进入外文书籍时自动开始翻译', false),
    sw('setting.translate.keepOriginal', '保留原文', '译文下方同时显示原文', true),
    sw('setting.translate.mergeParagraph', '合并段落', '把被切断的段落合并后再翻译，效果更自然', true),
  ]),
];

// ═══════════════════════════ 漫画（MainRouteSettingsManga）═══════════════════════════

export const SETTINGS_MANGA_GROUPS: SettingGroup[] = [
  new SettingGroup('阅读方式', [
    sw('setting.manga.rightToLeft', '从右到左翻页', '日漫习惯；关闭则从左到右', false),
    sw('setting.manga.cropBorders', '自动裁白边', '近似裁边：放大并裁掉四周约 4% 边缘', false),
    sw('setting.manga.doublePageLandscape', '横屏双页', '横屏时并排显示两页', true),
  ]),
  new SettingGroup('加载', [
    sw('setting.manga.preloadNext', '预加载下一页', '翻页更顺滑，但消耗更多流量', true),
    txt('setting.manga.quality', '图片质量', 'low / medium / high，影响解码精度与内存', 'high', 'high'),
  ]),
];

// ═══════════════════════════ 隐私（MainRouteSettingsPrivate）═══════════════════════════

export const SETTINGS_PRIVATE_GROUPS: SettingGroup[] = [
  new SettingGroup('数据保护', [
    sw('setting.private.hideRecent', '隐藏最近阅读', '首页不显示最近阅读卡片', false),
    sw('setting.private.maskTitles', '隐藏书名', '书架与列表里书名打码，需长按才显示', false),
    // 原文案写「禁用崩溃上报」但本应用从来没有上报，崩溃记录只写本机；
    // 这个开关实际控制的是「要不要留本机记录」，所以文案照实写
    sw('setting.private.disableCrashReport', '禁用崩溃记录', '关闭后崩溃不再写入本机记录（可在「关于 → 崩溃报告」查看已有记录）', false),
  ]),
  new SettingGroup('网络', [
    sw('setting.private.blockPrivateNet', '禁止访问局域网', '书源请求禁止指向 192.168/10.x 等私网地址', false),
    sw('setting.private.stripReferer', '去除 Referer', '请求时不带 Referer，减少被溯源', false),
  ]),
];

// ═══════════════════════════ 气泡（MainRouteSettingsBubble）═══════════════════════════

export const SETTINGS_BUBBLE_GROUPS: SettingGroup[] = [
  new SettingGroup('气泡样式', [
    // 以下两项对齐上游 PreferKey.paragraphBubblePackage / forceSoftwareParagraphBubble。
    // 原来这里有四项（气泡大小 / 不透明度 / 震动反馈 / 自动隐藏）—— 核对上游
    // PreferKey.kt 后确认那四项**原项目并不存在**，是本工程早期凭空写的，
    // 对齐上游 PreferKey.paragraphBubblePackage / forceSoftwareParagraphBubble。
    // 段评气泡渲染见 service/ParagraphBubbleService + ReaderPage.paragraphView。
    txt('setting.bubble.package', '段评气泡包', 'bubblePackages/<目录名>，留空用内置样式', '', '内置样式'),
    sw('setting.bubble.forceSoftware', '强制软件渲染', '段评气泡在某些机型上出现残影时打开', false),
  ]),
];

// ═══════════════════════════ 封面（MainRouteSettingsCover / CoverAlbums）═══════════════════════════

export const SETTINGS_COVER_GROUPS: SettingGroup[] = [
  new SettingGroup('封面来源', [
    sw('setting.cover.preferCustom', '优先自定义封面', '有自定义封面时不使用书源封面', true),
    sw('setting.cover.autoFillDouban', '从豆瓣等补全封面', '关闭后不再自动从豆瓣/Bangumi 等来源补全缺失封面', true),
    sw('setting.cover.strictMatch', '严格匹配书名和作者',
      '开启后价格/评分等资料必须同时匹配书名和作者，避免同名书串数据；关闭为模糊匹配（默认）', false),
    sw('setting.cover.cacheRemote', '缓存远程封面', '把封面下载到本地，省流量', true),
    txt('setting.cover.quality', '封面清晰度', 'low / medium / high', 'medium', 'medium'),
  ]),
  new SettingGroup('相册', [
    nav('封面相册', '管理已保存的自定义封面', 'pages/CoverAlbumsPage'),
  ]),
];

// ═══════════════════════════ 下载与缓存（MainRouteSettingsDownloadCache）═══════════════════════════

export const SETTINGS_DOWNLOAD_GROUPS: SettingGroup[] = [
  new SettingGroup('下载', [
    txt('setting.download.threadCount', '并发线程数', '同时下载的分片数，建议 4-8', '8', '8'),
    txt('setting.download.retry', '重试次数', '单个分片失败后的重试次数', '3', '3'),
    sw('setting.download.wifiOnly', '仅 Wi-Fi 下载', '移动网络下不自动下载', true),
  ]),
  new SettingGroup('缓存', [
    nav('缓存管理', '查看与清理章节缓存', 'pages/CacheManagePage'),
    nav('文件管理', '查看应用占用的文件', 'pages/FileManagePage'),
  ]),
];
