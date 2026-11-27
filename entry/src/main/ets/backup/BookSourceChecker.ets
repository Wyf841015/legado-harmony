/**
 * 书源有效性体检（**完全离线**，不发任何网络请求）。
 *
 * 迁移自 legado:
 *   help/source/CheckSource.kt 里「校验前」的那层静态检查（必填字段、规则是否为空、
 *   URL 是否带 {{key}} 占位）
 *   + data/entities/BookSource.kt 的 addErrorComment/removeErrorComment（错误注释的读写约定）
 * 差异：
 *   · Kotlin 侧把「能不能真正搜到书」和「字段填没填对」混在一次在线校验里；
 *     这里只做**静态字段**体检，返回结构化 BookSourceIssue[]，在线校验仍归 net/rule 层
 *   · 新增「占位变量拼写/大小写」检测（legado 只有在运行期抛错时才会暴露，往往要翻日志才看懂）
 *   · 检测出的问题不再写进 bookSourceComment（那是 CheckSource 的职责），本层只返回结果，纯函数无副作用
 *
 * 检查范围（全部离线可判）：
 *   ① 主键与名称：bookSourceUrl / bookSourceName 必填、URL 形态、空白字符
 *   ② 取书途径：searchUrl 与 exploreUrl 至少要有一个
 *   ③ 搜索：{{key}} 占位、ruleSearch.bookList / bookUrl / name
 *   ④ 发现：exploreUrl 是否合法 JSON 数组、ruleExplore.bookList / bookUrl
 *   ⑤ 目录：ruleToc.chapterList / chapterName / chapterUrl
 *   ⑥ 正文：ruleContent.content
 *   ⑦ 书籍 URL 相对路径缺 {{bookUrl}} 前缀
 *   ⑧ 占位变量：{{xxx}} 大小写不匹配 / 疑似拼写错误（编辑距离 <= 2）
 *   ⑨ 规则语法前缀：@css:/@XPath:/@json:/@js: 空体、<js> 未闭合、$[ 方括号不配平
 *   ⑩ 其他：header 非法 JSON、bookUrlPattern 非法正则、分组被标「失效」、错误注释残留
 */
import { BookSource, BOOK_SOURCE_TYPE_TEXT } from '../core/BookSource';
import { JsonUtils } from '../utils/JsonUtils';

// ─────────────────────────── 结果模型 ───────────────────────────

/** 问题级别 */
export enum BookSourceIssueLevel {
  /** 致命：这个源按现状无法完成「搜索 → 目录 → 正文」链路 */
  ERROR = 0,
  /** 警告：能跑但大概率出问题（空书名、缺占位、拼写错） */
  WARNING = 1,
  /** 提示：不一定是错，只是值得看一眼 */
  INFO = 2
}

/** 单条体检问题 */
export interface BookSourceIssue {
  level: BookSourceIssueLevel;
  /** 出问题的字段（点号路径，如 'ruleToc.chapterList'）；整体性问题用 '' 或 'bookSourceUrl' */
  field: string;
  /** 中文说明，可直接展示给用户 */
  message: string;
}

/** 单条书源的体检报告 */
export class BookSourceCheckReport {
  sourceUrl: string = '';
  sourceName: string = '';
  issues: BookSourceIssue[] = [];

  errorCount(): number {
    return BookSourceChecker.countByLevel(this.issues, BookSourceIssueLevel.ERROR);
  }

  warningCount(): number {
    return BookSourceChecker.countByLevel(this.issues, BookSourceIssueLevel.WARNING);
  }

  infoCount(): number {
    return BookSourceChecker.countByLevel(this.issues, BookSourceIssueLevel.INFO);
  }

  hasError(): boolean {
    return this.errorCount() > 0;
  }

  /** 一条问题都没有 */
  isClean(): boolean {
    return this.issues.length === 0;
  }

  /** 一句话摘要 */
  summary(): string {
    if (this.issues.length === 0) {
      return '未发现问题';
    }
    return `${this.errorCount()} 个错误 / ${this.warningCount()} 个警告 / ${this.infoCount()} 条提示`;
  }
}

/** 批量体检汇总 */
export interface BookSourceCheckSummary {
  /** 书源总数 */
  total: number;
  /** 零问题的书源数 */
  clean: number;
  /** 有 ERROR 的书源数 */
  withError: number;
  /** 只有 WARNING/INFO 的书源数 */
  withWarningOnly: number;
  errorCount: number;
  warningCount: number;
  infoCount: number;
}

// ─────────────────────────── 内部结构 ───────────────────────────

