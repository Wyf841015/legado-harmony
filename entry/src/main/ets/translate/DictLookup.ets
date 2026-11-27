/**
 * 点词查词：取词 → 多字典并行查询 → 按优先级合并
 *
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/data/entities/DictRule.kt
 *     （sysDict/dictRule 的「urlRule 取词 + showRule 解析」模型 → core/DictRule.ets）
 *   · app/src/main/java/io/legado/app/data/repository/DictRuleRepository.kt
 *     （按 sortNumber 升序、只取 enabled 的规则 → sortRules()）
 *   · app/src/main/java/io/legado/app/model/analyzeRule/AnalyzeRule.kt 的 getString(showRule)
 *     （真正发请求 + 跑规则的部分在 translate/RuleDictQuery.ets，保持本文件纯逻辑）
 *
 * 差异：
 *   1. 上游「取词」靠 WebView 长按选中（系统的选区），这里必须自己从「点击位置 + 原文」
 *      算出一个词 —— 中英两套边界规则见 extractWord()/extractCandidates()。
 *   2. 上游一次只查一个字典（用户点菜单里的某一项）；这里**多字典并行**查完再按
 *      sortNumber 优先级合并，UI 可以一次展示全部来源。（任务要求）
 *   3. 网络/解析全部走注入的 DictQueryProvider：本文件零 IO、零 @kit 依赖，
 *      因此可以被 .compiler 完整类型检查，也能在 Node 里跑断言。
 *   4. 失败隔离：某个字典超时/报错不影响其他字典，错误信息进 DictResult.errors，
 *      条目照常返回（上游是整体 try/catch 后弹 toast，用户看不到其他字典的结果）。
 *
 * 不变式（测试断言）：
 *   · extractWord 返回的串一定是原文的子串（不许凭空造词），且必然包含点击位置的字符
 *   · 中文候选按长度降序、都不超过 4 字、都不跨标点；英文候选都不断在连字符中间
 *   · merge 后条目按 (sortNumber, dictName) 有序；同一来源的重复条目只留一条
 *   · 某个字典的条目不会被另一个字典的失败牵连（失败只写 errors）
 */

import { Semaphore } from '../net/Semaphore';
import { DictRule } from '../core/DictRule';

/* ══════════════════════════ 常量 ══════════════════════════ */

/** 中文滑窗最大词长（任务口径：1~4 字） */
export const DICT_MAX_CJK_WORD_LEN: number = 4;

/** 默认最多同时查几个字典 */
export const DICT_DEFAULT_CONCURRENCY: number = 4;

/** 默认最多保留多少个词条（UI 一屏放不下更多，少了也不影响查词） */
export const DICT_DEFAULT_MAX_ENTRIES: number = 20;

/** 单条词条最多保留几行释义 */
export const DICT_DEFAULT_MAX_DEFINITIONS: number = 8;

/** 词条 raw 片段最多截多少字符（调试/复制用，不是正文） */
export const DICT_MAX_RAW_CHARS: number = 400;

/** 能当「词头」的最长长度（超过这个长度的首行只当释义，不当词头） */
export const DICT_MAX_HEADWORD_CHARS: number = 24;

/** 最多同时查几个字典的硬上限 */
export const DICT_MAX_CONCURRENCY_LIMIT: number = 8;

/* ══════════════════════════ 字符判定 ══════════════════════════ */

function isHanCode(c: number): boolean {
  return (c >= 0x4e00 && c <= 0x9fff) || (c >= 0x3400 && c <= 0x4dbf) || (c >= 0xf900 && c <= 0xfaff);
}

function isKanaCode(c: number): boolean {
  return (c >= 0x3040 && c <= 0x309f) || (c >= 0x30a0 && c <= 0x30ff)
    || (c >= 0xff66 && c <= 0xff9d);
}

function isLatinCode(c: number): boolean {
  return (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a)
    || (c >= 0x00c0 && c <= 0x024f);
}

function isDigitCode(c: number): boolean {
  return c >= 0x30 && c <= 0x39;
}

/** 汉字 / 假名 / 々 / 〇 —— 「按字切词」的语言（日文词也要能查） */
export function isCjkWordChar(ch: string): boolean {
  if (ch.length !== 1) {
    return false;
  }
  const c: number = ch.charCodeAt(0);
  return isHanCode(c) || isKanaCode(c) || c === 0x3005 || c === 0x3007;
}

