/**
 * Bangumi 漫画元数据 —— 豆瓣对漫画常常查不到条目，漫画改从 Bangumi 取。
 *
 * 数据来源（都是公开接口，只取书名/封面/评分/出版信息这类事实字段）：
 *   · POST /v0/search/subjects  type=2（漫画） → 候选 id / 标题 / 封面
 *   · GET  /v0/subjects/{id}    → 详情、infobox、封面大图
 *   · GET  /subject/{id}?responseGroup=medium（旧接口）→ 评分、更全的 infobox
 *
 * 说明：Bangumi 本身没有「定价」字段，只有 infobox 里偶尔写「售价 / 价格」。
 * 取不到就留空，详情页显示「—」，不伪造数据。
 *
 * 复用 DoubanBookMeta 的 BookMeta 结构，这样详情页/封面回填不用改两套模型。
 */

import { HttpClient, StrResponse } from '../../net/HttpClient';
import { BookMeta } from './DoubanBookMeta';

/** Bangumi 搜索候选 */
export interface BangumiHit {
  id: string;
  title: string;
  cover: string;
  date: string;
}

const BANGUMI_API: string = 'https://api.bgm.tv';
const USER_AGENT: string = 'legado-harmony/1.0 (comic metadata)';

/** 请求头：Bangumi 要求有 User-Agent */
function bangumiHeaders(): Map<string, string> {
  const h: Map<string, string> = new Map<string, string>();
  h.set('User-Agent', USER_AGENT);
  h.set('Accept', 'application/json');
  return h;
}

/** Bangumi 条目页地址 */
export function bangumiSubjectUrl(id: string): string {
  return 'https://bgm.tv/subject/' + id;
}

/** 解析 v0 搜索结果（纯函数，Node 可测） */
export function parseBangumiSearch(jsonText: string, query: string): BangumiHit[] {
  let data: ESObject;
  try {
    data = JSON.parse(jsonText) as ESObject;
  } catch (e) {
    return [];
  }
  const arrObj: ESObject = data !== null && data !== undefined
    ? (data as ESObject)['data'] as ESObject : null;
  if (arrObj === null || arrObj === undefined || !Array.isArray(arrObj)) {
    return [];
  }
  const arr: ESObject[] = arrObj as ESObject[];
  const out: BangumiHit[] = [];
  for (let i = 0; i < arr.length && out.length < 10; i++) {
    const it: ESObject = arr[i];
    if (it === null || it === undefined) {
      continue;
    }
    const id: string = String(it['id'] ?? '');
    const cn: string = String(it['name_cn'] ?? '');
    const jp: string = String(it['name'] ?? '');
    const title: string = cn.length > 0 ? cn : jp;
    if (id.length === 0 || title.length === 0) {
      continue;
    }
    const images: ESObject = it['images'] as ESObject;
    const cover: string = images === null || images === undefined
      ? '' : String(images['large'] ?? images['common'] ?? '');
    out.push({ id: id, title: title, cover: cover, date: String(it['date'] ?? '') });
  }
  return out;
}

/** 从候选里挑与书名最贴近的一条（纯函数） */
export function pickBestBangumi(hits: BangumiHit[], query: string): BangumiHit | null {
  if (hits.length === 0) {
    return null;
  }
  const q: string = query.trim();
  for (let i = 0; i < hits.length; i++) {
    if (hits[i].title === q) {
      return hits[i];
    }
  }
  for (let i = 0; i < hits.length; i++) {
    if (hits[i].title.indexOf(q) >= 0 || q.indexOf(hits[i].title) >= 0) {
      return hits[i];
    }
  }
  // 有封面的优先，避免拿到只有文字的条目
  for (let i = 0; i < hits.length; i++) {
    if (hits[i].cover.length > 0) {
      return hits[i];
    }
  }
  return hits[0];
}

/** 从 infobox 取字段：按给定顺序找第一个非空值（纯函数） */
export function bangumiInfobox(infobox: ESObject, keys: string[]): string {
  if (infobox === null || infobox === undefined || !Array.isArray(infobox)) {
    return '';
  }
  const arr: ESObject[] = infobox as ESObject[];
  for (let k = 0; k < keys.length; k++) {
    for (let i = 0; i < arr.length; i++) {
      const row: ESObject = arr[i];
      if (row === null || row === undefined) {
        continue;
      }
      if (String(row['key'] ?? '') === keys[k]) {
        return String(row['value'] ?? '');
      }
    }
  }
  return '';
}

