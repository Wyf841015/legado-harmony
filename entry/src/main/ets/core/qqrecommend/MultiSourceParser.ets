/**
 * 多书站首页推荐解析器 —— QQ 读书 / 豆瓣 / 番茄 / 七猫。
 *
 * 各站首页数据形态不同：
 *   · QQ 读书、七猫：Nuxt SSR，__NUXT__ 是压缩 IIFE，字段被换成形参变量，
 *     必须执行 IIFE 才能还原 → 用项目自带 evalJsStructuredSync（书源 @js 引擎）
 *   · 番茄：window.__INITIAL_STATE__ 是纯 JSON → JSON.parse 即可
 *   · 豆瓣：服务端渲染 HTML，书籍在 <div class="cover"><img src alt=书名> 里 → 正则
 *
 * 合规：只取书名/作者/封面 URL 这类事实信息，不落地简介正文（版权文本）。
 * 封面直接用站点原始 URL（不落地图片，仅前端展示时加载）。
 */

import { evalJsStructuredSync } from '../../rule/js/interp/JsInterp';

/** 统一书籍项 */
export interface BookItem {
  /** 站点标识：qq / douban / fanqie / qimao */
  source: string;
  /** 站点显示名 */
  sourceName: string;
  /** 书名（用于跳书源搜索） */
  title: string;
  author: string;
  /** 封面 URL（站点原始地址，可能为空） */
  cover: string;
  /** 分类标签（统一后的类别：热门推荐/榜单/新书速递…） */
  category: string;
  /** 热度值（>-1 可排序；无热度为 -1） */
  heat: number;
}

/** 单一站点的解析结果 */
export interface SourceResult {
  source: string;
  sourceName: string;
  ok: boolean;
  error: string;
  /** 按类别分组的书籍（每类已取前 N 本） */
  groups: BookGroup[];
}

export interface BookGroup {
  category: string;
  books: BookItem[];
}

/** 每站每类取前几本 */
export const PER_SOURCE_PER_GROUP: number = 10;

/** 站点信息表 */
export const SOURCE_NAMES: Map<string, string> = new Map<string, string>([
  ['qq', 'QQ 读书'],
  ['douban', '豆瓣读书'],
  ['fanqie', '番茄小说'],
  ['qimao', '七猫免费小说'],
]);

/**
 * 统一分类：把各站语义相近的类别映射到统一大类，实现「每个分类聚合多源」。
 * 返回 '' 表示该类别不纳入聚合首页。
 */
export function normalizeCategory(raw: string): string {
  if (raw.indexOf('热门') >= 0 || raw.indexOf('人气') >= 0
      || raw.indexOf('推荐') >= 0 || raw.indexOf('编辑') >= 0
      || raw.indexOf('本周') >= 0 || raw.indexOf('豆瓣') >= 0) {
    return '热门推荐';
  }
  if (raw.indexOf('榜') >= 0 || raw.indexOf('男生') >= 0 || raw.indexOf('女生') >= 0
      || raw.indexOf('出版') >= 0) {
    return '榜单';
  }
  if (raw.indexOf('新书') >= 0 || raw.indexOf('签约') >= 0) {
    return '新书速递';
  }
  return raw;
}

/** 把各站原始类别归一化（解析时用） */
function norm(raw: string): string {
  const n: string = normalizeCategory(raw);
  return n.length > 0 ? n : raw;
}

/** 截断数组 */
function take<T>(arr: T[], n: number): T[] {
  return arr.length > n ? arr.slice(0, n) : arr;
}

/** 从 HTML 提取 window.__NUXT__ IIFE 表达式 */
export function extractNuxtExpr(html: string): string {
  const marker: string = 'window.__NUXT__=';
  const i: number = html.indexOf(marker);
  if (i < 0) {
    return '';
  }
  const start: number = i + marker.length;
  const endTag: number = html.indexOf('</script>', start);
  let expr: string = endTag >= 0 ? html.substring(start, endTag) : html.substring(start);
  expr = expr.trim();
  while (expr.length > 0 && expr.charAt(expr.length - 1) === ';') {
    expr = expr.substring(0, expr.length - 1).trim();
  }
  return expr;
}

/** 统一执行 JS 提取脚本，返回 JSON 字符串（失败返回 ''） */
function runExtract(script: string): string {
  try {
    const out: string = evalJsStructuredSync(script, new Map<string, string>());
    // 引擎可能返回带引号的 JSON 字符串，剥一层
    if (out.length >= 2 && out.charAt(0) === '"' && out.charAt(out.length - 1) === '"') {
      try {
        return JSON.parse(out) as string;
      } catch (e) {
        return out;
      }
    }
    return out;
  } catch (e) {
    return '';
  }
}

