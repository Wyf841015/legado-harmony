/**
 * 书源编辑的纯逻辑（pages/BookSourceEditPage 用）。
 *
 * 上游：ui/book/source/edit/BookSourceEditActivity.kt（GPL-3.0，legado）
 *
 * 为什么单独抽出来：书源规则有 40 多个字段，表单里最容易出的问题是
 *   · 新建时漏填 URL / 填了 `ftp://` 这种根本取不到正文的地址
 *   · 编辑已有书源时把 URL 改掉 —— URL 是书源主键，改了等于换成另一个书源，
 *     书架里指向旧 URL 的书全部失去书源（上游编辑页里 URL 也是禁改的）
 *   · 规则留空却被当成"清空"写库，把用户原有的规则抹掉
 * 这些判断放纯函数里，能上 Node 断言；页面只负责取值和渲染。
 */

import { BookSource } from '../core/BookSource';

/** 一个可编辑字段：键 + 中文标签 + 提示（提示写上游的示例值，方便照着填） */
export class RuleField {
  key: string = '';
  label: string = '';
  hint: string = '';

  constructor(key: string, label: string, hint: string) {
    this.key = key;
    this.label = label;
    this.hint = hint;
  }
}

/** 搜索规则字段（顺序照表单阅读顺序） */
export const SEARCH_RULE_FIELDS: RuleField[] = [
  new RuleField('bookList', '搜索结果列表', '.book-list > li'),
  new RuleField('name', '书名', '.name'),
  new RuleField('author', '作者', '.author'),
  new RuleField('intro', '简介', '.intro'),
  new RuleField('kind', '分类', '.kind'),
  new RuleField('lastChapter', '最新章节', '.last'),
  new RuleField('updateTime', '更新时间', '.time'),
  new RuleField('bookUrl', '详情页地址', 'href'),
  new RuleField('coverUrl', '封面地址', 'img@src'),
  new RuleField('wordCount', '字数', '.words'),
  new RuleField('checkKeyWord', '校验关键字', '')
];

/** 详情页规则字段 */
export const BOOK_INFO_RULE_FIELDS: RuleField[] = [
  new RuleField('init', '预处理 JS', ''),
  new RuleField('name', '书名', 'h1@text'),
  new RuleField('author', '作者', '.author@text'),
  new RuleField('intro', '简介', '.intro@text'),
  new RuleField('kind', '分类', '.kind@text'),
  new RuleField('lastChapter', '最新章节', '.last@text'),
  new RuleField('updateTime', '更新时间', '.time@text'),
  new RuleField('coverUrl', '封面', 'img@src'),
  new RuleField('tocUrl', '目录地址', ''),
  new RuleField('wordCount', '字数', '.words@text'),
  new RuleField('canReName', '允许改名', ''),
  new RuleField('downloadUrls', '备用下载地址', ''),
  new RuleField('relatedBooks', '相关推荐', '')
];

/** 目录规则字段 */
export const TOC_RULE_FIELDS: RuleField[] = [
  new RuleField('preUpdateJs', '预处理 JS', ''),
  new RuleField('chapterList', '章节列表', '.chapter-list dd'),
  new RuleField('chapterName', '章节名', 'a@text'),
  new RuleField('chapterUrl', '章节地址', 'a@href'),
  new RuleField('formatJs', '格式化 JS', ''),
  new RuleField('isVolume', '卷名规则', ''),
  new RuleField('isVip', 'VIP 规则', ''),
  new RuleField('isPay', '付费规则', ''),
  new RuleField('updateTime', '更新时间', ''),
  new RuleField('nextTocUrl', '下一页目录', '')
];

