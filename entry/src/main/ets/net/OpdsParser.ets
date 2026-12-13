/**
 * OPDS 1.2 / Calibre 目录解析（B1）
 *
 * 只解析用户自己填写的 OPDS 地址，不内置任何公共书库（版权口径见功能建议文档 B1）。
 * 用现成的 HtmlParser.parseXml（jsoup xmlParser 等价物）+ CSS select，
 * 支持 Atom 标准的 feed/entry、title/author/summary、封面 link、acquisition link、
 * 以及 rel="next" 分页。
 */
import { HtmlParser } from '../rule/html/HtmlParser';
import { HtmlNode, HtmlElements } from '../rule/html/HtmlNode';
import { StringUtils } from '../utils/StringUtils';

/** 一个可下载格式（acquisition link） */
export class OpdsDownloadLink {
  url: string = '';
  /** 原始 MIME（如 application/epub+zip） */
  mime: string = '';
  /** 归一化的本地扩展名（epub/pdf/cbz/txt/mobi/fb2/...，空=不支持） */
  ext: string = '';
  /** 展示标签（EPUB / PDF / 漫画CBZ ...） */
  label: string = '';
}

/** 书名里抽出的、被本地解析支持的扩展名集合（与 LocalBookLoader.EXT_TO_KIND 对齐） */
const SUPPORTED_EXTS: string[] = ['epub', 'pdf', 'cbz', 'txt', 'mobi', 'azw', 'azw3', 'prc', 'fb2', 'md', 'umd'];

/** MIME → 本地扩展名。必须精确匹配：application/epub+zip 含 'zip' 但不是 cbz！ */
export function mimeToExt(mime: string): string {
  const m: string = mime.toLowerCase().split(';')[0].trim();
  // 1) epub 优先（application/epub+zip 绝不能落进 zip 分支）
  if (m.indexOf('epub') >= 0) return 'epub';
  if (m.indexOf('pdf') >= 0) return 'pdf';
  // 2) 漫画：comicbook / x-cbr / cbz（注意/vnd.comicbook+zip）
  if (m.indexOf('comic') >= 0 || m.indexOf('cbz') >= 0 || m.indexOf('x-cbr') >= 0
    || m === 'application/zip') return 'cbz';
  // 3) mobi / azw / prc（Amazon 系）
  if (m.indexOf('mobi') >= 0 || m.indexOf('amazon') >= 0 || m.indexOf('azw') >= 0) return 'mobi';
  if (m.indexOf('fb2') >= 0 || m.indexOf('fictionbook') >= 0) return 'fb2';
  if (m.indexOf('umd') >= 0) return 'umd';
  // 4) 纯文本
  if (m === 'text/plain' || m.indexOf('text/markdown') >= 0) return m.indexOf('markdown') >= 0 ? 'md' : 'txt';
  return '';
}

/** URL 路径后缀 → 本地扩展名（无后缀返回空） */
export function urlToExt(url: string): string {
  const u: string = url.split('?')[0].split('#')[0];
  const dot: number = u.lastIndexOf('.');
  if (dot < 0 || dot >= u.length - 1) return '';
  const ext: string = u.slice(dot + 1).toLowerCase();
  if (ext === 'zip') return 'cbz';
  if (ext === 'markdown') return 'md';
  return SUPPORTED_EXTS.indexOf(ext) >= 0 ? ext : '';
}

/** 综合 URL + MIME 推断扩展名；都不支持返回空 */
export function resolveExt(url: string, mime: string): string {
  const byUrl: string = urlToExt(url);
  if (byUrl.length > 0) return byUrl;
  return mimeToExt(mime);
}

/** 扩展名的展示标签 */
function extLabel(ext: string): string {
  if (ext === 'epub') return 'EPUB';
  if (ext === 'pdf') return 'PDF';
  if (ext === 'cbz') return '漫画 CBZ';
  if (ext === 'txt') return 'TXT';
  if (ext === 'md') return 'Markdown';
  if (ext === 'mobi' || ext === 'azw' || ext === 'azw3' || ext === 'prc') return 'MOBI';
  if (ext === 'fb2') return 'FB2';
  if (ext === 'umd') return 'UMD';
  return ext.toUpperCase();
}

/** OPDS 目录里的一本书 */
export class OpdsEntry {
  title: string = '';
  author: string = '';
  summary: string = '';
  /** 书籍详情页链接（用于打开/加书架） */
  detailUrl: string = '';
  /** 下载链接（acquisition，epub/pdf 等） */
  downloadUrl: string = '';
  /** 下载格式（MIME 或扩展名），= downloads[0]，兼容旧逻辑 */
  format: string = '';
  /** 所有可下载格式（多格式 epub/pdf/mobi 供用户选择） */
  downloads: OpdsDownloadLink[] = [];
  coverUrl: string = '';
  /** 该条目的 id（去重） */
  id: string = '';
  /** true = 目录/分类导航入口（无 acquisition），false = 可加入书架的书 */
  isCatalog: boolean = false;
  /** true = 站外链接（如反馈群），点开用浏览器而非当 catalog 加载 */
  isExternal: boolean = false;
}

/** 一页 OPDS 目录 */
export class OpdsFeed {
  title: string = '';
  entries: OpdsEntry[] = [];
  /** 下一页 URL（rel=next），空串表示没有 */
  nextUrl: string = '';
}