/** JSON 解析后按 n 截断成 BookItem[] */
function parseBooksJson(raw: string, source: string, category: string): BookItem[] {
  if (raw.length === 0) {
    return [];
  }
  let arr: ESObject[] = [];
  try {
    const p: ESObject = JSON.parse(raw) as ESObject;
    if (Array.isArray(p)) {
      arr = p as ESObject[];
    }
  } catch (e) {
    return [];
  }
  const out: BookItem[] = [];
  for (let i = 0; i < arr.length && out.length < PER_SOURCE_PER_GROUP; i++) {
    const o: ESObject = arr[i];
    if (o === null || o === undefined) {
      continue;
    }
    const title: string = String(o['t'] ?? '');
    if (title.length === 0) {
      continue;
    }
    out.push({
      source: source,
      sourceName: SOURCE_NAMES.get(source) ?? source,
      title: title,
      author: String(o['a'] ?? ''),
      cover: String(o['c'] ?? ''),
      category: category,
      heat: Number(o['h'] ?? -1),
    });
  }
  return out;
}

/** 构造 Nuxt 提取脚本：从指定数据路径拿书，输出 [{t,a,c}] JSON */
function nuxtScript(expr: string, pathExpr: string): string {
  // pathExpr 形如 "(__D.data[0].topData[0]||[])" — 返回书对象数组
  return 'var __D=' + expr + ';'
    + 'var __a=' + pathExpr + ';'
    + 'var __r=[];'
    + 'for(var i=0;i<__a.length&&__r.length<' + PER_SOURCE_PER_GROUP + ';i++){'
    + 'var b=__a[i];if(b&&b.title){'
    + 'var bid=String(b.bid||"");'
    + 'var cv=(b.image_link||b.avatar||b.cover||"");'
    + 'if(!cv&&bid&&bid.length>3){cv="https://wfqqreader-1252317822.image.myqcloud.com/cover/"+bid.substring(bid.length-3)+"/"+bid+"/t5_"+bid+".jpg"}'
    + '__r.push({t:b.title,a:b.author||"",c:cv,h:(b.readingNum||b.number||0)})}}'
    + 'JSON.stringify(__r);';
}

/** 解析 QQ 读书首页 */
export function parseQQ(html: string): SourceResult {
  const expr: string = extractNuxtExpr(html);
  if (expr.length === 0) {
    return { source: 'qq', sourceName: 'QQ 读书', ok: false, error: '无 __NUXT__', groups: [] };
  }
  const groups: BookGroup[] = [];
  // QQ 的 topData 是二维数组（男/女/出版），取每组前 N
  const hot: BookItem[] = parseBooksJson(
    runExtract(nuxtScript(expr, '((__D.data&&__D.data[0]&&__D.data[0].topData&&__D.data[0].topData[0])||[])')),
    'qq', norm('热门推荐'));
  if (hot.length > 0) {
    groups.push({ category: '热门推荐', books: hot });
  }
  const rank: BookItem[] = parseBooksJson(
    runExtract(nuxtScript(expr, '((__D.data&&__D.data[0]&&__D.data[0].rankData&&__D.data[0].rankData[0]&&__D.data[0].rankData[0].columns&&__D.data[0].rankData[0].columns[0]&&__D.data[0].rankData[0].columns[0].data&&__D.data[0].rankData[0].columns[0].data.books)||[])')),
    'qq', norm('榜单'));
  if (rank.length > 0) {
    groups.push({ category: '榜单', books: rank });
  }
  return { source: 'qq', sourceName: 'QQ 读书', ok: groups.length > 0, error: '', groups: groups };
}

/** 解析七猫首页（__NUXT__ IIFE，字段 image_link） */
export function parseQimao(html: string): SourceResult {
  const expr: string = extractNuxtExpr(html);
  if (expr.length === 0) {
    return { source: 'qimao', sourceName: '七猫免费小说', ok: false, error: '无 __NUXT__', groups: [] };
  }
  const groups: BookGroup[] = [];
  const paths: [string, string][] = [
    ['人气热书', '((__D.data&&__D.data[0]&&__D.data[0].popularList)||[])'],
    ['新书', '((__D.data&&__D.data[0]&&__D.data[0].signNewBookData)||[])'],
    ['男生榜单', '((__D.data&&__D.data[0]&&__D.data[0].overRankDataBoy)||[])'],
    ['女生榜单', '((__D.data&&__D.data[0]&&__D.data[0].overRankDataGirl)||[])'],
  ];
  for (let i = 0; i < paths.length; i++) {
    const books: BookItem[] = parseBooksJson(
      runExtract(nuxtScript(expr, paths[i][1])), 'qimao', norm(paths[i][0]));
    if (books.length > 0) {
      groups.push({ category: norm(paths[i][0]), books: books });
    }
  }
  return { source: 'qimao', sourceName: '七猫免费小说', ok: groups.length > 0, error: '', groups: groups };
}