/** 正文规则字段 */
export const CONTENT_RULE_FIELDS: RuleField[] = [
  new RuleField('content', '正文', '#content@html'),
  new RuleField('subContent', '副文', ''),
  new RuleField('title', '正文内标题', ''),
  new RuleField('nextContentUrl', '下一页正文', ''),
  new RuleField('webJs', 'WebJS', ''),
  new RuleField('sourceRegex', '正则取源', ''),
  new RuleField('replaceRegex', '正则替换', ''),
  new RuleField('imageStyle', '图片样式', ''),
  new RuleField('imageDecode', '图片解密 JS', ''),
  new RuleField('payAction', '购买操作', ''),
  new RuleField('callBackJs', '回调 JS', '')
];

/**
 * 规则段顺序与段名（下标与下面两张表一一对应）。
 *
 * 页面按段渲染折叠区，预检结论按段名回填到字段行，所以两边必须是同一套下标。
 */
export const RULE_SECTION_TITLES: string[] = ['搜索', '详情', '目录', '正文'];

/** 各段字段表（下标同 RULE_SECTION_TITLES） */
export const RULE_SECTION_FIELDS: RuleField[][] = [
  SEARCH_RULE_FIELDS, BOOK_INFO_RULE_FIELDS, TOC_RULE_FIELDS, CONTENT_RULE_FIELDS
];

/**
 * 各段必填字段键（缺了整条链路取不到内容）。
 *
 * 只列「缺了必然断链」的：搜索没有列表/书名/详情地址就搜不到书；详情缺书名页面空；
 * 目录缺列表/章节名/章节地址就抓不到目录；正文缺 content 就读不了正文。
 * 其余字段留空是合法的（很多源只填一部分），不列进来。
 */
export const RULE_SECTION_REQUIRED: string[][] = [
  ['bookList', 'name', 'bookUrl'],
  ['name'],
  ['chapterList', 'chapterName', 'chapterUrl'],
  ['content']
];


/**
 * 规则对象 → Map（页面表单按 key 取值）。
 *
 * ArkTS 禁止 `for...in` 与动态下标，所以这里逐字段显式搬，别改成循环。
 */
export function searchRuleToMap(source: BookSource): Map<string, string> {
  const m: Map<string, string> = new Map<string, string>();
  m.set('checkKeyWord', source.ruleSearch.checkKeyWord);
  m.set('bookList', source.ruleSearch.bookList);
  m.set('name', source.ruleSearch.name);
  m.set('author', source.ruleSearch.author);
  m.set('intro', source.ruleSearch.intro);
  m.set('kind', source.ruleSearch.kind);
  m.set('lastChapter', source.ruleSearch.lastChapter);
  m.set('updateTime', source.ruleSearch.updateTime);
  m.set('bookUrl', source.ruleSearch.bookUrl);
  m.set('coverUrl', source.ruleSearch.coverUrl);
  m.set('wordCount', source.ruleSearch.wordCount);
  return m;
}

export function bookInfoRuleToMap(source: BookSource): Map<string, string> {
  const m: Map<string, string> = new Map<string, string>();
  m.set('init', source.ruleBookInfo.init);
  m.set('name', source.ruleBookInfo.name);
  m.set('author', source.ruleBookInfo.author);
  m.set('intro', source.ruleBookInfo.intro);
  m.set('kind', source.ruleBookInfo.kind);
  m.set('lastChapter', source.ruleBookInfo.lastChapter);
  m.set('updateTime', source.ruleBookInfo.updateTime);
  m.set('coverUrl', source.ruleBookInfo.coverUrl);
  m.set('tocUrl', source.ruleBookInfo.tocUrl);
  m.set('wordCount', source.ruleBookInfo.wordCount);
  m.set('canReName', source.ruleBookInfo.canReName);
  m.set('downloadUrls', source.ruleBookInfo.downloadUrls);
  m.set('relatedBooks', source.ruleBookInfo.relatedBooks);
  return m;
}

