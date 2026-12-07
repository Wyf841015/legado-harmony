/**
 * 新书后台补目录的平台实现（由 EntryAbility 注入到 ShelfTocPrefetchRegistry）。
 *
 * 场景：从搜索结果 / 书源搜索直接「加入书架」时没有目录，
 * BookRepository.addSearchBook 落库后异步触发这里，把目录补齐并 saveToc，
 * 让书架的未读章节角标（totalChapterNum - durChapterIndex - 1）能算出来。
 *
 * 三条守卫保证「只对新加的书 + 不重复拉」：
 *   · 本地书不补（没有书源，目录来自本地解析且入库时就带章节）；
 *   · totalChapterNum > 0 不补（详情页带目录上架、或已经补过）；
 *   · origin 为空不补（没有书源就拉不到目录）。
 *
 * 复用 BookInfoViewModel.openBook() 的完整链路（读库 → 读本地目录 → 拉详情 → 拉目录），
 * 不另写一套规则解析；结束后重新读一行完整实体再 saveToc，避免 update 清掉其它字段。
 * 整个方法吞掉所有异常 —— 补目录是尽力而为，加书架的结果不受影响。
 */

import { ShelfTocPrefetcher } from './ShelfTocPrefetchRegistry';
import { BookRepository } from '../data/repository/BookRepository';
import { ChapterRepository } from '../data/repository/ChapterRepository';
import { BookSourceRepository } from '../data/repository/BookSourceRepository';
import { BookInfoViewModel } from '../viewmodel/BookInfoViewModel';
import { Book, BOOK_TYPE_LOCAL } from '../core/Book';
import { BookChapter } from '../core/BookChapter';

export class DefaultShelfTocPrefetcher implements ShelfTocPrefetcher {
  async prefetch(bookUrl: string): Promise<void> {
    if (bookUrl.length === 0) {
      return;
    }
    try {
      const bookRepo: BookRepository = BookRepository.fromProvider();
      const chapterRepo: ChapterRepository = ChapterRepository.fromProvider();
      const sourceRepo: BookSourceRepository = BookSourceRepository.fromProvider();

      const book: Book | null = await bookRepo.getBook(bookUrl);
      if (book === null) {
        return;
      }
      if ((book.type & BOOK_TYPE_LOCAL) > 0) {
        return;
      }
      if (book.totalChapterNum > 0) {
        return;
      }
      if (book.origin.length === 0) {
        return;
      }

      const vm: BookInfoViewModel = new BookInfoViewModel(bookRepo, chapterRepo, sourceRepo);
      const opened: boolean = await vm.openBook(bookUrl);
      if (!opened) {
        return;
      }
      const chapters: BookChapter[] = vm.getChapters();
      if (chapters.length === 0) {
        return;
      }

      // openBook 里 applyDraft 改的是 VM 持有的实体、且详情字段并未落库；
      // 重新读一行完整实体再 saveToc，避免 bookDao.update 把别的字段清空。
      const fresh: Book | null = await bookRepo.getBook(bookUrl);
      if (fresh === null) {
        return;
      }
      const saved: Book = await bookRepo.saveToc(fresh, chapters, bookUrl);
      // 新书第一次补目录时，saveToc 会把 lastCheckCount 记成「全量章数」
      // （newCount = chapters.length - 0），书架据此打「有更新」NEW 标记 ——
      // 刚上架的书不该算更新，归零；latestChapterTitle / 总章数保留。
      if (saved.lastCheckCount > 0) {
        saved.lastCheckCount = 0;
        await bookRepo.updateBook(saved);
      }
    } catch (raw) {
      console.warn('[ShelfTocPrefetch] 补目录异常: ' + `${raw}`);
    }
  }
}
