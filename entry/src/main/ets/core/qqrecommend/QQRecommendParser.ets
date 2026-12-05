/**
 * QQ 读书首页推荐数据解析（纯逻辑，不碰 UI / 网络）。
 *
 * QQ 读书首页 https://book.qq.com/ 是 Nuxt SSR 页面，数据在
 * `window.__NUXT__=(function(a,b,...){return {...}})(args...)` 里。
 * 数据字段被压缩成形参变量（如 cbid:b），必须执行这段 IIFE 才能还原，
 * 不能用正则抠字面量。这里复用项目自带的 evalJsStructuredSync（书源 @js 引擎），
 * 真机实测 71KB 表达式约 77ms 解析完成。
 *
 * 只有 evalJsStructuredSync 失败时才走降级（返回空数组，由 ViewModel 决定提示）。
 */

import { evalJsStructuredSync } from '../../rule/js/interp/JsInterp';

/** 一本书（统一字段，供 UI 渲染） */
export interface QQBook {
  bid: string;
  title: string;
  author: string;
  /** 封面地址（由 bid 按 QQ 读书 CDN 规则拼接，非抓取字段） */
  coverUrl: string;
  /** '热门' / '男生精选·热门榜' / '女生精选·新书榜' 等分组标签 */
  group: string;
}

/** 解析结果 */
export interface QQRecommendData {
  /** 首页热门推荐（顶部横滑区） */
  hot: QQBook[];
  /** 榜单（男生/女生/出版 × 热门榜/新书榜…） */
  rankGroups: QQGroup[];
  /** 编辑推荐/新书（图文卡片） */
  news: QQNews[];
  fetchedAt: number;
}

export interface QQGroup {
  title: string;
  books: QQBook[];
}

export interface QQNews {
  /** 清洗后的书名（去掉「（主演同名剧原著小说）」等括号说明） */
  title: string;
  /** 书籍 ID（从 destUrl 的 /book-detail/<bid> 提取；资讯类为空） */
  bid: string;
  coverUrl: string;
  url: string;
}

/**
 * QQ 读书封面 CDN 规则（实测 3 本书均 200）：
 *   https://wfqqreader-1252317822.image.myqcloud.com/cover/{bid后3位}/{bid}/t5_{bid}.jpg
 * bid 非法（非数字）时返回空串，UI 用占位图。
 */
export function buildCoverUrl(bid: string): string {
  if (bid.length === 0 || !/^\d+$/.test(bid)) {
    return '';
  }
  const suffix: string = bid.substring(bid.length - 3);
  return 'https://wfqqreader-1252317822.image.myqcloud.com/cover/'
    + suffix + '/' + bid + '/t5_' + bid + '.jpg';
}

/** 从 HTML 中提取 window.__NUXT__ 的 IIFE 表达式（到 </script> 为止） */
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
  // 去掉结尾分号（IIFE 本身以 ) 结尾）
  while (expr.length > 0 && expr.charAt(expr.length - 1) === ';') {
    expr = expr.substring(0, expr.length - 1).trim();
  }
  return expr;
}

/**
 * 构造交给 JS 引擎的脚本：执行 __NUXT__ IIFE，取推荐相关字段，输出 JSON。
 * 用 JSON.stringify 包一层，避免解释器把对象压成 "[object Object]"。
 */