/** 从 feed 页 XML 解析出目录 */
export function parseOpdsFeed(xml: string, baseUrl: string): OpdsFeed {
  const feed: OpdsFeed = new OpdsFeed();
  const doc: HtmlNode = HtmlParser.parseXml(xml, baseUrl);
  const titleNode: HtmlNode | null = doc.selectFirst('feed > title');
  feed.title = titleNode !== null ? StringUtils.trim(titleNode.text()) : '';

  const entries: HtmlElements = doc.select('feed > entry');
  for (let i = 0; i < entries.size(); i++) {
    const e: HtmlNode | null = entries.get(i);
    if (e === null) continue;
    const item: OpdsEntry = new OpdsEntry();
    const t: HtmlNode | null = e.selectFirst('title');
    item.title = t !== null ? StringUtils.trim(t.text()) : '';
    const a: HtmlNode | null = e.selectFirst('author > name');
    item.author = a !== null ? StringUtils.trim(a.text()) : '';
    const s: HtmlNode | null = e.selectFirst('summary');
    item.summary = s !== null ? StringUtils.trim(s.text()) : '';
    const idNode: HtmlNode | null = e.selectFirst('id');
    item.id = idNode !== null ? StringUtils.trim(idNode.text()) : '';

    // link 节点：按 foliate-js 口径先收集标志，再判定条目类型。
    // 关键：不能只看单个 link —— OPDS 真实 feed 里导航条目的 type 带
    // `kind=acquisition`（修饰目标 feed），书的封面 rel 是 `.../image` 不是 cover。
    const links: HtmlElements = e.select('link');
    let hasAcq: boolean = false;
    let hasNav: boolean = false;
    let hasImage: boolean = false;
    let firstCatalogHref: string = '';
    let firstOtherHref: string = '';
    for (let j = 0; j < links.size(); j++) {
      const l: HtmlNode | null = links.get(j);
      if (l === null) continue;
      const rel: string = l.attr('rel');
      const href: string = l.absUrl('href');
      const type: string = l.attr('type');
      // 封面：OPDS 标准 .../image、.../image/thumbnail；
      // Calibre/TaleBook 实测用 .../cover 与 .../thumbnail（都认）
      if ((rel.indexOf('/image') >= 0 || rel.indexOf('/cover') >= 0
        || rel.indexOf('/thumbnail') >= 0) && item.coverUrl.length === 0) {
        item.coverUrl = href;
        hasImage = true;
      }
      //  acquisition（含 .../acquisition/buy|borrow|sample、preview）
      if (rel.indexOf('acquisition') >= 0 || rel === 'preview') {
        hasAcq = true;
        const ext: string = resolveExt(href, type);
        // 只收录本地能解析的格式，避免用户点了才报"格式不支持"
        if (ext.length > 0 && href.length > 0) {
          const link: OpdsDownloadLink = new OpdsDownloadLink();
          link.url = href;
          link.mime = type;
          link.ext = ext;
          link.label = extLabel(ext);
          item.downloads.push(link);
        }
        if (item.downloadUrl.length === 0) {
          item.downloadUrl = href;
          item.format = type;
        }
      }
      // 目录导航：type 含 opds-catalog/opds+xml，或 rel=subsection
      if (type.indexOf('opds-catalog') >= 0 || type.indexOf('opds+xml') >= 0
        || rel.indexOf('subsection') >= 0) {
        hasNav = true;
        if (firstCatalogHref.length === 0) firstCatalogHref = href;
      }
      if (firstOtherHref.length === 0 && (rel.length === 0 || rel.indexOf('alternate') >= 0)) {
        firstOtherHref = href;
      }
      // 站外链接（text/html），记下来给「反馈群组」这类条目用
      if (type.indexOf('text/html') >= 0 && href.length > 0) {
        item.isExternal = true;
        item.detailUrl = href;
      }
    }

    if (hasAcq) {
      // 有 acquisition = 书（不管有没有 opds-catalog 类型的详情页 link）
      item.isCatalog = false;
    } else if (firstCatalogHref.length > 0 || hasNav) {
      // 指向子 catalog = 目录
      item.isCatalog = true;
      item.isExternal = false;
      item.detailUrl = firstCatalogHref;
    } else if (hasImage || item.coverUrl.length > 0) {
      // 有封面无下载格式（Calibre 删了文件但保留元数据）= 书，只显示元数据
      item.isCatalog = false;
    } else {
      // 剩下既无 acquisition、无子 catalog、无封面 —— 当目录兜底，避免误加书
      item.isCatalog = true;
    }
    if (item.detailUrl.length === 0) {
      // 书详情页/alternate → 用它；否则 id 兜底（urn: 之类，只作唯一键）
      item.detailUrl = firstOtherHref.length > 0 ? firstOtherHref : item.id;
    }
    if (item.title.length > 0 || item.detailUrl.length > 0) {
      feed.entries.push(item);
    }
  }

  // 分页：feed > link[rel="next"]
  const links: HtmlElements = doc.select('feed > link');
  for (let j = 0; j < links.size(); j++) {
    const l: HtmlNode | null = links.get(j);
    if (l !== null && l.attr('rel').indexOf('next') >= 0) {
      feed.nextUrl = l.absUrl('href');
      break;
    }
  }
  return feed;
}