/** 拉丁字母 / 数字 / 撇号（"don't" 算一个词） */
export function isLatinWordChar(ch: string): boolean {
  if (ch.length !== 1) {
    return false;
  }
  const c: number = ch.charCodeAt(0);
  return isLatinCode(c) || isDigitCode(c) || c === 0x27 || c === 0x2019;
}

/** 能参与取词的字符（中英任意一种） */
export function isWordChar(ch: string): boolean {
  return isCjkWordChar(ch) || isLatinWordChar(ch);
}

function charAtSafe(text: string, index: number): string {
  if (index < 0 || index >= text.length) {
    return '';
  }
  return text.charAt(index);
}

/* ══════════════════════════ 词条 / 结果 ══════════════════════════ */

/** 一条词条（一个字典对某个词的一次回答） */
export class DictEntry {
  /** 词头（字典给出的词形；解析不出就用查询词） */
  word: string = '';
  /** 来源字典名（DictRule.name） */
  dictName: string = '';
  /** 来源优先级（DictRule.sortNumber，越小越优先） */
  priority: number = 0;
  /** 释义行 */
  definitions: string[] = [];
  /** 附加信息行（音标 / 词性 / 例句标签之类，解析不出就空） */
  extra: string = '';
  /** 原始响应片段（截断到 DICT_MAX_RAW_CHARS） */
  raw: string = '';

  constructor(word: string = '', dictName: string = '', priority: number = 0) {
    this.word = word;
    this.dictName = dictName;
    this.priority = priority;
  }

  /** 去重键：词头 + 全部释义（大小写与空白归一，避免「Apple / apple」算两条） */
  key(): string {
    let norm: string = (this.word + '|' + this.definitions.join('\u0001')).toLowerCase();
    norm = norm.replace(/\s+/g, ' ');
    return norm;
  }

  firstDefinition(): string {
    return this.definitions.length > 0 ? this.definitions[0] : '';
  }

  /** 所有释义拼成一串（UI 单行预览用） */
  definitionText(separator: string): string {
    return this.definitions.join(separator);
  }

  isEmpty(): boolean {
    return this.definitions.length === 0 && this.extra.length === 0;
  }

  describe(): string {
    return '[' + this.dictName + '] ' + this.word + ' → ' + this.definitionText(' / ');
  }
}

/** 一次查词的总结果（对应任务要求的 DictResult { word, entries, source }） */
export class DictResult {
  /** 查的词 */
  word: string = '';
  /** 合并后的词条（按优先级排列） */
  entries: DictEntry[] = [];
  /** 命中的字典名（按优先级，逗号分隔） */
  source: string = '';
  /** 滑窗候选词（含主词，长 → 短；UI 可让用户换词重查） */
  candidates: string[] = [];
  /** 各字典的失败信息（不影响 entries） */
  errors: string[] = [];

  constructor(word: string = '') {
    this.word = word;
  }

  isEmpty(): boolean {
    return this.entries.length === 0;
  }

  /** 命中的字典个数 */
  sourceCount(): number {
    return this.source.length === 0 ? 0 : this.source.split(',').length;
  }

  /** 某个字典贡献了几条 */
  countOf(dictName: string): number {
    let n: number = 0;
    for (let i = 0; i < this.entries.length; i++) {
      if (this.entries[i].dictName === dictName) {
        n++;
      }
    }
    return n;
  }

  describe(): string {
    return this.word + '：' + this.entries.length + ' 条 / ' + this.sourceCount() + ' 个来源';
  }
}

/** 取词结果（点击位置解析出来的词 + 候选） */
export class WordPick {
  /** 主词（最长候选） */
  word: string = '';
  /** 全部候选（含主词，长度降序） */
  candidates: string[] = [];
  /** 归一化后的点击位置（越界会被钳回来） */
  offset: number = 0;
  /** 取词依据：'cjk' / 'latin' / 'none' */
  kind: string = '';

  constructor(word: string = '', candidates: string[] = [], offset: number = 0, kind: string = '') {
    this.word = word;
    this.candidates = candidates;
    this.offset = offset;
    this.kind = kind;
  }

  isEmpty(): boolean {
    return this.word.length === 0;
  }

