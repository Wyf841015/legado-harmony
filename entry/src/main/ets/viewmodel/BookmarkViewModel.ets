/**
 * 书签 ViewModel。
 *
 * 迁移来源：legado app/src/main/java/io/legado/app/ui/book/bookmark/BookmarkViewModel.kt
 *   路由 MainRouteAllBookmark（我的 → 其它 → 书签，全部书签）
 *
 * 数据层：data/dao/BookmarkDao.ets（本次新建，表 DDL 早已存在于 Schema）
 */
import { relationalStore } from '@kit.ArkData';
import { DbProvider } from '../data/db/DbProvider';
import { BookmarkDao } from '../data/dao/BookmarkDao';
import { Bookmark } from '../core/Bookmark';

/** 空列表文案 */
export const BOOKMARK_EMPTY_TEXT: string = '还没有书签\n阅读时添加书签后会出现在这里';

/** 书签展示行（扁平化，@Observed 只观察顶层字段） */
export class BookmarkRow {
  /** 主键时间戳 */
  time: number = 0;
  bookName: string = '';
  bookAuthor: string = '';
  bookUrl: string = '';
  chapterIndex: number = 0;
  /** 章内字符位置（书签跳转要落回原处，不能只靠章序号） */
  chapterPos: number = 0;
  chapterName: string = '';
  /** 书签备注（用户写的） */
  content: string = '';
  /** 摘录正文片段（用于预览） */
  excerpt: string = '';
  /** 时间展示 */
  timeText: string = '';

  constructor(time: number, bookName: string, bookAuthor: string, bookUrl: string,
    chapterIndex: number, chapterName: string, content: string, excerpt: string,
    timeText: string, chapterPos: number = 0) {
    this.time = time;
    this.bookName = bookName;
    this.bookAuthor = bookAuthor;
    this.bookUrl = bookUrl;
    this.chapterIndex = chapterIndex;
    this.chapterName = chapterName;
    this.content = content;
    this.excerpt = excerpt;
    this.timeText = timeText;
    this.chapterPos = chapterPos;
  }
}

function timeTextOf(ms: number): string {
  if (ms <= 0) {
    return '—';
  }
  const d: Date = new Date(ms);
  const hh: string = d.getHours() < 10 ? `0${d.getHours()}` : `${d.getHours()}`;
  const mm: string = d.getMinutes() < 10 ? `0${d.getMinutes()}` : `${d.getMinutes()}`;
  return `${d.getMonth() + 1}月${d.getDate()}日 ${hh}:${mm}`;
}

@Observed
export class BookmarkViewModel {
  private dao: BookmarkDao | null = null;

  marks: Bookmark[] = [];
  rows: BookmarkRow[] = [];

  keyword: string = '';
  isSearch: boolean = false;

  isLoading: boolean = false;
  loadError: string = '';
  loadedOnce: boolean = false;
  lastMessage: string = '';

  totalCount: number = 0;
  isEmpty: boolean = false;
  emptyText: string = BOOKMARK_EMPTY_TEXT;

  constructor(dao: BookmarkDao | null) {
    this.dao = dao;
  }

  static async create(): Promise<BookmarkViewModel> {
    const store: relationalStore.RdbStore = await DbProvider.awaitStore();
    return new BookmarkViewModel(new BookmarkDao(store));
  }

  private requireDao(): BookmarkDao {
    if (this.dao === null) {
      throw new Error('BOOKMARK_NO_DAO: 未注入 BookmarkDao');
    }
    return this.dao;
  }

  static reasonOf(raw: Object): string {
    if (raw instanceof Error) {
      return raw.message;
    }
    return String(raw);
  }

  async load(): Promise<void> {
    this.isLoading = true;
    this.loadError = '';
    try {
      const dao: BookmarkDao = this.requireDao();
      const kw: string = this.keyword.trim();
      const list: Bookmark[] = kw.length > 0 ? await dao.search(kw) : await dao.all();
      this.marks = list;
      this.loadedOnce = true;
      this.rebuildRows();
    } catch (raw) {
      this.loadError = BookmarkViewModel.reasonOf(raw);
      this.marks = [];
      this.rows = [];
      this.totalCount = 0;
      this.isEmpty = true;
    } finally {
      this.isLoading = false;
    }
  }

  async refresh(): Promise<void> {
    await this.load();
  }

  setKeyword(kw: string): void {
    this.keyword = kw;
    this.load().catch((e: Error) => {
      this.loadError = BookmarkViewModel.reasonOf(e);
    });
  }

  toggleSearch(): void {
    this.isSearch = !this.isSearch;
    if (!this.isSearch && this.keyword.length > 0) {
      this.keyword = '';
      this.load().catch(() => {});
    }
  }