/**
 * 合并 Bangumi 详情 → BookMeta（纯函数）。
 * v0Detail / legacyDetail 任一可为 null；都拿不到时仍用搜索结果兜底。
 */
export function mergeBangumiMeta(hit: BangumiHit, v0Detail: ESObject,
  legacyDetail: ESObject, query: string): BookMeta {
  const v0: ESObject = v0Detail === null || v0Detail === undefined ? null : v0Detail;
  const lg: ESObject = legacyDetail === null || legacyDetail === undefined ? null : legacyDetail;
  const v0Info: ESObject = v0 === null ? null : (v0 as ESObject)['infobox'] as ESObject;
  const lgInfo: ESObject = lg === null ? null : (lg as ESObject)['infobox'] as ESObject;

  const pick = (keys: string[]): string => {
    const a: string = bangumiInfobox(v0Info, keys);
    return a.length > 0 ? a : bangumiInfobox(lgInfo, keys);
  };

  const images: ESObject = v0 === null ? null : (v0 as ESObject)['images'] as ESObject;
  const cover: string = images === null || images === undefined
    ? hit.cover
    : String(images['large'] ?? images['common'] ?? hit.cover);

  let rating: number = 0;
  let ratingCount: number = 0;
  if (lg !== null) {
    const r: ESObject = (lg as ESObject)['rating'] as ESObject;
    if (r !== null && r !== undefined) {
      rating = Number(r['score'] ?? 0);
      ratingCount = Number(r['total'] ?? 0);
    }
  }

  const nameCn: string = v0 === null ? hit.title : String((v0 as ESObject)['name_cn'] ?? hit.title);
  const nameJp: string = v0 === null ? '' : String((v0 as ESObject)['name'] ?? '');
  const date: string = v0 === null ? hit.date : String((v0 as ESObject)['date'] ?? hit.date);

  return {
    query: query,
    title: nameCn.length > 0 ? nameCn : hit.title,
    author: pick(['作者', '原作', '作画', '脚本']),
    cover: cover,
    rating: rating,
    ratingCount: ratingCount,
    url: bangumiSubjectUrl(hit.id),
    publisher: pick(['出版社', '出版']),
    publishDate: date.length > 0 ? date : pick(['发售日', '出版日期']),
    isbn: pick(['ISBN', 'isbn']),
    binding: pick(['装帧']),
    // Bangumi 没有定价字段，只有 infobox 里偶尔写；取不到留空
    price: pick(['定价', '售价', '价格']),
    series: pick(['丛书', '系列']),
    originalTitle: nameJp !== nameCn ? nameJp : '',
    source: 'Bangumi',
  };
}

/** 按书名查 Bangumi 漫画元数据（搜索 + 两次详情，任何一步失败都安全降级） */
export async function fetchBangumiMeta(title: string, coverOnly: boolean = false): Promise<BookMeta | null> {
  const q: string = title.trim();
  if (q.length === 0) {
    return null;
  }
  const headers: Map<string, string> = bangumiHeaders();
  try {
    const searchBody: ESObject = { keyword: q, type: 2, limit: 10 } as ESObject;
    const resp: StrResponse = await HttpClient.post(
      BANGUMI_API + '/v0/search/subjects', JSON.stringify(searchBody), headers, 'utf-8');
    if (!resp.ok || resp.body.length === 0) {
      return null;
    }
    const hit: BangumiHit | null = pickBestBangumi(parseBangumiSearch(resp.body, q), q);
    if (hit === null) {
      return null;
    }
    // 搜索结果只补封面，一次请求就够，别为 10 本书发 30 个请求
    if (coverOnly) {
      return mergeBangumiMeta(hit, null, null, q);
    }

    let detail: ESObject = null;
    try {
      const d: StrResponse = await HttpClient.get(BANGUMI_API + '/v0/subjects/' + hit.id, headers);
      if (d.ok && d.body.length > 0) {
        detail = JSON.parse(d.body) as ESObject;
      }
    } catch (e) {
      // v0 详情失败：用搜索结果兜底
    }

    let legacy: ESObject = null;
    try {
      const d: StrResponse = await HttpClient.get(
        BANGUMI_API + '/subject/' + hit.id + '?responseGroup=medium', headers);
      if (d.ok && d.body.length > 0) {
        legacy = JSON.parse(d.body) as ESObject;
      }
    } catch (e) {
      // 旧接口失败：评分留 0，不影响封面和书名
    }

    return mergeBangumiMeta(hit, detail, legacy, q);
  } catch (e) {
    return null;
  }
}