/** 一条可扫描的规则字段（字段路径 + 规则原文） */
interface RuleFieldPair {
  field: string;
  value: string;
}

/** 已知的内置变量名（AnalyzeRule/AnalyzeUrl 提供的上下文变量） */
const BUILTIN_VARIABLES: string[] = [
  'key', 'page', 'baseUrl', 'bookUrl', 'bookName', 'bookAuthor', 'chapterUrl', 'chapterTitle',
  'chapterName', 'title', 'css', 'JSON', 'body', 'html', 'cookies', 'cookie', 'loginInfo',
  'origin', 'originName', 'book', 'variable', 'src', 'sourceUrl', 'sourceName',
  'searchKey', 'searchPage', 'durChapterIndex', 'durChapterTitle', 'nextChapterUrl', 'prevChapterUrl'
];

/** 规则前缀标记，用于判断「这段文字是不是规则而不是普通文本」 */
const RULE_PREFIXES: string[] = ['@css:', '@XPath:', '@json:', '@jsonPath:', '@js:', '<js>', '$.']

/** 变量名相似度检测最短长度（太短的词编辑距离噪声大） */
const SIMILAR_NAME_MIN_LEN: number = 4;

/** 变量名相似度阈值 */
const SIMILAR_NAME_MAX_DISTANCE: number = 2;

/** 创建一条 issue */
function issue(level: BookSourceIssueLevel, field: string, message: string): BookSourceIssue {
  const item: BookSourceIssue = { level: level, field: field, message: message };
  return item;
}

/** 文本是否为空（trim 后） */
function isBlank(text: string): boolean {
  return text.trim().length === 0;
}

/** 是否 JS 规则（@js:… 或 <js>…</js>）——JS 规则里的 URL/占位由脚本自己拼，静态检查不适用 */
function isJsRule(value: string): boolean {
  const v: string = value.trim();
  const lower: string = v.toLowerCase();
  return lower.startsWith('@js:') || lower.startsWith('<js>') || lower.includes('<js>');
}

/** 文本里是否出现任意规则前缀（含 CSS/JSONPath/XPath 写法） */
function hasRulePrefix(value: string): boolean {
  const v: string = value.trim();
  for (let i = 0; i < RULE_PREFIXES.length; i++) {
    if (v.startsWith(RULE_PREFIXES[i])) {
      return true;
    }
  }
  return false;
}

/** 相对路径（以 / 开头）——这种 URL 规则必须自己拼上 {{bookUrl}} 之类的基址 */
function isRootRelativeUrl(value: string): boolean {
  const v: string = value.trim();
  if (!v.startsWith('/')) {
    return false;
  }
  // '@css:/...' 这种是选择器，不是路径
  return !hasRulePrefix(v);
}

// ─────────────────────────── 编辑距离（拼写检测） ───────────────────────────

/** Levenshtein 距离，超过 max 直接返回 max+1（够用即可，不追求最优） */
function editDistance(a: string, b: string, max: number): number {
  const la: number = a.length;
  const lb: number = b.length;
  if (Math.abs(la - lb) > max) {
    return max + 1;
  }
  const prev: number[] = [];
  for (let j = 0; j <= lb; j++) {
    prev.push(j);
  }
  for (let i = 1; i <= la; i++) {
    const cur: number[] = [i];
    for (let j = 1; j <= lb; j++) {
      const cost: number = a.charCodeAt(i - 1) === b.charCodeAt(j - 1) ? 0 : 1;
      const del: number = prev[j] + 1;
      const ins: number = cur[j - 1] + 1;
      const sub: number = prev[j - 1] + cost;
      let best: number = del < ins ? del : ins;
      if (sub < best) {
        best = sub;
      }
      cur.push(best);
    }
    for (let j = 0; j <= lb; j++) {
      prev[j] = cur[j];
    }
  }
  return prev[lb];
}

/** 在内置变量表里找「只差大小写」或「编辑距离 <= 2」的近名 */
interface SimilarName {
  /** 近似的内置变量名；没有近似项时为空串 */
  name: string;
  /** true = 仅大小写不同 */
  caseOnly: boolean;
}

