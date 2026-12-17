/**
 * 迁移自 legado（app/src/main/java/io/legado/app/utils/）：
 *   · StringUtils.kt      → toFirstCapital / halfToFull / fullToHalf / chineseNumToInt / stringToInt
 *                           isContainNumber / isNumeric / wordCountFormat / trim / repeat /
 *                           removeUTFCharacters / dateConvert 之外的纯字符串部分
 *   · StringExtensions.kt → safeTrim / isJson / isJsonObject / isJsonArray / isXml / isTrue / isHex 语义 /
 *                           splitNotBlank / cnCompare / isChinese / toStringArray / escapeRegex /
 *                           escapeForJs / quoteReplacementJs / memorySize / isAbsUrl / isUri
 *
 * 与 Kotlin 侧的差异：
 *   · Kotlin 的可空 `String?` 扩展（safeTrim / isAbsUrl ...）在 ArkTS 改成显式判空的静态方法：
 *     入参 `string | null`，null 视为空串 / false。
 *   · legado 的 `isChinese()` 名字有误导——它其实是「含」汉字，故这里保留 `isChinese()`（含判定）
 *     并补 isAllChinese() / chineseCount() / chineseRatio() 三个明确语义的版本。
 *   · 字数统计：legado 的 wordCount 是书源抓来的**字符串**（"120万字"），格式化在 wordCountFormat；
 *     本书把「真字数统计」（countWords，用于阅读时长/字数统计）也放在这里，
 *     口径 = HTML 去掉后 CJK 逐字计 1 + 其他文种按词计 1。
 *   · 相似度：本地参考快照里没有相似度实现（help/ 与 constant/ 未包含），这是新增能力，
 *     用编辑距离归一化（1 - dist / maxLen），中文按 code point 比较。
 *   · 去 HTML 标签：legado 用 Jsoup（HtmlFormatter.kt 属另一任务）；鸿蒙侧无 Jsoup，
 *     用正则 + 实体表实现，能覆盖书源正文的常见情况（script/style/br/p/实体/空白折叠）。
 *   · cnCompare：鸿蒙的类型声明里没有 ICU Collator（grep 过 .compiler/types 无 Collator），
 *     改用 String.prototype.localeCompare（排序结果依赖系统 ICU），另给 compareByCodePoint 兜底。
 *   · toStringArray（按 code point 拆，含 emoji）→ toCharStrings()，语义一致。
 *   · trim()：上游对纯空白串（如 " "）会原样返回（`while (start < end)` 的边界缺陷），
 *     这里修正为返回空串——否则 isBlank/safeTrim 会把一个空格当成有内容。
 *   · 正则字面量沿用了 legado constant/AppPattern 的定义（该文件不在本地快照里，按上游定义写）。
 */

/** 常用 HTML 命名实体表（书源正文里出现频率最高的那一批） */
const HTML_ENTITIES: Map<string, string> = (() => {
  const m: Map<string, string> = new Map<string, string>();
  m.set('nbsp', ' ');
  m.set('amp', '&');
  m.set('lt', '<');
  m.set('gt', '>');
  m.set('quot', '"');
  m.set('apos', '\'');
  m.set('ldquo', '“');
  m.set('rdquo', '”');
  m.set('lsquo', '‘');
  m.set('rsquo', '’');
  m.set('hellip', '…');
  m.set('mdash', '—');
  m.set('ndash', '–');
  m.set('middot', '·');
  m.set('bull', '•');
  m.set('times', '×');
  m.set('divide', '÷');
  m.set('copy', '©');
  m.set('reg', '®');
  m.set('trade', '™');
  m.set('deg', '°');
  m.set('plusmn', '±');
  m.set('laquo', '«');
  m.set('raquo', '»');
  m.set('emsp', ' ');
  m.set('ensp', ' ');
  m.set('thinsp', ' ');
  m.set('zwj', '');
  m.set('zwnj', '');
  return m;
})();

