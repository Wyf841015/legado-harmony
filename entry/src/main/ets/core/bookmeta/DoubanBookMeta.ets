/**
 * 豆瓣图书元数据兜底服务 —— 按书名查封面/作者/评分。
 *
 * 用途：书源搜索结果通常只有书名/作者/最新章节，没有封面和评分。
 * 本服务在搜索完成后，对结果书名批量查豆瓣，补齐封面 + 评分作为兜底。
 *
 * 合规：只用豆瓣搜索页 window.__DATA__（robots 未禁止），
 * 不碰 /so/ 等明确禁止路径；只取封面 URL/作者/评分这类事实信息，
 * 不落地简介正文。
 */

import { HttpClient, StrResponse } from '../../net/HttpClient';
import { strictHitMatches } from './BookMetaMatcher';

/** 豆瓣图书元数据 */
export interface BookMeta {
  /** 查询的书名（原样回填，便于匹配） */
  query: string;
  /** 豆瓣返回的标题（可能带「册数」后缀） */
  title: string;
  /** 作者（从 abstract 的 "作者 / 出版社 / ..." 提取） */
  author: string;
  /** 封面 URL（过滤豆瓣默认图） */
  cover: string;
  /** 评分（0 = 无评分） */
  rating: number;
  /** 评价人数 */
  ratingCount: number;
  /** 豆瓣详情页 URL */
  url: string;
  /* ── 详情页扩展字段（获取不到为 ''，页面显示「无」） ── */
  /** 出版社 */
  publisher: string;
  /** 出版时间 */
  publishDate: string;
  /** ISBN */
  isbn: string;
  /** 装帧 */
  binding: string;
  /** 定价 */
  price: string;
  /** 丛书 */
  series: string;
  /** 原作名 */
  originalTitle: string;
  /** 数据来源：豆瓣 / Bangumi（漫画走 Bangumi，UI 上显示对应来源） */
  source: string;
}


/** 豆瓣默认封面（要过滤，避免显示统一灰图） */
const DOUBAN_DEFAULT_COVER: string = 'book-default-lpic.gif';

/** 豆瓣搜索页地址 */
export function doubanSearchUrl(title: string): string {
  return 'https://book.douban.com/subject_search?search_text=' + encodeURIComponent(title);
}

/**
 * 从 HTML 提取 window.__DATA__ 的 JSON 片段。
 * 格式：window.__DATA__ = {...};\n window.__USER__ = ...
 * 必须用括号配对找对象结束（跳过字符串内括号），否则尾部 __USER__ 会让 JSON.parse 失败。
 */
export function extractDataJson(html: string): string {
  const marker: string = 'window.__DATA__';
  const i: number = html.indexOf(marker);
  if (i < 0) {
    return '';
  }
  const eq: number = html.indexOf('=', i);
  const braceStart: number = html.indexOf('{', eq);
  if (eq < 0 || braceStart < 0) {
    return '';
  }
  let depth: number = 0;
  let inStr: boolean = false;
  let escaped: boolean = false;
  let end: number = -1;
  for (let p = braceStart; p < html.length; p++) {
    const ch: string = html.charAt(p);
    if (inStr) {
      if (escaped) { escaped = false; }
      else if (ch === '\\') { escaped = true; }
      else if (ch === '"') { inStr = false; }
      continue;
    }
    if (ch === '"') { inStr = true; }
    else if (ch === '{') { depth++; }
    else if (ch === '}') {
      depth--;
      if (depth === 0) { end = p + 1; break; }
    }
  }
  return end < 0 ? '' : html.substring(braceStart, end);
}

/** 从 "作者 / 出版社 / 日期" 提取作者（第一段，去空格） */
export function extractAuthor(abstract: string): string {
  if (abstract.length === 0) {
    return '';
  }
  const parts: string[] = abstract.split('/');
  return parts.length > 0 ? parts[0].trim() : '';
}

/**
 * 解析豆瓣搜索页 HTML → 元数据列表。
 * 纯函数，便于 Node 测试（网络部分在 fetch 里）。
 */
