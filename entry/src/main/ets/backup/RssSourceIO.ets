/**
 * RSS 订阅源 IO：RssSource ↔ JSON。
 *
 * 迁移来源：legado app/src/main/java/io/legado/app/data/entities/RssSource.kt 的 Gson 序列化行为，
 * 以及本工程 backup/BookSourceIO.ets 的同类实现（书源版）。
 *
 * 为什么需要它：书源那边已有 bookSourceFromJson/parseBookSources，而订阅源此前只有
 * 规则子对象的转换（rssListRuleFromJson 等），**没有整条 RssSource 的解析**，
 * 所以「订阅源管理 → 导入」无从落地。这里补齐。
 *
 * 解析策略（与社区订阅源 JSON 的实际形态对齐）：
 *   · 支持三种外形：`[...]` 数组 / `{"sources":[...]}` / 单个 `{...}` 对象
 *   · 字段缺省一律取 RssSource 的默认值，**不因缺字段而丢弃整条**（社区源常只写部分字段）
 *   · sourceUrl 为空视为无效条目，跳过并在结果里记录原因
 *   · 规则类字段（list/item/content/webView/startPage）如果是对象，转成 JSON 字符串存
 *     —— 与本工程 RssSource 的持久化形态一致
 */
import { RssSource } from '../core/RssSource';

/** 单条解析失败的原因 */
export class RssSourceParseIssue {
  index: number = 0;
  reason: string = '';

  constructor(index: number, reason: string) {
    this.index = index;
    this.reason = reason;
  }
}

/** 解析结果 */
export class RssSourceParseResult {
  /** 成功解析出的订阅源 */
  sources: RssSource[] = [];
  /** 失败条目及原因 */
  issues: RssSourceParseIssue[] = [];

  okCount(): number {
    return this.sources.length;
  }

  failCount(): number {
    return this.issues.length;
  }

  /** 是否一条都没解出来 */
  isEmpty(): boolean {
    return this.sources.length === 0;
  }
}

/** 从 JSON 对象里取字符串（缺失/类型不符 → ''） */
function readStr(obj: Record<string, ESObject>, key: string): string {
  const v: ESObject = obj[key];
  return typeof v === 'string' ? v as string : '';
}

/** 从 JSON 对象里取布尔；数字 0/1 也认 */
function readBool(obj: Record<string, ESObject>, key: string, fallback: boolean): boolean {
  const v: ESObject = obj[key];
  if (typeof v === 'boolean') {
    return v as boolean;
  }
  if (typeof v === 'number') {
    return (v as number) !== 0;
  }
  return fallback;
}

/** 从 JSON 对象里取数字 */
function readNum(obj: Record<string, ESObject>, key: string, fallback: number): number {
  const v: ESObject = obj[key];
  if (typeof v === 'number') {
    return v as number;
  }
  return fallback;
}

/** 规则字段：对象 → JSON 字符串；字符串原样 */
function readRuleJson(obj: Record<string, ESObject>, key: string): string {
  const v: ESObject = obj[key];
  if (typeof v === 'string') {
    return v as string;
  }
  if (typeof v === 'object' && v !== null) {
    try {
      return JSON.stringify(v);
    } catch (e) {
      return '';
    }
  }
  return '';
}

/**
 * 单个 JSON 对象 → RssSource。
 * 返回 null 表示该条无效（缺 sourceUrl）。
 */
export function rssSourceFromObject(obj: Record<string, ESObject>): RssSource | null {
  const url: string = readStr(obj, 'sourceUrl').trim();
  if (url.length === 0) {
    return null;
  }
  const s = new RssSource();
  s.sourceUrl = url;
  s.sourceName = readStr(obj, 'sourceName');
  s.sourceIcon = readStr(obj, 'sourceIcon');
  s.sourceGroup = readStr(obj, 'sourceGroup');
  s.sourceComment = readStr(obj, 'sourceComment');
  s.enabled = readBool(obj, 'enabled', true);
  s.variableComment = readStr(obj, 'variableComment');
  s.jsLib = readStr(obj, 'jsLib');
  s.enabledCookieJar = readBool(obj, 'enabledCookieJar', true);
  s.concurrentRate = readStr(obj, 'concurrentRate');
  s.header = readStr(obj, 'header');
  s.loginUrl = readStr(obj, 'loginUrl');
  s.loginUi = readStr(obj, 'loginUi');
  s.loginCheckJs = readStr(obj, 'loginCheckJs');
  s.coverDecodeJs = readStr(obj, 'coverDecodeJs');
  s.sortUrl = readStr(obj, 'sortUrl');
  s.singleUrl = readBool(obj, 'singleUrl', false);
  s.articleStyle = readNum(obj, 'articleStyle', s.articleStyle);
  s.ruleArticles = readStr(obj, 'ruleArticles');
  s.ruleNextPage = readStr(obj, 'ruleNextPage');
  s.ruleTitle = readStr(obj, 'ruleTitle');
  s.rulePubDate = readStr(obj, 'rulePubDate');
  s.ruleDescription = readStr(obj, 'ruleDescription');
  s.ruleImage = readStr(obj, 'ruleImage');
  s.ruleLink = readStr(obj, 'ruleLink');
  s.ruleContent = readStr(obj, 'ruleContent');
  s.contentWhitelist = readStr(obj, 'contentWhitelist');
  s.contentBlacklist = readStr(obj, 'contentBlacklist');
  s.shouldOverrideUrlLoading = readStr(obj, 'shouldOverrideUrlLoading');
  s.style = readStr(obj, 'style');
  s.enableJs = readBool(obj, 'enableJs', true);
  s.loadWithBaseUrl = readBool(obj, 'loadWithBaseUrl', true);
  s.injectJs = readStr(obj, 'injectJs');
  s.preloadJs = readStr(obj, 'preloadJs');
  s.startHtml = readStr(obj, 'startHtml');
  s.startStyle = readStr(obj, 'startStyle');
  s.startJs = readStr(obj, 'startJs');
  s.showWebLog = readBool(obj, 'showWebLog', false);
  s.lastUpdateTime = readNum(obj, 'lastUpdateTime', 0);
  s.customOrder = readNum(obj, 'customOrder', 0);
  s.type = readNum(obj, 'type', s.type);
  s.preload = readBool(obj, 'preload', false);
  s.cacheFirst = readBool(obj, 'cacheFirst', false);
  s.searchUrl = readStr(obj, 'searchUrl');
  s.redirectPolicy = readStr(obj, 'redirectPolicy');
  return s;
}