  describe(): string {
    return this.word + '(' + this.kind + ') ← ' + this.candidates.join(',');
  }
}

/* ══════════════════════════ 取词（纯函数） ══════════════════════════ */

/**
 * 点击位置的字符不是词字时，往左右各看一格找一个「用户其实想点」的字符。
 * 典型场景：点击光标落在词尾右侧（offset === 词尾），或点在标点上。
 * 只允许回退一格 —— 退多了会把「上一句的最后一个词」当成点击目标。
 */
function normalizeOffset(text: string, offset: number): number {
  if (text.length === 0) {
    return -1;
  }
  let pos: number = offset;
  if (pos < 0) {
    pos = 0;
  }
  if (pos >= text.length) {
    pos = text.length - 1;
  }
  if (isWordChar(charAtSafe(text, pos))) {
    return pos;
  }
  if (pos > 0 && isWordChar(charAtSafe(text, pos - 1))) {
    return pos - 1;
  }
  if (pos + 1 < text.length && isWordChar(charAtSafe(text, pos + 1))) {
    return pos + 1;
  }
  return -1;
}

/** 中文连续段（不含标点）的左右边界：返回 [start, end) */
function cjkRunBounds(text: string, offset: number): number[] {
  let start: number = offset;
  let end: number = offset + 1;
  while (start > 0 && isCjkWordChar(charAtSafe(text, start - 1))) {
    start--;
  }
  while (end < text.length && isCjkWordChar(charAtSafe(text, end))) {
    end++;
  }
  return [start, end];
}

/** 英文单词边界：空格 / 连字符 / 其他标点都算边界 */
function latinTokenBounds(text: string, offset: number): number[] {
  let start: number = offset;
  let end: number = offset + 1;
  while (start > 0 && isLatinWordChar(charAtSafe(text, start - 1))) {
    start--;
  }
  while (end < text.length && isLatinWordChar(charAtSafe(text, end))) {
    end++;
  }
  return [start, end];
}

/**
 * 从「原文 + 点击位置」提取候选词。
 *
 * 中文（含日文汉字/假名）：1~4 字滑窗。所有**包含点击位置**的 1~4 字连续窗口都进候选，
 * 长度从长到短、同长度下按起点从早到晚。主词 = 第一个（最长的那个）。
 * 这样「他的的确确」点第 3 个字 → 候选 ["的确确","的确","确"]，
 * 用户看到的默认是最长匹配，选不准还能往下选短词（UI 层用 candidates）。
 *
 * 英文：按空格 / 连字符 / 标点切 token；点在某一段上取那一段。
 * 如果这个词是 "well-known" 这种连写复合词的一部分，**额外的**整词候选排在后面
 * （主词仍是被点中的那一段，符合「按连字符边界」的字面要求，也不丢复合词的可能）。
 */
export function extractCandidates(text: string, offset: number): WordPick {
  const pick: WordPick = new WordPick('', [], 0, 'none');
  if (text === undefined || text === null || text.length === 0) {
    return pick;
  }
  const pos: number = normalizeOffset(text, offset);
  if (pos < 0) {
    return pick;
  }
  pick.offset = pos;
  const ch: string = charAtSafe(text, pos);

  if (isCjkWordChar(ch)) {
    pick.kind = 'cjk';
    const bounds: number[] = cjkRunBounds(text, pos);
    const runStart: number = bounds[0];
    const runEnd: number = bounds[1];
    const out: string[] = [];
    for (let len = DICT_MAX_CJK_WORD_LEN; len >= 1; len--) {
      if (len > runEnd - runStart) {
        continue;
      }
      // 所有包含 pos 的窗口：[s, s+len)，s 满足 s ≤ pos ≤ s+len-1
      let sMin: number = pos - len + 1;
      if (sMin < runStart) {
        sMin = runStart;
      }
      let sMax: number = pos;
      if (sMax > runEnd - len) {
        sMax = runEnd - len;
      }
      for (let s = sMin; s <= sMax; s++) {
        const word: string = text.substring(s, s + len);
        if (out.indexOf(word) < 0) {
          out.push(word);
        }
      }
    }
    pick.candidates = out;
    pick.word = out.length > 0 ? out[0] : '';
    return pick;
  }

  if (isLatinWordChar(ch)) {
    pick.kind = 'latin';
    const bounds: number[] = latinTokenBounds(text, pos);
    const token: string = text.substring(bounds[0], bounds[1]);
    const out: string[] = [];
    if (token.length > 0) {
      out.push(token);
    }
    // 连写复合词：向左右扩，遇到 '-' 且另一侧也是词字就把整串收进来
    let compStart: number = bounds[0];
    let compEnd: number = bounds[1];
    while (compStart >= 2 && charAtSafe(text, compStart - 1) === '-'
      && isLatinWordChar(charAtSafe(text, compStart - 2))) {
      compStart -= 2;
      while (compStart > 0 && isLatinWordChar(charAtSafe(text, compStart - 1))) {
        compStart--;
      }
    }
    while (compEnd + 1 < text.length && charAtSafe(text, compEnd) === '-'
      && isLatinWordChar(charAtSafe(text, compEnd + 1))) {
      compEnd += 2;
      while (compEnd < text.length && isLatinWordChar(charAtSafe(text, compEnd))) {
        compEnd++;
      }
    }
    if (compEnd > compStart) {
      const compound: string = text.substring(compStart, compEnd);
      if (compound !== token && out.indexOf(compound) < 0) {
        out.push(compound);
      }
    }
    pick.candidates = out;
    pick.word = out.length > 0 ? out[0] : '';
    return pick;
  }

  return pick;
}

