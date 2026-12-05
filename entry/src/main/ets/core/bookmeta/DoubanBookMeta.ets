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
    });
    if (out.length >= 5) {
      break;
    }
  }
  return out;
}

/**
 * 选最佳匹配：优先标题完全等于 query，其次标题以 query 开头，最后第一个有封面的。
 */
export function pickBest(list: BookMeta[], query: string): BookMeta | null {
  if (list.length === 0) {
    return null;
  }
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

/** 按书名查豆瓣元数据（网络 + 解析） */
export async function fetchBookMeta(title: string): Promise<BookMeta | null> {
  if (title.length === 0) {
    return null;
  }
  try {
    const resp: StrResponse = await HttpClient.get(doubanSearchUrl(title));
    if (!resp.ok || resp.body.length === 0) {
      return null;
    }
    return pickBest(parseDoubanMeta(resp.body, title), title);
  } catch (e) {
    return null;
  }
}