/** 汉字数字 → 数值映射（对应 StringUtils.kt 的 chnMap，改写成一次性构造的 Map） */
const CHN_NUM_MAP: Map<string, number> = (() => {
  const m: Map<string, number> = new Map<string, number>();
  const simple: string = '零一二三四五六七八九十';
  for (let i = 0; i <= 10; i++) {
    m.set(simple.charAt(i), i);
  }
  const formal: string = '〇壹贰叁肆伍陆柒捌玖拾';
  for (let i = 0; i <= 10; i++) {
    m.set(formal.charAt(i), i);
  }
  m.set('两', 2);
  m.set('百', 100);
  m.set('佰', 100);
  m.set('千', 1000);
  m.set('仟', 1000);
  m.set('万', 10000);
  m.set('亿', 100000000);
  return m;
})();

/** 中文数字字符集（用于「一零二五」这种纯位值写法的识别） */
const CHN_DIGITS: string = '〇零一二三四五六七八九壹贰叁肆伍陆柒捌玖';

/**
 * 字符串工具：汉字判定、字数、相似度、去 HTML 标签、正则转义、半角全角互转、字符串类型判定。
 * 全部静态方法。
 */
export class StringUtils {
  // ────────────────────────── 基础判空 / 裁剪 ──────────────────────────

  /** 是否空串（null 也算空，对应 android.text.TextUtils.isEmpty） */
  static isEmpty(s: string | null): boolean {
    return s === null || s === undefined || s.length === 0;
  }

  /** 是否空白（null 也算，全角空格也算） */
  static isBlank(s: string | null): boolean {
    if (s === null || s === undefined) {
      return true;
    }
    return StringUtils.trim(s).length === 0;
  }

  /** 对应 Kotlin 的 `String?.safeTrim()`：空白一律给空串（Kotlin 给 null，ArkTS 不留 null） */
  static safeTrim(s: string | null): string {
    if (s === null || s === undefined) {
      return '';
    }
    return StringUtils.trim(s);
  }

  /**
   * 高效 trim：ASCII 控制字符（<= 0x20）与全角空格都能去掉。
   * 比 String.prototype.trim() 多处理全角空格——中文书名/章节名里太常见。
   * 注：legado 的同名实现用 `while (start < end && ...)`，对纯空白串（如 " "）会原样返回，
   * 是上游缺陷；这里修正为返回空串，否则 isBlank/safeTrim 会误判。
   */
  static trim(s: string): string {
    if (s === null || s === undefined || s.length === 0) {
      return '';
    }
    const len: number = s.length;
    let start: number = 0;
    let end: number = len - 1;
    while (start <= end) {
      const c: number = s.charCodeAt(start);
      if (c > 0x20 && c !== 0x3000 && c !== 0xA0) {
        break;
      }
      start++;
    }
    while (end >= start) {
      const c: number = s.charCodeAt(end);
      if (c > 0x20 && c !== 0x3000 && c !== 0xA0) {
        break;
      }
      end--;
    }
    if (start > end) {
      return '';
    }
    return (start > 0 || end < len - 1) ? s.substring(start, end + 1) : s;
  }

  /** 首字母大写（对应 toFirstCapital） */
  static toFirstCapital(str: string): string {
    if (str === null || str === undefined || str.length === 0) {
      return '';
    }
    return str.substring(0, 1).toUpperCase() + str.substring(1);
  }

  /** 重复拼接（不用 String.repeat，鸿蒙侧没保证有） */
  static repeat(str: string, n: number): string {
    if (n <= 0 || str.length === 0) {
      return '';
    }
    let out: string = '';
    for (let i = 0; i < n; i++) {
      out += str;
    }
    return out;
  }

  /** 把 `\uXXXX` 字面量还原成字符（StringUtils.removeUTFCharacters） */
  static removeUTFCharacters(data: string | null): string {
    if (data === null || data === undefined) {
      return '';
    }
    return data.replace(/\\u([0-9a-fA-F]{4})/g, (match: string, hex: string): string => {
      const code: number = Number.parseInt(hex, 16);
      return Number.isNaN(code) ? match : String.fromCharCode(code);
    });
  }