export function parseDoubanMeta(html: string, query: string): BookMeta[] {
  const jsonText: string = extractDataJson(html);
  if (jsonText.length === 0) {
    return [];
  }
  let data: ESObject;
  try {
    data = JSON.parse(jsonText) as ESObject;
  } catch (e) {
    return [];
  }
  const items: ESObject = data !== null && data !== undefined ? (data as ESObject)['items'] as ESObject : null;
  if (items === null || items === undefined || !Array.isArray(items)) {
    return [];
  }
  const out: BookMeta[] = [];
  const arr: ESObject[] = items as ESObject[];
  for (let i = 0; i < arr.length; i++) {
    const it: ESObject = arr[i];
    // 只要图书条目（search_subject），跳过丛书/系列
    if (it === null || it === undefined || (it as ESObject)['tpl_name'] !== 'search_subject') {
      continue;
    }
    const title: string = String(it['title'] ?? '');
    if (title.length === 0) {
      continue;
    }
    const coverRaw: string = String(it['cover_url'] ?? '');
    // 过滤豆瓣默认灰图
    const cover: string = coverRaw.indexOf(DOUBAN_DEFAULT_COVER) >= 0 ? '' : coverRaw;
    const ratingObj: ESObject = it['rating'] as ESObject;
    const rating: number = ratingObj === null || ratingObj === undefined ? 0 : Number(ratingObj['value'] ?? 0);
    const ratingCount: number = ratingObj === null || ratingObj === undefined ? 0 : Number(ratingObj['count'] ?? 0);
    out.push({
      query: query,
      title: title,
      author: extractAuthor(String(it['abstract'] ?? '')),
      cover: cover,
      rating: rating,
      ratingCount: ratingCount,
      url: String(it['url'] ?? ''),
      publisher: '', publishDate: '', isbn: '', binding: '',
      price: '', series: '', originalTitle: '', source: '豆瓣',
    });
    if (out.length >= 5) {
      break;
    }
  }
  return out;
}

/**
 * 选最佳匹配。两种模式由调用方（读「严格匹配书名和作者」开关）显式指定：
 *
 * · strict=false（默认，模糊）：原逻辑 —— 标题全等 → 标题前缀 → 第一个有封面的。
 *   仅用于封面补全这类「缺了就空着、不会有价格串台」的场景，且开关默认开。
 * · strict=true（严格）：标题归一化全等 **且** 作者归一化全等才返回；
 *   作者缺失或任一字段不符一律 null，绝不退回模糊结果。价格/评分/出版社等
 *   事实字段在严格模式下只认双字段都命中的那一条，避免同名书串数据。
 *
 * @param author 期望作者（用户书里的作者）；严格模式下必填，为空则不接受任何候选。
 * @param strict 是否严格模式。
 */
export function pickBest(list: BookMeta[], query: string,
  author: string = '', strict: boolean = false): BookMeta | null {
  if (list.length === 0) {
    return null;
  }
  if (strict) {
    for (let i = 0; i < list.length; i++) {
      if (strictHitMatches(list[i].title, list[i].author, query, author)) {
        return list[i];
      }
    }
    // 严格模式：宁缺勿滥，没有任何双字段命中就返回 null，不降级模糊结果
    return null;
  }
  // 模糊模式（默认）：保留历史兜底链
  for (let i = 0; i < list.length; i++) {
    if (list[i].title === query && list[i].cover.length > 0) {
      return list[i];
    }
  }
  for (let i = 0; i < list.length; i++) {
    if (list[i].title.indexOf(query) === 0 && list[i].cover.length > 0) {
      return list[i];
    }
  }
  for (let i = 0; i < list.length; i++) {
    if (list[i].cover.length > 0) {
      return list[i];
    }
  }
  return null;
}

/**
 * 从豆瓣详情页 id="info" 区提取一个字段值。
 * 格式：<span class="pl">出版社:</span> <a ...>江苏凤凰文艺出版社</a> <br>
 * 或：<span class="pl">出版时间:</span> 2025-8<br>
 * 用非贪婪匹配取 pl 标签后到 <br> 之间的文本，去掉 HTML 标签。
 */
