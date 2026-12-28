/**
 * 设置项搜索索引（供 SettingsSearchPage 用，对应上游 MainRouteSettingsSearch）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/main/settings/SettingsSearchActivity.kt —— 上游把设置项做成可搜索的列表，
 *   搜到后直接跳到该项所在位置（MainRouteSettingsTarget / ReadTarget 就是它的落点）。
 *
 * 本工程的索引来源分两部分：
 *   ① 主设置页（SettingsPage）内的项 —— 那里是 @Builder 硬编码，没法反射，只能手工登记
 *   ② 8 个配置驱动的子页 —— 从 settings/SettingsPageDefs.ets 自动生成，不会漏
 *
 * 为什么不用「全量反射」：ArkTS 没有运行时可枚举的组件树，@Builder 体在编译期展开后
 * 无法反查 label。所以主设置页那 14 项手工维护一份；子页因为已经是数据驱动，
 * 直接遍历配置即可 —— 新增子页设置项只改配置，搜索自动跟上。
 */
import {
  SettingItem, SettingGroup, SettingKind,
  SETTINGS_OTHER_GROUPS, SETTINGS_LAB_GROUPS, SETTINGS_TRANSLATION_GROUPS,
  SETTINGS_MANGA_GROUPS, SETTINGS_PRIVATE_GROUPS, SETTINGS_BUBBLE_GROUPS,
  SETTINGS_COVER_GROUPS, SETTINGS_DOWNLOAD_GROUPS
} from './SettingsPageDefs';

/** 一条可搜索的设置项 */
export class SearchEntry {
  /** 展示名 */
  label: string = '';
  /** 所属分组（主设置页分区名，或子页标题） */
  section: string = '';
  /** 说明文字（搜索时会一起匹配） */
  detail: string = '';
  /** 额外搜索词：别名 / 俗称 / 英文，用空格分隔 */
  keywords: string = '';
  /** 跳转目标；空串表示就在设置主页（点后返回即可） */
  route: string = '';

  constructor(label: string, section: string, detail: string, keywords: string, route: string) {
    this.label = label;
    this.section = section;
    this.detail = detail;
    this.keywords = keywords;
    this.route = route;
  }

  /** 是否命中关键词（label / detail / keywords / section 任一包含即命中） */
  matches(kw: string): boolean {
    const k: string = kw.toLowerCase();
    return this.label.toLowerCase().indexOf(k) >= 0
      || this.detail.toLowerCase().indexOf(k) >= 0
      || this.keywords.toLowerCase().indexOf(k) >= 0
      || this.section.toLowerCase().indexOf(k) >= 0;
  }
}

/** 主设置页内的项（手工登记：@Builder 无法反射） */
const MAIN_SETTINGS_ENTRIES: SearchEntry[] = [
  new SearchEntry('字号', '阅读', '正文字号大小', '字体大小 font size', ''),
  new SearchEntry('行距', '阅读', '行高 = 字号 × 行距', '行高 行间距 line height', ''),
  new SearchEntry('段距', '阅读', '段落之间的空隙', '段落间距 paragraph', ''),
  new SearchEntry('字间距', '阅读', '0 为字库默认，负值收紧', '字距 letter spacing', ''),
  new SearchEntry('页边距', '阅读', '正文左右留白', '边距 margin padding', ''),
  new SearchEntry('首行缩进', '阅读', '0 = 不缩进，2 = 缩进两个汉字', '缩进 indent', ''),
  new SearchEntry('字体', '阅读', '正文字体选择', 'font 字型', ''),
  new SearchEntry('配色方案', '主题', '整套配色切换', '主题 颜色 theme color', 'pages/CustomThemePage'),
  new SearchEntry('深色模式', '主题', '跟随系统 / 浅色 / 深色', '夜间模式 暗色 dark mode', 'pages/CustomThemePage'),
  new SearchEntry('阅读背景色', '外观', '阅读页底色', '背景 background', ''),
  new SearchEntry('清空自定义背景色', '外观', '退回阅读主题的预设底色', '还原背景', ''),
  new SearchEntry('背景图', '外观', '阅读页背景图片', '壁纸 wallpaper', ''),
  new SearchEntry('清除背景图', '外观', '移除已设置的背景图片', '删除壁纸', ''),
  new SearchEntry('翻页方式', '翻页', '覆盖 / 滑动 / 无动画等', '翻页 动画 page flip', ''),
  new SearchEntry('繁简转换', '高级', '简体 ↔ 繁体转换', '简体 繁体 转换 chinese', ''),
  new SearchEntry('恢复默认设置', '高级', '字号/排版/主题/翻页/繁简一并还原', '重置 reset 还原', ''),
  // ── 跳转类入口 ──
  new SearchEntry('AI 设置', '更多', '服务商、API Key 与默认模型', 'ai 模型 大模型 llm', 'pages/AiSettingsPage'),
  new SearchEntry('网页浏览', '更多', '打开任意网页', 'webview 浏览器 browser', 'pages/WebViewPage'),
  new SearchEntry('语音设置', '其它', '引擎 / 音色池 / 多角色 / BGM / 音效', 'tts 朗读 voice 音色 bgm 引擎 多角色', 'pages/VoiceSettingsPage'),
  new SearchEntry('书源管理', '更多', '导入 / 校验 / 启停书源', '书源 source 导入', 'pages/BookSourcePage'),
  new SearchEntry('缓存管理', '更多', '章节缓存总览与清理', '缓存 cache 清理', 'pages/CacheManagePage'),
  new SearchEntry('备份与恢复', '更多', '本地 / WebDAV 备份与恢复', '备份 恢复 backup webdav', 'pages/BackupPage'),
  new SearchEntry('其它设置', '更多', '界面 / 行为 / 数据习惯', '杂项 other', 'pages/SettingsOtherPage'),
  new SearchEntry('封面', '更多', '封面来源与缓存', '封面 cover 图片', 'pages/SettingsCoverPage'),
  new SearchEntry('下载与缓存', '更多', '并发数 / 重试 / 仅 Wi-Fi', '下载 download 线程 并发', 'pages/SettingsDownloadPage'),
  new SearchEntry('翻译', '更多', '翻译接口、目标语言', '翻译 translate', 'pages/SettingsTranslationPage'),
  new SearchEntry('漫画', '更多', '翻页方向、裁边', '漫画 manga comic', 'pages/SettingsMangaPage'),
  new SearchEntry('气泡', '更多', '气泡大小、透明度', '气泡 bubble 悬浮', 'pages/SettingsBubblePage'),
  new SearchEntry('隐私', '更多', '数据保护与网络匿名', '隐私 privacy 安全', 'pages/SettingsPrivatePage'),
  new SearchEntry('实验室', '更多', '实验性功能与调试开关', '实验 lab 调试 debug', 'pages/SettingsLabPage'),
  new SearchEntry('文件管理', '更多', '查看与清理应用占用文件', '文件 file 目录', 'pages/FileManagePage'),
  new SearchEntry('书签', '更多', '全部书签', '书签 bookmark', 'pages/BookmarkPage'),
  new SearchEntry('阅读记录', '更多', '阅读时长与记录', '阅读记录 统计 record', 'pages/ReadRecordPage'),
  new SearchEntry('关于', '更多', '版本与许可', '关于 about 版本 version', 'pages/AboutPage')
];