function findSimilarBuiltin(name: string): SimilarName {
  const lower: string = name.toLowerCase();
  for (let i = 0; i < BUILTIN_VARIABLES.length; i++) {
    const candidate: string = BUILTIN_VARIABLES[i];
    if (candidate === name) {
      const exact: SimilarName = { name: candidate, caseOnly: false };
      return exact;
    }
    if (candidate.toLowerCase() === lower) {
      const caseOnly: SimilarName = { name: candidate, caseOnly: true };
      return caseOnly;
    }
  }
  if (name.length < SIMILAR_NAME_MIN_LEN) {
    const none: SimilarName = { name: '', caseOnly: false };
    return none;
  }
  for (let i = 0; i < BUILTIN_VARIABLES.length; i++) {
    const candidate: string = BUILTIN_VARIABLES[i];
    if (candidate.length < SIMILAR_NAME_MIN_LEN) {
      continue;
    }
    if (editDistance(name, candidate, SIMILAR_NAME_MAX_DISTANCE) <= SIMILAR_NAME_MAX_DISTANCE) {
      const near: SimilarName = { name: candidate, caseOnly: false };
      return near;
    }
  }
  const none: SimilarName = { name: '', caseOnly: false };
  return none;
}

/** 收集文本里出现的所有 {{xxx}} 占位名（去重，保序） */
function collectPlaceholders(value: string): string[] {
  const names: string[] = [];
  if (value.indexOf('{{') < 0) {
    return names;
  }
  const re: RegExp = /\{\{([^{}]*)\}\}/g;
  let m: RegExpExecArray | null = re.exec(value);
  while (m !== null) {
    const name: string = m[1].trim();
    if (name.length > 0) {
      names.push(name);
    }
    m = re.exec(value);
  }
  return names;
}

/** 占位名是否该跳过（JS 表达式 / 对象路径 / 自定义变量） */
function skipPlaceholder(name: string): boolean {
  // {{book.name}}、{{java.put(...)}}、{{$.a.b}} 这类是表达式，静态判不了，一律放过
  const markers: string[] = ['.', '(', ')', '[', ']', '"', '\'', '$', '+', '?', ':='];
  for (let i = 0; i < markers.length; i++) {
    if (name.includes(markers[i])) {
      return true;
    }
  }
  return false;
}

// ─────────────────────────── 规则字段收集 ───────────────────────────