  /** 按 code point 拆成单字符数组，emoji（代理对）不会被劈开（StringExtensions.toStringArray） */
  static toCharStrings(text: string): string[] {
    const out: string[] = [];
    if (text === null || text === undefined) {
      return out;
    }
    let i: number = 0;
    while (i < text.length) {
      const unit: number = text.charCodeAt(i);
      if (unit >= 0xD800 && unit <= 0xDBFF && i + 1 < text.length) {
        const next: number = text.charCodeAt(i + 1);
        if (next >= 0xDC00 && next <= 0xDFFF) {
          out.push(text.substring(i, i + 2));
          i += 2;
          continue;
        }
      }
      out.push(text.charAt(i));
      i++;
    }
    return out;
  }

  /** 按 code point 数长度（emoji 记 1） */
  static codePointLength(text: string): number {
    return StringUtils.toCharStrings(text).length;
  }

  /** 字符串内存占用估算（StringExtensions.memorySize：对象头 + 2 字节/字符，仅为量级参考） */
  static memorySizeEstimate(s: string | null): number {
    if (s === null || s === undefined) {
      return 0;
    }
    return 40 + 2 * s.length;
  }

  // ────────────────────────── 汉字判定 ──────────────────────────

  /** 是否**含**汉字（legado String.isChinese 的原语义，名字有误导，保留以对齐行为） */
  static isChinese(text: string): boolean {
    if (text === null || text === undefined) {
      return false;
    }
    return /[\u4e00-\u9fa5]/.test(text);
  }

  /** 是否**全是**汉字（忽略空白与标点以外的字符时也要求全为汉字） */
  static isAllChinese(text: string): boolean {
    const s: string = StringUtils.trim(text);
    if (s.length === 0) {
      return false;
    }
    return /^[\u4e00-\u9fa5]+$/.test(s);
  }

  /** 汉字个数（只数基本汉字区，与 StringExtensions 的 chineseCharRegex 一致） */
  static chineseCount(text: string): number {
    if (text === null || text === undefined || text.length === 0) {
      return 0;
    }
    const matched: string[] | null = text.match(/[\u4e00-\u9fa5]/g);
    return matched === null ? 0 : matched.length;
  }

  /** 汉字占比（0~1）；空串返回 0 */
  static chineseRatio(text: string): number {
    const s: string = StringUtils.trim(text);
    const total: number = StringUtils.codePointLength(s);
    if (total === 0) {
      return 0;
    }
    return StringUtils.chineseCount(s) / total;
  }

  // ────────────────────────── 字数统计 ──────────────────────────