export function extractInfoField(html: string, label: string): string {
  // labels 可能是 "出版社:" / "出版时间:" / "ISBN:" 等
  const re: RegExp = new RegExp('<span[^>]*class="pl"[^>]*>\\s*' + label +
    '\\s*:?\\s*</span>([\\s\\S]*?)(?:<br\\s*/?>|</div>)', 'i');
  const m: RegExpMatchArray | null = html.match(re);
  if (m === null || m.length < 2) {
    return '';
  }
  // 去 HTML 标签 + &nbsp; + 折叠空白
  const raw: string = m[1]
    .replace(/<[^>]*>/g, '')
    .replace(/&nbsp;/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
  return raw;
}

/**
 * 解析豆瓣详情页 HTML → 扩展元数据（合并进已有 BookMeta）。
 * 纯函数，可测试。只取事实性字段，不取简介正文。
 */
export function mergeDoubanDetail(meta: BookMeta, html: string): BookMeta {
  const out: BookMeta = {
    query: meta.query, title: meta.title, author: meta.author, cover: meta.cover,
    rating: meta.rating, ratingCount: meta.ratingCount, url: meta.url,
    publisher: '', publishDate: '', isbn: '', binding: '',
    price: '', series: '', originalTitle: '', source: meta.source,
  };
  out.publisher = extractInfoField(html, '出版社');
  out.publishDate = extractInfoField(html, '出版时间');
  out.isbn = extractInfoField(html, 'ISBN');
  out.binding = extractInfoField(html, '装帧');
  out.price = extractInfoField(html, '定价');
  out.series = extractInfoField(html, '丛书');
  out.originalTitle = extractInfoField(html, '原作名');
  return out;
}

/** 详情页地址（由搜索结果的 url 直接取；这里兜底拼一个） */
export function doubanDetailUrl(id: string): string {
  return 'https://book.douban.com/subject/' + id + '/';
}

/** 按书名查豆瓣元数据（网络 + 解析） */
export async function fetchBookMeta(title: string, author: string = '',
  strict: boolean = false): Promise<BookMeta | null> {
  if (title.length === 0) {
    return null;
  }
  try {
    const resp: StrResponse = await HttpClient.get(doubanSearchUrl(title));
    if (!resp.ok || resp.body.length === 0) {
      return null;
    }
    return pickBest(parseDoubanMeta(resp.body, title), title, author, strict);
  } catch (e) {
    return null;
  }
}

/**
 * 封面兜底：本地解析出的封面路径优先；为空则按书名查豆瓣。
 *
 * TXT / MOBI / PDF / UMD 不产出本地封面，EPUB 也可能没有封面图 —— 这些情况统一
 * 走豆瓣。任何网络异常都静默降级为空串（书架显示书名首字占位），不影响入库。
 */
export async function coverWithDouban(title: string, localCover: string): Promise<string> {
  if (localCover.length > 0) {
    return localCover;
  }
  const word: string = title.trim();
  if (word.length === 0) {
    return '';
  }
  try {
    const meta: BookMeta | null = await fetchBookMeta(word);
    return meta === null ? '' : meta.cover;
  } catch (e) {
    return '';
  }
}

/**
 * 按书名查豆瓣完整元数据（搜索页 + 详情页两跳）。
 * 第一跳拿书名/作者/评分/封面/详情页 URL；第二跳进详情页补出版社/ISBN 等。
 * 第二跳失败不影响第一跳结果（扩展字段留空，页面显示「无」）。
 */
export async function fetchBookMetaFull(title: string, author: string = '',
  strict: boolean = false): Promise<BookMeta | null> {
  const base: BookMeta | null = await fetchBookMeta(title, author, strict);
  if (base === null || base.url.length === 0) {
    return base;
  }
  try {
    const resp: StrResponse = await HttpClient.get(base.url);
    if (resp.ok && resp.body.length > 0) {
      return mergeDoubanDetail(base, resp.body);
    }
  } catch (e) {
    // 详情页失败不影响基础元数据
  }
  return base;
}
