/**
 * 章节进度匹配 —— 换源 / 目录重建后把「读到第几章」搬到新目录上。
 *
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/help/book/BookHelp.kt
 *     → getDurChapter(oldDurChapterIndex, oldDurChapterName, newChapterList, oldChapterListSize)
 *     → getChapterNum() / getPureChapterName()
 *
 * 为什么必须重算：换源后新目录的章节序号和旧目录没有任何对应关系。
 * 旧实现把 durChapterIndex 原样搬到新书上，于是「读到第 800 章」在新源里
 * 可能指向第 800 章的另一本书段落 —— 用户一打开就跳到完全无关的剧情。
 *
 * 算法（与上游一致，四步）：
 *   ① 按「旧序号 / 旧总章数」比例估一个落点 durIndex；
 *   ② 以 [min(旧序号, durIndex) - 10, max(旧序号, durIndex) + 10] 为搜索窗口；
 *   ③ 窗口内比较归一化后的章节名（Jaccard 相似度），相似度 > 0.96 即认定同一章；
 *   ④ 名字对不上（改标题的源）时退回比「第 N 章」里的数字，数字相差 < 1 也算命中；
 *      两者都不成立就按比例估算值（钳到新目录范围内），至少不会跑出目录。
 *
 * 纯函数、无 IO，供 Node 断言直接调用。
 */

import { StringUtils } from './StringUtils';

/** 名字相似度达标线（与上游 `nameSim > 0.96` 一致） */
export const CHAPTER_NAME_SIMILAR: number = 0.96;

/** 搜索窗口半径（章）：上游取 ±10，容得下「卷首几章同名」的偏移 */
export const CHAPTER_MATCH_WINDOW: number = 10;

/** 「第N章 / 第N节 / 第N回 / 第N话 / 第N篇 / 第N集」里的数字 */
const CHAPTER_NUM_IN_TEXT: RegExp =
  /.*?第([\d零〇一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]+)[章节篇回集话]/;

/** 纯数字标题（`12、xxx` / `12. xxx` / `12,xxx`）里的数字 */
const CHAPTER_NUM_PREFIX: RegExp =
  /^(?:[\d零〇一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]+[,:、])*([\d零〇一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]+)(?:[,:、]|\.[^\d])/;

/** 空白（全角/半角都算） */
const CHAPTER_SPACE: RegExp = /\s/g;

export class ChapterMatch {

  /**
   * 章节名里的章节号；取不到返回 -1（与上游 getChapterNum 的 `-1` 口径一致）。
   * 先全角转半角、去空白，再依次试「第N章」与「N、」两种写法。
   */
  static chapterNumber(title: string): number {
    const text: string = StringUtils.fullToHalf(title === null || title === undefined ? '' : title)
      .replace(CHAPTER_SPACE, '');
    if (text.length === 0) {
      return -1;
    }
    const m1: RegExpMatchArray | null = text.match(CHAPTER_NUM_IN_TEXT);
    if (m1 !== null && m1.length > 1) {
      return StringUtils.stringToInt(m1[1]);
    }
    const m2: RegExpMatchArray | null = text.match(CHAPTER_NUM_PREFIX);
    if (m2 !== null && m2.length > 1) {
      return StringUtils.stringToInt(m2[1]);
    }
    return -1;
  }

  /**
   * 归一化章节名：去掉「第N章」「（求月票）」这类噪声，只留实质文字。
   * 直接复用 StringUtils.chapterNameKey —— 它已经在书签/目录合并里被验证过，
   * 不再另写一份规则（两份规则迟早会漂移）。
   */
  static pureChapterName(title: string): string {
    return StringUtils.chapterNameKey(title === null || title === undefined ? '' : title);
  }

  /**
   * Jaccard 相似度（去重字符集口径，对齐 commons-text 的 JaccardSimilarity）。
   * 中文标题字符少，按「不重复字符集合」比较比按二元组更稳：
   * 「第 3 章 风起」与「第三章 风起」归一后完全相同 → 1.0。
   */
  static jaccard(a: string, b: string): number {
    if (a.length === 0 || b.length === 0) {
      return 0;
    }
    const setA: Set<string> = new Set<string>(a.split(''));
    const setB: Set<string> = new Set<string>(b.split(''));
    let intersection: number = 0;
    setA.forEach((ch: string): void => {
      if (setB.has(ch)) {
        intersection++;
      }
    });
    const union: number = setA.size + setB.size - intersection;
    return union <= 0 ? 0 : intersection / union;
  }

  /**
   * 把旧目录的章节序号映射到新目录。
   *
   * @param oldIndex        旧 durChapterIndex（0 基）
   * @param oldTitle        旧 durChapterTitle（用来认章）
   * @param newTitles       新目录的章节标题（按序）
   * @param oldChapterCount 旧目录总章数（≤0 表示未知，此时不做比例估算）
   * @returns 新目录里的章节序号；新目录为空时原样返回旧序号（调用方自行钳制）
   */
  static matchIndex(oldIndex: number, oldTitle: string, newTitles: string[],
    oldChapterCount: number): number {
    const index: number = Math.trunc(oldIndex);
    if (!(index > 0)) {
      return 0;
    }
    const size: number = newTitles.length;
    if (size === 0) {
      return index;
    }
    const oldNum: number = ChapterMatch.chapterNumber(oldTitle);
    const oldName: string = ChapterMatch.pureChapterName(oldTitle);
    // 比例估算：旧序号在旧目录里的相对位置 → 新目录的对应位置。
    // ⚠ 上游写的是 `oldIndex * oldSize / newSize`（量纲反了：旧目录 100 章读到 50、
    // 新目录 20 章时会算出 250）。这里按「读到 50% → 新目录 50%」算，只影响
    // 兜底落点与搜索窗口的位置，命名的判定标准完全不变。
    const estimate: number = oldChapterCount > 0
      ? Math.floor(index * size / oldChapterCount)
      : index;
    const lo: number = Math.max(0, Math.min(index, estimate) - CHAPTER_MATCH_WINDOW);
    const hi: number = Math.min(size - 1, Math.max(index, estimate) + CHAPTER_MATCH_WINDOW);

    let nameSim: number = 0;
    let newIndex: number = Math.min(lo, size - 1);
    if (oldName.length > 0) {
      for (let i: number = lo; i <= hi; i++) {
        const sim: number = ChapterMatch.jaccard(oldName, ChapterMatch.pureChapterName(newTitles[i]));
        if (sim > nameSim) {
          nameSim = sim;
          newIndex = i;
        }
      }
    }
    let newNum: number = 0;
    if (nameSim < CHAPTER_NAME_SIMILAR && oldNum > 0) {
      for (let i: number = lo; i <= hi; i++) {
        const num: number = ChapterMatch.chapterNumber(newTitles[i]);
        if (num === oldNum) {
          newNum = num;
          newIndex = i;
          break;
        }
        if (Math.abs(num - oldNum) < Math.abs(newNum - oldNum)) {
          newNum = num;
          newIndex = i;
        }
      }
    }
    if (nameSim > CHAPTER_NAME_SIMILAR || Math.abs(newNum - oldNum) < 1) {
      return newIndex < 0 ? 0 : (newIndex > size - 1 ? size - 1 : newIndex);
    }
    // 名字和编号都对不上（目录被彻底重写）：退回比例估算值，并钳进新目录范围
    const fallback: number = estimate < 0 ? 0 : (estimate > size - 1 ? size - 1 : estimate);
    return fallback;
  }
}