/** 把一条书源里所有「可执行规则/URL」字段摊平成 (字段路径, 原文) 列表 */
function collectRuleFields(src: BookSource): RuleFieldPair[] {
  const out: RuleFieldPair[] = [];
  const push = (field: string, value: string): void => {
    if (!isBlank(value)) {
      const pair: RuleFieldPair = { field: field, value: value };
      out.push(pair);
    }
  };

  // 顶层
  push('searchUrl', src.searchUrl);
  push('exploreUrl', src.exploreUrl);
  push('exploreScreen', src.exploreScreen);
  push('bookUrlPattern', src.bookUrlPattern);
  push('header', src.header);
  push('loginUrl', src.loginUrl);
  push('loginUi', src.loginUi);
  push('loginCheckJs', src.loginCheckJs);
  push('coverDecodeJs', src.coverDecodeJs);
  push('jsLib', src.jsLib);
  push('homepageModules', src.homepageModules);

  // 搜索规则
  const rs = src.ruleSearch;
  push('ruleSearch.checkKeyWord', rs.checkKeyWord);
  push('ruleSearch.bookList', rs.bookList);
  push('ruleSearch.name', rs.name);
  push('ruleSearch.author', rs.author);
  push('ruleSearch.intro', rs.intro);
  push('ruleSearch.kind', rs.kind);
  push('ruleSearch.lastChapter', rs.lastChapter);
  push('ruleSearch.updateTime', rs.updateTime);
  push('ruleSearch.bookUrl', rs.bookUrl);
  push('ruleSearch.coverUrl', rs.coverUrl);
  push('ruleSearch.wordCount', rs.wordCount);

  // 发现规则
  const re = src.ruleExplore;
  push('ruleExplore.bookList', re.bookList);
  push('ruleExplore.name', re.name);
  push('ruleExplore.author', re.author);
  push('ruleExplore.intro', re.intro);
  push('ruleExplore.kind', re.kind);
  push('ruleExplore.lastChapter', re.lastChapter);
  push('ruleExplore.updateTime', re.updateTime);
  push('ruleExplore.bookUrl', re.bookUrl);
  push('ruleExplore.coverUrl', re.coverUrl);
  push('ruleExplore.wordCount', re.wordCount);
  push('ruleExplore.pageParam', re.pageParam);

  // 详情规则
  const ri = src.ruleBookInfo;
  push('ruleBookInfo.init', ri.init);
  push('ruleBookInfo.name', ri.name);
  push('ruleBookInfo.author', ri.author);
  push('ruleBookInfo.intro', ri.intro);
  push('ruleBookInfo.kind', ri.kind);
  push('ruleBookInfo.lastChapter', ri.lastChapter);
  push('ruleBookInfo.updateTime', ri.updateTime);
  push('ruleBookInfo.coverUrl', ri.coverUrl);
  push('ruleBookInfo.tocUrl', ri.tocUrl);
  push('ruleBookInfo.wordCount', ri.wordCount);
  push('ruleBookInfo.canReName', ri.canReName);
  push('ruleBookInfo.downloadUrls', ri.downloadUrls);
  push('ruleBookInfo.relatedBooks', ri.relatedBooks);

  // 目录规则
  const rt = src.ruleToc;
  push('ruleToc.preUpdateJs', rt.preUpdateJs);
  push('ruleToc.chapterList', rt.chapterList);
  push('ruleToc.chapterName', rt.chapterName);
  push('ruleToc.chapterUrl', rt.chapterUrl);
  push('ruleToc.formatJs', rt.formatJs);
  push('ruleToc.isVolume', rt.isVolume);
  push('ruleToc.isVip', rt.isVip);
  push('ruleToc.isPay', rt.isPay);
  push('ruleToc.updateTime', rt.updateTime);
  push('ruleToc.nextTocUrl', rt.nextTocUrl);

  // 正文规则
  const rc = src.ruleContent;
  push('ruleContent.content', rc.content);
  push('ruleContent.subContent', rc.subContent);
  push('ruleContent.title', rc.title);
  push('ruleContent.nextContentUrl', rc.nextContentUrl);
  push('ruleContent.webJs', rc.webJs);
  push('ruleContent.sourceRegex', rc.sourceRegex);
  push('ruleContent.replaceRegex', rc.replaceRegex);
  push('ruleContent.imageStyle', rc.imageStyle);
  push('ruleContent.imageDecode', rc.imageDecode);
  push('ruleContent.payAction', rc.payAction);
  push('ruleContent.callBackJs', rc.callBackJs);

  // 段评规则
  const rv = src.ruleReview;
  push('ruleReview.reviewUrl', rv.reviewUrl);
  push('ruleReview.avatarRule', rv.avatarRule);
  push('ruleReview.contentRule', rv.contentRule);
  push('ruleReview.postTimeRule', rv.postTimeRule);
  push('ruleReview.reviewQuoteUrl', rv.reviewQuoteUrl);
  push('ruleReview.voteUpUrl', rv.voteUpUrl);
  push('ruleReview.voteDownUrl', rv.voteDownUrl);
  push('ruleReview.postReviewUrl', rv.postReviewUrl);
  push('ruleReview.postQuoteUrl', rv.postQuoteUrl);
  push('ruleReview.deleteUrl', rv.deleteUrl);

  return out;
}

// ─────────────────────────── 单项检查 ───────────────────────────

/** ① 主键与名称 */
function checkIdentity(src: BookSource, issues: BookSourceIssue[]): void {
  const url: string = src.bookSourceUrl;
  if (isBlank(url)) {
    issues.push(issue(BookSourceIssueLevel.ERROR, 'bookSourceUrl', '书源地址为空，无法作为主键入库'));
  } else {
    const lower: string = url.trim().toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')
      && !lower.startsWith('data:') && !lower.startsWith('file:')) {
      issues.push(issue(BookSourceIssueLevel.WARNING, 'bookSourceUrl',
        '书源地址不是 http(s):// 开头，多数取书流程会直接失败'));
    }
    if (/\s/.test(url)) {
      issues.push(issue(BookSourceIssueLevel.WARNING, 'bookSourceUrl',
        '书源地址里含空白字符（空格/制表/换行），请求时会被当成非法 URL'));
    }
  }
  if (isBlank(src.bookSourceName)) {
    issues.push(issue(BookSourceIssueLevel.ERROR, 'bookSourceName',
      '书源名称为空，书架/搜索页无法区分来源'));
  }
  if (src.bookSourceType < BOOK_SOURCE_TYPE_TEXT || src.bookSourceType > 4) {
    issues.push(issue(BookSourceIssueLevel.WARNING, 'bookSourceType',
      `书源类型 ${src.bookSourceType} 不在 0~4 之内（0文本 1音频 2图片 3文件 4视频）`));
  }
  if (src.respondTime < 0) {
    issues.push(issue(BookSourceIssueLevel.INFO, 'respondTime',
      '响应时间为负数，智能排序会把它当成最快的源'));
  }
  // 上一轮在线校验留下的错误注释
  if (src.bookSourceComment.includes('// Error: ')) {
    issues.push(issue(BookSourceIssueLevel.WARNING, 'bookSourceComment',
      '注释里残留 // Error: 记录，说明该源上次校验失败过'));
  }
  // 分组被标失效
  if (src.bookSourceGroup.includes('失效') || src.bookSourceGroup.includes('校验超时')) {
    issues.push(issue(BookSourceIssueLevel.INFO, 'bookSourceGroup',
      '分组里含「失效 / 校验超时」标记，该源被前次校验判为不可用'));
  }
}