/** 一个子页的配置 → 若干索引项 */
class SubPageDef {
  title: string = '';
  route: string = '';
  groups: SettingGroup[] = [];

  constructor(title: string, route: string, groups: SettingGroup[]) {
    this.title = title;
    this.route = route;
    this.groups = groups;
  }
}

const SUB_PAGE_DEFS: SubPageDef[] = [
  new SubPageDef('其它设置', 'pages/SettingsOtherPage', SETTINGS_OTHER_GROUPS),
  new SubPageDef('实验室', 'pages/SettingsLabPage', SETTINGS_LAB_GROUPS),
  new SubPageDef('翻译', 'pages/SettingsTranslationPage', SETTINGS_TRANSLATION_GROUPS),
  new SubPageDef('漫画', 'pages/SettingsMangaPage', SETTINGS_MANGA_GROUPS),
  new SubPageDef('隐私', 'pages/SettingsPrivatePage', SETTINGS_PRIVATE_GROUPS),
  new SubPageDef('气泡', 'pages/SettingsBubblePage', SETTINGS_BUBBLE_GROUPS),
  new SubPageDef('封面', 'pages/SettingsCoverPage', SETTINGS_COVER_GROUPS),
  new SubPageDef('下载与缓存', 'pages/SettingsDownloadPage', SETTINGS_DOWNLOAD_GROUPS)
];

/** 由配置生成索引项（子页设置项） */
function entriesOfSubPage(def: SubPageDef): SearchEntry[] {
  const out: SearchEntry[] = [];
  for (let i = 0; i < def.groups.length; i++) {
    const g: SettingGroup = def.groups[i];
    for (let j = 0; j < g.items.length; j++) {
      const it: SettingItem = g.items[j];
      // 只索引「有开关/输入」的真实设置项与跳转项；INFO 类没有可操作内容，跳过
      if (it.kind === SettingKind.INFO) {
        continue;
      }
      const section: string = `${def.title} · ${g.title}`;
      out.push(new SearchEntry(it.label, section, it.subtitle, '', it.route.length > 0 ? it.route : def.route));
    }
  }
  return out;
}

/** 全量索引（主设置页 + 8 个子页） */
export function buildSearchIndex(): SearchEntry[] {
  const all: SearchEntry[] = [];
  for (let i = 0; i < MAIN_SETTINGS_ENTRIES.length; i++) {
    all.push(MAIN_SETTINGS_ENTRIES[i]);
  }
  for (let i = 0; i < SUB_PAGE_DEFS.length; i++) {
    const sub: SearchEntry[] = entriesOfSubPage(SUB_PAGE_DEFS[i]);
    for (let j = 0; j < sub.length; j++) {
      all.push(sub[j]);
    }
  }
  return all;
}

/** 按关键词搜索；空关键词返回空数组（避免一进页面就糊一屏） */
export function searchSettings(index: SearchEntry[], keyword: string): SearchEntry[] {
  const kw: string = keyword.trim();
  if (kw.length === 0) {
    return [];
  }
  const out: SearchEntry[] = [];
  for (let i = 0; i < index.length; i++) {
    if (index[i].matches(kw)) {
      out.push(index[i]);
    }
  }
  return out;
}

/** 热门搜索建议（空关键词时展示） */
export const SETTINGS_SEARCH_SUGGESTIONS: string[] = [
  '字号', '深色模式', '配色', '缓存', '备份', '语音', '翻译', '隐私'
];
