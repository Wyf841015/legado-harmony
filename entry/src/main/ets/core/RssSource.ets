/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/RssSource.kt（7480 字节）
 * 表：rssSources（见 data/db/Schema.ets 的 SQL_CREATE_RSS_SOURCE，45 列，主键 sourceUrl）
 *
 * 差异：
 *   · Kotlin data class + Parcelable + Room @Entity → 普通 class，无参 + 字段全默认值
 *   · `: Parcelable, BaseSource` 不迁移 BaseSource 继承：本批硬要求实体之间互不 import，
 *     BaseSource.ets 属于「既有实体文件」。这里只把 RssSource 真正用到的两个契约
 *     （getTag / getKey）与注入式能力（JS 求值、登录头缓存）就地实现成最小版本；
 *     需要整套 BaseSource 行为（login()/getHeaderMap() 等）时，由装配层把 RssSource
 *     的字段喂给 BaseSource 的实现，不在实体层做类型继承。
 *   · `String?` → string（'' ≡ null）；`Boolean`/`Boolean?` → boolean；`Long` → number
 *   · 规则字段一律 string：值可能是 CSS 选择器 / JSONPath / XPath / JS 片段
 *     （@js:、<js>、$.、$[、@css:、@XPath: 等前缀），本层只承载，不做任何解析
 *   · Kotlin 把 21 个规则列平铺在 data class 里（列表/正文/WebView/起始页混在一起）。
 *     这里照 core/BookSource.ets 的做法按用途收成 5 组 interface：
 *       RssListRule / RssItemRule / RssContentRule / RssWebViewRule / RssStartPageRule，
 *     合成 RssRuleSet；每组配 xxxToJson / xxxFromJson。
 *     ⚠️ 这些 JSON 往返**不是** Room TypeConverter 等价物：本表在库里是 21 个独立列，
 *        落库走「平铺列 ⇄ 规则集」的 toRuleSet()/applyRuleSet()；
 *        JSON 往返是给规则编辑页整组读写、备份导出/导入用的（与 BookSource.ets 同一套工具函数风格）。
 *   · addGroup / removeGroup 用本地 splitGroupNames()（不能 import BookSource.ets 的 splitNotBlank）
 *   · `getDisplayNameGroup()` 改为 getDisplayNameGroup()（Kotlin 是手误拼写 DisPlay 之外的写法，
 *     上游 RssSource 就是 getDisplayNameGroup，BookSource 才是 getDisPlayNameGroup）
 *
 * 只 import 基类模块（取 RSS 簇共享常量）。
 */
import { RSS_GROUP_SPLIT_REGEX, RSS_TYPE_WEB } from './BaseRssArticle';

/** 重定向策略默认值，对应 Kotlin 的 @ColumnInfo(defaultValue = "ASK_CROSS_ORIGIN") */
export const RSS_REDIRECT_POLICY_DEFAULT: string = 'ASK_CROSS_ORIGIN';

/** 列表样式默认值（0 普通列表） */
export const RSS_ARTICLE_STYLE_DEFAULT: number = 0;

// ═══════════════════════ 嵌套规则对象 ═══════════════════════

/**
 * 列表规则（Kotlin `/*列表规则*\/` 段）。
 * 值形如 '.post-list'、'@css:…'、'$.data[*]'、'@js:…'，本层只存字符串。
 */
export interface RssListRule {
  /** 列表样式：0 普通 / 1 卡片 / 2 紧凑 */
  articleStyle: number;
  /** 文章列表规则 */
  ruleArticles: string;
  /** 下一页规则 */
  ruleNextPage: string;
}

/** 单篇文章字段规则（进文章后按这些规则取各字段） */
export interface RssItemRule {
  /** 标题规则 */
  ruleTitle: string;
  /** 发布日期规则 */
  rulePubDate: string;
  /** 描述规则（webView 模式） */
  ruleDescription: string;
  /** 图片规则（webView 模式） */
  ruleImage: string;
  /** 链接规则（webView 模式） */
  ruleLink: string;
}

/** 正文规则 + 正文范围控制 */
export interface RssContentRule {
  /** 正文规则 */
  ruleContent: string;
  /** 正文 url 白名单 */
  contentWhitelist: string;
  /** 正文 url 黑名单 */
  contentBlacklist: string;
  /**
   * 跳转 url 拦截：js，返回 true 拦截。
   * js 里可用 url 变量，也可以借它调起阅读内搜索、加书架等，简化规则写法，不用 webView 注入。
   */
  shouldOverrideUrlLoading: string;
}

/** WebView 规则 */
export interface RssWebViewRule {
  /** webView 样式 */
  style: string;
  /** 是否启用 js */
  enableJs: boolean;
  /** 是否用 baseUrl 加载 */
  loadWithBaseUrl: boolean;
  /** 注入 js */
  injectJs: string;
  /** 提前预注入 js */
  preloadJs: string;
  /** 是否输出 web 网页日志 */
  showWebLog: boolean;
}

/** web 形式起始页规则 */
export interface RssStartPageRule {
  /** 起始页 html */
  startHtml: string;
  /** 起始页样式 */
  startStyle: string;
  /** 起始页 js */
  startJs: string;
}

/** 一个 RSS 源的整套规则（5 组），平铺列与它一一对应 */
export interface RssRuleSet {
  list: RssListRule;
  item: RssItemRule;
  content: RssContentRule;
  webView: RssWebViewRule;
  startPage: RssStartPageRule;
}

// ═══════════════════════ 规则工厂（字段全默认） ═══════════════════════

export function createRssListRule(): RssListRule {
  const r: RssListRule = {
    articleStyle: RSS_ARTICLE_STYLE_DEFAULT,
    ruleArticles: '',
    ruleNextPage: ''
  };
  return r;
}

export function createRssItemRule(): RssItemRule {
  const r: RssItemRule = {
    ruleTitle: '',
    rulePubDate: '',
    ruleDescription: '',
    ruleImage: '',
    ruleLink: ''
  };
  return r;
}

export function createRssContentRule(): RssContentRule {
  const r: RssContentRule = {
    ruleContent: '',
    contentWhitelist: '',
    contentBlacklist: '',
    shouldOverrideUrlLoading: ''
  };
  return r;
}

export function createRssWebViewRule(): RssWebViewRule {
  const r: RssWebViewRule = {
    style: '',
    enableJs: true,
    loadWithBaseUrl: true,
    injectJs: '',
    preloadJs: '',
    showWebLog: false
  };
  return r;
}

export function createRssStartPageRule(): RssStartPageRule {
  const r: RssStartPageRule = {
    startHtml: '',
    startStyle: '',
    startJs: ''
  };
  return r;
}

export function createRssRuleSet(): RssRuleSet {
  const r: RssRuleSet = {
    list: createRssListRule(),
    item: createRssItemRule(),
    content: createRssContentRule(),
    webView: createRssWebViewRule(),
    startPage: createRssStartPageRule()
  };
  return r;
}

// ═══════════════════════ JSON 读写工具 ═══════════════════════

/** 从 JSON 对象里取字符串字段；缺失/类型不符返回 '' */
function readStr(obj: Record<string, ESObject>, key: string): string {
  const v: ESObject = obj[key];
  return typeof v === 'string' ? v as string : '';
}

/** 从 JSON 对象里取整数字段；缺失/类型不符返回 fallback */
function readNum(obj: Record<string, ESObject>, key: string, fallback: number): number {
  const v: ESObject = obj[key];
  if (typeof v === 'number') {
    return v as number;
  }
  if (typeof v === 'boolean') {
    return (v as boolean) ? 1 : 0;
  }
  return fallback;
}

/** 从 JSON 对象里取布尔字段；缺失/类型不符返回 fallback。数字 0/1 也认 */
function readBool(obj: Record<string, ESObject>, key: string, fallback: boolean): boolean {
  const v: ESObject = obj[key];
  if (typeof v === 'boolean') {
    return v as boolean;
  }
  if (typeof v === 'number') {
    return (v as number) !== 0;
  }
  if (typeof v === 'string') {
    const s = (v as string).trim().toLowerCase();
    if (s === 'true' || s === '1') {
      return true;
    }
    if (s === 'false' || s === '0') {
      return false;
    }
  }
  return fallback;
}

/** 字符串键值对（值统一 JSON.stringify，保证转义） */
function kvStr(key: string, value: string): string {
  return `${JSON.stringify(key)}:${JSON.stringify(value)}`;
}

/** 数字键值对（校验过 NaN/Infinity，非法值写 0） */
function kvNum(key: string, value: number): string {
  const v = Number.isFinite(value) ? value : 0;
  return `${JSON.stringify(key)}:${v}`;
}

/** 布尔键值对 */
function kvBool(key: string, value: boolean): string {
  return `${JSON.stringify(key)}:${value ? 'true' : 'false'}`;
}

/** 把若干键值对拼成 JSON 对象串 */
function joinJson(pairs: string[]): string {
  return '{' + pairs.join(',') + '}';
}

/** 解析成 JSON 对象；空串/脏 JSON 返回 undefined（调用方回落到默认值） */
function parseObject(json: string): Record<string, ESObject> | undefined {
  if (json.trim().length === 0) {
    return undefined;
  }
  try {
    const o = JSON.parse(json) as Record<string, ESObject>;
    if (o === undefined || o === null) {
      return undefined;
    }
    return o;
  } catch (e) {
    return undefined;
  }
}

// ── 列表规则 ⇄ JSON ──

export function rssListRuleToJson(r: RssListRule): string {
  return joinJson([
    kvNum('articleStyle', r.articleStyle),
    kvStr('ruleArticles', r.ruleArticles),
    kvStr('ruleNextPage', r.ruleNextPage)
  ]);
}

export function rssListRuleFromJson(json: string): RssListRule {
  const r = createRssListRule();
  const o = parseObject(json);
  if (o === undefined) {
    return r;
  }
  r.articleStyle = readNum(o, 'articleStyle', RSS_ARTICLE_STYLE_DEFAULT);
  r.ruleArticles = readStr(o, 'ruleArticles');
  r.ruleNextPage = readStr(o, 'ruleNextPage');
  return r;
}

// ── 单篇文章字段规则 ⇄ JSON ──

export function rssItemRuleToJson(r: RssItemRule): string {
  return joinJson([
    kvStr('ruleTitle', r.ruleTitle),
    kvStr('rulePubDate', r.rulePubDate),
    kvStr('ruleDescription', r.ruleDescription),
    kvStr('ruleImage', r.ruleImage),
    kvStr('ruleLink', r.ruleLink)
  ]);
}

export function rssItemRuleFromJson(json: string): RssItemRule {
  const r = createRssItemRule();
  const o = parseObject(json);
  if (o === undefined) {
    return r;
  }
  r.ruleTitle = readStr(o, 'ruleTitle');
  r.rulePubDate = readStr(o, 'rulePubDate');
  r.ruleDescription = readStr(o, 'ruleDescription');
  r.ruleImage = readStr(o, 'ruleImage');
  r.ruleLink = readStr(o, 'ruleLink');
  return r;
}

// ── 正文规则 ⇄ JSON ──

export function rssContentRuleToJson(r: RssContentRule): string {
  return joinJson([
    kvStr('ruleContent', r.ruleContent),
    kvStr('contentWhitelist', r.contentWhitelist),
    kvStr('contentBlacklist', r.contentBlacklist),
    kvStr('shouldOverrideUrlLoading', r.shouldOverrideUrlLoading)
  ]);
}

export function rssContentRuleFromJson(json: string): RssContentRule {
  const r = createRssContentRule();
  const o = parseObject(json);
  if (o === undefined) {
    return r;
  }
  r.ruleContent = readStr(o, 'ruleContent');
  r.contentWhitelist = readStr(o, 'contentWhitelist');
  r.contentBlacklist = readStr(o, 'contentBlacklist');
  r.shouldOverrideUrlLoading = readStr(o, 'shouldOverrideUrlLoading');
  return r;
}

// ── WebView 规则 ⇄ JSON ──

export function rssWebViewRuleToJson(r: RssWebViewRule): string {
  return joinJson([
    kvStr('style', r.style),
    kvBool('enableJs', r.enableJs),
    kvBool('loadWithBaseUrl', r.loadWithBaseUrl),
    kvStr('injectJs', r.injectJs),
    kvStr('preloadJs', r.preloadJs),
    kvBool('showWebLog', r.showWebLog)
  ]);
}

export function rssWebViewRuleFromJson(json: string): RssWebViewRule {
  const r = createRssWebViewRule();
  const o = parseObject(json);
  if (o === undefined) {
    return r;
  }
  r.style = readStr(o, 'style');
  r.enableJs = readBool(o, 'enableJs', true);
  r.loadWithBaseUrl = readBool(o, 'loadWithBaseUrl', true);
  r.injectJs = readStr(o, 'injectJs');
  r.preloadJs = readStr(o, 'preloadJs');
  r.showWebLog = readBool(o, 'showWebLog', false);
  return r;
}

// ── 起始页规则 ⇄ JSON ──

export function rssStartPageRuleToJson(r: RssStartPageRule): string {
  return joinJson([
    kvStr('startHtml', r.startHtml),
    kvStr('startStyle', r.startStyle),
    kvStr('startJs', r.startJs)
  ]);
}

export function rssStartPageRuleFromJson(json: string): RssStartPageRule {
  const r = createRssStartPageRule();
  const o = parseObject(json);
  if (o === undefined) {
    return r;
  }
  r.startHtml = readStr(o, 'startHtml');
  r.startStyle = readStr(o, 'startStyle');
  r.startJs = readStr(o, 'startJs');
  return r;
}

// ── 整组规则集 ⇄ JSON（每组是嵌套对象） ──

export function rssRuleSetToJson(rs: RssRuleSet): string {
  return joinJson([
    `${JSON.stringify('list')}:${rssListRuleToJson(rs.list)}`,
    `${JSON.stringify('item')}:${rssItemRuleToJson(rs.item)}`,
    `${JSON.stringify('content')}:${rssContentRuleToJson(rs.content)}`,
    `${JSON.stringify('webView')}:${rssWebViewRuleToJson(rs.webView)}`,
    `${JSON.stringify('startPage')}:${rssStartPageRuleToJson(rs.startPage)}`
  ]);
}

export function rssRuleSetFromJson(json: string): RssRuleSet {
  const rs = createRssRuleSet();
  const o = parseObject(json);
  if (o === undefined) {
    return rs;
  }
  const list: ESObject = o['list'];
  if (typeof list === 'object' && list !== null) {
    rs.list = rssListRuleFromJson(JSON.stringify(list));
  }
  const item: ESObject = o['item'];
  if (typeof item === 'object' && item !== null) {
    rs.item = rssItemRuleFromJson(JSON.stringify(item));
  }
  const content: ESObject = o['content'];
  if (typeof content === 'object' && content !== null) {
    rs.content = rssContentRuleFromJson(JSON.stringify(content));
  }
  const webView: ESObject = o['webView'];
  if (typeof webView === 'object' && webView !== null) {
    rs.webView = rssWebViewRuleFromJson(JSON.stringify(webView));
  }
  const startPage: ESObject = o['startPage'];
  if (typeof startPage === 'object' && startPage !== null) {
    rs.startPage = rssStartPageRuleFromJson(JSON.stringify(startPage));
  }
  return rs;
}

// ═══════════════════════ 分组工具 ═══════════════════════

/**
 * 按分组分隔符切分并去空，对应 legado `splitNotBlank(AppPattern.splitGroupRegex)`。
 * （BookSource.ets 里有同名能力的导出函数，但本批禁止 import 既有实体文件，故就地实现。）
 */
export function splitGroupNames(text: string): string[] {
  const out: string[] = [];
  const parts = text.split(RSS_GROUP_SPLIT_REGEX);
  for (let i = 0; i < parts.length; i++) {
    const p = parts[i].trim();
    if (p.length > 0) {
      out.push(p);
    }
  }
  return out;
}

// ═══════════════════════ RSS 源实体 ═══════════════════════

/**
 * RSS 订阅源定义。
 * 45 列里，导航用的 3 列（sourceUrl/sourceName/sourceIcon）与规则用的 21 列是全表主体，
 * 其余是 WebView 行为、登录、排序、缓存策略等开关。
 */
export class RssSource {
  /** 源地址（含 http/https）。**主键** */
  sourceUrl: string = '';

  /** 名称 */
  sourceName: string = '';

  /** 图标 url */
  sourceIcon: string = '';

  /** 分组（逗号/分号分隔），'' 表示未分组 */
  sourceGroup: string = '';

  /** 注释 */
  sourceComment: string = '';

  /** 是否启用 */
  enabled: boolean = true;

  /** 自定义变量说明 */
  variableComment: string = '';

  /** js 库 */
  jsLib: string = '';

  /** 启用 cookieJar 自动保存每次请求的 cookie（Kotlin Boolean? 默认 true） */
  enabledCookieJar: boolean = true;

  /** 并发率，形如 "1/1000"；'' 表示不限 */
  concurrentRate: string = '';

  /** 请求头（JSON 对象，或 @js:/<js> 规则） */
  header: string = '';

  /** 登录地址 */
  loginUrl: string = '';

  /** 登录 UI 定义（JSON 数组） */
  loginUi: string = '';

  /** 登录检测 js */
  loginCheckJs: string = '';

  /** 封面解密 js */
  coverDecodeJs: string = '';

  /** 分类 url（多分类的源用它取分类列表） */
  sortUrl: string = '';

  /** 是否单 url 源 */
  singleUrl: boolean = false;

  /** 列表样式：0 普通 / 1 卡片 / 2 紧凑 */
  articleStyle: number = RSS_ARTICLE_STYLE_DEFAULT;

  /** 列表规则 */
  ruleArticles: string = '';

  /** 下一页规则 */
  ruleNextPage: string = '';

  /** 标题规则 */
  ruleTitle: string = '';

  /** 发布日期规则 */
  rulePubDate: string = '';

  /** 描述规则（webView 模式） */
  ruleDescription: string = '';

  /** 图片规则（webView 模式） */
  ruleImage: string = '';

  /** 链接规则（webView 模式） */
  ruleLink: string = '';

  /** 正文规则 */
  ruleContent: string = '';

  /** 正文 url 白名单 */
  contentWhitelist: string = '';

  /** 正文 url 黑名单 */
  contentBlacklist: string = '';

  /**
   * 跳转 url 拦截规则（js）：返回 true 拦截。
   * js 里可用 url 变量，也可借它调起阅读内搜索、加书架等，简化规则写法，不用 webView 注入。
   */
  shouldOverrideUrlLoading: string = '';

  /** webView 样式 */
  style: string = '';

  /** 是否启用 js */
  enableJs: boolean = true;

  /** 是否用 baseUrl 加载 */
  loadWithBaseUrl: boolean = true;

  /** 注入 js */
  injectJs: string = '';

  /** 提前预注入 js */
  preloadJs: string = '';

  /** web 形式起始页 html */
  startHtml: string = '';

  /** web 形式起始页样式 */
  startStyle: string = '';

  /** web 形式起始页 js */
  startJs: string = '';

  /** 是否输出 web 网页日志 */
  showWebLog: boolean = false;

  /** 最后更新时间（毫秒），用于排序 */
  lastUpdateTime: number = 0;

  /** 手动排序编号 */
  customOrder: number = 0;

  /** 内容类型，见 RSS_TYPE_*（0 网页 / 1 图片 / 2 视频） */
  type: number = RSS_TYPE_WEB;

  /** 是否启用预加载 */
  preload: boolean = false;

  /** 是否优先读缓存 */
  cacheFirst: boolean = false;

  /** 搜索 url（源内搜索） */
  searchUrl: string = '';

  /** 用户控制的重定向策略，默认 ASK_CROSS_ORIGIN */
  redirectPolicy: string = RSS_REDIRECT_POLICY_DEFAULT;

  // ── 标识契约（对应 Kotlin override getTag / getKey） ──

  /** 源名称 */
  getTag(): string {
    return this.sourceName;
  }

  /** 源 url */
  getKey(): string {
    return this.sourceUrl;
  }

  // ── 判等 ──

  hashCode(): number {
    // 对应 Kotlin sourceUrl.hashCode()：djb2 变体，仅需同串同值
    let h = 5381;
    for (let i = 0; i < this.sourceUrl.length; i++) {
      h = ((h << 5) + h + this.sourceUrl.charCodeAt(i)) | 0;
    }
    return h;
  }

  equals(other: RssSource): boolean {
    return other.sourceUrl === this.sourceUrl;
  }

  /** 全字段比对，用于导入时判断是否需要更新；'' 与 null 视为相等（对应 Kotlin equal） */
  equal(source: RssSource): boolean {
    return this.equalStr(this.sourceUrl, source.sourceUrl)
      && this.equalStr(this.sourceName, source.sourceName)
      && this.equalStr(this.sourceIcon, source.sourceIcon)
      && this.enabled === source.enabled
      && this.equalStr(this.sourceGroup, source.sourceGroup)
      && this.enabledCookieJar === source.enabledCookieJar
      && this.equalStr(this.sourceComment, source.sourceComment)
      && this.equalStr(this.concurrentRate, source.concurrentRate)
      && this.equalStr(this.header, source.header)
      && this.equalStr(this.loginUrl, source.loginUrl)
      && this.equalStr(this.loginUi, source.loginUi)
      && this.equalStr(this.loginCheckJs, source.loginCheckJs)
      && this.equalStr(this.coverDecodeJs, source.coverDecodeJs)
      && this.equalStr(this.sortUrl, source.sortUrl)
      && this.singleUrl === source.singleUrl
      && this.articleStyle === source.articleStyle
      && this.equalStr(this.ruleArticles, source.ruleArticles)
      && this.equalStr(this.ruleNextPage, source.ruleNextPage)
      && this.equalStr(this.ruleTitle, source.ruleTitle)
      && this.equalStr(this.rulePubDate, source.rulePubDate)
      && this.equalStr(this.ruleDescription, source.ruleDescription)
      && this.equalStr(this.ruleImage, source.ruleImage)
      && this.equalStr(this.ruleLink, source.ruleLink)
      && this.equalStr(this.ruleContent, source.ruleContent)
      && this.enableJs === source.enableJs
      && this.loadWithBaseUrl === source.loadWithBaseUrl
      && this.equalStr(this.variableComment, source.variableComment)
      && this.equalStr(this.style, source.style)
      && this.equalStr(this.injectJs, source.injectJs)
      && this.equalStr(this.preloadJs, source.preloadJs)
      && this.equalStr(this.startHtml, source.startHtml)
      && this.equalStr(this.startStyle, source.startStyle)
      && this.equalStr(this.startJs, source.startJs)
      && this.showWebLog === source.showWebLog
      && this.type === source.type
      && this.preload === source.preload
      && this.cacheFirst === source.cacheFirst
      && this.equalStr(this.searchUrl, source.searchUrl);
  }

  // ── 展示 ──

  /** 展示名：有分组拼成 "名称 (分组)"，对应 Kotlin getDisplayNameGroup */
  getDisplayNameGroup(): string {
    if (this.sourceGroup.trim().length === 0) {
      return this.sourceName;
    }
    return `${this.sourceName} (${this.sourceGroup})`;
  }

  // ── 分组操作 ──

  /** 追加分组（去重），对应 Kotlin addGroup */
  addGroup(groups: string): RssSource {
    if (this.sourceGroup.length > 0) {
      const set = new Set<string>();
      const old = splitGroupNames(this.sourceGroup);
      for (let i = 0; i < old.length; i++) {
        set.add(old[i]);
      }
      const added = splitGroupNames(groups);
      for (let i = 0; i < added.length; i++) {
        set.add(added[i]);
      }
      this.sourceGroup = Array.from(set).join(',');
    }
    if (this.sourceGroup.trim().length === 0) {
      this.sourceGroup = groups;
    }
    return this;
  }

  /** 移除分组，对应 Kotlin removeGroup */
  removeGroup(groups: string): RssSource {
    if (this.sourceGroup.length > 0) {
      const set = new Set<string>();
      const old = splitGroupNames(this.sourceGroup);
      for (let i = 0; i < old.length; i++) {
        set.add(old[i]);
      }
      const removed = splitGroupNames(groups);
      for (let i = 0; i < removed.length; i++) {
        set.delete(removed[i]);
      }
      this.sourceGroup = Array.from(set).join(',');
    }
    return this;
  }

  /** 是否属于某分组 */
  hasGroup(group: string): boolean {
    if (this.sourceGroup.length === 0) {
      return false;
    }
    const old = splitGroupNames(this.sourceGroup);
    for (let i = 0; i < old.length; i++) {
      if (old[i] === group) {
        return true;
      }
    }
    return false;
  }

  // ── 注释拼接 ──

  /** 变量说明拼上其他注释，对应 Kotlin getDisplayVariableComment */
  getDisplayVariableComment(otherComment: string): string {
    if (this.variableComment.trim().length === 0) {
      return otherComment;
    }
    return `${this.variableComment}\n${otherComment}`;
  }

  // ── 平铺列 ⇄ 规则集（本表真正的落库口径：21 个独立列） ──

  /** 21 个规则列收成 5 组规则集 */
  toRuleSet(): RssRuleSet {
    const rs = createRssRuleSet();

    const list = createRssListRule();
    list.articleStyle = this.articleStyle;
    list.ruleArticles = this.ruleArticles;
    list.ruleNextPage = this.ruleNextPage;
    rs.list = list;

    const item = createRssItemRule();
    item.ruleTitle = this.ruleTitle;
    item.rulePubDate = this.rulePubDate;
    item.ruleDescription = this.ruleDescription;
    item.ruleImage = this.ruleImage;
    item.ruleLink = this.ruleLink;
    rs.item = item;

    const content = createRssContentRule();
    content.ruleContent = this.ruleContent;
    content.contentWhitelist = this.contentWhitelist;
    content.contentBlacklist = this.contentBlacklist;
    content.shouldOverrideUrlLoading = this.shouldOverrideUrlLoading;
    rs.content = content;

    const webView = createRssWebViewRule();
    webView.style = this.style;
    webView.enableJs = this.enableJs;
    webView.loadWithBaseUrl = this.loadWithBaseUrl;
    webView.injectJs = this.injectJs;
    webView.preloadJs = this.preloadJs;
    webView.showWebLog = this.showWebLog;
    rs.webView = webView;

    const startPage = createRssStartPageRule();
    startPage.startHtml = this.startHtml;
    startPage.startStyle = this.startStyle;
    startPage.startJs = this.startJs;
    rs.startPage = startPage;

    return rs;
  }

  /** 规则集写回 21 个平铺列（编辑页保存时调） */
  applyRuleSet(rs: RssRuleSet): void {
    this.articleStyle = rs.list.articleStyle;
    this.ruleArticles = rs.list.ruleArticles;
    this.ruleNextPage = rs.list.ruleNextPage;

    this.ruleTitle = rs.item.ruleTitle;
    this.rulePubDate = rs.item.rulePubDate;
    this.ruleDescription = rs.item.ruleDescription;
    this.ruleImage = rs.item.ruleImage;
    this.ruleLink = rs.item.ruleLink;

    this.ruleContent = rs.content.ruleContent;
    this.contentWhitelist = rs.content.contentWhitelist;
    this.contentBlacklist = rs.content.contentBlacklist;
    this.shouldOverrideUrlLoading = rs.content.shouldOverrideUrlLoading;

    this.style = rs.webView.style;
    this.enableJs = rs.webView.enableJs;
    this.loadWithBaseUrl = rs.webView.loadWithBaseUrl;
    this.injectJs = rs.webView.injectJs;
    this.preloadJs = rs.webView.preloadJs;
    this.showWebLog = rs.webView.showWebLog;

    this.startHtml = rs.startPage.startHtml;
    this.startStyle = rs.startPage.startStyle;
    this.startJs = rs.startPage.startJs;
  }

  /** 规则集 ⇄ JSON（整组读写/备份导出用），对应 BookSource.ets 的 ruleXxxJson() 风格 */
  ruleSetJson(): string {
    return rssRuleSetToJson(this.toRuleSet());
  }

  setRuleSetJson(json: string): void {
    this.applyRuleSet(rssRuleSetFromJson(json));
  }

  // ── 内部 ──

  /** '' 与 null 视为相等（ArktS 侧两者都是 ''，故直接比串） */
  private equalStr(a: string, b: string): boolean {
    return a === b;
  }
}
