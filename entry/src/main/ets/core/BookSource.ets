/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/BookSource.kt（10957 字节）
 * 嵌套规则迁移自 app/src/main/java/io/legado/app/data/entities/rule/：
 *   SearchRule.kt / BookInfoRule.kt / TocRule.kt / ContentRule.kt / ExploreRule.kt / ReviewRule.kt
 * 差异：
 *   · Kotlin data class + Parcelable + Room @Entity → 普通 class，无参构造 + 字段全默认值
 *     （relationalStore 表 book_sources，主键 bookSourceUrl，非自增）
 *   · Room @TypeConverter（规则对象 ⇄ JSON 列）→ 规则仍是强类型对象 + 每源 xxxJson()/setXxxJson() 往返
 *   · Kotlin 的 BookListRule 公共接口（10 个列表字段）在 ArkTS 里禁交叉类型，
 *     SearchRule / ExploreRule 各自把字段显式列全
 *   · String? → string（'' = 未设置）；Long → number（毫秒/响应耗时都在安全整数范围）
 *   · 规则字段一律 string：值可能是 CSS 选择器 / JSONPath / XPath / JS 片段（@js:、<js>、$.、$[、@css:、@XPath: 等前缀），
 *     本层只承载，不做任何解析（解析属 rule/ 模块）
 *   · getInvalidGroupNames 在 Kotlin 里 joinToString 返回 String，这里保持 string
 *   · addErrorComment 的入参由 Throwable 收窄为 message: string
 *   · hashCode/equals 见类内方法（equals 按 bookSourceUrl 判等，与 Kotlin 一致）
 */
import { BaseSource, clearExploreKindsCache } from './BaseSource';

// ── 书源类型，对应 io.legado.app.constant.BookSourceType ──

/** 文本 */
export const BOOK_SOURCE_TYPE_TEXT: number = 0;
/** 音频 */
export const BOOK_SOURCE_TYPE_AUDIO: number = 1;
/** 图片 */
export const BOOK_SOURCE_TYPE_IMAGE: number = 2;
/** 文件（只提供下载） */
export const BOOK_SOURCE_TYPE_FILE: number = 3;
/** 视频 */
export const BOOK_SOURCE_TYPE_VIDEO: number = 4;

/** 分组分隔符，对应 legado AppPattern.splitGroupRegex */
export const GROUP_SPLIT_REGEX: RegExp = /[,，;；]/;

/** 智能排序的默认响应时间（毫秒），对应 Kotlin respondTime 默认 180000L */
export const DEFAULT_RESPOND_TIME: number = 180000;

// ─────────────────────────── 嵌套规则对象 ───────────────────────────

/**
 * 搜索结果处理规则，迁移自 rule/SearchRule.kt
 * 值形如 '.book-list'、'@css:…'、'$.data[*]'、'@js:…'，本层只存字符串
 */
export interface SearchRule {
  /** 校验关键字 */
  checkKeyWord: string;
  bookList: string;
  name: string;
  author: string;
  intro: string;
  kind: string;
  lastChapter: string;
  updateTime: string;
  bookUrl: string;
  coverUrl: string;
  wordCount: string;
}

/** 发现结果规则，迁移自 rule/ExploreRule.kt */
export interface ExploreRule {
  bookList: string;
  name: string;
  author: string;
  intro: string;
  kind: string;
  lastChapter: string;
  updateTime: string;
  bookUrl: string;
  coverUrl: string;
  wordCount: string;
  /** 发现页翻页参数名，留空按 page 处理 */
  pageParam: string;
}

/** 书籍详情页规则，迁移自 rule/BookInfoRule.kt */
export interface BookInfoRule {
  /** 详情页预处理 js */
  init: string;
  name: string;
  author: string;
  intro: string;
  kind: string;
  lastChapter: string;
  updateTime: string;
  coverUrl: string;
  tocUrl: string;
  wordCount: string;
  /** 是否允许修改书名 */
  canReName: string;
  /** 备用下载地址规则 */
  downloadUrls: string;
  /** 相关推荐书籍规则 */
  relatedBooks: string;
}

/** 目录页规则，迁移自 rule/TocRule.kt */
export interface TocRule {
  /** 目录页预处理 js */
  preUpdateJs: string;
  chapterList: string;
  chapterName: string;
  chapterUrl: string;
  /** 格式化 js：改章节名/地址 */
  formatJs: string;
  isVolume: string;
  isVip: string;
  isPay: string;
  updateTime: string;
  /** 下一页目录 url */
  nextTocUrl: string;
}

/** 正文页规则，迁移自 rule/ContentRule.kt */
export interface ContentRule {
  content: string;
  /** 副文规则，拼接在正文后（或取歌词等） */
  subContent: string;
  /** 有些站点只能在正文里取标题 */
  title: string;
  nextContentUrl: string;
  webJs: string;
  /** 正文取源正则 */
  sourceRegex: string;
  /** 正文替换规则 */
  replaceRegex: string;
  /** 图片样式：默认居中；FULL 为最大宽度 */
  imageStyle: string;
  /** 图片 bytes 二次解密 js */
  imageDecode: string;
  /** 购买操作，js 或含 {{js}} 的 url */
  payAction: string;
  /** 监听到事件后执行的回调 js */
  callBackJs: string;
}

/** 段评规则，迁移自 rule/ReviewRule.kt */
export interface ReviewRule {
  /** 段评 URL */
  reviewUrl: string;
  /** 段评发布者头像 */
  avatarRule: string;
  /** 段评内容 */
  contentRule: string;
  /** 段评发布时间 */
  postTimeRule: string;
  /** 获取段评回复 URL */
  reviewQuoteUrl: string;
  /** 点赞 URL */
  voteUpUrl: string;
  /** 点踩 URL */
  voteDownUrl: string;
  /** 发送回复 URL */
  postReviewUrl: string;
  /** 发送回复段评 URL */
  postQuoteUrl: string;
  /** 删除段评 URL */
  deleteUrl: string;
}

// ─────────────────────────── 规则工厂（字段全默认 ''） ───────────────────────────

/**
 * 新建一份默认书源。
 *
 * 规则对象必须是**新实例**：直接 `new BookSource()` 时各 rule 字段是类实例字段初始化，
 * ArkTS 里同一 Page 反复 new 没问题，但表单要拿它当"空模板"改字段，
 * 所以用工厂显式把五个规则对象都换成新的空规则，避免共享引用导致改一处脏两处。
 */
export function createBookSource(): BookSource {
  const source: BookSource = new BookSource();
  source.ruleSearch = createSearchRule();
  source.ruleExplore = createExploreRule();
  source.ruleBookInfo = createBookInfoRule();
  source.ruleToc = createTocRule();
  source.ruleContent = createContentRule();
  return source;
}

export function createSearchRule(): SearchRule {
  const r: SearchRule = {
    checkKeyWord: '', bookList: '', name: '', author: '', intro: '', kind: '',
    lastChapter: '', updateTime: '', bookUrl: '', coverUrl: '', wordCount: ''
  };
  return r;
}

export function createExploreRule(): ExploreRule {
  const r: ExploreRule = {
    bookList: '', name: '', author: '', intro: '', kind: '', lastChapter: '',
    updateTime: '', bookUrl: '', coverUrl: '', wordCount: '', pageParam: ''
  };
  return r;
}

export function createBookInfoRule(): BookInfoRule {
  const r: BookInfoRule = {
    init: '', name: '', author: '', intro: '', kind: '', lastChapter: '', updateTime: '',
    coverUrl: '', tocUrl: '', wordCount: '', canReName: '', downloadUrls: '', relatedBooks: ''
  };
  return r;
}

export function createTocRule(): TocRule {
  const r: TocRule = {
    preUpdateJs: '', chapterList: '', chapterName: '', chapterUrl: '', formatJs: '',
    isVolume: '', isVip: '', isPay: '', updateTime: '', nextTocUrl: ''
  };
  return r;
}

export function createContentRule(): ContentRule {
  const r: ContentRule = {
    content: '', subContent: '', title: '', nextContentUrl: '', webJs: '', sourceRegex: '',
    replaceRegex: '', imageStyle: '', imageDecode: '', payAction: '', callBackJs: ''
  };
  return r;
}

export function createReviewRule(): ReviewRule {
  const r: ReviewRule = {
    reviewUrl: '', avatarRule: '', contentRule: '', postTimeRule: '', reviewQuoteUrl: '',
    voteUpUrl: '', voteDownUrl: '', postReviewUrl: '', postQuoteUrl: '', deleteUrl: ''
  };
  return r;
}

// ─────────────────────────── JSON 读写工具 ───────────────────────────

/** 从 JSON 对象里取字符串字段；缺失/类型不符返回 '' */
function readStr(obj: Record<string, ESObject>, key: string): string {
  const v: ESObject = obj[key];
  return typeof v === 'string' ? v as string : '';
}

/** 拼 JSON 键值对（值统一 JSON.stringify，保证转义） */
function kv(key: string, value: string): string {
  return `${JSON.stringify(key)}:${JSON.stringify(value)}`;
}

// ── 规则 ⇄ JSON（对应 Kotlin Room TypeConverter） ──

export function searchRuleToJson(r: SearchRule): string {
  return '{' + [
    kv('checkKeyWord', r.checkKeyWord), kv('bookList', r.bookList), kv('name', r.name),
    kv('author', r.author), kv('intro', r.intro), kv('kind', r.kind),
    kv('lastChapter', r.lastChapter), kv('updateTime', r.updateTime),
    kv('bookUrl', r.bookUrl), kv('coverUrl', r.coverUrl), kv('wordCount', r.wordCount)
  ].join(',') + '}';
}

export function searchRuleFromJson(json: string): SearchRule {
  const r = createSearchRule();
  if (json.trim().length === 0) {
    return r;
  }
  try {
    const o = JSON.parse(json) as Record<string, ESObject>;
    r.checkKeyWord = readStr(o, 'checkKeyWord');
    r.bookList = readStr(o, 'bookList');
    r.name = readStr(o, 'name');
    r.author = readStr(o, 'author');
    r.intro = readStr(o, 'intro');
    r.kind = readStr(o, 'kind');
    r.lastChapter = readStr(o, 'lastChapter');
    r.updateTime = readStr(o, 'updateTime');
    r.bookUrl = readStr(o, 'bookUrl');
    r.coverUrl = readStr(o, 'coverUrl');
    r.wordCount = readStr(o, 'wordCount');
  } catch (e) {
    return createSearchRule();
  }
  return r;
}

export function exploreRuleToJson(r: ExploreRule): string {
  return '{' + [
    kv('bookList', r.bookList), kv('name', r.name), kv('author', r.author),
    kv('intro', r.intro), kv('kind', r.kind), kv('lastChapter', r.lastChapter),
    kv('updateTime', r.updateTime), kv('bookUrl', r.bookUrl), kv('coverUrl', r.coverUrl),
    kv('wordCount', r.wordCount), kv('pageParam', r.pageParam)
  ].join(',') + '}';
}

export function exploreRuleFromJson(json: string): ExploreRule {
  const r = createExploreRule();
  if (json.trim().length === 0) {
    return r;
  }
  try {
    const o = JSON.parse(json) as Record<string, ESObject>;
    r.bookList = readStr(o, 'bookList');
    r.name = readStr(o, 'name');
    r.author = readStr(o, 'author');
    r.intro = readStr(o, 'intro');
    r.kind = readStr(o, 'kind');
    r.lastChapter = readStr(o, 'lastChapter');
    r.updateTime = readStr(o, 'updateTime');
    r.bookUrl = readStr(o, 'bookUrl');
    r.coverUrl = readStr(o, 'coverUrl');
    r.wordCount = readStr(o, 'wordCount');
    r.pageParam = readStr(o, 'pageParam');
  } catch (e) {
    return createExploreRule();
  }
  return r;
}

export function bookInfoRuleToJson(r: BookInfoRule): string {
  return '{' + [
    kv('init', r.init), kv('name', r.name), kv('author', r.author), kv('intro', r.intro),
    kv('kind', r.kind), kv('lastChapter', r.lastChapter), kv('updateTime', r.updateTime),
    kv('coverUrl', r.coverUrl), kv('tocUrl', r.tocUrl), kv('wordCount', r.wordCount),
    kv('canReName', r.canReName), kv('downloadUrls', r.downloadUrls),
    kv('relatedBooks', r.relatedBooks)
  ].join(',') + '}';
}

export function bookInfoRuleFromJson(json: string): BookInfoRule {
  const r = createBookInfoRule();
  if (json.trim().length === 0) {
    return r;
  }
  try {
    const o = JSON.parse(json) as Record<string, ESObject>;
    r.init = readStr(o, 'init');
    r.name = readStr(o, 'name');
    r.author = readStr(o, 'author');
    r.intro = readStr(o, 'intro');
    r.kind = readStr(o, 'kind');
    r.lastChapter = readStr(o, 'lastChapter');
    r.updateTime = readStr(o, 'updateTime');
    r.coverUrl = readStr(o, 'coverUrl');
    r.tocUrl = readStr(o, 'tocUrl');
    r.wordCount = readStr(o, 'wordCount');
    r.canReName = readStr(o, 'canReName');
    r.downloadUrls = readStr(o, 'downloadUrls');
    r.relatedBooks = readStr(o, 'relatedBooks');
  } catch (e) {
    return createBookInfoRule();
  }
  return r;
}

export function tocRuleToJson(r: TocRule): string {
  return '{' + [
    kv('preUpdateJs', r.preUpdateJs), kv('chapterList', r.chapterList),
    kv('chapterName', r.chapterName), kv('chapterUrl', r.chapterUrl),
    kv('formatJs', r.formatJs), kv('isVolume', r.isVolume), kv('isVip', r.isVip),
    kv('isPay', r.isPay), kv('updateTime', r.updateTime), kv('nextTocUrl', r.nextTocUrl)
  ].join(',') + '}';
}

export function tocRuleFromJson(json: string): TocRule {
  const r = createTocRule();
  if (json.trim().length === 0) {
    return r;
  }
  try {
    const o = JSON.parse(json) as Record<string, ESObject>;
    r.preUpdateJs = readStr(o, 'preUpdateJs');
    r.chapterList = readStr(o, 'chapterList');
    r.chapterName = readStr(o, 'chapterName');
    r.chapterUrl = readStr(o, 'chapterUrl');
    r.formatJs = readStr(o, 'formatJs');
    r.isVolume = readStr(o, 'isVolume');
    r.isVip = readStr(o, 'isVip');
    r.isPay = readStr(o, 'isPay');
    r.updateTime = readStr(o, 'updateTime');
    r.nextTocUrl = readStr(o, 'nextTocUrl');
  } catch (e) {
    return createTocRule();
  }
  return r;
}

export function contentRuleToJson(r: ContentRule): string {
  return '{' + [
    kv('content', r.content), kv('subContent', r.subContent), kv('title', r.title),
    kv('nextContentUrl', r.nextContentUrl), kv('webJs', r.webJs),
    kv('sourceRegex', r.sourceRegex), kv('replaceRegex', r.replaceRegex),
    kv('imageStyle', r.imageStyle), kv('imageDecode', r.imageDecode),
    kv('payAction', r.payAction), kv('callBackJs', r.callBackJs)
  ].join(',') + '}';
}

export function contentRuleFromJson(json: string): ContentRule {
  const r = createContentRule();
  if (json.trim().length === 0) {
    return r;
  }
  try {
    const o = JSON.parse(json) as Record<string, ESObject>;
    r.content = readStr(o, 'content');
    r.subContent = readStr(o, 'subContent');
    r.title = readStr(o, 'title');
    r.nextContentUrl = readStr(o, 'nextContentUrl');
    r.webJs = readStr(o, 'webJs');
    r.sourceRegex = readStr(o, 'sourceRegex');
    r.replaceRegex = readStr(o, 'replaceRegex');
    r.imageStyle = readStr(o, 'imageStyle');
    r.imageDecode = readStr(o, 'imageDecode');
    r.payAction = readStr(o, 'payAction');
    r.callBackJs = readStr(o, 'callBackJs');
  } catch (e) {
    return createContentRule();
  }
  return r;
}

export function reviewRuleToJson(r: ReviewRule): string {
  return '{' + [
    kv('reviewUrl', r.reviewUrl), kv('avatarRule', r.avatarRule),
    kv('contentRule', r.contentRule), kv('postTimeRule', r.postTimeRule),
    kv('reviewQuoteUrl', r.reviewQuoteUrl), kv('voteUpUrl', r.voteUpUrl),
    kv('voteDownUrl', r.voteDownUrl), kv('postReviewUrl', r.postReviewUrl),
    kv('postQuoteUrl', r.postQuoteUrl), kv('deleteUrl', r.deleteUrl)
  ].join(',') + '}';
}

export function reviewRuleFromJson(json: string): ReviewRule {
  const r = createReviewRule();
  if (json.trim().length === 0) {
    return r;
  }
  try {
    const o = JSON.parse(json) as Record<string, ESObject>;
    r.reviewUrl = readStr(o, 'reviewUrl');
    r.avatarRule = readStr(o, 'avatarRule');
    r.contentRule = readStr(o, 'contentRule');
    r.postTimeRule = readStr(o, 'postTimeRule');
    r.reviewQuoteUrl = readStr(o, 'reviewQuoteUrl');
    r.voteUpUrl = readStr(o, 'voteUpUrl');
    r.voteDownUrl = readStr(o, 'voteDownUrl');
    r.postReviewUrl = readStr(o, 'postReviewUrl');
    r.postQuoteUrl = readStr(o, 'postQuoteUrl');
    r.deleteUrl = readStr(o, 'deleteUrl');
  } catch (e) {
    return createReviewRule();
  }
  return r;
}

/** 按分组分隔符切分并去空，对应 legado splitNotBlank(AppPattern.splitGroupRegex) */
export function splitNotBlank(text: string, sep: RegExp): string[] {
  const out: string[] = [];
  const parts = text.split(sep);
  for (let i = 0; i < parts.length; i++) {
    const p = parts[i].trim();
    if (p.length > 0) {
      out.push(p);
    }
  }
  return out;
}

// ─────────────────────────── 书源实体 ───────────────────────────

/**
 * 书源规则定义，对应 legado `data class BookSource : Parcelable, BaseSource`。
 * 持久化到 relationalStore 表 book_sources，主键 bookSourceUrl。
 */
export class BookSource extends BaseSource {
  /** 地址，包括 http/https。**主键** */
  bookSourceUrl: string = '';

  /** 名称 */
  bookSourceName: string = '';

  /** 分组（逗号/分号分隔），'' 表示未分组 */
  bookSourceGroup: string = '';

  /** 类型，见 BOOK_SOURCE_TYPE_* */
  bookSourceType: number = BOOK_SOURCE_TYPE_TEXT;

  /** 详情页 url 正则（用于判断某 url 是否属于本源） */
  bookUrlPattern: string = '';

  /** 手动排序编号 */
  customOrder: number = 0;

  /** 是否启用 */
  enabled: boolean = true;

  /** 启用发现 */
  enabledExplore: boolean = true;

  /** 登录检测 js */
  loginCheckJs: string = '';

  /** 封面解密 js */
  coverDecodeJs: string = '';

  /** 注释 */
  bookSourceComment: string = '';

  /** 自定义变量说明 */
  variableComment: string = '';

  /** 最后更新时间（毫秒），用于排序 */
  lastUpdateTime: number = 0;

  /** 响应时间（毫秒），用于排序；默认 180000 */
  respondTime: number = DEFAULT_RESPOND_TIME;

  /** 智能排序权重 */
  weight: number = 0;

  /** 发现 url（JSON 数组，元素形如 {title, url, style}） */
  exploreUrl: string = '';

  /** 发现筛选规则 */
  exploreScreen: string = '';

  /** 发现规则 */
  ruleExplore: ExploreRule = createExploreRule();

  /** 搜索 url；{{key}} 为关键字占位 */
  searchUrl: string = '';

  /** 搜索规则 */
  ruleSearch: SearchRule = createSearchRule();

  /** 书籍信息页规则 */
  ruleBookInfo: BookInfoRule = createBookInfoRule();

  /** 目录页规则 */
  ruleToc: TocRule = createTocRule();

  /** 正文页规则 */
  ruleContent: ContentRule = createContentRule();

  /** 段评规则 */
  ruleReview: ReviewRule = createReviewRule();

  /** 是否监听事件执行回调规则 */
  eventListener: boolean = false;

  /** 由书源控制的自定义按钮 */
  customButton: boolean = false;

  /** 首页模块定义（JSON 数组：key/type(banner|ranking|grid|card|filter)/title/args?/url?） */
  homepageModules: string = '';

  // ── BaseSource 契约 ──

  /** 书源名称 */
  getTag(): string {
    return this.bookSourceName;
  }

  /** 书源 URL */
  getKey(): string {
    return this.bookSourceUrl;
  }

  /** 清理本源发现分类缓存 */
  protected onRefreshExplore(): void {
    clearExploreKindsCache(this.bookSourceUrl);
  }

  // ── 判等 ──

  hashCode(): number {
    // 对应 Kotlin bookSourceUrl.hashCode()：djb2 变体，仅需同串同值
    let h = 5381;
    for (let i = 0; i < this.bookSourceUrl.length; i++) {
      h = ((h << 5) + h + this.bookSourceUrl.charCodeAt(i)) | 0;
    }
    return h;
  }

  equals(other: BookSource): boolean {
    return other.bookSourceUrl === this.bookSourceUrl;
  }

  // ── 规则访问器（对应 Kotlin getSearchRule() 等；ArkTS 字段非空，直接返回） ──

  getSearchRule(): SearchRule {
    return this.ruleSearch;
  }

  getExploreRule(): ExploreRule {
    return this.ruleExplore;
  }

  getBookInfoRule(): BookInfoRule {
    return this.ruleBookInfo;
  }

  getTocRule(): TocRule {
    return this.ruleToc;
  }

  getContentRule(): ContentRule {
    return this.ruleContent;
  }

  getReviewRule(): ReviewRule {
    return this.ruleReview;
  }

  // ── 规则入库往返（对应 Room TypeConverter） ──

  ruleSearchJson(): string {
    return searchRuleToJson(this.ruleSearch);
  }

  setRuleSearchJson(json: string): void {
    this.ruleSearch = searchRuleFromJson(json);
  }

  ruleExploreJson(): string {
    return exploreRuleToJson(this.ruleExplore);
  }

  setRuleExploreJson(json: string): void {
    this.ruleExplore = exploreRuleFromJson(json);
  }

  ruleBookInfoJson(): string {
    return bookInfoRuleToJson(this.ruleBookInfo);
  }

  setRuleBookInfoJson(json: string): void {
    this.ruleBookInfo = bookInfoRuleFromJson(json);
  }

  ruleTocJson(): string {
    return tocRuleToJson(this.ruleToc);
  }

  setRuleTocJson(json: string): void {
    this.ruleToc = tocRuleFromJson(json);
  }

  ruleContentJson(): string {
    return contentRuleToJson(this.ruleContent);
  }

  setRuleContentJson(json: string): void {
    this.ruleContent = contentRuleFromJson(json);
  }

  ruleReviewJson(): string {
    return reviewRuleToJson(this.ruleReview);
  }

  setRuleReviewJson(json: string): void {
    this.ruleReview = reviewRuleFromJson(json);
  }

  // ── 展示 ──

  /** 展示名：有分组拼成 "名称 (分组)" */
  getDisPlayNameGroup(): string {
    if (this.bookSourceGroup.trim().length === 0) {
      return this.bookSourceName;
    }
    return `${this.bookSourceName} (${this.bookSourceGroup})`;
  }

  // ── 分组操作 ──

  /** 追加分组（去重），对应 legado addGroup */
  addGroup(groups: string): BookSource {
    if (this.bookSourceGroup.length > 0) {
      const set = new Set<string>();
      const old = splitNotBlank(this.bookSourceGroup, GROUP_SPLIT_REGEX);
      for (let i = 0; i < old.length; i++) {
        set.add(old[i]);
      }
      const added = splitNotBlank(groups, GROUP_SPLIT_REGEX);
      for (let i = 0; i < added.length; i++) {
        set.add(added[i]);
      }
      this.bookSourceGroup = Array.from(set).join(',');
    }
    if (this.bookSourceGroup.trim().length === 0) {
      this.bookSourceGroup = groups;
    }
    return this;
  }

  /** 移除分组，对应 legado removeGroup */
  removeGroup(groups: string): BookSource {
    if (this.bookSourceGroup.length > 0) {
      const set = new Set<string>();
      const old = splitNotBlank(this.bookSourceGroup, GROUP_SPLIT_REGEX);
      for (let i = 0; i < old.length; i++) {
        set.add(old[i]);
      }
      const removed = splitNotBlank(groups, GROUP_SPLIT_REGEX);
      for (let i = 0; i < removed.length; i++) {
        set.delete(removed[i]);
      }
      this.bookSourceGroup = Array.from(set).join(',');
    }
    return this;
  }

  /** 是否属于某分组 */
  hasGroup(group: string): boolean {
    if (this.bookSourceGroup.length === 0) {
      return false;
    }
    const old = splitNotBlank(this.bookSourceGroup, GROUP_SPLIT_REGEX);
    for (let i = 0; i < old.length; i++) {
      if (old[i] === group) {
        return true;
      }
    }
    return false;
  }

  /** 去掉「失效」「校验超时」分组 */
  removeInvalidGroups(): void {
    this.removeGroup(this.getInvalidGroupNames());
  }

  /** 取失效分组名，逗号连接；无失效分组返回 '' */
  getInvalidGroupNames(): string {
    if (this.bookSourceGroup.length === 0) {
      return '';
    }
    const names: string[] = [];
    const old = splitNotBlank(this.bookSourceGroup, GROUP_SPLIT_REGEX);
    for (let i = 0; i < old.length; i++) {
      if (old[i].includes('失效') || old[i] === '校验超时') {
        names.push(old[i]);
      }
    }
    return names.join(', ');
  }

  // ── 注释维护 ──

  /** 清掉 // Error: 开头的错误注释段 */
  removeErrorComment(): void {
    const comment = this.bookSourceComment;
    if (comment.length === 0) {
      return;
    }
    const blocks = comment.split('\n\n');
    const kept: string[] = [];
    for (let i = 0; i < blocks.length; i++) {
      if (!blocks[i].startsWith('// Error: ')) {
        kept.push(blocks[i]);
      }
    }
    this.bookSourceComment = kept.join('\n');
  }

  /** 在注释最前面追加一条错误信息 */
  addErrorComment(message: string): void {
    const head = `// Error: ${message}`;
    if (this.bookSourceComment.trim().length === 0) {
      this.bookSourceComment = head;
    } else {
      this.bookSourceComment = `${head}\n\n${this.bookSourceComment}`;
    }
  }

  // ── 杂项 ──

  /**
   * 取校验关键字：ruleSearch.checkKeyWord 是「干净关键字」才用它，
   * 含 http / :: / ++ / -- 说明是复合规则，回退 default。
   */
  getCheckKeyword(defaultKeyword: string): string {
    const kw = this.ruleSearch.checkKeyWord;
    if (kw.trim().length > 0 && !kw.includes('http') && !kw.includes('::')
      && !kw.includes('++') && !kw.includes('--')) {
      return kw;
    }
    return defaultKeyword;
  }

  /** 变量说明拼上其他注释 */
  getDisplayVariableComment(otherComment: string): string {
    if (this.variableComment.trim().length === 0) {
      return otherComment;
    }
    return `${this.variableComment}\n${otherComment}`;
  }

  /** 全字段比对（含各规则），用于导入时判断是否需要更新；'' 与 null 视为相等 */
  equal(source: BookSource): boolean {
    return this.equalStr(this.bookSourceName, source.bookSourceName)
      && this.equalStr(this.bookSourceUrl, source.bookSourceUrl)
      && this.equalStr(this.bookSourceGroup, source.bookSourceGroup)
      && this.bookSourceType === source.bookSourceType
      && this.equalStr(this.bookUrlPattern, source.bookUrlPattern)
      && this.equalStr(this.bookSourceComment, source.bookSourceComment)
      && this.customOrder === source.customOrder
      && this.enabled === source.enabled
      && this.enabledExplore === source.enabledExplore
      && this.enabledCookieJar === source.enabledCookieJar
      && this.equalStr(this.variableComment, source.variableComment)
      && this.equalStr(this.concurrentRate, source.concurrentRate)
      && this.equalStr(this.jsLib, source.jsLib)
      && this.equalStr(this.header, source.header)
      && this.equalStr(this.loginUrl, source.loginUrl)
      && this.equalStr(this.loginUi, source.loginUi)
      && this.equalStr(this.loginCheckJs, source.loginCheckJs)
      && this.equalStr(this.coverDecodeJs, source.coverDecodeJs)
      && this.equalStr(this.homepageModules, source.homepageModules)
      && this.equalStr(this.exploreUrl, source.exploreUrl)
      && this.equalStr(this.searchUrl, source.searchUrl)
      && searchRuleToJson(this.ruleSearch) === searchRuleToJson(source.ruleSearch)
      && exploreRuleToJson(this.ruleExplore) === exploreRuleToJson(source.ruleExplore)
      && bookInfoRuleToJson(this.ruleBookInfo) === bookInfoRuleToJson(source.ruleBookInfo)
      && tocRuleToJson(this.ruleToc) === tocRuleToJson(source.ruleToc)
      && contentRuleToJson(this.ruleContent) === contentRuleToJson(source.ruleContent);
  }

  private equalStr(a: string, b: string): boolean {
    return a === b || (a.length === 0 && b.length === 0);
  }
}
