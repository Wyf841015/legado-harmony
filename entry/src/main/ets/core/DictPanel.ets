/**
 * 查词面板的纯逻辑（阅读器选中文字 → 词典）。
 *
 * 上游：ui/dict/DictActivity.kt + DictLookup 的 UI 部分（GPL-3.0，legado）
 *
 * 为什么单独抽出来：DictLookup / RuleDictQuery 这条链 668 + 92 行**早就在仓库里**，
 * 但全工程零消费方 —— 读者选中一个字/词根本没法查。接入时有几处容易做错、
 * 且错了界面上看不出来：
 *   ① 选中范围要「左右扩展成完整词」：ArkUI 的选择回调给的是 selectionStart/End，
 *      用户手指压出来的范围经常只有半个词（英文只有 1~2 个字母）
 *   ② 没有启用任何字典时要明说（不是显示"没查到"），否则用户以为词错了
 *   ③ 释义行里混着 HTML 实体与多余空白，直接显示会露出 `&nbsp;`
 */
import { DictEntry, DictResult, WordPick, DictLookup } from '../translate/DictLookup';

/** 一条要显示的词条（已整理成 UI 可直接渲染的形状） */
export class DictEntryView {
  /** 来源字典名 */
  dictName: string = '';
  /** 词头 */
  word: string = '';
  /** 音标/词性等附加信息（可能为空） */
  extra: string = '';
  /** 释义行（已清洗，逐行显示） */
  lines: string[] = [];

  constructor(dictName: string, word: string, extra: string, lines: string[]) {
    this.dictName = dictName;
    this.word = word;
    this.extra = extra;
    this.lines = lines;
  }
}

/** 面板整体状态（页面据此决定显示什么） */
export class DictPanelState {
  /** 查的词 */
  word: string = '';
  /** 是否正在查 */
  loading: boolean = false;
  /** 词条 */
  entries: DictEntryView[] = [];
  /** 命中的字典名 */
  sourceNames: string[] = [];
  /** 各字典失败信息 */
  errors: string[] = [];
  /** 候选词（可点着换词重查） */
  candidates: string[] = [];
  /** 没配置/没启用字典时给这句，而不是显示"没查到" */
  noDictionary: boolean = false;

  constructor(word: string = '') {
    this.word = word;
  }

  /** 有没有内容可显示 */
  hasEntries(): boolean {
    return this.entries.length > 0;
  }

  /** 顶部摘要：「3 条 / 2 个来源」或「无结果」 */
  summary(): string {
    if (this.noDictionary) {
      return '还没有启用任何字典';
    }
    if (this.loading) {
      return '查询中…';
    }
    if (this.entries.length === 0) {
      return this.errors.length > 0 ? '全部字典查询失败' : '没有查到释义';
    }
    const srcCount: number = this.sourceNames.length;
    return `${this.entries.length} 条释义 / ${srcCount} 个来源`;
  }
}

/**
 * 清洗释义行：去 HTML 实体、压缩空白、丢空行。
 *
 * 字典规则抓回来的东西经常是 `<br>` 切出来的碎片，里面还带 `&nbsp;`；
 * 不洗的话面板里会出现一堆 `&nbsp;&nbsp;` 占位符。
 */
export function cleanDictLines(lines: string[]): string[] {
  const out: string[] = [];
  for (let i = 0; i < lines.length; i++) {
    let line: string = lines[i] === null || lines[i] === undefined ? '' : lines[i];
    line = line.replace(/(&nbsp;)+/g, ' ');
    line = line.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&');
    line = line.replace(/&quot;/g, '"').replace(/&#39;/g, '\'');
    line = line.replace(/[ \t\u00a0]+/g, ' ').trim();
    if (line.length > 0) {
      out.push(line);
    }
  }
  return out;
}

/** DictEntry → UI 视图 */
export function toEntryView(entry: DictEntry): DictEntryView {
  return new DictEntryView(
    entry.dictName,
    entry.word,
    cleanOneLine(entry.extra),
    cleanDictLines(entry.definitions)
  );
}

function cleanOneLine(text: string): string {
  const lines: string[] = cleanDictLines([text]);
  return lines.length > 0 ? lines[0] : '';
}

/**
 * 把 DictResult 转成面板状态。
 *
 * @param dictionaryCount 当前启用的字典数：为 0 时给「还没启用任何字典」，
 *        而不是让用户看到"没有查到释义"（后者会让人以为是词打错了）
 */
export function toPanelState(result: DictResult, dictionaryCount: number): DictPanelState {
  const state: DictPanelState = new DictPanelState(result.word);
  state.loading = false;
  state.candidates = result.candidates;
  state.errors = result.errors;
  if (dictionaryCount <= 0) {
    state.noDictionary = true;
    return state;
  }
  const views: DictEntryView[] = [];
  const names: string[] = [];
  for (let i = 0; i < result.entries.length; i++) {
    const entry: DictEntry = result.entries[i];
    if (entry.isEmpty()) {
      continue;
    }
    views.push(toEntryView(entry));
    if (names.indexOf(entry.dictName) < 0) {
      names.push(entry.dictName);
    }
  }
  state.entries = views;
  state.sourceNames = names;
  return state;
}

/**
 * 选中范围 → 要查的词。
 *
 * ArkUI 的 onTextSelectionChange 给的是字符下标；用户手指压出来的范围常常只有半个词
 * （英文 1~2 个字母），所以用 DictLookup 的滑窗取词把它扩展成完整词。
 *
 * @param paragraph 被选中的整段文本
 * @param start     选择起点（含）
 * @param end       选择终点（不含），可能等于 start（光标态）
 */
export function resolveWord(paragraph: string, start: number, end: number): WordPick {
  const text: string = paragraph === null || paragraph === undefined ? '' : paragraph;
  if (text.length === 0) {
    return emptyPick();
  }
  let from: number = Math.min(Math.max(Math.trunc(start), 0), text.length);
  let to: number = Math.min(Math.max(Math.trunc(end), 0), text.length);
  if (to < from) {
    const tmp: number = from;
    from = to;
    to = tmp;
  }
  const selected: string = text.substring(from, to).trim();
  // 从选择起点取词（DictLookup.extract 会左右扩展成完整词）
  const at: number = Math.min(from, text.length - 1);
  const picked: WordPick = DictLookup.extract(text, at);
  if (selected.length === 0) {
    // 光标态：直接用扩展结果
    return picked;
  }
  // 选中的东西**包含在**扩展词里，且扩展词更长 → 说明用户只圈了词的一部分
  // （英文手指压出来常常只有 1~2 个字母），这时该查完整词。
  // 反之（选中一句话、含空格、选中就是完整词）都保留用户选中的原文。
  const extended: string = picked.word;
  if (extended.length > selected.length && extended.indexOf(selected) >= 0) {
    return picked;
  }
  const pick: WordPick = new WordPick();
  pick.word = selected;
  pick.candidates = [selected];
  return pick;
}

function emptyPick(): WordPick {
  return new WordPick();
}