/** 只要主词（extractCandidates 的便捷入口） */
export function extractWord(text: string, offset: number): string {
  return extractCandidates(text, offset).word;
}

/* ══════════════════════════ 查询接口 ══════════════════════════ */

/** 错误对象 → 可读文本（ArkTS 里 catch 到的 e 只能用 as 收窄，禁止 any） */
function errorMessage(e: ESObject): string {
  if (e === null || e === undefined) {
    return '未知错误';
  }
  const err: Error = e as Error;
  const msg: string = err.message;
  if (msg !== undefined && msg !== null && msg.length > 0) {
    return msg;
  }
  return '未知错误';
}

/**
 * 单个字典的查询入口。
 * 真实实现见 translate/RuleDictQuery.ets（HttpClient + AnalyzeUrl/AnalyzeRule）；
 * 测试实现直接返回固定词条 —— 本文件因此不依赖网络层。
 */
export interface DictQueryProvider {
  /**
   * 查一个词。
   * @returns 词条列表；查不到返回空数组（不是错误）
   * @throws 网络/解析失败必须 throw（失败信息会进 DictResult.errors，其他字典不受影响）
   */
  query(word: string, rule: DictRule): Promise<DictEntry[]>;
}

/** 查词配置 */
export class DictLookupConfig {
  /** 并发查几个字典 */
  concurrency: number = DICT_DEFAULT_CONCURRENCY;
  /** 最多保留多少词条 */
  maxEntries: number = DICT_DEFAULT_MAX_ENTRIES;
  /** 单条词条最多几行释义 */
  maxDefinitions: number = DICT_DEFAULT_MAX_DEFINITIONS;
  /** 最多用几个字典（余下按优先级截断） */
  maxDictionaries: number = 16;

  clone(): DictLookupConfig {
    const c: DictLookupConfig = new DictLookupConfig();
    c.concurrency = this.concurrency;
    c.maxEntries = this.maxEntries;
    c.maxDefinitions = this.maxDefinitions;
    c.maxDictionaries = this.maxDictionaries;
    return c;
  }

  effectiveConcurrency(): number {
    const n: number = Math.floor(this.concurrency);
    if (!(n > 0)) {
      return 1;
    }
    return n > DICT_MAX_CONCURRENCY_LIMIT ? DICT_MAX_CONCURRENCY_LIMIT : n;
  }

  effectiveMaxEntries(): number {
    const n: number = Math.floor(this.maxEntries);
    return n > 0 ? n : DICT_DEFAULT_MAX_ENTRIES;
  }

  effectiveMaxDefinitions(): number {
    const n: number = Math.floor(this.maxDefinitions);
    return n > 0 ? n : DICT_DEFAULT_MAX_DEFINITIONS;
  }
}

/* ══════════════════════════ 查词器 ══════════════════════════ */