export function tocRuleToMap(source: BookSource): Map<string, string> {
  const m: Map<string, string> = new Map<string, string>();
  m.set('preUpdateJs', source.ruleToc.preUpdateJs);
  m.set('chapterList', source.ruleToc.chapterList);
  m.set('chapterName', source.ruleToc.chapterName);
  m.set('chapterUrl', source.ruleToc.chapterUrl);
  m.set('formatJs', source.ruleToc.formatJs);
  m.set('isVolume', source.ruleToc.isVolume);
  m.set('isVip', source.ruleToc.isVip);
  m.set('isPay', source.ruleToc.isPay);
  m.set('updateTime', source.ruleToc.updateTime);
  m.set('nextTocUrl', source.ruleToc.nextTocUrl);
  return m;
}

export function contentRuleToMap(source: BookSource): Map<string, string> {
  const m: Map<string, string> = new Map<string, string>();
  m.set('content', source.ruleContent.content);
  m.set('subContent', source.ruleContent.subContent);
  m.set('title', source.ruleContent.title);
  m.set('nextContentUrl', source.ruleContent.nextContentUrl);
  m.set('webJs', source.ruleContent.webJs);
  m.set('sourceRegex', source.ruleContent.sourceRegex);
  m.set('replaceRegex', source.ruleContent.replaceRegex);
  m.set('imageStyle', source.ruleContent.imageStyle);
  m.set('imageDecode', source.ruleContent.imageDecode);
  m.set('payAction', source.ruleContent.payAction);
  m.set('callBackJs', source.ruleContent.callBackJs);
  return m;
}

/** Map → 搜索规则（写回 BookSource 前调用；缺键按空串，不当成"清空"以外的语义） */
export function applySearchRuleMap(source: BookSource, m: Map<string, string>): void {
  source.ruleSearch.checkKeyWord = valueOf(m, 'checkKeyWord');
  source.ruleSearch.bookList = valueOf(m, 'bookList');
  source.ruleSearch.name = valueOf(m, 'name');
  source.ruleSearch.author = valueOf(m, 'author');
  source.ruleSearch.intro = valueOf(m, 'intro');
  source.ruleSearch.kind = valueOf(m, 'kind');
  source.ruleSearch.lastChapter = valueOf(m, 'lastChapter');
  source.ruleSearch.updateTime = valueOf(m, 'updateTime');
  source.ruleSearch.bookUrl = valueOf(m, 'bookUrl');
  source.ruleSearch.coverUrl = valueOf(m, 'coverUrl');
  source.ruleSearch.wordCount = valueOf(m, 'wordCount');
}

export function applyBookInfoRuleMap(source: BookSource, m: Map<string, string>): void {
  source.ruleBookInfo.init = valueOf(m, 'init');
  source.ruleBookInfo.name = valueOf(m, 'name');
  source.ruleBookInfo.author = valueOf(m, 'author');
  source.ruleBookInfo.intro = valueOf(m, 'intro');
  source.ruleBookInfo.kind = valueOf(m, 'kind');
  source.ruleBookInfo.lastChapter = valueOf(m, 'lastChapter');
  source.ruleBookInfo.updateTime = valueOf(m, 'updateTime');
  source.ruleBookInfo.coverUrl = valueOf(m, 'coverUrl');
  source.ruleBookInfo.tocUrl = valueOf(m, 'tocUrl');
  source.ruleBookInfo.wordCount = valueOf(m, 'wordCount');
  source.ruleBookInfo.canReName = valueOf(m, 'canReName');
  source.ruleBookInfo.downloadUrls = valueOf(m, 'downloadUrls');
  source.ruleBookInfo.relatedBooks = valueOf(m, 'relatedBooks');
}

export function applyTocRuleMap(source: BookSource, m: Map<string, string>): void {
  source.ruleToc.preUpdateJs = valueOf(m, 'preUpdateJs');
  source.ruleToc.chapterList = valueOf(m, 'chapterList');
  source.ruleToc.chapterName = valueOf(m, 'chapterName');
  source.ruleToc.chapterUrl = valueOf(m, 'chapterUrl');
  source.ruleToc.formatJs = valueOf(m, 'formatJs');
  source.ruleToc.isVolume = valueOf(m, 'isVolume');
  source.ruleToc.isVip = valueOf(m, 'isVip');
  source.ruleToc.isPay = valueOf(m, 'isPay');
  source.ruleToc.updateTime = valueOf(m, 'updateTime');
  source.ruleToc.nextTocUrl = valueOf(m, 'nextTocUrl');
}

