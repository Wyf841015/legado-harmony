/**
 * 缓存维护：孤立章节缓存的识别与清理（上游 CacheMaintenanceScreen 的 OrphanChapters 页）。
 *
 * 上游：ui/book/cache/manage/CacheMaintenanceViewModel.kt（GPL-3.0，legado）
 *
 * 为什么需要它：章节缓存是按 bookUrl 落盘的，**删书不会自动删缓存**。
 * 用户删掉几十本书之后，缓存目录里还留着一堆 `某书_ab12cd34ef` 的目录，
 * 占几百 MB 甚至几 GB，而现有的「缓存管理」页只列**书架里还在的书**，
 * 孤立的那些永远看不到、也删不掉。
 *
 * 判断口径（对齐上游 OrphanChapters）：
 *   · 缓存条目的 bookUrl 不在书架列表里 → 孤儿，可删
 *   · 缓存条目 bookUrl 为空（meta 文件缺失/损坏）→ **无法判断**，单独归一类，
 *     既不算孤儿也不自动删。宁可留着让用户自己决定，也不能凭目录名瞎猜后删错。
 */
import { BookCacheEntry } from '../service/ChapterCache';

/** 一条孤儿缓存（UI 直接渲染） */
export class OrphanCacheRow {
  bookUrl: string = '';
  bookName: string = '';
  /** 磁盘目录名 */
  dirName: string = '';
  chapterCount: number = 0;
  bytes: number = 0;
  lastWriteAt: number = 0;
  /** 是否被勾选 */
  selected: boolean = false;

  constructor(entry: BookCacheEntry) {
    this.bookUrl = entry.bookUrl;
    this.bookName = entry.bookName;
    this.dirName = entry.dirName;
    this.chapterCount = entry.chapterCount;
    this.bytes = entry.bytes;
    this.lastWriteAt = entry.lastWriteAt;
  }

  /** 复制一行（换新实例才能让 @State 检测到变化） */
  clone(selected: boolean): OrphanCacheRow {
    const copy: OrphanCacheRow = new OrphanCacheRow(new BookCacheEntry());
    copy.bookUrl = this.bookUrl;
    copy.bookName = this.bookName;
    copy.dirName = this.dirName;
    copy.chapterCount = this.chapterCount;
    copy.bytes = this.bytes;
    copy.lastWriteAt = this.lastWriteAt;
    copy.selected = selected;
    return copy;
  }

  /** 显示名：书名为空时退回目录名（meta 里没书名但 bookUrl 在的边界情况） */
  displayName(): string {
    if (this.bookName.length > 0) {
      return this.bookName;
    }
    return this.dirName.length > 0 ? this.dirName : '（未知书名）';
  }
}

/** 识别结果 */
export class OrphanScanResult {
  /** 可删的孤儿 */
  orphans: OrphanCacheRow[] = [];
  /** 仍在书架上的（不删） */
  keptCount: number = 0;
  /** bookUrl 无法识别的（meta 缺失；不擅自删） */
  unknown: OrphanCacheRow[] = [];
  /** 缓存总字节（含 kept） */
  totalBytes: number = 0;
  /** 缓存总书数 */
  totalBooks: number = 0;

  /** 孤儿总字节 */
  orphanBytes(): number {
    let sum: number = 0;
    for (let i = 0; i < this.orphans.length; i++) {
      sum += this.orphans[i].bytes;
    }
    return sum;
  }

  /** 孤儿总章节数 */
  orphanChapters(): number {
    let sum: number = 0;
    for (let i = 0; i < this.orphans.length; i++) {
      sum += this.orphans[i].chapterCount;
    }
    return sum;
  }

  /** 有没有可清理的东西 */
  hasOrphans(): boolean {
    return this.orphans.length > 0;
  }

  /** 摘要文案（扫描完成后显示） */
  summary(): string {
    if (this.totalBooks === 0) {
      return '还没有任何章节缓存';
    }
    if (!this.hasOrphans()) {
      return `${this.totalBooks} 本书的缓存都有对应书籍，没有孤立缓存`;
    }
    return `${this.orphans.length} 本书的缓存已无对应书籍，占 ${formatBytes(this.orphanBytes())}`;
  }
}

/**
 * 分类：把缓存条目按「书架里还在不在」分成三类。
 *
 * @param entries    缓存目录扫出来的条目（ChapterCache.bookEntries）
 * @param shelfUrls  书架里所有书的 bookUrl（BookDao.getAll 的 bookUrl）
 */