/** ② 取书途径 */
function checkEntry(src: BookSource, issues: BookSourceIssue[]): void {
  const noSearch: boolean = isBlank(src.searchUrl);
  const noExplore: boolean = isBlank(src.exploreUrl);
  if (noSearch && noExplore) {
    issues.push(issue(BookSourceIssueLevel.ERROR, 'searchUrl',
      '既没有搜索地址也没有发现地址，这个源取不到任何书'));
    return;
  }
  if (noSearch && !noExplore) {
    issues.push(issue(BookSourceIssueLevel.INFO, 'searchUrl',
      '没有搜索地址，只能在发现页浏览取书（此功能正常）'));
  }
}

/** ③ 搜索规则 */
function checkSearch(src: BookSource, issues: BookSourceIssue[]): void {
  if (isBlank(src.searchUrl)) {
    return;
  }
  const rs = src.ruleSearch;
  // {{key}} 占位：JS 规则自己拼 URL，不参与此检查
  if (!isJsRule(src.searchUrl)) {
    let keyAnywhere: boolean = src.searchUrl.indexOf('{{key}}') >= 0;
    if (!keyAnywhere) {
      const fields: RuleFieldPair[] = collectRuleFields(src);
      for (let i = 0; i < fields.length; i++) {
        if (fields[i].value.indexOf('{{key}}') >= 0) {
          keyAnywhere = true;
          break;
        }
      }
    }
    if (!keyAnywhere) {
      issues.push(issue(BookSourceIssueLevel.ERROR, 'searchUrl',
        '搜索 URL 里没有 {{key}} 占位（也没在别的规则里用到），搜索任意关键字都会返回同一结果'));
    }
  }
  if (isBlank(rs.bookList)) {
    issues.push(issue(BookSourceIssueLevel.ERROR, 'ruleSearch.bookList',
      '搜索结果列表规则为空，搜索永远返回 0 条'));
  }
  if (isBlank(rs.bookUrl) && !isJsRule(rs.bookList)) {
    issues.push(issue(BookSourceIssueLevel.WARNING, 'ruleSearch.bookUrl',
      '搜索结果里没有取书籍地址的规则，点进详情页会拿不到 URL'));
  }
  if (isBlank(rs.name)) {
    issues.push(issue(BookSourceIssueLevel.WARNING, 'ruleSearch.name',
      '搜索结果没有书名规则，列表会显示空白'));
  }
  if (isBlank(rs.author)) {
    issues.push(issue(BookSourceIssueLevel.INFO, 'ruleSearch.author',
      '没有作者规则，搜索结果不显示作者'));
  }
}

/** ④ 发现规则 */
function checkExplore(src: BookSource, issues: BookSourceIssue[]): void {
  if (isBlank(src.exploreUrl)) {
    return;
  }
  if (!src.enabledExplore) {
    issues.push(issue(BookSourceIssueLevel.INFO, 'exploreUrl',
      '填了发现地址但「启用发现」是关的，发现页不会显示这个源'));
  }
  if (isJsRule(src.exploreUrl)) {
    // JS 生成发现列表，静态判不了结构
    if (isBlank(src.ruleExplore.bookList)) {
      issues.push(issue(BookSourceIssueLevel.WARNING, 'ruleExplore.bookList',
        '发现规则里没有列表规则，发现页会空白'));
    }
    return;
  }
  const arr: ESObject[] | null = JsonUtils.parseArray(src.exploreUrl);
  if (arr === null) {
    issues.push(issue(BookSourceIssueLevel.WARNING, 'exploreUrl',
      '发现地址不是合法 JSON 数组（应为 [{"title":"分类","url":"…"}, …]），发现页会空白'));
    return;
  }
  if (arr.length === 0) {
    issues.push(issue(BookSourceIssueLevel.WARNING, 'exploreUrl',
      '发现地址是空数组，发现页没有任何分类'));
    return;
  }
  // 元素必须带 title 与 url
  let missing: number = 0;
  for (let i = 0; i < arr.length; i++) {
    const item: ESObject = arr[i];
    if (!JsonUtils.isPlainObject(item)) {
      missing += 1;
      continue;
    }
    const obj = item as Record<string, ESObject>;
    const title: string = JsonUtils.getString(obj, 'title', '');
    const url: string = JsonUtils.getString(obj, 'url', '');
    if (isBlank(title) || isBlank(url)) {
      missing += 1;
    }
  }
  if (missing > 0) {
    issues.push(issue(BookSourceIssueLevel.WARNING, 'exploreUrl',
      `发现地址里有 ${missing} 个分类缺少 title 或 url，这些分类点了没反应`));
  }
  if (isBlank(src.ruleExplore.bookList)) {
    issues.push(issue(BookSourceIssueLevel.WARNING, 'ruleExplore.bookList',
      '发现规则里没有列表规则，发现页会空白'));
  }
  if (isBlank(src.ruleExplore.bookUrl)) {
    issues.push(issue(BookSourceIssueLevel.INFO, 'ruleExplore.bookUrl',
      '发现规则里没有书籍地址规则，从发现页进不了详情页'));
  }
}

