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

/** OPDS 目录里的一本书 */
export class OpdsEntry {
  title: string = '';
  author: string = '';
  summary: string = '';
  /** 书籍详情页链接（用于打开/加书架） */
  detailUrl: string = '';
  /** 下载链接（acquisition，epub/pdf 等） */
  downloadUrl: string = '';
  /** 下载格式（MIME 或扩展名） */
  format: string = '';
  coverUrl: string = '';
  /** 该条目的 id（去重） */
  id: string = '';
  /** true = 目录/分类导航入口（无 acquisition），false = 可加入书架的书 */
  isCatalog: boolean = false;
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

    // link 节点：封面 / 详情 / 下载
    const links: HtmlElements = e.select('link');
    for (let j = 0; j < links.size(); j++) {
      const l: HtmlNode | null = links.get(j);
      if (l === null) continue;
      const rel: string = l.attr('rel');
      const href: string = l.absUrl('href');
      const type: string = l.attr('type');
      const isNav: boolean = rel.indexOf('subsection') >= 0
        || type.indexOf('opds-catalog') >= 0 || type.indexOf('opds+xml') >= 0;
      if (rel.indexOf('cover') >= 0 && item.coverUrl.length === 0) {
        item.coverUrl = href;
      } else if (rel.indexOf('acquisition') >= 0 && item.downloadUrl.length === 0) {
        item.downloadUrl = href;
        item.format = type;
        item.isCatalog = false;
      } else if (isNav && item.detailUrl.length === 0) {
        // 目录导航：进入子目录，不是书
        item.detailUrl = href;
        item.isCatalog = true;
      } else if ((rel.length === 0 || rel.indexOf('alternate') >= 0) && item.detailUrl.length === 0) {
        item.detailUrl = href;
      }
    }
    // 没有 detail 但有 id（不少 OPDS 把详情放 id）时用 id 兜底
    if (item.detailUrl.length === 0 && item.id.length > 0) {
      item.detailUrl = item.id;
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
