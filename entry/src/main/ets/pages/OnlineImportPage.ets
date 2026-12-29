/**
 * 在线一键导入（对齐上游 OnLineImportActivity + Import*RuleViewModel）。
 *
 * 上游格式：`legado://import/{path}?src={url}`（旧协议 yuedu:// 等价）。
 * 订阅页/任意网页里点「一键导入」时，由 Web 组件的 onOverrideUrlLoading 拦截后跳到这里。
 * （不用 onLoadIntercept：它连初始 loadUrl 都会回调，异常会让首页加载卡成空白页。）
 *
 * 分流策略（与上游 OnLineImportActivity.path 分支一致）：
 *   · bookSource / rssSource → 跳到已有导入面板（保留覆盖策略选择，不静默写库）
 *   · replaceRule / textTocRule / dictRule / httpTTS → 拉取解析 → **预览勾选** → 只导入选中项
 *   · theme → 从主题 JSON 取主色种子，存为 CUSTOM# 配色并应用
 *   · readConfig → 下载 zip（Content-Type: zip/octet-stream）解出 readConfig.json，
 *     映射到本工程 ReaderSettings 落盘
 *   · addToBookshelf → 复用书源页已有的「按链接匹配书源 → 打开详情」链路
 *   · 其它未知类型 → 先按 determineType 嗅探（zip=排版 / JSON 按字段判定），仍不认识才如实提示
 *
 * 预览勾选对齐上游 ImportReplaceRuleViewModel / ImportTxtTocRuleViewModel /
 * ImportDictRuleViewModel：解析后逐条与数据库比对，已存在的默认不勾选，
 * 用户可全选/取消；替换规则支持「设分组 / 追加到原分组」。
 *
 * 边界：上游的 ReadBookConfig.Config 字段比本工程 ReaderSettings 多得多，
 * 这里只映射双方都有的排版字段（字号/行距/段距/页边距/缩进/主题档位），
 * 不认识的字段不写库也不报错；背景图/字体二进制不导入。
 */
import { TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { parseImportUri, ImportIntent, kindLabelOf, pageHintOf, determineImportKind, looksLikeHttpUrl,
  kindOfJsonContent, isKindSupported,
  KIND_BOOK_SOURCE, KIND_RSS_SOURCE, KIND_REPLACE_RULE, KIND_TEXT_TOC_RULE,
  KIND_HTTP_TTS, KIND_DICT_RULE, KIND_THEME, KIND_READ_CONFIG, KIND_ADD_TO_SHELF,
  KIND_DETERMINE, KIND_UNKNOWN } from '../core/QrImport';
import { HttpClient, HttpRequest, StrResponse } from '../net/HttpClient';
import { DbProvider } from '../data/db/DbProvider';
import { ReplaceRuleDao, ReplaceRuleRow,
  REPLACE_RULE_MIN_ORDER, REPLACE_RULE_DEFAULT_TIMEOUT } from '../data/dao/ReplaceRuleDao';
import { DictRuleDao, TxtTocRuleDao } from '../data/dao/SmallRuleDaos';
import { DictRule } from '../core/DictRule';
import { TxtTocRule } from '../core/TxtTocRule';
import { HttpTTS } from '../core/HttpTTS';
import { TtsEngineStore, TtsEngineConfig } from '../playback/TtsEngineStore';
// TtsEngineConfig.fromHttpTts 在 TtsEngineStore.ets 内定义，见 TtsEngineConfig 类
import { JsonUtils } from '../utils/JsonUtils';
import { ToastHelper } from '../ui/ToastHelper';
import { common } from '@kit.AbilityKit';
import { zlib } from '@kit.BasicServicesKit';
import { FileUtils } from '../utils/FileUtils';
import { loadCustomThemes, saveCustomTheme, applyCustomTheme } from '../viewmodel/CustomThemeViewModel';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { CustomThemeEntry, schemeNameOfSeed } from '../theme/CustomThemeRegistry';
import { ReaderSettings, FileReaderSettingsStore } from '../viewmodel/ReadBookViewModel';
import { ReaderThemeMode } from '../theme/ReaderTheme';
import { HIcon } from '../ui/HarmonyIcon';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_BODY_M,
  HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON
} from '../theme/HmosTokens';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { Md3ColorScheme, ThemeTokens,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 与上游 OnLineImportViewModel 一致：去掉这个尾部标记后再发请求 */
const NO_UA_SUFFIX: string = '#requestWithoutUA';
/** 上游 ReadBookConfig.configFileName（注意不是 config.json） */
const READ_CONFIG_FILE_NAME: string = 'readConfig.json';
const READ_CONFIG_ZIP_NAME: string = 'online_read_config.zip';
const READ_CONFIG_DIR_NAME: string = 'online_read_config';

/** 一个待导入的主题配置（上游 ThemeConfigStore.Config 的最小等价） */
class ThemeImportEntry {
  name: string = '';
  seed: number = -1;
  exists: boolean = false;
  selected: boolean = false;

  constructor(name: string, seed: number, exists: boolean) {
    this.name = name;
    this.seed = seed;
    this.exists = exists;
    this.selected = !exists;
  }
}

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 颜色值（0xRRGGBB 数字 / #RRGGBB / #AARRGGBB / 10 进制字符串）→ 种子色 */
function colorToSeed(raw: ESObject): number {
  if (typeof raw === 'number') {
    const n: number = raw as number;
    return Number.isFinite(n) && n >= 0 && n <= 0xFFFFFF ? Math.trunc(n) : -1;
  }
  if (typeof raw !== 'string') {
    return -1;
  }
  let text: string = (raw as string).trim().replace(/^#/, '').replace(/^0x/i, '');
  if (text.length === 8) {
    text = text.substring(2);
  }
  if (text.length === 6) {
    const n: number = Number.parseInt(text, 16);
    return Number.isNaN(n) ? -1 : n;
  }
  if (/^\d+$/.test(text)) {
    const n: number = Number.parseInt(text, 10);
    return n >= 0 && n <= 0xFFFFFF ? n : -1;
  }
  return -1;
}

/** 把对象或单元素数组都归一化成对象数组 */
function objectArray(text: string): Record<string, ESObject>[] {
  const value: ESObject = JsonUtils.parseValue(text);
  const items: ESObject[] = [];
  if (Array.isArray(value)) {
    const arr: ESObject[] = value as ESObject[];
    for (let i = 0; i < arr.length; i++) {
      items.push(arr[i]);
    }
  } else if (value !== null && typeof value === 'object') {
    items.push(value);
  }
  const out: Record<string, ESObject>[] = [];
  for (let i = 0; i < items.length; i++) {
    const item: ESObject = items[i];
    if (item !== null && typeof item === 'object') {
      out.push(item as Record<string, ESObject>);
    }
  }
  return out;
}

/**
 * 主题 JSON → 待导入主题列表。上游 ThemeConfigStore.Config 的主色键是
 * primaryColor（字符串色值），本工程自定义主题只吃一个 0xRRGGBB 种子色，
 * 所以取 primaryColor 作为种子；同时兼容常见的 seed/primary 等导出格式。
 */
export function themeConfigsFromJson(text: string, exists: boolean = false): ThemeImportEntry[] {
  const items: Record<string, ESObject>[] = objectArray(text);
  const keys: string[] = ['primaryColor', 'themeColor', 'cPrimary', 'seed', 'seedColor',
    'primary', 'themeColorPrimary', 'colorPrimary', 'primaryColorHex', 'color'];
  const out: ThemeImportEntry[] = [];
  for (let i = 0; i < items.length; i++) {
    const obj: Record<string, ESObject> = items[i];
    let seed: number = -1;
    for (let k = 0; k < keys.length && seed < 0; k++) {
      seed = colorToSeed(obj[keys[k]]);
    }
    if (seed < 0) {
      continue;
    }
    const name: string = JsonUtils.getString(obj, 'themeName',
      JsonUtils.getString(obj, 'name', JsonUtils.getString(obj, 'title', '')));
    out.push(new ThemeImportEntry(name, seed, exists));
  }
  return out;
}

/** 主题 JSON → 种子色（0xRRGGBB）。取第一条可识别的主色，找不到返回 -1。 */
export function themeSeedFromJson(text: string): number {
  const configs: ThemeImportEntry[] = themeConfigsFromJson(text);
  return configs.length > 0 ? configs[0].seed : -1;
}

/** 主题名（themeName / name / title 依次尝试） */
export function themeNameFromJson(text: string): string {
  const items: Record<string, ESObject>[] = objectArray(text);
  if (items.length === 0) {
    return '';
  }
  return JsonUtils.getString(items[0], 'themeName',
    JsonUtils.getString(items[0], 'name', JsonUtils.getString(items[0], 'title', '')));
}

/**
 * 上游 ReadBookConfig.Config（readConfig.json）→ 本工程 ReaderSettings。
 * 只映射双方都有的排版字段：字号 / 行距 / 段距 / 字距 / 页边距 / 首行缩进 / 背景档位。
 * 上游的字体文件、背景图、高亮规则不导入（本工程没有等价落盘位置）。
 */
export function readerSettingsFromStyleJson(text: string, base: ReaderSettings): ReaderSettings {
  const out = new ReaderSettings(base);
  const items: Record<string, ESObject>[] = objectArray(text);
  if (items.length === 0) {
    return out;
  }
  const obj: Record<string, ESObject> = items[0];
  out.fontSize = JsonUtils.getInt(obj, 'textSize', JsonUtils.getInt(obj, 'fontSize', out.fontSize));
  // 上游 lineSpacingExtra 是 dp 增量，本工程用倍数（1.0 = 行高本身）
  const extra: number = JsonUtils.getInt(obj, 'lineSpacingExtra', -1);
  if (extra >= 0) {
    out.lineSpacing = 1 + extra / (out.fontSize > 0 ? out.fontSize : 20);
  } else {
    out.lineSpacing = JsonUtils.getInt(obj, 'lineSpacing', out.lineSpacing);
  }
  out.paragraphSpacing = JsonUtils.getInt(obj, 'paragraphSpacing', out.paragraphSpacing);
  out.letterSpacing = JsonUtils.getInt(obj, 'letterSpacing', out.letterSpacing);
  // 上游左右边距分开存，本工程只有一个 pagePadding，取平均
  const padLeft: number = JsonUtils.getInt(obj, 'paddingLeft', -1);
  const padRight: number = JsonUtils.getInt(obj, 'paddingRight', -1);
  if (padLeft >= 0 && padRight >= 0) {
    out.pagePadding = Math.round((padLeft + padRight) / 2);
  } else {
    out.pagePadding = JsonUtils.getInt(obj, 'pagePadding', out.pagePadding);
  }
  // 上游 paragraphIndent 是全角空格串，本工程按字符数记
  const indent: string = JsonUtils.getString(obj, 'paragraphIndent', '');
  if (indent.length > 0) {
    out.firstLineIndent = indent.split('　').length - 1;
  } else {
    out.firstLineIndent = JsonUtils.getInt(obj, 'firstLineIndent', out.firstLineIndent);
  }
  const bg: number = colorToSeed(obj['bgStr']);
  const resolvedBg: number = bg >= 0
    ? bg
    : JsonUtils.getInt(obj, 'bgColor', JsonUtils.getInt(obj, 'backgroundColor', -1));
  if (resolvedBg >= 0) {
    const r: number = (resolvedBg >> 16) & 0xff;
    const g: number = (resolvedBg >> 8) & 0xff;
    const b: number = resolvedBg & 0xff;
    const bright: number = (r + g + b) / 3;
    if (bright < 60) {
      out.themeMode = ReaderThemeMode.PURE_BLACK;
    } else if (bright < 128) {
      out.themeMode = ReaderThemeMode.NIGHT;
    } else if (bright > 200 && g > r && g > b) {
      out.themeMode = ReaderThemeMode.EYE_CARE;
    } else if (r > b + 20 && g > b + 10) {
      out.themeMode = ReaderThemeMode.PARCHMENT;
    } else {
      out.themeMode = ReaderThemeMode.PAPER;
    }
  }
  out.normalize();
  return out;
}

/** 预览行：一条待导入规则 + 是否已存在 + 勾选状态（对齐上游 selectStatus） */
class ImportPreviewRow {
  index: number = 0;
  title: string = '';
  summary: string = '';
  exists: boolean = false;
  selected: boolean = false;

  constructor(index: number, title: string, summary: string, exists: boolean) {
    this.index = index;
    this.title = title;
    this.summary = summary;
    this.exists = exists;
    // 上游 comparisonSource()：已存在默认不勾选，新增默认勾选
    this.selected = !exists;
  }
}

@Entry
@Component
struct OnlineImportPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private title: string = '在线导入';
  @State private srcUrl: string = '';
  @State private statusText: string = '';
  @State private errorText: string = '';
  @State private resultText: string = '';
  @State private busy: boolean = false;
  @State private canImport: boolean = false;
  @State private targetPage: string = '';

  // ── 预览勾选状态 ──
  @State private showPreview: boolean = false;
  @State private previewRows: ImportPreviewRow[] = [];
  @State private groupName: string = '';
  @State private addToGroup: boolean = false;

  private intent: ImportIntent = new ImportIntent();
  /** 扫码得到的裸 JSON（不经过网络下载时直接用） */
  private rawText: string = '';
  /** 解析后的强类型对象（与 previewRows 按下标一一对应，只导入勾选的） */
  private replaceRules: ReplaceRuleRow[] = [];
  private tocRules: TxtTocRule[] = [];
  private dictRules: DictRule[] = [];
  private ttsConfigs: TtsEngineConfig[] = [];
  private themeConfigs: ThemeImportEntry[] = [];

  aboutToAppear(): void {
    const params: ESObject = router.getParams();
    const record: Record<string, ESObject> | null =
      (params === undefined || params === null) ? null : params as Record<string, ESObject>;
    const rawUrl: string = record === null || record['url'] === undefined ? '' : `${record['url']}`;
    const rawText: string = record === null || record['text'] === undefined ? '' : `${record['text']}`;
    if (rawUrl.length > 0) {
      this.intent = parseImportUri(rawUrl);
      this.srcUrl = this.intent.srcUrl;
      // 深链的 path 不认识（分享站自定义的 /booksource、/book-source 之类）但带了地址：
      // 不要直接报「无法识别这个导入类型」，按 determine 下载后嗅探真实类型。
      if (this.intent.kind === KIND_UNKNOWN && this.srcUrl.length > 0) {
        this.intent.kind = KIND_DETERMINE;
        this.intent.kindLabel = kindLabelOf(KIND_DETERMINE);
      }
      if (this.srcUrl.length === 0) {
        this.errorText = '这个链接里没有导入地址（缺少 src 参数）';
        return;
      }
    } else if (rawText.length > 0 && looksLikeHttpUrl(rawText)) {
      // 有的入口把「分享地址」塞在 text 里传进来（不是 url）。
      // 不认出来就会掉进 kindOfJsonContent → unknown → 「无法识别这个导入类型」。
      this.intent = parseImportUri(rawText);
      this.srcUrl = this.intent.srcUrl.length > 0 ? this.intent.srcUrl : rawText.trim();
      this.intent.kind = KIND_DETERMINE;
      this.intent.kindLabel = kindLabelOf(KIND_DETERMINE);
    } else if (rawText.length > 0) {
      this.rawText = rawText;
      this.intent.raw = rawText;
      const kindParam: string = record === null || record['kind'] === undefined
        ? '' : `${record['kind']}`;
      this.intent.kind = kindParam.length > 0 ? kindParam : kindOfJsonContent(rawText);
      this.intent.kindLabel = kindLabelOf(this.intent.kind);
      if (!isKindSupported(this.intent.kind)) {
        this.errorText = 'JSON 格式不对：没有识别出书源 / 订阅 / 规则 / 主题';
        return;
      }
    } else {
      this.errorText = '没有收到导入内容';
      return;
    }
    this.title = this.intent.kindLabel.length > 0 ? `导入${this.intent.kindLabel}` : '在线导入';
    if (this.intent.kind === KIND_BOOK_SOURCE) {
      this.goImportPage('pages/BookSourcePage');
      return;
    }
    if (this.intent.kind === KIND_RSS_SOURCE) {
      this.goImportPage('pages/RssSourceManagePage');
      return;
    }
    if (this.intent.kind === KIND_ADD_TO_SHELF) {
      this.goBookSourcePageForBook();
      return;
    }
    this.canImport = isKindSupported(this.intent.kind);
    this.targetPage = this.pageForKind(this.intent.kind);
    if (!this.canImport) {
      const hint: string = pageHintOf(this.intent.kind);
      this.statusText = hint.length > 0
        ? `本工程还没有「${this.intent.kindLabel}」的等价导入器，可到「${hint}」手动导入。`
        : '无法识别这个导入类型。';
      return;
    }
    // 与上游 OnLineImportActivity 一致：进入页面即开始下载/解析，不需要再点一次按钮
    this.prepareImport().catch((e: Error): void => {
      this.errorText = `导入失败：${e.message}`;
    });
  }

  private pageForKind(kind: string): string {
    switch (kind) {
      case KIND_REPLACE_RULE:
        return 'pages/ReplaceRulePage';
      case KIND_TEXT_TOC_RULE:
        return 'pages/TxtTocRulePage';
      case KIND_DICT_RULE:
        return 'pages/DictRulePage';
      case KIND_HTTP_TTS:
        return 'pages/VoiceSettingsPage';
      case KIND_THEME:
        return 'pages/CustomThemePage';
      case KIND_READ_CONFIG:
        return 'pages/BookReadConfigPage';
      default:
        return '';
    }
  }

  /** 书源/订阅源：复用已有导入面板，让用户自己选覆盖策略 */
  private goImportPage(url: string): void {
    this.statusText = '正在打开导入界面…';
    router.replaceUrl({
      url: url,
      params: { qrImport: this.srcUrl }
    }).catch((e: Error): void => {
      this.statusText = '';
      this.errorText = `打开导入界面失败：${e.message}`;
    });
  }

  /** addToBookshelf：复用书源页的「匹配书源 → 打开详情」链路 */
  private goBookSourcePageForBook(): void {
    this.statusText = '正在查找书籍详情…';
    router.replaceUrl({
      url: 'pages/BookSourcePage',
      params: { openBookUrl: this.srcUrl }
    }).catch((e: Error): void => {
      this.statusText = '';
      this.errorText = `打开书源页失败：${e.message}`;
    });
  }

  private cleanUrl(): string {
    return this.srcUrl.endsWith(NO_UA_SUFFIX)
      ? this.srcUrl.substring(0, this.srcUrl.length - NO_UA_SUFFIX.length)
      : this.srcUrl;
  }

  /** 下载并保留响应头/原始字节：determineType 要看 Content-Type，readConfig 要 zip 字节 */
  private async fetchRaw(): Promise<StrResponse> {
    const req = new HttpRequest(this.cleanUrl());
    if (this.srcUrl.endsWith(NO_UA_SUFFIX)) {
      // 上游 AppConst.UA_NAME = "null"，避免站点按 UA 返回不同格式
      req.header('User-Agent', 'null');
    }
    const resp: StrResponse = await HttpClient.request(req);
    if (!resp.ok) {
      throw new Error(resp.code === 0 ? `网络请求失败：${resp.error}` : `服务器返回 HTTP ${resp.code}`);
    }
    return resp;
  }

  /**
   * 拉取 / 嗅探 / 分流：
   *   · 已知类型直接用 path 的 kind
   *   · determine（未知 path）按 Content-Type + JSON 字段嗅探
   *   · readConfig 用原始字节解 zip；theme 与规则类用文本预览勾选
   */
  private async prepareImport(): Promise<void> {
    if (this.busy || !this.canImport) {
      return;
    }
    this.busy = true;
    this.errorText = '';
    this.resultText = '';
    this.showPreview = false;
    this.previewRows = [];
    this.statusText = '正在拉取导入内容…';
    try {
      let text: string = this.rawText;
      let resp: StrResponse | null = null;
      if (text.length === 0 && this.srcUrl.length > 0) {
        resp = await this.fetchRaw();
        text = resp.body;
      }
      let kind: string = this.intent.kind;
      if (kind === KIND_DETERMINE) {
        const headerValue: string | undefined = resp === null
          ? undefined : resp.headers.get('content-type');
        const contentType: string = headerValue === undefined ? '' : headerValue;
        kind = determineImportKind(contentType, text);
        this.intent.kind = kind;
        this.intent.kindLabel = kindLabelOf(kind);
        this.title = `导入${this.intent.kindLabel}`;
        this.targetPage = this.pageForKind(kind);
      }
      // 嗅探出「书源 / 订阅源」就交给对应管理页去导入（它们有逐条预览与合并策略）。
      // 这里原来只赋了 targetPage 就继续往下走 buildPreview，书源 JSON 在规则预览里
      // 解析不出任何条目，用户看到的就是「没有解析到可导入的规则」。
      if (kind === KIND_BOOK_SOURCE) {
        this.busy = false;
        this.goImportPage('pages/BookSourcePage');
        return;
      }
      if (kind === KIND_RSS_SOURCE) {
        this.busy = false;
        this.goImportPage('pages/RssSourceManagePage');
        return;
      }
      if (kind === KIND_ADD_TO_SHELF) {
        this.busy = false;
        this.goBookSourcePageForBook();
        return;
      }
      if (text.trim().length === 0 && kind !== KIND_READ_CONFIG) {
        throw new Error('响应内容为空');
      }
      if (kind === KIND_READ_CONFIG) {
        if (resp === null || resp.bytes === undefined || resp.bytes.length === 0) {
          throw new Error('排版配置是 zip，但没有拿到二进制响应内容');
        }
        await this.importReadConfig(resp.bytes as Uint8Array);
        this.resultText = '已导入阅读排版配置';
        return;
      }
      if (kind === KIND_THEME) {
        const configs: ThemeImportEntry[] = themeConfigsFromJson(text);
        if (configs.length === 0) {
          throw new Error('主题 JSON 里没有可识别的主色');
        }
        await this.buildThemePreview(configs);
        this.showPreview = true;
        this.statusText = `共 ${configs.length} 个主题，默认只勾选新增项`;
        return;
      }
      this.statusText = '正在解析并比对已有规则…';
      const rows: ImportPreviewRow[] = await this.buildPreview(text);
      if (rows.length === 0) {
        this.errorText = '没有解析到可导入的规则：内容格式可能不对';
      } else {
        this.previewRows = rows;
        this.showPreview = true;
        this.statusText = `共 ${rows.length} 条，默认只勾选新增项（已存在的不勾选）`;
      }
    } catch (raw) {
      this.errorText = `解析失败：${raw instanceof Error ? raw.message : String(raw)}`;
    } finally {
      this.statusText = '';
      this.busy = false;
    }
  }

  /** 主题预览：与上游 comparisonSource() 一致，已存在的默认不勾选 */
  private async buildThemePreview(configs: ThemeImportEntry[]): Promise<void> {
    const ctx = getContext(this) as common.Context;
    const entries: CustomThemeEntry[] = await loadCustomThemes(ctx);
    const rows: ImportPreviewRow[] = [];
    for (let i = 0; i < configs.length; i++) {
      const cfg: ThemeImportEntry = configs[i];
      const id: string = schemeNameOfSeed(cfg.seed);
      let exists: boolean = false;
      for (let k = 0; k < entries.length; k++) {
        if (entries[k].id === id || entries[k].name === cfg.name && cfg.name.length > 0) {
          exists = true;
          break;
        }
      }
      cfg.exists = exists;
      cfg.selected = !exists;
      rows.push(new ImportPreviewRow(i,
        cfg.name.length > 0 ? cfg.name : `主题 ${i + 1}`,
        `种子色 #${cfg.seed.toString(16).padStart(6, '0')}`, exists));
    }
    this.themeConfigs = configs;
    this.previewRows = rows;
  }

  /** readConfig zip → config.json → ReaderSettings 落盘（最小等价实现） */
  private async importReadConfig(bytes: Uint8Array): Promise<void> {
    const cacheDir: string = FileUtils.cacheDir();
    if (cacheDir.length === 0) {
      throw new Error('应用缓存目录不可用');
    }
    const zipPath: string = FileUtils.getPath(cacheDir, [READ_CONFIG_ZIP_NAME]);
    const destDir: string = FileUtils.getPath(cacheDir, [READ_CONFIG_DIR_NAME]);
    await FileUtils.deletePath(destDir, true);
    await FileUtils.makeDirs(destDir);
    if (!await FileUtils.writeBytes(zipPath, bytes)) {
      throw new Error('保存排版配置 zip 失败');
    }
    try {
      const options: zlib.Options = { keepTopLevelFolder: false };
      await zlib.decompressFile(zipPath, destDir, options);
      const configPath: string = FileUtils.getPath(destDir, [READ_CONFIG_FILE_NAME]);
      if (!await FileUtils.exist(configPath)) {
        throw new Error(`zip 里没有 ${READ_CONFIG_FILE_NAME}`);
      }
      const text: string = await FileUtils.readText(configPath, 'utf-8');
      const store = new FileReaderSettingsStore();
      const base: ReaderSettings = ReaderSettings.fromJson(await store.read());
      const next: ReaderSettings = readerSettingsFromStyleJson(text, base);
      await store.write(next.toJson());
    } finally {
      await FileUtils.deletePath(zipPath, true);
      await FileUtils.deletePath(destDir, true);
    }
  }

  private isDarkNow(): boolean {
    const bg: number = this.colors.background;
    const r: number = (bg >> 16) & 0xff;
    const g: number = (bg >> 8) & 0xff;
    const b: number = bg & 0xff;
    return (r + g + b) / 3 < 128;
  }

  /** 按类型解析文本并逐条比对已有数据，生成预览行 */
  private async buildPreview(text: string): Promise<ImportPreviewRow[]> {
    const rows: ImportPreviewRow[] = [];
    switch (this.intent.kind) {
      case KIND_REPLACE_RULE: {
        this.replaceRules = this.parseReplaceRules(text);
        const dao: ReplaceRuleDao = new ReplaceRuleDao(await DbProvider.awaitStore());
        for (let i = 0; i < this.replaceRules.length; i++) {
          const rule: ReplaceRuleRow = this.replaceRules[i];
          const existing: ReplaceRuleRow | null = rule.id > 0 ? await dao.findById(rule.id) : null;
          rows.push(new ImportPreviewRow(i, rule.name.length > 0 ? rule.name : `规则 ${i + 1}`,
            `${rule.pattern} → ${rule.replacement}`, existing !== null));
        }
        break;
      }
      case KIND_TEXT_TOC_RULE: {
        this.tocRules = this.parseTxtTocRules(text);
        const dao: TxtTocRuleDao = new TxtTocRuleDao(await DbProvider.awaitStore());
        const all: TxtTocRule[] = await dao.all();
        for (let i = 0; i < this.tocRules.length; i++) {
          const rule: TxtTocRule = this.tocRules[i];
          rows.push(new ImportPreviewRow(i, rule.name.length > 0 ? rule.name : `规则 ${i + 1}`,
            rule.chapterRule, this.tocIdExists(all, rule.id)));
        }
        break;
      }
      case KIND_DICT_RULE: {
        this.dictRules = this.parseDictRules(text);
        const dao: DictRuleDao = new DictRuleDao(await DbProvider.awaitStore());
        for (let i = 0; i < this.dictRules.length; i++) {
          const rule: DictRule = this.dictRules[i];
          const found: DictRule[] = await dao.getByName(rule.name);
          rows.push(new ImportPreviewRow(i, rule.name, rule.urlRule, found.length > 0));
        }
        break;
      }
      case KIND_HTTP_TTS: {
        this.ttsConfigs = this.parseHttpTts(text);
        const store: TtsEngineStore = TtsEngineStore.shared();
        await store.load();
        const existing: TtsEngineConfig[] = store.list();
        for (let i = 0; i < this.ttsConfigs.length; i++) {
          const cfg: TtsEngineConfig = this.ttsConfigs[i];
          rows.push(new ImportPreviewRow(i, cfg.name, cfg.urlTemplate,
            this.ttsNameExists(existing, cfg.name)));
        }
        break;
      }
      default:
        break;
    }
    return rows;
  }

  private tocIdExists(all: TxtTocRule[], id: number): boolean {
    for (let i = 0; i < all.length; i++) {
      if (all[i].id === id) {
        return true;
      }
    }
    return false;
  }

  private ttsNameExists(all: TtsEngineConfig[], name: string): boolean {
    for (let i = 0; i < all.length; i++) {
      if (all[i].name === name) {
        return true;
      }
    }
    return false;
  }

  /* ───── 解析：文本 → 强类型数组（对齐上游 importAwait / importSourceAwait） ───── */

  private parseReplaceRules(text: string): ReplaceRuleRow[] {
    const items: Record<string, ESObject>[] = objectArray(text);
    const rules: ReplaceRuleRow[] = [];
    for (let i = 0; i < items.length; i++) {
      const obj: Record<string, ESObject> = items[i];
      const rule: ReplaceRuleRow = new ReplaceRuleRow();
      rule.id = JsonUtils.getInt(obj, 'id', 0);
      rule.name = JsonUtils.getString(obj, 'name', '');
      rule.group = JsonUtils.getString(obj, 'group', '');
      rule.pattern = JsonUtils.getString(obj, 'pattern', '');
      rule.replacement = JsonUtils.getString(obj, 'replacement', '');
      rule.scope = JsonUtils.getString(obj, 'scope', '');
      rule.scopeTitle = JsonUtils.getBoolean(obj, 'scopeTitle', false);
      rule.scopeContent = JsonUtils.getBoolean(obj, 'scopeContent', true);
      rule.excludeScope = JsonUtils.getString(obj, 'excludeScope', '');
      rule.isEnabled = JsonUtils.getBoolean(obj, 'isEnabled',
        JsonUtils.getBoolean(obj, 'enabled', true));
      rule.isRegex = JsonUtils.getBoolean(obj, 'isRegex', true);
      rule.timeoutMillisecond = JsonUtils.getInt(obj, 'timeoutMillisecond', REPLACE_RULE_DEFAULT_TIMEOUT);
      rule.sortOrder = JsonUtils.getInt(obj, 'order', REPLACE_RULE_MIN_ORDER);
      if (rule.name.length > 0 || rule.pattern.length > 0) {
        rules.push(rule);
      }
    }
    return rules;
  }

  private parseTxtTocRules(text: string): TxtTocRule[] {
    const items: Record<string, ESObject>[] = objectArray(text);
    const rules: TxtTocRule[] = [];
    const now: number = Date.now();
    for (let i = 0; i < items.length; i++) {
      const obj: Record<string, ESObject> = items[i];
      const rule: TxtTocRule = new TxtTocRule();
      rule.id = JsonUtils.getInt(obj, 'id', 0);
      rule.assignIdIfAbsent(now + i);
      rule.name = JsonUtils.getString(obj, 'name', '');
      // 上游 @SerializedName(alternate = ["rule"])
      rule.chapterRule = JsonUtils.getString(obj, 'chapterRule', JsonUtils.getString(obj, 'rule', ''));
      rule.volumeRule = JsonUtils.getString(obj, 'volumeRule', '');
      rule.example = JsonUtils.getString(obj, 'example', '');
      rule.serialNumber = JsonUtils.getInt(obj, 'serialNumber', rule.serialNumber);
      rule.enable = JsonUtils.getBoolean(obj, 'enable', true);
      if (rule.name.length > 0 || rule.chapterRule.length > 0) {
        rules.push(rule);
      }
    }
    return rules;
  }

  private parseDictRules(text: string): DictRule[] {
    const items: Record<string, ESObject>[] = objectArray(text);
    const rules: DictRule[] = [];
    for (let i = 0; i < items.length; i++) {
      const obj: Record<string, ESObject> = items[i];
      const rule: DictRule = new DictRule();
      rule.name = JsonUtils.getString(obj, 'name', '');
      rule.urlRule = JsonUtils.getString(obj, 'urlRule', '');
      rule.showRule = JsonUtils.getString(obj, 'showRule', '');
      rule.enabled = JsonUtils.getBoolean(obj, 'enabled', true);
      rule.sortNumber = JsonUtils.getInt(obj, 'sortNumber', 0);
      if (rule.name.length > 0) {
        rules.push(rule);
      }
    }
    return rules;
  }

  private parseHttpTts(text: string): TtsEngineConfig[] {
    const trimmed: string = text.trim();
    const jsonText: string = trimmed.startsWith('[') ? trimmed : `[${trimmed}]`;
    const entities: HttpTTS[] = HttpTTS.fromJsonArray(jsonText);
    const out: TtsEngineConfig[] = [];
    for (let i = 0; i < entities.length; i++) {
      const entity: HttpTTS = entities[i];
      if (!entity.hasUrlTemplate() || entity.name.length === 0) {
        continue;
      }
      const config: TtsEngineConfig = TtsEngineConfig.fromHttpTts(entity);
      if (entity.id <= 0) {
        config.engineKey = '';
      }
      out.push(config);
    }
    return out;
  }

  /* ───── 勾选操作 ───── */

  private setRowSelected(index: number, selected: boolean): void {
    if (index < 0 || index >= this.previewRows.length) {
      return;
    }
    this.previewRows[index].selected = selected;
    // 重新赋值触发 ForEach 刷新（ArkTS 改元素属性不会自动刷新）
    this.previewRows = this.previewRows.slice();
  }

  private selectAllRows(selected: boolean): void {
    for (let i = 0; i < this.previewRows.length; i++) {
      this.previewRows[i].selected = selected;
    }
    this.previewRows = this.previewRows.slice();
  }

  private selectedCount(): number {
    let count: number = 0;
    for (let i = 0; i < this.previewRows.length; i++) {
      if (this.previewRows[i].selected) {
        count++;
      }
    }
    return count;
  }

  /** 替换规则分组：追加时去重合并，覆盖时直接设值 */
  private groupFor(original: string): string {
    const group: string = this.groupName.trim();
    if (group.length === 0) {
      return original;
    }
    if (!this.addToGroup || original.length === 0) {
      return group;
    }
    const parts: string[] = original.split(',');
    for (let i = 0; i < parts.length; i++) {
      if (parts[i].trim() === group) {
        return original;
      }
    }
    return `${original},${group}`;
  }

  /** 第二步：只把勾选的写入数据库 */
  private async confirmImport(): Promise<void> {
    if (this.busy) {
      return;
    }
    const count: number = this.selectedCount();
    if (count === 0) {
      ToastHelper.short('请至少勾选一项');
      return;
    }
    this.busy = true;
    this.errorText = '';
    this.statusText = '正在导入选中的内容…';
    try {
      const written: number = await this.persistSelected();
      this.showPreview = false;
      this.resultText = `已导入 ${written} 条${this.intent.kindLabel}`;
      ToastHelper.short(this.resultText);
    } catch (raw) {
      this.errorText = `导入失败：${raw instanceof Error ? raw.message : String(raw)}`;
    } finally {
      this.statusText = '';
      this.busy = false;
    }
  }

  private async persistSelected(): Promise<number> {
    switch (this.intent.kind) {
      case KIND_THEME: {
        const ctx = getContext(this) as common.Context;
        let entries: CustomThemeEntry[] = await loadCustomThemes(ctx);
        const chosen: ThemeImportEntry[] = [];
        for (let i = 0; i < this.previewRows.length; i++) {
          if (this.previewRows[i].selected) {
            chosen.push(this.themeConfigs[this.previewRows[i].index]);
          }
        }
        for (let i = 0; i < chosen.length; i++) {
          entries = await saveCustomTheme(ctx, chosen[i].name, chosen[i].seed, entries);
        }
        if (chosen.length > 0) {
          applyCustomTheme(chosen[0].seed, this.isDarkNow());
        }
        return chosen.length;
      }
      case KIND_REPLACE_RULE: {
        const chosen: ReplaceRuleRow[] = [];
        for (let i = 0; i < this.previewRows.length; i++) {
          if (this.previewRows[i].selected) {
            const rule: ReplaceRuleRow = this.replaceRules[this.previewRows[i].index];
            rule.group = this.groupFor(rule.group);
            chosen.push(rule);
          }
        }
        if (chosen.length > 0) {
          const dao: ReplaceRuleDao = new ReplaceRuleDao(await DbProvider.awaitStore());
          await dao.insert(...chosen);
        }
        return chosen.length;
      }
      case KIND_TEXT_TOC_RULE: {
        const chosen: TxtTocRule[] = [];
        for (let i = 0; i < this.previewRows.length; i++) {
          if (this.previewRows[i].selected) {
            chosen.push(this.tocRules[this.previewRows[i].index]);
          }
        }
        if (chosen.length > 0) {
          const dao: TxtTocRuleDao = new TxtTocRuleDao(await DbProvider.awaitStore());
          await dao.insert(...chosen);
        }
        return chosen.length;
      }
      case KIND_DICT_RULE: {
        const chosen: DictRule[] = [];
        for (let i = 0; i < this.previewRows.length; i++) {
          if (this.previewRows[i].selected) {
            chosen.push(this.dictRules[this.previewRows[i].index]);
          }
        }
        if (chosen.length > 0) {
          const dao: DictRuleDao = new DictRuleDao(await DbProvider.awaitStore());
          await dao.insert(...chosen);
        }
        return chosen.length;
      }
      case KIND_HTTP_TTS: {
        const chosen: TtsEngineConfig[] = [];
        for (let i = 0; i < this.previewRows.length; i++) {
          if (this.previewRows[i].selected) {
            chosen.push(this.ttsConfigs[this.previewRows[i].index]);
          }
        }
        if (chosen.length > 0) {
          const store: TtsEngineStore = TtsEngineStore.shared();
          await store.load();
          for (let i = 0; i < chosen.length; i++) {
            await store.save(chosen[i]);
          }
        }
        return chosen.length;
      }
      default:
        return 0;
    }
  }

  private copyLink(): void {
    if (this.srcUrl.length === 0) {
      return;
    }
    try {
      const data: pasteboard.PasteData =
        pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.srcUrl);
      pasteboard.getSystemPasteboard().setData(data).then((): void => {
        ToastHelper.short('链接已复制');
      }).catch((): void => {
        ToastHelper.short('复制失败');
      });
    } catch (raw) {
      ToastHelper.short('复制失败');
    }
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Navigation() {
      Column() {
        Scroll() {
          Column() {
            this.infoCard()
            if (this.statusText.length > 0) {
              this.statusCard()
            }
            if (this.errorText.length > 0) {
              this.errorCard()
            }
            if (this.showPreview) {
              this.previewCard()
            }
            if (this.resultText.length > 0) {
              this.resultCard()
            }
            if (this.canImport && !this.showPreview) {
              this.actionCard()
            }
            this.noteCard()
            Blank().height(HMOS_GAP_SECTION)
          }
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title(this.title, {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }


  @Builder
  infoCard() {
    Column() {
      Text('导入类型')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
      Text(this.intent.kindLabel.length > 0 ? this.intent.kindLabel : '未识别')
        .fontSize(HMOS_FONT_BODY_L)
        .fontColor(this.colors.primary)
        .width('100%')
        .margin({ top: 4, bottom: 12 })
      Text('规则地址')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
      Text(this.srcUrl)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .width('100%')
        .margin({ top: 4 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  statusCard() {
    Text(this.statusText)
      .fontSize(HMOS_FONT_CAPTION_M)
      .fontColor(this.colors.primary)
      .width('100%')
      .padding(HMOS_GAP_CARD)
      .margin({ top: HMOS_GAP_CARD })
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
  }

  @Builder
  errorCard() {
    Text(this.errorText)
      .fontSize(HMOS_FONT_BODY_M)
      .fontColor(this.colors.error)
      .width('100%')
      .padding(HMOS_GAP_CARD)
      .margin({ top: HMOS_GAP_CARD })
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.08))
  }

  /** 预览勾选卡片：对齐上游 Import*RuleDialog 的列表 + selectStatus */
  @Builder
  previewCard() {
    Column() {
      Row() {
        Text(`待导入 ${this.previewRows.length} 条 · 已选 ${this.selectedCount()} 条`)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        Text('全选')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.primary)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .onClick((): void => {
            this.selectAllRows(true);
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('全不选')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .onClick((): void => {
            this.selectAllRows(false);
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 8 })

      ForEach(this.previewRows, (row: ImportPreviewRow) => {
        Row() {
          Checkbox({ name: `rule-${row.index}` })
            .select(row.selected)
            .selectedColor(this.colors.primary)
            .onChange((value: boolean): void => {
              this.setRowSelected(row.index, value);
            })
          Column() {
            Row() {
              Text(row.title)
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.colors.onSurface)
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              if (row.exists) {
                Text('已存在')
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.tertiary)
                  .margin({ left: 6 })
              } else {
                Text('新增')
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.primary)
                  .margin({ left: 6 })
              }
            }
            .width('100%')
            Text(row.summary)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 2 })
              .onClick((): void => {
                this.setRowSelected(row.index, !this.previewRows[row.index].selected);
              })
              .hoverEffect(HoverEffect.Highlight)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          .margin({ left: 10 })
        }
        .width('100%')
        .padding({ top: 8, bottom: 8 })
        .alignItems(VerticalAlign.Center)
      }, (row: ImportPreviewRow): string => `${row.index}#${row.selected ? 1 : 0}`)

      // 替换规则支持分组（上游 isAddGroup / groupName）
      if (this.intent.kind === KIND_REPLACE_RULE) {
        Column() {
          TextInput({ placeholder: '导入分组（可选），留空保持原分组', text: this.groupName })
            .width('100%')
            .height(40)
            .onChange((value: string): void => {
              this.groupName = value;
            })
          Row() {
            Text('追加到原分组（不勾选则替换原分组）')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.addToGroup })
              .selectedColor(switchSelectedColor(this.colors))
              .switchPointColor(switchPointColor(this.colors))
              .switchStyle(switchStyleFor(this.colors))
              .onChange((on: boolean): void => {
                this.addToGroup = on;
              })
          }
          .width('100%')
          .margin({ top: 8 })
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .margin({ top: 8 })
      }

      Row() {
        Text(this.busy ? '导入中…' : `确认导入 ${this.selectedCount()} 条`)
          .fontSize(HMOS_FONT_BODY_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onPrimary)
          .height(HMOS_TOUCH_TARGET_MIN + 4)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .backgroundColor(this.busy ? this.colors.surfaceVariant : this.colors.primary)
          .onClick((): void => {
            if (!this.busy) {
              this.confirmImport().catch((e: Error): void => {
                this.errorText = `导入失败：${e.message}`;
              });
            }
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('取消')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurfaceVariant)
          .height(HMOS_TOUCH_TARGET_MIN + 4)
          .width(80)
          .textAlign(TextAlign.Center)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .backgroundColor(this.colors.surfaceContainer)
          .margin({ left: 8 })
          .onClick((): void => {
            this.showPreview = false;
            this.previewRows = [];
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .margin({ top: 12 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  resultCard() {
    Column() {
      Text(this.resultText)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .width('100%')
      if (this.targetPage.length > 0) {
        Text('去规则页查看')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.primary)
          .margin({ top: 10 })
          .padding({ left: 12, right: 12 })
          .height(30)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
          .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .onClick((): void => {
            router.pushUrl({ url: this.targetPage }).catch((): void => {});
          })
          .hoverEffect(HoverEffect.Highlight)
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
  }

  @Builder
  actionCard() {
    Row() {
      Text(this.busy ? '拉取中…' : (this.resultText.length > 0 ? '重新导入' : '拉取并预览'))
        .fontSize(HMOS_FONT_BODY_L)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onPrimary)
        .height(HMOS_TOUCH_TARGET_MIN + 4)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(this.busy ? this.colors.surfaceVariant : this.colors.primary)
        .onClick((): void => {
          if (!this.busy) {
            this.prepareImport().catch((e: Error): void => {
              this.errorText = `解析失败：${e.message}`;
            });
          }
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('复制链接')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .height(HMOS_TOUCH_TARGET_MIN + 4)
        .width(96)
        .textAlign(TextAlign.Center)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(this.colors.surfaceContainer)
        .margin({ left: 8 })
        .onClick((): void => {
          this.copyLink();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .margin({ top: HMOS_GAP_CARD })
  }

  @Builder
  noteCard() {
    Column() {
      Text('说明')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: HMOS_GAP_CARD, bottom: 4 })
      Text('规则与主题会先拉取并列出全部条目，默认只勾选新增项；你可以全选/取消，'
        + '确认后只导入选中的内容（与上游导入对话框一致）。'
        + '阅读排版配置按 zip 解出 readConfig.json，只映射字号/行距/段距/页边距等共有字段；'
        + '书源与订阅源仍由你在面板里选择覆盖策略。')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .lineHeight(18)
    }
    .width('100%')
  }
}