/** ⑤ 目录 + ⑥ 正文：链路必需项 */
function checkChain(src: BookSource, issues: BookSourceIssue[]): void {
  const rt = src.ruleToc;
  if (isBlank(rt.chapterList)) {
    issues.push(issue(BookSourceIssueLevel.ERROR, 'ruleToc.chapterList',
      '目录列表规则为空，抓不到任何章节'));
  }
  if (isBlank(rt.chapterName)) {
    issues.push(issue(BookSourceIssueLevel.WARNING, 'ruleToc.chapterName',
      '没有章节名规则，目录会显示空标题'));
  }
  if (isBlank(rt.chapterUrl)) {
    issues.push(issue(BookSourceIssueLevel.WARNING, 'ruleToc.chapterUrl',
      '没有章节地址规则，点章节会打不开正文'));
  }
  if (isBlank(src.ruleContent.content)) {
    // 图片/音频/文件/视频源可以没有正文规则（内容就是媒体文件本身），此时只算提示
    if (src.bookSourceType === 0) {
      issues.push(issue(BookSourceIssueLevel.ERROR, 'ruleContent.content',
        '正文规则为空，章节内容永远是空的'));
    } else {
      issues.push(issue(BookSourceIssueLevel.INFO, 'ruleContent.content',
        '非文本源可以没有正文规则（内容就是媒体文件本身）'));
    }
  }
}

/** ⑦ 书籍 URL 相对路径缺 {{bookUrl}} */
function checkBookUrlPrefix(src: BookSource, issues: BookSourceIssue[]): void {
  const urlFields: RuleFieldPair[] = [];
  const tocUrl: RuleFieldPair = { field: 'ruleBookInfo.tocUrl', value: src.ruleBookInfo.tocUrl };
  const nextToc: RuleFieldPair = { field: 'ruleToc.nextTocUrl', value: src.ruleToc.nextTocUrl };
  const nextContent: RuleFieldPair = {
    field: 'ruleContent.nextContentUrl', value: src.ruleContent.nextContentUrl
  };
  urlFields.push(tocUrl);
  urlFields.push(nextToc);
  urlFields.push(nextContent);
  for (let i = 0; i < urlFields.length; i++) {
    const pair = urlFields[i];
    if (isBlank(pair.value) || isJsRule(pair.value)) {
      continue;
    }
    if (isRootRelativeUrl(pair.value)) {
      issues.push(issue(BookSourceIssueLevel.WARNING, pair.field,
        `URL 规则是相对路径「${pair.value.trim()}」，缺少 {{bookUrl}} 之类的基址前缀，请求会发到错误域名`));
    }
  }
}

/** ⑧ 占位变量拼写 */
function checkPlaceholders(src: BookSource, issues: BookSourceIssue[]): void {
  const fields: RuleFieldPair[] = collectRuleFields(src);
  const reported = new Set<string>();
  for (let i = 0; i < fields.length; i++) {
    const pair = fields[i];
    if (pair.value.indexOf('{{') < 0) {
      continue;
    }
    const names: string[] = collectPlaceholders(pair.value);
    for (let k = 0; k < names.length; k++) {
      const name: string = names[k];
      if (skipPlaceholder(name)) {
        continue;
      }
      const similar: SimilarName = findSimilarBuiltin(name);
      if (similar.name.length === 0 || similar.name === name) {
        continue;
      }
      const key: string = `${pair.field}|${name}`;
      if (reported.has(key)) {
        continue;
      }
      reported.add(key);
      if (similar.caseOnly) {
        issues.push(issue(BookSourceIssueLevel.WARNING, pair.field,
          `占位变量 {{${name}}} 大小写不匹配，应为 {{${similar.name}}}（变量名区分大小写）`));
      } else {
        issues.push(issue(BookSourceIssueLevel.WARNING, pair.field,
          `占位变量 {{${name}}} 疑似拼写错误，最接近的内置变量是 {{${similar.name}}}`));
      }
    }
  }
}

