/**
 * 页 ↔ 章内字符偏移的互转 —— 纯函数、零 UI 依赖，可 Node 直测。
 *
 * 为什么单独抽出来：
 *   分页结果 `pages` 是 `string[][]`（每页若干个正文片段），而朗读的
 *   `SpeechSegment.start/end` 是**章内字符偏移**。这两套坐标系之间的换算
 *   原来只有单向的 `pageIndexAtCharPos`（读到哪里 → 第几页），
 *   反向（第几页 → 从哪个字符开始读）是缺的 ——
 *   这正是「点朗读总是从章节开头开始」「手动翻页朗读不跟」的根因。
 *
 * 坐标系约定（与 ReaderPage.repaginate 一致）：
 *   正文 = 所有片段用 '\n' 连接；于是第 i 页第 j 段之后要跳过 1 个 '\n'。
 *   即每个片段对偏移的贡献是 `text.length + 1`。
 *
 * 两个方法互为逆运算（见 test/page_char_index_test.js 的往返断言）。
 */
export class PageCharIndex {
  /** 某页占据的字符长度（含片段间的 '\n'） */
  static pageLength(page: string[]): number {
    let len: number = 0;
    for (let i = 0; i < page.length; i++) {
      len += page[i].length + 1;
    }
    return len;
  }

  /** 第 page 页首行对应的章内字符偏移（越界会钳到首/末页） */
  static pageStartOffset(pages: string[][], page: number): number {
    if (pages.length === 0) {
      return 0;
    }
    const target: number = page < 0 ? 0 : (page > pages.length - 1 ? pages.length - 1 : page);
    let acc: number = 0;
    for (let i = 0; i < target; i++) {
      acc += PageCharIndex.pageLength(pages[i]);
    }
    return acc;
  }

  /** 章内字符偏移落在第几页（与 pageStartOffset 互逆） */
  static pageOfOffset(pages: string[][], offset: number): number {
    if (pages.length === 0) {
      return 0;
    }
    const pos: number = offset < 0 ? 0 : offset;
    let acc: number = 0;
    for (let i = 0; i < pages.length; i++) {
      const len: number = PageCharIndex.pageLength(pages[i]);
      if (pos < acc + len) {
        return i;
      }
      acc += len;
    }
    return pages.length - 1;
  }

  /** 本章总字符数（含片段间 '\n'），用作偏移上限 */
  static totalLength(pages: string[][]): number {
    let acc: number = 0;
    for (let i = 0; i < pages.length; i++) {
      acc += PageCharIndex.pageLength(pages[i]);
    }
    return acc;
  }
}