/**
 * 点词查词器。
 *
 * 用法：
 *   const lookup = new DictLookup(new RuleDictQuery());
 *   const result = await lookup.lookupAt(paragraph, clickOffset, enabledRules);
 */
export class DictLookup {
  private provider: DictQueryProvider;
  private config: DictLookupConfig;

  constructor(provider: DictQueryProvider, config?: DictLookupConfig) {
    this.provider = provider;
    this.config = config === undefined ? new DictLookupConfig() : config;
  }

  getConfig(): DictLookupConfig {
    return this.config;
  }

  /** 只取词不查（UI 可以立刻把词显示出来，再等请求） */
  static extract(text: string, offset: number): WordPick {
    return extractCandidates(text, offset);
  }

  /** 从点击位置取词并查全部字典 */
  async lookupAt(text: string, offset: number, rules: DictRule[]): Promise<DictResult> {
    const pick: WordPick = extractCandidates(text, offset);
    if (pick.word.length === 0) {
      const empty: DictResult = new DictResult('');
      return empty;
    }
    const result: DictResult = await this.lookup(pick.word, rules);
    result.candidates = pick.candidates;
    return result;
  }

  /**
   * 查一个已知词。
   * 单字典失败只写 errors；所有字典都失败时 entries 为空但 errors 有内容。
   */
  async lookup(word: string, rules: DictRule[]): Promise<DictResult> {
    const result: DictResult = new DictResult(word);
    const sorted: DictRule[] = DictLookup.sortRules(rules);
    const cap: number = Math.floor(this.config.maxDictionaries) > 0
      ? Math.floor(this.config.maxDictionaries) : sorted.length;
    // 字典太多时按优先级截断：并行查 20 个字典只会让每个都更慢
    const usable: DictRule[] = sorted.length > cap ? sorted.slice(0, cap) : sorted;
    if (word.length === 0 || usable.length === 0) {
      return result;
    }
    const sem: Semaphore = new Semaphore(this.config.effectiveConcurrency());
    const groups: DictEntry[][] = [];
    for (let i = 0; i < usable.length; i++) {
      groups.push([]);
    }
    const failures: string[] = [];
    const tasks: Promise<void>[] = [];
    for (let i = 0; i < usable.length; i++) {
      const rule: DictRule = usable[i];
      const slot: number = i;
      const task: Promise<void> = sem.withPermit(async (): Promise<void> => {
        try {
          const entries: DictEntry[] = await this.provider.query(word, rule);
          if (entries !== undefined && entries !== null) {
            groups[slot] = DictLookup.normalizeEntries(entries, word, rule, this.config);
          }
        } catch (e) {
          failures.push(rule.name + '：' + errorMessage(e));
        }
      });
      tasks.push(task);
    }
    if (tasks.length > 0) {
      await Promise.all(tasks);
    }
    return DictLookup.merge(word, groups, failures, this.config);
  }

  /**
   * 规则排序：只留 enabled、按 sortNumber 升序。
   * 同序号时按名字的 UTF-16 码元序 —— 只为「顺序稳定可复现」，不追求中文拼音序
   * （拼音序要另接 StringUtils.cnCompare，查词列表本来也没这个要求）。
   * 上游 DAO 的 `WHERE enabled ORDER BY sortNumber` 是同一口径，只是没定义同序号顺序。
   * 截断（config.maxDictionaries）在 lookup() 里做 —— 本方法只负责「顺序」。
   */
  static sortRules(rules: DictRule[]): DictRule[] {
    const out: DictRule[] = [];
    if (rules === undefined || rules === null) {
      return out;
    }
    for (let i = 0; i < rules.length; i++) {
      const rule: DictRule = rules[i];
      if (rule !== undefined && rule !== null && rule.enabled && rule.name.length > 0) {
        out.push(rule);
      }
    }
    out.sort((a: DictRule, b: DictRule): number => {
      if (a.sortNumber !== b.sortNumber) {
        return a.sortNumber - b.sortNumber;
      }
      return a.name < b.name ? -1 : (a.name > b.name ? 1 : 0);
    });
    return out;
  }