export function classifyCacheEntries(entries: BookCacheEntry[], shelfUrls: string[]): OrphanScanResult {
  const result: OrphanScanResult = new OrphanScanResult();
  // 书架 url 放 Set：书架可能上千本，逐条 indexOf 是 O(n*m)
  const shelf: Set<string> = new Set<string>();
  for (let i = 0; i < shelfUrls.length; i++) {
    const url: string = shelfUrls[i] === null || shelfUrls[i] === undefined ? '' : shelfUrls[i];
    if (url.length > 0) {
      shelf.add(url);
    }
  }
  for (let i = 0; i < entries.length; i++) {
    const entry: BookCacheEntry = entries[i];
    result.totalBytes += entry.bytes;
    result.totalBooks += 1;
    const url: string = entry.bookUrl === null || entry.bookUrl === undefined ? '' : entry.bookUrl;
    if (url.length === 0) {
      // meta 缺失：无法判断归属，归 unknown（不自动删）
      result.unknown.push(new OrphanCacheRow(entry));
      continue;
    }
    if (shelf.has(url)) {
      result.keptCount += 1;
      continue;
    }
    result.orphans.push(new OrphanCacheRow(entry));
  }
  // 大的排前面：用户一眼看到最该清的是哪些
  result.orphans.sort((a: OrphanCacheRow, b: OrphanCacheRow): number => b.bytes - a.bytes);
  result.unknown.sort((a: OrphanCacheRow, b: OrphanCacheRow): number => b.bytes - a.bytes);
  return result;
}

/** 按当前勾选返回要删的 bookUrl 列表 */
export function selectedUrls(rows: OrphanCacheRow[]): string[] {
  const out: string[] = [];
  for (let i = 0; i < rows.length; i++) {
    if (rows[i].selected && rows[i].bookUrl.length > 0) {
      out.push(rows[i].bookUrl);
    }
  }
  return out;
}

/** 全选/全不选 */
export function setAllSelected(rows: OrphanCacheRow[], selected: boolean): OrphanCacheRow[] {
  for (let i = 0; i < rows.length; i++) {
    rows[i].selected = selected;
  }
  return rows;
}

/**
 * 勾选/取消某一行，返回**新的** OrphanScanResult。
 *
 * 为什么要换新对象：ArkUI 的 @State 只在引用变化时重渲染；原地改
 * `scan.orphans[i].selected` 再赋值同一个对象，界面上勾选框不会变 ——
 * 用户会以为点不动（这类"点了没反应"最难查，因为逻辑其实是对的）。
 */
export function toggleRow(scan: OrphanScanResult, index: number, selected: boolean): OrphanScanResult {
  const next: OrphanScanResult = newScanLike(scan);
  const rows: OrphanCacheRow[] = [];
  for (let i = 0; i < scan.orphans.length; i++) {
    rows.push(i === index ? scan.orphans[i].clone(selected) : scan.orphans[i].clone(scan.orphans[i].selected));
  }
  next.orphans = rows;
  return next;
}

/** 全选/全不选，返回新的 OrphanScanResult（理由同上） */
export function toggleAllRows(scan: OrphanScanResult, selected: boolean): OrphanScanResult {
  const next: OrphanScanResult = newScanLike(scan);
  const rows: OrphanCacheRow[] = [];
  for (let i = 0; i < scan.orphans.length; i++) {
    rows.push(scan.orphans[i].clone(selected));
  }
  next.orphans = rows;
  return next;
}

/** 复制除 orphans 以外的字段 */
function newScanLike(scan: OrphanScanResult): OrphanScanResult {
  const next: OrphanScanResult = new OrphanScanResult();
  next.keptCount = scan.keptCount;
  next.unknown = scan.unknown;
  next.totalBytes = scan.totalBytes;
  next.totalBooks = scan.totalBooks;
  return next;
}

/** 删除前确认文案（写清数量、占用、后果） */
export function confirmText(rows: OrphanCacheRow[]): string {
  const urls: string[] = selectedUrls(rows);
  if (urls.length === 0) {
    return '还没有勾选任何书';
  }
  let bytes: number = 0;
  let chapters: number = 0;
  for (let i = 0; i < rows.length; i++) {
    if (rows[i].selected) {
      bytes += rows[i].bytes;
      chapters += rows[i].chapterCount;
    }
  }
  return `将删除 ${urls.length} 本书的 ${chapters} 章缓存（${formatBytes(bytes)}）。`
    + '这些书已不在书架，删除不影响任何在读的书。';
}

/** 删除结果文案 */
export function deleteSummary(doneBooks: number, doneBytes: number, failed: number): string {
  if (failed > 0) {
    return `已清理 ${doneBooks} 本（${formatBytes(doneBytes)}），${failed} 本失败（可能被占用或无权限）`;
  }
  return `已清理 ${doneBooks} 本，释放 ${formatBytes(doneBytes)}`;
}

/** 字节格式化（与上游 CacheMaintenanceScreen.formatBytes 同口径） */
export function formatBytes(bytes: number): string {
  const b: number = bytes < 0 || Number.isNaN(bytes) ? 0 : bytes;
  if (b < 1024) {
    return `${Math.round(b)} B`;
  }
  const kb: number = b / 1024;
  if (kb < 1024) {
    return `${round1(kb)} KB`;
  }
  const mb: number = kb / 1024;
  if (mb < 1024) {
    return `${round1(mb)} MB`;
  }
  return `${round1(mb / 1024)} GB`;
}

function round1(n: number): number {
  return Math.round(n * 10) / 10;
}