export function buildExtractScript(expr: string): string {
  // 注意：ohos-typescript 转译下 `+ // 行注释` 换行会把下一行字符串变成一元 +（NaN），
  // 因此所有注释都放在独立行，字符串拼接行之间不留行尾注释。
  const hotLoop: string =
    'for(var i=0;i<__t.length;i++){var g=__t[i]||[];for(var j=0;j<g.length;j++){var b=g[j];if(b&&b.title){__r.push({k:"hot",g:i,t:b.title,a:b.author||"",id:String(b.bid||"")})}}}';
  const rankLoop: string =
    'for(var m=0;m<__rk.length;m++){var grp=__rk[m]||{};var cols=grp.columns||[];for(var n=0;n<cols.length;n++){var col=cols[n]||{};var books=(col.data&&col.data.books)||[];for(var p=0;p<books.length;p++){var q=books[p];if(q&&q.title){__r.push({k:"rank",g:(grp.title||"" )+"·"+(col.name||""),t:q.title,a:q.author||"",id:String(q.bid||"")})}}}}';
  // 新书速递：从 destUrl 提 bid（纯字符串操作，避免依赖 JsInterp 正则），标题去全角括号说明。
  // 合规：不抓 content（版权简介文本），与热门/榜单保持一致。
  const newsLoop: string =
    'var __nw=__d.newsData||[];for(var x=0;x<__nw.length;x++){var w=__nw[x];if(w&&w.title){'
    + 'var t=w.title||"";var p=t.indexOf("（");if(p>0){t=t.substring(0,p)}'
    + 'var u=w.destUrl||"";var bid="";var k=u.indexOf("/book-detail/");if(k>=0){var rest=u.substring(k+13);var e=rest.indexOf("/");if(e<0){e=rest.length}bid=rest.substring(0,e)}'
    + '__r.push({k:"news",t:t,id:bid,u:u})}}';
  return 'var __D=' + expr + ';'
    + 'var __r=[];'
    + 'var __d=(__D&&__D.data&&__D.data[0])||{};'
    + 'var __t=__d.topData||[];'
    + hotLoop
    + 'var __rk=__d.rankData||[];'
    + rankLoop
    + newsLoop
    + 'JSON.stringify(__r);';
}

/**
 * 解析 QQ 读书首页 HTML → 推荐数据。
 * 失败返回 null（由 ViewModel 决定兜底）。
 */
export function parseQQRecommend(html: string): QQRecommendData | null {
  const expr: string = extractNuxtExpr(html);
  if (expr.length === 0) {
    return null;
  }
  let raw: string = '';
  try {
    raw = evalJsStructuredSync(buildExtractScript(expr), new Map<string, string>());
  } catch (e) {
    return null;
  }
  if (raw.length === 0) {
    return null;
  }
  // evalJsStructuredSync 可能对纯字符串结果返回带引号的 JSON；统一按 JSON 数组解析
  let arr: ESObject[] | null = null;
  try {
    const parsed: ESObject = JSON.parse(raw) as ESObject;
    if (Array.isArray(parsed)) {
      arr = parsed as ESObject[];
    } else if (typeof parsed === 'string') {
      arr = JSON.parse(parsed as string) as ESObject[];
    }
  } catch (e) {
    return null;
  }
  if (arr === null || arr.length === 0) {
    return null;
  }

  const hot: QQBook[] = [];
  const rankMap: Map<string, QQBook[]> = new Map<string, QQBook[]>();
  const news: QQNews[] = [];
  for (let i = 0; i < arr.length; i++) {
    const o: ESObject = arr[i];
    if (o === null || o === undefined) {
      continue;
    }
    const kind: string = String(o['k'] ?? '');
    const title: string = String(o['t'] ?? '');
    if (title.length === 0) {
      continue;
    }
    if (kind === 'news') {
      const bid: string = String(o['id'] ?? '');
      news.push({
        title: title,
        bid: bid,
        coverUrl: buildCoverUrl(bid),
        url: String(o['u'] ?? '')
      });
      continue;
    }
    const book: QQBook = {
      bid: String(o['id'] ?? ''),
      title: title,
      author: String(o['a'] ?? ''),
      coverUrl: buildCoverUrl(String(o['id'] ?? '')),
      group: String(o['g'] ?? ''),
    };
    if (kind === 'hot') {
      hot.push(book);
    } else if (kind === 'rank') {
      const g: string = book.group.length > 0 ? book.group : '榜单';
      const list: QQBook[] | undefined = rankMap.get(g);
      if (list === undefined) {
        rankMap.set(g, [book]);
      } else {
        list.push(book);
      }
    }
  }
  const rankGroups: QQGroup[] = [];
  rankMap.forEach((books: QQBook[], title: string): void => {
    rankGroups.push({ title: title, books: books });
  });
  return { hot: hot, rankGroups: rankGroups, news: news, fetchedAt: Date.now() };
}