  /**
   * 合并各字典结果（纯函数，可单独断言）。
   *
   * 顺序即优先级：groups 必须已按 sortRules 的顺序排好；合并时保持「先到先坐」，
   * 相同的 (词头 + 释义) 只留优先级最高的那条。条目总数封顶 config.maxEntries。
   *
   * @param groups 每个字典一组词条（与 sortRules 顺序一一对应）
   * @param failures 失败信息（原样进结果）
   */
  static merge(word: string, groups: DictEntry[][], failures: string[], config: DictLookupConfig): DictResult {
    const result: DictResult = new DictResult(word);
    const seen: Map<string, number> = new Map<string, number>();
    const sources: string[] = [];
    const maxEntries: number = config.effectiveMaxEntries();
    for (let g = 0; g < groups.length; g++) {
      const group: DictEntry[] = groups[g];
      for (let i = 0; i < group.length; i++) {
        if (result.entries.length >= maxEntries) {
          break;
        }
        const entry: DictEntry = group[i];
        if (entry.isEmpty()) {
          continue;
        }
        const key: string = entry.key();
        if (seen.has(key)) {
          continue;
        }
        seen.set(key, 1);
        result.entries.push(entry);
        if (sources.indexOf(entry.dictName) < 0) {
          sources.push(entry.dictName);
        }
      }
    }
    result.source = sources.join(',');
    result.errors = failures === undefined || failures === null ? [] : failures.slice(0);
    return result;
  }

  /**
   * 规整单个字典的返回：补词头 / 补来源 / 截断释义与 raw。
   * 字典没给词头时用查询词填（多数「整段响应体当结果」的字典就是这样）。
   */
  static normalizeEntries(entries: DictEntry[], word: string, rule: DictRule, config: DictLookupConfig): DictEntry[] {
    const out: DictEntry[] = [];
    const maxDefs: number = config.effectiveMaxDefinitions();
    for (let i = 0; i < entries.length; i++) {
      const src: DictEntry = entries[i];
      if (src === undefined || src === null) {
        continue;
      }
      const entry: DictEntry = new DictEntry(
        src.word.length > 0 ? src.word : word,
        src.dictName.length > 0 ? src.dictName : rule.name,
        src.priority !== 0 ? src.priority : rule.sortNumber
      );
      const defs: string[] = [];
      for (let d = 0; d < src.definitions.length && d < maxDefs; d++) {
        const line: string = src.definitions[d].trim();
        if (line.length > 0) {
          defs.push(line);
        }
      }
      entry.definitions = defs;
      entry.extra = src.extra;
      entry.raw = src.raw.length > DICT_MAX_RAW_CHARS ? src.raw.substring(0, DICT_MAX_RAW_CHARS) : src.raw;
      if (!entry.isEmpty()) {
        out.push(entry);
      }
    }
    return out;
  }

  /**
   * 把「整段响应体」解析成词条（纯函数）。
   *
   * 用于 showRule 为空的字典（DictRule.useBodyAsResult() === true，上游直接返回 body）：
   * 约定首行是词头（若它不超过 DICT_MAX_HEADWORD_CHARS 且不是释义格式），其余非空行是释义。
   * 纯文本字典（如"汉典"这类直接吐释义的）没有词头行，那就全当释义、词头交给调用方补。
   */
  static parseBodyEntries(dictName: string, priority: number, body: string): DictEntry[] {
    const out: DictEntry[] = [];
    if (body === undefined || body === null || body.trim().length === 0) {
      return out;
    }
    const lines: string[] = body.split('\n');
    const trimmed: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      const line: string = lines[i].trim();
      if (line.length > 0) {
        trimmed.push(line);
      }
    }
    if (trimmed.length === 0) {
      return out;
    }
    const entry: DictEntry = new DictEntry('', dictName, priority);
    entry.raw = body.length > DICT_MAX_RAW_CHARS ? body.substring(0, DICT_MAX_RAW_CHARS) : body;
    let from: number = 0;
    if (trimmed.length > 1 && trimmed[0].length <= DICT_MAX_HEADWORD_CHARS) {
      // 首行很短且不是「词性 + 释义」那种长句 → 当词头
      entry.word = trimmed[0];
      from = 1;
    }
    const defs: string[] = [];
    for (let i = from; i < trimmed.length && defs.length < DICT_DEFAULT_MAX_DEFINITIONS; i++) {
      defs.push(trimmed[i]);
    }
    entry.definitions = defs;
    if (!entry.isEmpty()) {
      out.push(entry);
    }
    return out;
  }
}