/** ⑨ 规则语法前缀 */
function checkRuleSyntax(src: BookSource, issues: BookSourceIssue[]): void {
  const fields: RuleFieldPair[] = collectRuleFields(src);
  const prefixes: string[] = ['@css:', '@XPath:', '@json:', '@jsonPath:', '@js:'];
  for (let i = 0; i < fields.length; i++) {
    const pair = fields[i];
    const value: string = pair.value.trim();
    // 前缀后必须有内容
    for (let k = 0; k < prefixes.length; k++) {
      const prefix: string = prefixes[k];
      if (value === prefix || (value.startsWith(prefix) && value.length === prefix.length)) {
        issues.push(issue(BookSourceIssueLevel.WARNING, pair.field,
          `规则只有「${prefix}」前缀没有内容`));
      }
    }
    // <js> 必须闭合
    const lower: string = value.toLowerCase();
    if (lower.startsWith('<js>') && lower.lastIndexOf('<js>') === 0
      && lower.lastIndexOf('</js>') !== lower.length - 5) {
      issues.push(issue(BookSourceIssueLevel.WARNING, pair.field,
        '<js> 规则没有正确闭合（应为 <js>…</js>）'));
    }
    // JSONPath 方括号必须配平
    if (value.startsWith('$.') || value.startsWith('$[')) {
      const open: number = BookSourceChecker.countChar(value, '[');
      const close: number = BookSourceChecker.countChar(value, ']');
      if (open !== close) {
        issues.push(issue(BookSourceIssueLevel.WARNING, pair.field,
          `JSONPath 方括号不配平（${open} 个 [ / ${close} 个 ]）`));
      }
    }
    // @js: 规则里花括号必须配平（常见于漏写闭括号导致整条规则语法错）
    if (lower.startsWith('@js:') || lower.startsWith('<js>')) {
      const open: number = BookSourceChecker.countChar(value, '{');
      const close: number = BookSourceChecker.countChar(value, '}');
      // {{ }} 占位会在 json 里成对出现，这里比较的是「} 个数不应少于 {」
      if (open > close) {
        issues.push(issue(BookSourceIssueLevel.WARNING, pair.field,
          `JS 规则花括号不配平（${open} 个 { / ${close} 个 }），脚本必然报语法错`));
      }
    }
  }
}

/** ⑩ 其他：header / bookUrlPattern */
function checkMisc(src: BookSource, issues: BookSourceIssue[]): void {
  if (!isBlank(src.header) && !isJsRule(src.header)) {
    const obj = JsonUtils.parseObject(src.header);
    if (obj === null) {
      issues.push(issue(BookSourceIssueLevel.WARNING, 'header',
        '请求头不是合法 JSON 对象（也不以 @js:/<js> 开头），这条规则会被忽略'));
    }
  }
  if (!isBlank(src.bookUrlPattern)) {
    try {
      // 只验证能不能编译，不执行匹配
      new RegExp(src.bookUrlPattern);
    } catch (e) {
      issues.push(issue(BookSourceIssueLevel.WARNING, 'bookUrlPattern',
        'bookUrlPattern 不是合法正则表达式，按 URL 归属判断书源会失效'));
    }
  }
  if (!isBlank(src.loginUrl) && isBlank(src.loginUi) && isBlank(src.loginCheckJs)) {
    issues.push(issue(BookSourceIssueLevel.INFO, 'loginUrl',
      '有登录地址但没有 loginUi/loginCheckJs，登录流程无法交互'));
  }
  if (isBlank(src.bookSourceGroup)) {
    issues.push(issue(BookSourceIssueLevel.INFO, 'bookSourceGroup',
      '未分组，书源管理页会归到「未分组」'));
  }
}

// ─────────────────────────── 门面 ───────────────────────────

