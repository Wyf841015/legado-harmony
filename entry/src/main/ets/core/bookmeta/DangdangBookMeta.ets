/**
 * 当当图书元数据兜底 —— Bangumi 拿不到（或没有定价）时的第二来源。
 *
 * 当当搜索页一次请求就能拿到：书名、封面、定价（search_pre_price）、作者、
 * 出版社、出版日期。页面是 GBK，HttpClient.get 传 charset='gbk'。
 *
 * 只取列表页的事实字段，不请求详情页、不取简介正文。
 */

import { HttpClient, StrResponse } from '../../net/HttpClient';
import { BookMeta } from './DoubanBookMeta';
import { strictHitMatches } from './BookMetaMatcher';

const USER_AGENT: string = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) ' +
  'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36';

/** 当当搜索页地址 */
export function dangdangSearchUrl(title: string): string {
  return 'https://search.dangdang.com/?key=' + encodeURIComponent(title);
}

/** 去 HTML 标签 + 常见实体 */
function cleanText(s: string): string {
  let out: string = s.replace(/<[^>]*>/g, '');
  out = out.replace(/&yen;/gi, '¥').replace(/&nbsp;/gi, ' ')
    .replace(/&amp;/gi, '&').replace(/&quot;/gi, '"')
    .replace(/&#39;/g, "'");
  return out.replace(/\s+/g, ' ').trim();
}

/** 协议相对 URL 补 https */
function withScheme(s: string): string {
  const v: string = s.trim();
  if (v.startsWith('//')) {
    return 'https:' + v;
  }
  return v;
}

/**
 * 解析当当搜索页 → 元数据列表（纯函数，Node 可测）。
 * 商品块以 `<li ddt-pit=` 分隔，只取第一屏 8 条。
 */
export function parseDangdangMeta(html: string, query: string): BookMeta[] {
  const start: number = html.indexOf('<ul class="bigimg"');
  if (start < 0) {
    return [];
  }
  const end: number = html.indexOf('</ul>', start);
  const seg: string = end > start ? html.slice(start, end) : html.slice(start);
  const blocks: string[] = seg.split('<li ddt-pit=');
  const out: BookMeta[] = [];
  for (let i = 1; i < blocks.length && out.length < 8; i++) {
    const b: string = blocks[i];

    // 标题：<p class="name" ...><a title="书名：营销文案 ...">
    const nameIdx: number = b.indexOf('<p class="name"');
    let title: string = '';
    if (nameIdx >= 0) {
      const tm: RegExpExecArray | null = /<a[^>]+title="([^"]+)"/i.exec(b.slice(nameIdx));
      if (tm !== null) {
        // 当当把「书名：宣传语 / 书名 [作者] 著 ISBN ...」都拼在 title 里，
        // 按常见分隔符截断，只保留书名本身
        let raw: string = cleanText(tm[1]);
        const seps: string[] = ['：', ':', ' ', '[', '【', '（', '('];
        for (let k = 0; k < seps.length; k++) {
          const at: number = raw.indexOf(seps[k]);
          if (at > 0) {
            raw = raw.slice(0, at).trim();
          }
        }
        title = raw;
      }
    }
    if (title.length === 0) {
      continue;
    }

    const im: RegExpExecArray | null = /<img[^>]+src=['"]([^'"]+)['"]/i.exec(b);
    const coverRaw: string = im === null ? '' : withScheme(im[1]);
    // 当当无图时给的是相对占位图，别当成真封面
    const cover: string = coverRaw.indexOf('url_none') >= 0 ? '' : coverRaw;

    // 定价用「定价」而不是现价，避免把折扣价当原价统计
    const pm: RegExpExecArray | null = /search_pre_price[^>]*>([^<]*)/i.exec(b);
    const price: string = pm === null ? '' : cleanText(pm[1]);

    const am: RegExpExecArray | null = /name=['"]itemlist-author['"][^>]*>([^<]+)/i.exec(b);
    const author: string = am === null ? '' : cleanText(am[1]);

    const pub: RegExpExecArray | null = /name=['"]P_cbs['"][^>]*title=['"]([^'"]+)['"]/i.exec(b);
    const publisher: string = pub === null ? '' : cleanText(pub[1]);

    const dm: RegExpExecArray | null = /\/(\d{4}-\d{2}-\d{2})/.exec(b);
    const publishDate: string = dm === null ? '' : dm[1];

    const hm: RegExpExecArray | null = /class="pic"[^>]*href="([^"]+)"/i.exec(b);
    const url: string = hm === null ? '' : withScheme(hm[1]);

    out.push({
      query: query, title: title, author: author, cover: cover,
      rating: 0, ratingCount: 0, url: url,
      publisher: publisher, publishDate: publishDate, isbn: '', binding: '',
      price: price, series: '', originalTitle: '', source: '当当',
    });
  }
  return out;
}

/**
 * 选与书名最贴近的一条（纯函数）。
 *
 * strict=false（默认，模糊）：标题全等 → 标题互相包含 → 有封面有定价 → 第一条。
 * strict=true（严格）：标题归一化全等 + 作者归一化全等，任一不符返回 null，不降级。
 * 定价属于事实字段，严格模式下绝不能用模糊命中把别本书的价格算进来。
 */
export function pickBestDangdang(list: BookMeta[], query: string,
  author: string = '', strict: boolean = false): BookMeta | null {
  if (list.length === 0) {
    return null;
  }
  const q: string = query.trim();
  if (strict) {
    for (let i = 0; i < list.length; i++) {
      if (strictHitMatches(list[i].title, list[i].author, q, author)) {
        return list[i];
      }
    }
    return null;
  }
  for (let i = 0; i < list.length; i++) {
    if (list[i].title === q) {
      return list[i];
    }
  }
  for (let i = 0; i < list.length; i++) {
    if (list[i].title.indexOf(q) >= 0 || q.indexOf(list[i].title) >= 0) {
      return list[i];
    }
  }
  for (let i = 0; i < list.length; i++) {
    if (list[i].cover.length > 0 && list[i].price.length > 0) {
      return list[i];
    }
  }
  return list[0];
}

/** 按书名查当当图书元数据；网络/解析失败静默返回 null */
export async function fetchDangdangMeta(title: string, author: string = '',
  strict: boolean = false): Promise<BookMeta | null> {
  const q: string = title.trim();
  if (q.length === 0) {
    return null;
  }
  const headers: Map<string, string> = new Map<string, string>();
  headers.set('User-Agent', USER_AGENT);
  try {
    const resp: StrResponse = await HttpClient.get(dangdangSearchUrl(q), headers, 'gbk');
    if (!resp.ok || resp.body.length === 0) {
      return null;
    }
    return pickBestDangdang(parseDangdangMeta(resp.body, q), q, author, strict);
  } catch (e) {
    return null;
  }
}