/** 解析番茄首页（__INITIAL_STATE__ 纯 JSON） */
export function parseFanqie(html: string): SourceResult {
  const marker: string = 'window.__INITIAL_STATE__=';
  const i: number = html.indexOf(marker);
  if (i < 0) {
    return { source: 'fanqie', sourceName: '番茄小说', ok: false, error: '无 __INITIAL_STATE__', groups: [] };
  }
  // 番茄的赋值是 window.__INITIAL_STATE__=(function(){return {...}})();
  // JSON 后面还有 `)()` 包装，不能截到 </script>；必须按括号配对找对象结束。
  const start: number = i + marker.length;
  const braceStart: number = html.indexOf('{', start);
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
  if (end < 0) {
    return { source: 'fanqie', sourceName: '番茄小说', ok: false, error: 'JSON 边界未找到', groups: [] };
  }
  const jsonText: string = html.substring(braceStart, end);
  let d: ESObject;
  try {
    d = JSON.parse(jsonText) as ESObject;
  } catch (e) {
    return { source: 'fanqie', sourceName: '番茄小说', ok: false, error: 'JSON 解析失败', groups: [] };
  }
  const home: ESObject | null = d !== null && d !== undefined ? (d as ESObject)['home'] as ESObject : null;
  if (home === null || home === undefined) {
    return { source: 'fanqie', sourceName: '番茄小说', ok: false, error: '无 home 字段', groups: [] };
  }
  const keys: [string, string][] = [
    ['编辑推荐', 'editorList'], ['本周热书', 'weekList'],
    ['男生', 'boyList'], ['女生', 'girlList'],
  ];
  const groups: BookGroup[] = [];
  for (let i = 0; i < keys.length; i++) {
    const raw: ESObject = home[keys[i][1]] as ESObject;
    if (raw === null || raw === undefined || !Array.isArray(raw)) {
      continue;
    }
    const books: BookItem[] = [];
    const arr: ESObject[] = raw as ESObject[];
    for (let j = 0; j < arr.length && books.length < PER_SOURCE_PER_GROUP; j++) {
      const b: ESObject = arr[j];
      const title: string = String(b['bookName'] ?? '');
      if (title.length === 0) {
        continue;
      }
      books.push({
        source: 'fanqie', sourceName: '番茄小说', title: title,
        author: String(b['author'] ?? ''), cover: String(b['thumbUri'] ?? ''),
        category: norm(keys[i][0]), heat: -1,
      });
    }
    if (books.length > 0) {
      groups.push({ category: norm(keys[i][0]), books: books });
    }
  }
  return { source: 'fanqie', sourceName: '番茄小说', ok: groups.length > 0, error: '', groups: groups };
}

/** 解析豆瓣首页（HTML 正则，取 Top 榜单） */
export function parseDouban(html: string): SourceResult {
  const re: RegExp = /<div class="cover">\s*<a[^>]*>\s*<img src="([^"]+)"\s+alt="([^"]+)"/g;
  const books: BookItem[] = [];
  let m: RegExpExecArray | null = re.exec(html);
  while (m !== null && books.length < PER_SOURCE_PER_GROUP) {
    books.push({
      source: 'douban', sourceName: '豆瓣读书',
      title: m[2], author: '', cover: m[1], category: '热门推荐', heat: -1,
    });
    m = re.exec(html);
  }
  const groups: BookGroup[] = books.length > 0 ? [{ category: '热门推荐', books: books }] : [];
  return { source: 'douban', sourceName: '豆瓣读书', ok: books.length > 0, error: '', groups: groups };
}

/**
 * 按统一类别聚合多源结果：
 *   · 各源语义相近的类别已归一到同一 name（热门推荐/榜单/新书速递）
 *   · 同类下汇总所有源的书，实现「每个分类聚合多源」
 *   · 排序：有热度的按降序排前；无热度的随机打散排后
 */
export function aggregate(results: SourceResult[]): BookGroup[] {
  const buckets: Map<string, BookItem[]> = new Map<string, BookItem[]>();
  for (let i = 0; i < results.length; i++) {
    const r: SourceResult = results[i];
    if (!r.ok) {
      continue;
    }
    for (let g = 0; g < r.groups.length; g++) {
      const grp: BookGroup = r.groups[g];
      const list: BookItem[] | undefined = buckets.get(grp.category);
      if (list === undefined) {
        buckets.set(grp.category, grp.books.slice());
      } else {
        for (let b = 0; b < grp.books.length; b++) {
          list.push(grp.books[b]);
        }
      }
    }
  }
  const out: BookGroup[] = [];
  buckets.forEach((books: BookItem[], category: string): void => {
    // 有热度降序在前；无热度随机在后
    const withHeat: BookItem[] = [];
    const noHeat: BookItem[] = [];
    for (let i = 0; i < books.length; i++) {
      if (books[i].heat >= 0) {
        withHeat.push(books[i]);
      } else {
        noHeat.push(books[i]);
      }
    }
    withHeat.sort((a: BookItem, b: BookItem): number => b.heat - a.heat);
    // Fisher-Yates 洗牌（无热度项）
    for (let i = noHeat.length - 1; i > 0; i--) {
      const j: number = Math.floor(Math.random() * (i + 1));
      const tmp: BookItem = noHeat[i];
      noHeat[i] = noHeat[j];
      noHeat[j] = tmp;
    }
    out.push({ category: category, books: withHeat.concat(noHeat) });
  });
  return out;
}
