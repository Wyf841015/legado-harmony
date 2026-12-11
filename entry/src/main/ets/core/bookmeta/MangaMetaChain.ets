/**
 * 漫画元数据三级链：Bangumi → 当当 → 豆瓣。
 *
 * 背景：豆瓣对漫画经常没有条目，封面也常是占位灰图，所以漫画改走 Bangumi。
 * 但 Bangumi 本身没有「定价」字段（只有 infobox 里偶尔写「售价/价格」），
 * 而首页「累计阅读书籍价格」要的是定价，所以再用当当补齐缺的字段。
 * 两级都拿不到时返回 null，由调用方退回豆瓣。
 *
 * 放在这里而不是各自写在 ViewModel 里：详情页（BookInfoViewModel）
 * 和首页价格聚合（HomeViewModel）必须用同一套优先级与互补规则，
 * 否则同一个书名在两处会显示不同来源的数据。
 *
 * 互补原则：Bangumi 拿到的字段优先（书名/评分/封面更准），
 * 当当只补 Bangumi 缺的部分，不覆盖已有值。
 */
import { BookMeta } from './DoubanBookMeta';
import { fetchBangumiMeta } from './BangumiBookMeta';
import { fetchDangdangMeta } from './DangdangBookMeta';

/**
 * 按书名查漫画元数据。
 *
 * @param title     书名
 * @param author    作者（严格模式必填，用于双字段校验）
 * @param strict    严格模式：书名+作者都匹配才采用，不模糊兜底
 * @param coverOnly 只要封面（搜索页补封面用）：Bangumi 一次搜索请求就够，
 *                  不再追发两次详情请求；当当仍作为封面兜底。
 *                  注意严格模式 + coverOnly 时 Bangumi 拿不到作者，会返回 null。
 * @returns 两级都失败时返回 null（调用方应退回豆瓣）
 */
export async function fetchMangaMeta(title: string, coverOnly: boolean = false,
  author: string = '', strict: boolean = false): Promise<BookMeta | null> {
  const q: string = title.trim();
  if (q.length === 0) {
    return null;
  }
  let meta: BookMeta | null = null;
  try {
    meta = await fetchBangumiMeta(q, coverOnly, author, strict);
  } catch (e) {
    meta = null;
  }
  // coverOnly 只要封面：Bangumi 有封面就直接用，别为补定价多打一次当当
  const needDangdang: boolean = meta === null
    || meta.cover.length === 0
    || (!coverOnly && meta.price.length === 0);
  if (needDangdang) {
    let dd: BookMeta | null = null;
    try {
      dd = await fetchDangdangMeta(q, author, strict);
    } catch (e) {
      dd = null;
    }
    if (dd !== null) {
      meta = meta === null ? dd : mergeMangaMeta(meta, dd);
    }
  }
  return meta;
}

/**
 * 字段级互补：以 base（Bangumi）为准，用 extra（当当）补它缺的字段。
 * 纯函数，Node 可测。
 */
export function mergeMangaMeta(base: BookMeta, extra: BookMeta): BookMeta {
  if (base.price.length === 0) {
    base.price = extra.price;
  }
  if (base.cover.length === 0) {
    base.cover = extra.cover;
  }
  if (base.rating === 0) {
    base.rating = extra.rating;
    base.ratingCount = extra.ratingCount;
  }
  if (base.author.length === 0) {
    base.author = extra.author;
  }
  if (base.publisher.length === 0) {
    base.publisher = extra.publisher;
  }
  if (base.publishDate.length === 0) {
    base.publishDate = extra.publishDate;
  }
  if (base.isbn.length === 0) {
    base.isbn = extra.isbn;
  }
  if (base.binding.length === 0) {
    base.binding = extra.binding;
  }
  if (base.series.length === 0) {
    base.series = extra.series;
  }
  return base;
}