export function applyContentRuleMap(source: BookSource, m: Map<string, string>): void {
  source.ruleContent.content = valueOf(m, 'content');
  source.ruleContent.subContent = valueOf(m, 'subContent');
  source.ruleContent.title = valueOf(m, 'title');
  source.ruleContent.nextContentUrl = valueOf(m, 'nextContentUrl');
  source.ruleContent.webJs = valueOf(m, 'webJs');
  source.ruleContent.sourceRegex = valueOf(m, 'sourceRegex');
  source.ruleContent.replaceRegex = valueOf(m, 'replaceRegex');
  source.ruleContent.imageStyle = valueOf(m, 'imageStyle');
  source.ruleContent.imageDecode = valueOf(m, 'imageDecode');
  source.ruleContent.payAction = valueOf(m, 'payAction');
  source.ruleContent.callBackJs = valueOf(m, 'callBackJs');
}

function valueOf(m: Map<string, string>, key: string): string {
  const v: string | undefined = m.get(key);
  return v === undefined ? '' : v.trim();
}

/** 校验结果 */
export class SourceEditCheck {
  ok: boolean = false;
  /** 第一条错误（给 toast 用） */
  message: string = '';

  constructor(ok: boolean, message: string) {
    this.ok = ok;
    this.message = message;
  }
}

/**
 * 保存前校验。
 *
 * @param isNew 是否新建（新建时 URL 必填；编辑时 URL 不许改，由页面做只读）
 */
export function checkSourceBeforeSave(name: string, url: string, isNew: boolean): SourceEditCheck {
  const trimmedName: string = name.trim();
  const trimmedUrl: string = url.trim();
  if (trimmedName.length === 0) {
    return new SourceEditCheck(false, '书源名称不能为空');
  }
  if (isNew && trimmedUrl.length === 0) {
    return new SourceEditCheck(false, '书源地址不能为空');
  }
  if (trimmedUrl.length > 0 && !isHttpUrl(trimmedUrl)) {
    // ftp:// 之类取不到正文；允许 http/https 与不带协议的域名由页面补全
    return new SourceEditCheck(false, '书源地址要以 http:// 或 https:// 开头');
  }
  return new SourceEditCheck(true, '');
}

/** 是否 http(s) 地址 */
export function isHttpUrl(url: string): boolean {
  const lower: string = url.trim().toLowerCase();
  return lower.startsWith('http://') || lower.startsWith('https://');
}

/**
 * 补全地址：只写域名时补 `https://`，末尾多余的 `/` 去掉（与写库口径一致）。
 * 已经是 http(s) 的原样返回（只裁首尾空白）。
 */
export function normalizeSourceUrl(url: string): string {
  let v: string = url.trim();
  if (v.length === 0) {
    return '';
  }
  if (!v.toLowerCase().startsWith('http://') && !v.toLowerCase().startsWith('https://')) {
    v = 'https://' + v;
  }
  while (v.length > 1 && v.endsWith('/')) {
    v = v.substring(0, v.length - 1);
  }
  return v;
}

/**
 * 编辑已有书源时，URL 是否被改动（改了要拒绝保存）。
 *
 * 理由：bookSourceUrl 是书源主键，书架里的书靠它找书源；改了 URL 之后
 * 那些书会变成"没有书源"，用户读一半打不开，比"编辑不了 URL"严重得多。
 */
export function isUrlChanged(originalUrl: string, editingUrl: string): boolean {
  return originalUrl.trim() !== editingUrl.trim();
}

/** 规则里是否一条都没填（新建时提醒"至少填正文规则，否则取不到内容"） */
export function hasNoContentRule(m: Map<string, string>): boolean {
  const content: string = valueOf(m, 'content');
  return content.length === 0;
}