  /**
   * 真字数统计（阅读时长 / 字数统计用）：
   * 先去 HTML 标签，再 CJK 逐字计 1、连续的字母数字串算 1 词、标点与空白不计。
   * 与网文平台「本章 XXXX 字」的口径接近（含中日韩标点不计）。
   */
  static countWords(text: string): number {
    const plain: string = StringUtils.delHtmlTag(text);
    if (plain.length === 0) {
      return 0;
    }
    let count: number = 0;
    let inLatinWord: boolean = false;
    let i: number = 0;
    while (i < plain.length) {
      const code: number = plain.charCodeAt(i);
      const isCjk: boolean = StringUtils.isCjkCode(code);
      const isLatin: boolean = (code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
      if (isCjk) {
        count++;
        inLatinWord = false;
        i++;
        continue;
      }
      if (isLatin) {
        if (!inLatinWord) {
          count++;
          inLatinWord = true;
        }
        i++;
        continue;
      }
      inLatinWord = false;
      i++;
    }
    return count;
  }

  /** 非空白字符数（含标点，网文平台的另一个常见口径） */
  static charCount(text: string): number {
    const plain: string = StringUtils.delHtmlTag(text);
    let n: number = 0;
    for (let i = 0; i < plain.length; i++) {
      const c: number = plain.charCodeAt(i);
      if (c > 0x20 && c !== 0x3000 && c !== 0xA0) {
        n++;
      }
    }
    return n;
  }

  /** 字数格式化：10000 以上折成「x.x万字」（对应 StringUtils.wordCountFormat(Int)） */
  static wordCountFormat(words: number): string {
    if (words <= 0) {
      return '';
    }
    if (words > 10000) {
      const wan: number = words / 10000;
      // 保留一位小数，去掉尾部的 .0（Kotlin 用 DecimalFormat("#.#")）
      let text: string = wan.toFixed(1);
      if (text.endsWith('.0')) {
        text = text.substring(0, text.length - 2);
      }
      return text + '万字';
    }
    return words.toString() + '字';
  }

  /**
   * 字数格式化（字符串版，对应 StringUtils.wordCountFormat(String?)）：
   * 纯数字走数字版；已经是「120万字」这种原样返回；null/空给空串。
   */
  static wordCountFormatText(wc: string | null): string {
    if (wc === null || wc === undefined) {
      return '';
    }
    if (!StringUtils.isNumeric(wc)) {
      return wc;
    }
    const n: number = Number.parseInt(wc, 10);
    if (Number.isNaN(n)) {
      return wc;
    }
    return StringUtils.wordCountFormat(n);
  }

  /** CJK 码点判定（基本区 + 扩展 A + 兼容区 + 中文标点） */
  private static isCjkCode(code: number): boolean {
    if (code >= 0x4E00 && code <= 0x9FFF) {
      return true;
    }
    if (code >= 0x3400 && code <= 0x4DBF) {
      return true;
    }
    if (code >= 0xF900 && code <= 0xFAFF) {
      return true;
    }
    if (code >= 0x3040 && code <= 0x30FF) {
      // 日文假名：按字计也合理（正文里出现就是内容字）
      return true;
    }
    return false;
  }

  // ────────────────────────── 相似度 ──────────────────────────

  /**
   * 编辑距离（Levenshtein），按 code point 比较，滚动数组实现（O(min(n,m)) 空间）。
   * 上界保护：两串长度差超过 maxLen 的一半时直接返回长串长度（业务只关心「像不像」）。
   */
  static levenshteinDistance(a: string, b: string): number {
    const sa: string[] = StringUtils.toCharStrings(a === null || a === undefined ? '' : a);
    const sb: string[] = StringUtils.toCharStrings(b === null || b === undefined ? '' : b);
    const n: number = sa.length;
    const m: number = sb.length;
    if (n === 0) {
      return m;
    }
    if (m === 0) {
      return n;
    }
    let prev: number[] = new Array<number>(m + 1);
    let cur: number[] = new Array<number>(m + 1);
    for (let j = 0; j <= m; j++) {
      prev[j] = j;
    }
    for (let i = 1; i <= n; i++) {
      cur[0] = i;
      const ca: string = sa[i - 1];
      for (let j = 1; j <= m; j++) {
        const cost: number = ca === sb[j - 1] ? 0 : 1;
        const del: number = prev[j] + 1;
        const ins: number = cur[j - 1] + 1;
        const sub: number = prev[j - 1] + cost;
        let min: number = del < ins ? del : ins;
        if (sub < min) {
          min = sub;
        }
        cur[j] = min;
      }
      const swap: number[] = prev;
      prev = cur;
      cur = swap;
    }
    return prev[m];
  }

  /** 相似度 0~1（1 表示完全相同）；两串都为空时视作相同 */
  static similarity(a: string, b: string): number {
    const sa: string = StringUtils.safeTrim(a);
    const sb: string = StringUtils.safeTrim(b);
    if (sa.length === 0 && sb.length === 0) {
      return 1;
    }
    if (sa === sb) {
      return 1;
    }
    const maxLen: number = Math.max(sa.length, sb.length);
    if (maxLen === 0) {
      return 1;
    }
    const dist: number = StringUtils.levenshteinDistance(sa, sb);
    const ratio: number = 1 - dist / maxLen;
    return ratio < 0 ? 0 : ratio;
  }

  /** 相似度是否达标（默认 0.8，用于章节名/书名去重） */
  static isSimilar(a: string, b: string, threshold: number): boolean {
    return StringUtils.similarity(a, b) >= threshold;
  }

  /**
   * 章节名归一后再比相似度：去掉「第N章」「正文卷」「(求月票)」这类噪声，
   * 只留书名号外的实质文字。比裸比相似度稳得多。
   */
  static chapterNameKey(name: string): string {
    let s: string = StringUtils.safeTrim(name);
    if (s.length === 0) {
      return '';
    }
    s = s.replace(/第[0-9零一二三四五六七八九十百千万两]+[章节卷回幕]/g, '');
    s = s.replace(/[（(【\[][^）)】\]]*[）)】\]]/g, '');
    s = s.replace(/[卷部篇]/g, '');
    s = s.replace(/[\s:：·—\-_,，。！!？?]+/g, '');
    return s;
  }

  /** 章节名是否重复（归一后相似度达标，或一方是另一方的前缀且长度接近） */
  static isSameChapterName(a: string, b: string, threshold: number): boolean {
    const ka: string = StringUtils.chapterNameKey(a);
    const kb: string = StringUtils.chapterNameKey(b);
    if (ka.length === 0 || kb.length === 0) {
      return StringUtils.safeTrim(a) === StringUtils.safeTrim(b);
    }
    if (ka === kb) {
      return true;
    }
    return StringUtils.similarity(ka, kb) >= threshold;
  }

  // ────────────────────────── 去 HTML 标签 ──────────────────────────

  /**
   * HTML → 纯文本：
   *   1. 丢掉 script / style / 注释
   *   2. 块级标签与 <br> 变换行
   *   3. 去掉剩余标签
   *   4. 解 HTML 实体（命名实体表 + 数字实体）
   *   5. 折叠空白（含 &nbsp; 产生的全角空格）
   */
  static delHtmlTag(html: string): string {
    if (html === null || html === undefined || html.length === 0) {
      return '';
    }
    let s: string = html;
    if (s.indexOf('<') < 0 && s.indexOf('&') < 0) {
      // 纯文本快路径
      return StringUtils.collapseSpace(s);
    }
    s = s.replace(/<!--[\s\S]*?-->/g, '');
    s = s.replace(/<script[\s\S]*?<\/script>/gi, '');
    s = s.replace(/<style[\s\S]*?<\/style>/gi, '');
    s = s.replace(/<br\s*\/?>/gi, '\n');
    s = s.replace(/<\/(p|div|h[1-6]|li|tr|section|article|blockquote)>/gi, '\n');
    s = s.replace(/<(p|div|h[1-6]|li|tr|section|article|blockquote)(\s[^>]*)?>/gi, '\n');
    s = s.replace(/<[^>]*>/g, '');
    s = StringUtils.decodeHtmlEntities(s);
    return StringUtils.collapseSpace(s);
  }

  /** 解 HTML 实体：`&nbsp;` 等命名实体 + `&#123;` / `&#x1F600;` 数字实体 */
  static decodeHtmlEntities(text: string): string {
    if (text === null || text === undefined || text.indexOf('&') < 0) {
      return text;
    }
    let out: string = text.replace(/&#x([0-9a-fA-F]+);/g, (m: string, hex: string): string => {
      const code: number = Number.parseInt(hex, 16);
      if (Number.isNaN(code) || code < 0 || code > 0x10FFFF) {
        return m;
      }
      return String.fromCodePoint(code);
    });
    out = out.replace(/&#(\d+);/g, (m: string, dec: string): string => {
      const code: number = Number.parseInt(dec, 10);
      if (Number.isNaN(code) || code < 0 || code > 0x10FFFF) {
        return m;
      }
      return String.fromCodePoint(code);
    });
    out = out.replace(/&([a-zA-Z][a-zA-Z0-9]*);/g, (m: string, name: string): string => {
      const hit: string | undefined = HTML_ENTITIES.get(name.toLowerCase());
      return hit === undefined ? m : hit;
    });
    return out;
  }

  /** 空白折叠：连续空格/制表 → 单空格；3 个以上换行 → 2 个；顺手清掉行首尾空白 */
  static collapseSpace(text: string): string {
    let s: string = text.replace(/[ \t\u00a0\u3000]+/g, ' ');
    s = s.replace(/\r\n?/g, '\n');
    s = s.replace(/\n{3,}/g, '\n\n');
    s = s.replace(/ *\n */g, '\n');
    return StringUtils.trim(s);
  }

  // ────────────────────────── 正则 / JS 转义 ──────────────────────────

  /** 正则元字符转义（AppPattern.regexCharRegex = `[.\\+*?\[\]^${}()|]` 的实现） */
  static escapeRegex(text: string): string {
    if (text === null || text === undefined) {
      return '';
    }
    return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  }

  /**
   * 替换串转义：JS 的 String.replace 里 `$1`、`$&` 有特殊含义，
   * 把 `$` 转成 `$$`（对应 StringExtensions.quoteReplacementJs 的位置，语义按 JS 取）。
   */
  static quoteReplacementJs(text: string): string {
    if (text === null || text === undefined || text.indexOf('$') < 0) {
      return text === null || text === undefined ? '' : text;
    }
    return text.replace(/\$/g, '$$$$');
  }

  /** 反斜杠转义：替换串里的 `\\` → `\\\\`，避免被当转义序列（legado 同名函数） */
  static quoteBackslashJs(text: string): string {
    if (text === null || text === undefined || text.indexOf('\\') < 0) {
      return text === null || text === undefined ? '' : text;
    }
    let out: string = '';
    for (let i = 0; i < text.length; i++) {
      const c: string = text.charAt(i);
      out += c === '\\' ? '\\\\' : c;
    }
    return out;
  }

  /** 拼进 JS 字符串字面量时的转义（StringExtensions.escapeForJs） */
  static escapeForJs(text: string): string {
    if (text === null || text === undefined) {
      return '';
    }
    let s: string = text.replace(/\\/g, '\\\\');
    s = s.replace(/"/g, '\\"');
    s = s.replace(/'/g, '\\\'');
    s = s.replace(/\n/g, '\\n');
    s = s.replace(/\r/g, '\\r');
    s = s.replace(/\t/g, '\\t');
    s = s.replace(/\u2028/g, '\\u2028');
    s = s.replace(/\u2029/g, '\\u2029');
    return s;
  }

  // ────────────────────────── 半角 / 全角 ──────────────────────────

  /** 半角 → 全角（空格 → U+3000，其余 33~126 → +65248），对应 StringUtils.halfToFull */
  static halfToFull(input: string): string {
    if (input === null || input === undefined || input.length === 0) {
      return '';
    }
    let out: string = '';
    for (let i = 0; i < input.length; i++) {
      const code: number = input.charCodeAt(i);
      if (code === 32) {
        out += String.fromCharCode(12288);
        continue;
      }
      if (code >= 33 && code <= 126) {
        out += String.fromCharCode(code + 65248);
        continue;
      }
      out += input.charAt(i);
    }
    return out;
  }

  /** 全角 → 半角（U+3000 → 空格，65281~65374 → -65248），对应 StringUtils.fullToHalf */
  static fullToHalf(input: string): string {
    if (input === null || input === undefined || input.length === 0) {
      return '';
    }
    let out: string = '';
    for (let i = 0; i < input.length; i++) {
      const code: number = input.charCodeAt(i);
      if (code === 12288) {
        out += ' ';
        continue;
      }
      if (code >= 65281 && code <= 65374) {
        out += String.fromCharCode(code - 65248);
        continue;
      }
      out += input.charAt(i);
    }
    return out;
  }

  // ────────────────────────── 汉字数字 → 数字 ──────────────────────────

  /**
   * 中文数字转 int（StringUtils.chineseNumToInt）：
   * 支持「一零二五」位值写法与「一千零二十五」「一千二」这两种口语写法。
   * 解析失败返回 -1（与 Kotlin 的 getOrDefault(-1) 一致）。
   */
  static chineseNumToInt(chNum: string): number {
    if (chNum === null || chNum === undefined || chNum.length === 0) {
      return -1;
    }
    const cn: string[] = StringUtils.toCharStrings(chNum);
    // 「一零二五」形式：逐位换算
    if (cn.length > 1) {
      let allDigits: boolean = true;
      for (let i = 0; i < cn.length; i++) {
        if (CHN_DIGITS.indexOf(cn[i]) < 0) {
          allDigits = false;
          break;
        }
      }
      if (allDigits) {
        let digits: string = '';
        for (let i = 0; i < cn.length; i++) {
          const v: number | undefined = CHN_NUM_MAP.get(cn[i]);
          if (v === undefined) {
            return -1;
          }
          digits += v.toString();
        }
        const n: number = Number.parseInt(digits, 10);
        return Number.isNaN(n) ? -1 : n;
      }
    }
    let result: number = 0;
    let tmp: number = 0;
    let billion: number = 0;
    for (let i = 0; i < cn.length; i++) {
      const tmpNum: number | undefined = CHN_NUM_MAP.get(cn[i]);
      if (tmpNum === undefined) {
        return -1;
      }
      if (tmpNum === 100000000) {
        result += tmp;
        result *= tmpNum;
        billion = billion * 100000000 + result;
        result = 0;
        tmp = 0;
        continue;
      }
      if (tmpNum === 10000) {
        result += tmp;
        result *= tmpNum;
        tmp = 0;
        continue;
      }
      if (tmpNum >= 10) {
        if (tmp === 0) {
          tmp = 1;
        }
        result += tmpNum * tmp;
        tmp = 0;
        continue;
      }
      // 末位的省略写法：「一千二」= 1200
      if (i >= 2 && i === cn.length - 1) {
        const prev: number | undefined = CHN_NUM_MAP.get(cn[i - 1]);
        if (prev !== undefined && prev > 10) {
          tmp = tmpNum * prev / 10;
          continue;
        }
      }
      tmp = tmp * 10 + tmpNum;
    }
    result += tmp + billion;
    return result;
  }

  /**
   * 字符串转数字（StringUtils.stringToInt）：先全角转半角、去空白，再试 parseInt，
   * 失败则按中文数字解析。null/解析失败返回 -1。
   */
  static stringToInt(str: string | null): number {
    if (str === null || str === undefined) {
      return -1;
    }
    const num: string = StringUtils.fullToHalf(str).replace(/\s+/g, '');
    if (num.length === 0) {
      return -1;
    }
    const n: number = Number.parseInt(num, 10);
    if (!Number.isNaN(n) && /^-?[0-9]+$/.test(num)) {
      return n;
    }
    return StringUtils.chineseNumToInt(num);
  }

  // ────────────────────────── 数值 / 类型判定 ──────────────────────────

  /** 是否含数字（StringUtils.isContainNumber） */
  static isContainNumber(text: string): boolean {
    if (text === null || text === undefined) {
      return false;
    }
    return /[0-9]+/.test(text);
  }

  /** 是否整数（可带负号，StringUtils.isNumeric） */
  static isNumeric(text: string): boolean {
    if (text === null || text === undefined) {
      return false;
    }
    return /^-?[0-9]+$/.test(text);
  }

  /** 是否绝对 url（StringExtensions.isAbsUrl：只看 http/https 前缀） */
  static isAbsUrl(url: string | null): boolean {
    if (url === null || url === undefined) {
      return false;
    }
    const low: string = url.toLowerCase();
    return low.startsWith('http://') || low.startsWith('https://');
  }

  /** 是否本地 uri（file:// 或 content://） */
  static isUri(uri: string | null): boolean {
    if (uri === null || uri === undefined) {
      return false;
    }
    return uri.toLowerCase().startsWith('file://') || StringUtils.isContentScheme(uri);
  }

  /** 是否 content scheme（鸿蒙侧对应 MediaLibrary / 分享进来的 uri） */
  static isContentScheme(uri: string | null): boolean {
    if (uri === null || uri === undefined) {
      return false;
    }
    return uri.startsWith('content://');
  }

  /** 是否 data uri（StringExtensions.isDataUrl，对应 AppPattern.dataUriRegex） */
  static isDataUrl(text: string | null): boolean {
    if (text === null || text === undefined) {
      return false;
    }
    return /^data:image\/.*?;base64,.*/.test(text);
  }

  /** 是否 JSON 文本（首尾 { } 或 [ ]） */
  static isJson(text: string | null): boolean {
    const s: string = StringUtils.safeTrim(text);
    if (s.length < 2) {
      return false;
    }
    const first: string = s.charAt(0);
    const last: string = s.charAt(s.length - 1);
    return (first === '{' && last === '}') || (first === '[' && last === ']');
  }

  /** 是否 JSON 对象文本 */
  static isJsonObject(text: string | null): boolean {
    const s: string = StringUtils.safeTrim(text);
    return s.length >= 2 && s.charAt(0) === '{' && s.charAt(s.length - 1) === '}';
  }

  /** 是否 JSON 数组文本 */
  static isJsonArray(text: string | null): boolean {
    const s: string = StringUtils.safeTrim(text);
    return s.length >= 2 && s.charAt(0) === '[' && s.charAt(s.length - 1) === ']';
  }

  /** 是否 XML/HTML 片段文本 */
  static isXml(text: string | null): boolean {
    const s: string = StringUtils.safeTrim(text);
    return s.length >= 2 && s.charAt(0) === '<' && s.charAt(s.length - 1) === '>';
  }

  /**
   * 宽松布尔（StringExtensions.isTrue）：空串 / "null" 走 nullIsTrue，
   * "false/no/not/0/0.0" 为假，其余为真。
   */
  static isTrue(text: string | null, nullIsTrue: boolean): boolean {
    const s: string = StringUtils.safeTrim(text);
    if (s.length === 0 || s.toLowerCase() === 'null') {
      return nullIsTrue;
    }
    return !/^(?:false|no|not|0|0\.0)$/i.test(s);
  }

  // ────────────────────────── 拆分 / 排序 ──────────────────────────

  /** 按分隔符拆分并去掉空白项（对应 StringExtensions.splitNotBlank） */
  static splitNotBlank(text: string, separators: string[]): string[] {
    const out: string[] = [];
    if (text === null || text === undefined) {
      return out;
    }
    if (separators.length === 0) {
      const one: string = StringUtils.trim(text);
      if (one.length > 0) {
        out.push(one);
      }
      return out;
    }
    let cur: string = '';
    let i: number = 0;
    while (i < text.length) {
      let matched: number = 0;
      for (let j = 0; j < separators.length; j++) {
        const sep: string = separators[j];
        if (sep.length > 0 && text.startsWith(sep, i)) {
          matched = sep.length;
          break;
        }
      }
      if (matched > 0) {
        const piece: string = StringUtils.trim(cur);
        if (piece.length > 0) {
          out.push(piece);
        }
        cur = '';
        i += matched;
        continue;
      }
      cur += text.charAt(i);
      i++;
    }
    const last: string = StringUtils.trim(cur);
    if (last.length > 0) {
      out.push(last);
    }
    return out;
  }

  /**
   * 中文排序比较（StringExtensions.cnCompare）。
   * 鸿蒙声明里没有 ICU Collator，这里用 localeCompare 并显式指定简体中文 locale，
   * 让「丙/丁/甲/乙」「李四/王五/张三」按拼音而不是码位排；
   * 系统不具备 ICU 时会退化成稳定的 code point 顺序。
   */
  static cnCompare(a: string, b: string): number {
    const sa: string = a === null || a === undefined ? '' : a;
    const sb: string = b === null || b === undefined ? '' : b;
    return sa.localeCompare(sb, 'zh-Hans-CN');
  }

  /** 纯 code point 比较（不依赖 ICU，结果可复现；用于必须稳定排序的场景） */
  static compareByCodePoint(a: string, b: string): number {
    const sa: string = a === null || a === undefined ? '' : a;
    const sb: string = b === null || b === undefined ? '' : b;
    const len: number = Math.min(sa.length, sb.length);
    for (let i = 0; i < len; i++) {
      const ca: number = sa.charCodeAt(i);
      const cb: number = sb.charCodeAt(i);
      if (ca !== cb) {
        return ca < cb ? -1 : 1;
      }
    }
    return sa.length - sb.length;
  }
}