/** RssSource → 纯对象（导出用） */
export function rssSourceToObject(s: RssSource): Record<string, ESObject> {
  const o: Record<string, ESObject> = {};
  o['sourceUrl'] = s.sourceUrl;
  o['sourceName'] = s.sourceName;
  o['sourceIcon'] = s.sourceIcon;
  o['sourceGroup'] = s.sourceGroup;
  o['sourceComment'] = s.sourceComment;
  o['enabled'] = s.enabled;
  o['variableComment'] = s.variableComment;
  o['jsLib'] = s.jsLib;
  o['enabledCookieJar'] = s.enabledCookieJar;
  o['concurrentRate'] = s.concurrentRate;
  o['header'] = s.header;
  o['loginUrl'] = s.loginUrl;
  o['loginUi'] = s.loginUi;
  o['loginCheckJs'] = s.loginCheckJs;
  o['coverDecodeJs'] = s.coverDecodeJs;
  o['sortUrl'] = s.sortUrl;
  o['singleUrl'] = s.singleUrl;
  o['articleStyle'] = s.articleStyle;
  o['ruleArticles'] = s.ruleArticles;
  o['ruleNextPage'] = s.ruleNextPage;
  o['ruleTitle'] = s.ruleTitle;
  o['rulePubDate'] = s.rulePubDate;
  o['ruleDescription'] = s.ruleDescription;
  o['ruleImage'] = s.ruleImage;
  o['ruleLink'] = s.ruleLink;
  o['ruleContent'] = s.ruleContent;
  o['contentWhitelist'] = s.contentWhitelist;
  o['contentBlacklist'] = s.contentBlacklist;
  o['shouldOverrideUrlLoading'] = s.shouldOverrideUrlLoading;
  o['style'] = s.style;
  o['enableJs'] = s.enableJs;
  o['loadWithBaseUrl'] = s.loadWithBaseUrl;
  o['injectJs'] = s.injectJs;
  o['preloadJs'] = s.preloadJs;
  o['startHtml'] = s.startHtml;
  o['startStyle'] = s.startStyle;
  o['startJs'] = s.startJs;
  o['showWebLog'] = s.showWebLog;
  o['lastUpdateTime'] = s.lastUpdateTime;
  o['customOrder'] = s.customOrder;
  o['type'] = s.type;
  o['preload'] = s.preload;
  o['cacheFirst'] = s.cacheFirst;
  o['searchUrl'] = s.searchUrl;
  o['redirectPolicy'] = s.redirectPolicy;
  return o;
}

/**
 * 解析一段文本为订阅源列表。
 * 三种外形都支持；不抛异常（调用方拿 result.issues 展示失败原因）。
 */
export function parseRssSources(text: string): RssSourceParseResult {
  const result = new RssSourceParseResult();
  const raw: string = text.trim();
  if (raw.length === 0) {
    result.issues.push(new RssSourceParseIssue(0, '内容为空'));
    return result;
  }
  if (!raw.startsWith('[') && !raw.startsWith('{')) {
    result.issues.push(new RssSourceParseIssue(0, '不是合法的 JSON（应以 [ 或 { 开头）'));
    return result;
  }

  let items: Record<string, ESObject>[] = [];
  try {
    if (raw.startsWith('[')) {
      items = JSON.parse(raw) as Record<string, ESObject>[];
    } else {
      const root: Record<string, ESObject> = JSON.parse(raw) as Record<string, ESObject>;
      // {"sources":[...]} 形态
      const arr: ESObject = root['sources'];
      if (Array.isArray(arr)) {
        items = arr as Record<string, ESObject>[];
      } else {
        items = [root];
      }
    }
  } catch (e) {
    const err = e as Error;
    result.issues.push(new RssSourceParseIssue(0, `JSON 解析失败：${err.message}`));
    return result;
  }

  if (items.length === 0) {
    result.issues.push(new RssSourceParseIssue(0, '没有任何条目'));
    return result;
  }

  for (let i = 0; i < items.length; i++) {
    const parsed: RssSource | null = rssSourceFromObject(items[i]);
    if (parsed === null) {
      result.issues.push(new RssSourceParseIssue(i + 1, '缺少 sourceUrl'));
    } else {
      result.sources.push(parsed);
    }
  }
  return result;
}

/** 导出为 JSON 文本（pretty=true 时缩进 2 空格） */
export function exportRssSources(sources: RssSource[], pretty: boolean): string {
  const arr: Record<string, ESObject>[] = [];
  for (let i = 0; i < sources.length; i++) {
    arr.push(rssSourceToObject(sources[i]));
  }
  return pretty ? JSON.stringify(arr, null, 2) : JSON.stringify(arr);
}