  rebuildRows(): void {
    const rows: BookmarkRow[] = [];
    for (let i = 0; i < this.marks.length; i++) {
      const b: Bookmark = this.marks[i];
      // 摘录：正文片段压成单行并截断
      const flat: string = b.bookText.replace(/\s+/g, ' ').trim();
      const excerpt: string = flat.length > 80 ? `${flat.substring(0, 80)}…` : flat;
      rows.push(new BookmarkRow(
        b.time, b.bookName, b.bookAuthor, b.bookUrl, b.chapterIndex,
        b.chapterName, b.content, excerpt, timeTextOf(b.time), b.chapterPos));
    }
    this.rows = rows;
    this.totalCount = rows.length;
    this.isEmpty = rows.length === 0;
  }

  /* ═══════════ 导出（对照上游 export_bookmarks_json / export_bookmarks_markdown） ═══════════ */

  /** 导出为 JSON：保留全部字段，便于再导入或外部处理 */
  exportJson(): string {
    const list: string[] = [];
    for (let i = 0; i < this.marks.length; i++) {
      const b: Bookmark = this.marks[i];
      list.push(JSON.stringify({
        'bookName': b.bookName,
        'bookAuthor': b.bookAuthor,
        'bookUrl': b.bookUrl,
        'chapterIndex': b.chapterIndex,
        'chapterName': b.chapterName,
        'chapterPos': b.chapterPos,
        'time': b.time,
        // 备注与摘录分两列：content 是用户写的备注，bookText 是原文片段
        'note': b.content,
        'text': b.bookText,
      }));
    }
    return `[\n${list.join(',\n')}\n]`;
  }

  /**
   * 导出为 Markdown：按书分组，每条形如
   * `- [章节名](位置) — 备注`
   * 上游的 markdown 导出同样带书名分组标题。
   */
  exportMarkdown(): string {
    // 按「书名#作者」分组，保留首次出现的顺序
    const order: string[] = [];
    const groups: Map<string, Bookmark[]> = new Map<string, Bookmark[]>();
    for (let i = 0; i < this.marks.length; i++) {
      const b: Bookmark = this.marks[i];
      const key: string = `${b.bookName}#${b.bookAuthor}`;
      const bucket: Bookmark[] | undefined = groups.get(key);
      if (bucket === undefined) {
        order.push(key);
        groups.set(key, [b]);
      } else {
        bucket.push(b);
      }
    }
    const out: string[] = ['# 书签导出', ''];
    for (let g = 0; g < order.length; g++) {
      const bucket: Bookmark[] | undefined = groups.get(order[g]);
      if (bucket === undefined || bucket.length === 0) {
        continue;
      }
      const first: Bookmark = bucket[0];
      out.push(`## ${first.bookName} · ${first.bookAuthor.length > 0 ? first.bookAuthor : '未知作者'}`);
      out.push('');
      for (let i = 0; i < bucket.length; i++) {
        const b: Bookmark = bucket[i];
        const chap: string = b.chapterName.length > 0 ? b.chapterName : `第 ${b.chapterIndex + 1} 章`;
        const note: string = b.content.trim().length > 0 ? ` — ${b.content.trim()}` : '';
        out.push(`- **${chap}**${note}`);
        const text: string = b.bookText.replace(/\s+/g, ' ').trim();
        if (text.length > 0) {
          out.push(`  > ${text.length > 120 ? `${text.substring(0, 120)}…` : text}`);
        }
      }
      out.push('');
    }
    return out.join('\n');
  }

  /** 修改书签备注（上游 BookmarkEditContent 的 note 编辑） */
  async updateNote(time: number, note: string): Promise<boolean> {
    const mark: Bookmark | null = this.marks.find((m: Bookmark): boolean => m.time === time) ?? null;
    if (mark === null) {
      this.lastMessage = '书签已不存在';
      return false;
    }
    mark.content = note.trim();
    try {
      await this.requireDao().update(mark);
      await this.load();
      this.lastMessage = '备注已保存';
      return true;
    } catch (raw) {
      this.lastMessage = `保存备注失败：${BookmarkViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  async deleteOne(time: number): Promise<boolean> {
    try {
      await this.requireDao().deleteByTime(time);
      await this.load();
      this.lastMessage = '已删除书签';
      return true;
    } catch (raw) {
      this.lastMessage = `删除失败：${BookmarkViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  /** 删除某本书全部书签 */
  async deleteByBook(bookName: string, bookAuthor: string): Promise<boolean> {
    try {
      await this.requireDao().deleteByBook(bookName, bookAuthor);
      await this.load();
      this.lastMessage = `已删除「${bookName}」的全部书签`;
      return true;
    } catch (raw) {
      this.lastMessage = `删除失败：${BookmarkViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  async clearAll(): Promise<boolean> {
    try {
      await this.requireDao().clear();
      await this.load();
      this.lastMessage = '已清空全部书签';
      return true;
    } catch (raw) {
      this.lastMessage = `清空失败：${BookmarkViewModel.reasonOf(raw)}`;
      return false;
    }
  }
}