/** 书源体检器（全静态，无状态） */
export class BookSourceChecker {
  /** 体检一条书源；永不抛异常 */
  static check(src: BookSource): BookSourceCheckReport {
    const report = new BookSourceCheckReport();
    report.sourceUrl = src.bookSourceUrl;
    report.sourceName = src.bookSourceName;
    try {
      BookSourceChecker.runChecks(src, report.issues);
    } catch (e) {
      const err = e as Error;
      report.issues.push(issue(BookSourceIssueLevel.INFO, '',
        `体检过程本身出错（字段结构异常）：${err.message}`));
    }
    return report;
  }

  /** 体检一批书源；顺序与输入一致 */
  static checkAll(sources: BookSource[]): BookSourceCheckReport[] {
    const reports: BookSourceCheckReport[] = [];
    for (let i = 0; i < sources.length; i++) {
      reports.push(BookSourceChecker.check(sources[i]));
    }
    return reports;
  }

  /** 只要「有错」的书源 */
  static errorReports(reports: BookSourceCheckReport[]): BookSourceCheckReport[] {
    const out: BookSourceCheckReport[] = [];
    for (let i = 0; i < reports.length; i++) {
      if (reports[i].hasError()) {
        out.push(reports[i]);
      }
    }
    return out;
  }

  /** 汇总统计 */
  static summarize(reports: BookSourceCheckReport[]): BookSourceCheckSummary {
    const summary: BookSourceCheckSummary = {
      total: reports.length, clean: 0, withError: 0, withWarningOnly: 0,
      errorCount: 0, warningCount: 0, infoCount: 0
    };
    for (let i = 0; i < reports.length; i++) {
      const r = reports[i];
      summary.errorCount += r.errorCount();
      summary.warningCount += r.warningCount();
      summary.infoCount += r.infoCount();
      if (r.issues.length === 0) {
        summary.clean += 1;
      } else if (r.hasError()) {
        summary.withError += 1;
      } else {
        summary.withWarningOnly += 1;
      }
    }
    return summary;
  }

  /** 级别中文名 */
  static levelName(level: BookSourceIssueLevel): string {
    switch (level) {
      case BookSourceIssueLevel.ERROR:
        return '错误';
      case BookSourceIssueLevel.WARNING:
        return '警告';
      default:
        return '提示';
    }
  }

  /** 一条问题的可读文本：'[错误] ruleToc.chapterList: …' */
  static formatIssue(item: BookSourceIssue): string {
    const field: string = item.field.length > 0 ? ` ${item.field}` : '';
    return `[${BookSourceChecker.levelName(item.level)}]${field}: ${item.message}`;
  }

  /** 报告全文（每行一条），UI 直接贴进 Text */
  static formatReport(report: BookSourceCheckReport): string {
    if (report.issues.length === 0) {
      return `${report.sourceName}（${report.sourceUrl}）：未发现问题`;
    }
    const lines: string[] = [];
    lines.push(`${report.sourceName}（${report.sourceUrl}）：${report.summary()}`);
    for (let i = 0; i < report.issues.length; i++) {
      lines.push(BookSourceChecker.formatIssue(report.issues[i]));
    }
    return lines.join('\n');
  }

  /** 统计某个级别的问题条数 */
  static countByLevel(issues: BookSourceIssue[], level: BookSourceIssueLevel): number {
    let n: number = 0;
    for (let i = 0; i < issues.length; i++) {
      if (issues[i].level === level) {
        n += 1;
      }
    }
    return n;
  }

  /** 统计字符出现次数（规则括号配平检查用） */
  static countChar(text: string, ch: string): number {
    let n: number = 0;
    for (let i = 0; i < text.length; i++) {
      if (text.charAt(i) === ch) {
        n += 1;
      }
    }
    return n;
  }

  /** 依次跑全部检查项 */
  private static runChecks(src: BookSource, issues: BookSourceIssue[]): void {
    checkIdentity(src, issues);
    checkEntry(src, issues);
    checkSearch(src, issues);
    checkExplore(src, issues);
    checkChain(src, issues);
    checkBookUrlPrefix(src, issues);
    checkPlaceholders(src, issues);
    checkRuleSyntax(src, issues);
    checkMisc(src, issues);
    BookSourceChecker.sortIssues(issues);
  }

  /** 排序：ERROR 在前，同级按字段名 */
  private static sortIssues(issues: BookSourceIssue[]): void {
    issues.sort((a: BookSourceIssue, b: BookSourceIssue): number => {
      if (a.level !== b.level) {
        return a.level - b.level;
      }
      if (a.field === b.field) {
        return 0;
      }
      return a.field < b.field ? -1 : 1;
    });
  }
}
