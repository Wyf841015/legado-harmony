/**
 * 阅读页逻辑层（一期：滚动模式）。设计参照 legado:
 *   · feature/reader/ReadBookController.kt            —— 章节加载 / 切换 / 进度
 *   · ui/book/read/ReadBookViewModel.kt               —— 打开书、上下章、预取
 *   · help/book/ContentProcessor.kt                   —— 正文处理流水线（去重标题 → 重排 → 繁简 → 净化 → 分段）
 *   · help/book/ContentHelp.kt                        —— reSegment 段落重排（本文件为可读子集，见 reSegment 注释）
 *   · model/localBook/TextFile.kt                     —— 本地书按字节区间回读正文
 *   · model/WebBook.kt                                —— 网络书按书源 ruleContent 取正文
 *
 * 差异（一期边界，务必先读 docs/P4.1-reader-pagination-real-architecture.md）：
 *   · **不做分页**。上游 ReaderChapterBlockMeasurer(54KB) + ReaderPaginator(59KB) + ReaderCanvasSurface(201KB)
 *     是块级排版流水线，二期（P4.2）才做。本文件的阅读进度一律用「章节序号 + 章内字符偏移」，
 *     不产生页号，也不依赖任何测量结果。
 *   · 正文按段落切好交给 UI（`paragraphs`），由 UI 用 Scroll + 逐段 Text 渲染；
 *     整章塞进一个 Text 在几千字的章节上会明显掉帧。
 *   · reSegment（legado 的 ContentHelp.reSegment）只实现「合并错断 + 去段内空白 + 引号对话切段」，
 *     上游的引号配对状态机与随机强制切分（findNewLines/forceSplit）留到二期连同分页一起做。
 *   · 繁简转换走 utils/CjkConvert（core/BookChapter 内联的那份 1513 对表只用于章节标题）。
 *
 * 与 UI 的分工（docs/UI-layer-verification-limits.md）：`build()` 体无法被类型检查，
 * 所以凡是「会算错」的东西都在本文件里：三路章节加载链、进度换算、段落切分、
 * 替换净化、繁简转换、点击分区判定。ReaderPage 的 build() 只做绑定。
 */
import { rlog } from '../utils/DebugLog';
import { HighlightRule } from '../core/HighlightRule';
import { HighlightSpan, splitByHighlightRules } from '../core/HighlightSpans';
import { HighlightRuleDao } from '../data/dao/RuleStyleDao';
import { PrefsSettingsStore } from '../utils/PrefsSettingsStore';
import { fontFamilyOf, fontIdOfFamily, PageFlipMode, SETTINGS_STORE_KEY, SettingsViewModel, colorLuminance } from './SettingsViewModel';
import { Book } from '../core/Book';
import { SourceCallback } from '../rule/engine/SourceCallback';
import {
  BookChapter,
  CHINESE_CONVERT_NONE,
  CHINESE_CONVERT_T2S,
  CHINESE_CONVERT_S2T
} from '../core/BookChapter';
import { ReadConfig } from '../core/ReadConfig';
import { BookSource } from '../core/BookSource';
import { BookRepository } from '../data/repository/BookRepository';
import { ChapterRepository } from '../data/repository/ChapterRepository';
import { BookSourceRepository } from '../data/repository/BookSourceRepository';
import { BookInfoViewModel } from './BookInfoViewModel';
import { ReplaceRuleDao, ReplaceRuleRow } from '../data/dao/ReplaceRuleDao';
import { SHARED_JS_EVALUATOR } from '../rule/js/JsEvaluatorAdapter';
import { JsObjects } from '../rule/js/JsObjects';
import { ContentImages } from '../rule/js/ContentImages';
import { WebJsPrefetch } from '../rule/engine/WebJsPrefetch';
import { DbProvider } from '../data/db/DbProvider';
import { relationalStore } from '@kit.ArkData';
import { ChapterCache } from '../service/ChapterCache';
import { LocalBookLoader, LocalBookTocResult } from '../book/LocalBookLoader';
import { TxtParser, SPLIT_CHAPTER_MIN_BYTES } from '../book/TxtParser';
import { AnalyzeRule, RuleVariableStore } from '../rule/engine/AnalyzeRule';
import { safeCompile } from '../rule/SafeRegex';
import { AnalyzeUrl, AnalyzeUrlParams } from '../rule/engine/AnalyzeUrl';
import { injectSourceContext } from '../rule/engine/SourceContext';
import { HttpClient, HttpRequest, RequestMethod, StrResponse, DEFAULT_USER_AGENT } from '../net/HttpClient';
import { WebViewFetcher } from '../net/WebViewFetcher';
import { ChapterRefreshResult, refreshChapterUrl, looksTimeSensitive } from '../net/ChapterUrlRefresher';
import { chineseToSimplified, chineseToTraditional } from '../utils/CjkConvert';
import { FileUtils } from '../utils/FileUtils';
import {
  ReaderPalette,
  ReaderTheme,
  ReaderThemeMode,
  READER_FONT_SIZE_DEFAULT,
  READER_FONT_SIZE_MAX,
  READER_FONT_SIZE_MIN,
  READER_LINE_SPACING_DEFAULT,
  READER_LINE_SPACING_MAX,
  READER_LINE_SPACING_MIN,
  READER_PARAGRAPH_SPACING_DEFAULT,
  READER_PARAGRAPH_SPACING_MAX,
  READER_PARAGRAPH_SPACING_MIN
} from '../theme/ReaderTheme';

/* ═══════════════════════════ 常量 ═══════════════════════════ */

/** 阅读排版设置的落盘文件名（放在 FileUtils.filesDir() 下） */
export const READER_SETTINGS_FILE: string = 'reader_settings.json';

/** 默认段首缩进：两个全角空格（上游 ReadBookConfig.paragraphIndent 的默认值） */
export const DEFAULT_PARAGRAPH_INDENT: string = '\u3000\u3000';

/** 进度自动保存的最小间隔（ms）。滚动时每次 onScroll 都写库会拖慢主线程 */
export const PROGRESS_AUTOSAVE_MS: number = 3000;

/** 预取半径：当前章 ±1（一期只预取正文，不做分页预排版） */
export const PREFETCH_RADIUS: number = 1;

/**
 * 单章正文最多拼多少页（护栏）。
 *
 * 对齐上游 BookContent 的 nextContentUrl 串行翻页；上游没有页数上限，
 * 靠 `nextUrlList` 去重 + 协程取消兜底。这里给明确上限，避免 nextContentUrl
 * 规则写错的书源把一章拉成几十页请求。实际上限很少超过 5 页。
 */
export const MAX_CONTENT_PAGES: number = 20;

/** 点击左边缘的比例上限：小于它 → 上一屏 */
export const TAP_ZONE_LEFT_MAX_RATIO: number = 0.3;

/** 点击右边缘的比例下限：大于它 → 下一屏 */
export const TAP_ZONE_RIGHT_MIN_RATIO: number = 0.7;

/**
 * 单手模式：中间「菜单区」的横向/纵向比例区间。
 * 落在 [0.3, 0.7] × [0.3, 0.7] 内才弹菜单，其余（上/下/左/右）全部翻下一页。
 */
export const TAP_ZONE_CENTER_MIN_RATIO: number = 0.3;
export const TAP_ZONE_CENTER_MAX_RATIO: number = 0.7;

/**
 * 章节标题前置噪声的字符类（正则片段）。
 * 上游用的是 `\p{P}`（任意 Unicode 标点）；ArkTS 的 RegExp 对 unicode property escape 的支持
 * 依运行时而定，为了两端（真机 / Node 断言）行为一致，这里显式列出 ASCII 标点 + 中日韩标点区段。
 */
const TITLE_PUNCT_CLASS: string =
  '\\s\\u00A0\\u3000!-/:-@\\[-`{-~\\u2000-\\u206F\\u3001-\\u303F\\uFF01-\\uFF65\\u2010-\\u2027';

/** 句末标点（ContentHelp.MARK_SENTENCES_END） */
const SENTENCE_END_CHARS: string = '？。！?!~';

/** 行内空白（含全角空格 U+3000；`\s` 不含它，上游同样要单独写） */
const LINE_SPACE_REGEX: RegExp = /[\u3000\s]+/g;

/** 段落 trim 用的空白判定（上游 `it.code <= 0x20 || it == '　'`） */
const PARAGRAPH_BLANK_CODES: number = 0x20;

/** 目录每页章节数（配合翻页按钮浏览全部章节） */
const TOC_PAGE_SIZE: number = 41;

/**
 * ArkUI `Scroll.onScroll` 的 yOffset 正方向与「内容滚动偏移」相反
 * （SDK 注释：正值表示向上滑动 = 已滚动距离变小）。
 * 真机上若发现进度条随手指反向走，把这个常量改成 1 即可 —— 只影响符号，不改任何换算。
 */
export const SCROLL_DELTA_SIGN: number = -1;

/* ═══════════════════════════ 小工具 ═══════════════════════════ */

/** 异常 → 文案（ArkTS 里 `catch` 拿到的是 ESObject，不能直接当 Error 用） */
function reasonOf(raw: ESObject): string {
  const e = raw as Error;
  if (e !== null && e !== undefined && e.message !== undefined && e.message.length > 0) {
    return e.message;
  }
  return `${raw}`;
}

/** 正则元字符转义（对应 Kotlin String.escapeRegex） */
function escapeRegex(text: string): string {
  let out: string = '';
  for (let i = 0; i < text.length; i++) {
    const ch: string = text.charAt(i);
    out += '\\^$.*+?()[]{}|/'.indexOf(ch) >= 0 ? '\\' + ch : ch;
  }
  return out;
}

/** 纯文本替换（不解释 replacement 里的 $1 之类） */
function replaceAllLiteral(text: string, pattern: string, replacement: string): string {
  if (pattern.length === 0) {
    return text;
  }
  return text.split(pattern).join(replacement);
}

/**
 * 编译替换规则的正则，并强制带 `g`（正文净化的唯一编译路径）。
 * 这是「一条净化规则替换正文所有匹配」的关键：flags 必含 g，去掉 g 就会退化成只替第一处。
 * 上游 ReplaceRule.regex 是 Kotlin 的 Regex（自带全局语义）；JS 侧必须显式加 `g`，
 * 否则 `String.replace` 只替第一处，净化规则会看起来「没生效」。
 * Java 的内联标志前缀 `(?m)(?s)(?i)` 剥出来转成 flags（与 core/ReplaceRule.compileRegex 同口径）。
 */
function compileRuleRegex(pattern: string): RegExp | null {
  if (pattern.length === 0) {
    return null;
  }
  let body: string = pattern;
  let flags: string = 'g';
  while (body.length > 4 && body.startsWith('(?') && body.charAt(3) === ')') {
    const f: string = body.charAt(2);
    if (f !== 'm' && f !== 's' && f !== 'i') {
      break;
    }
    if (flags.indexOf(f) < 0) {
      flags += f;
    }
    body = body.substring(4);
  }
  try {
    // 用户可配置正则统一走安全编译，高危结构返回 null（与 SafeRegex 口径一致）
    return safeCompile(body, flags);
  } catch (e) {
    return null;
  }
}

/** 段落 trim：去掉首尾 ASCII 空白与全角空格 */
function trimParagraph(line: string): string {
  let start: number = 0;
  let end: number = line.length;
  while (start < end) {
    const c: number = line.charCodeAt(start);
    if (c > PARAGRAPH_BLANK_CODES && c !== 0x3000) {
      break;
    }
    start++;
  }
  while (end > start) {
    const c: number = line.charCodeAt(end - 1);
    if (c > PARAGRAPH_BLANK_CODES && c !== 0x3000) {
      break;
    }
    end--;
  }
  return line.substring(start, end);
}

/** 该字符是否句末标点 */
function isSentenceEnd(ch: string): boolean {
  return ch.length > 0 && SENTENCE_END_CHARS.indexOf(ch) >= 0;
}

/** 文本是否以句末标点结束 */
function endsWithSentenceEnd(text: string): boolean {
  if (text.length === 0) {
    return false;
  }
  return isSentenceEnd(text.charAt(text.length - 1));
}

/** 数字收敛到 [min, max] */
function clampNumber(value: number, min: number, max: number): number {
  if (!(value >= min)) {
    return min;
  }
  if (value > max) {
    return max;
  }
  return value;
}

/* ═══════════════════════════ 枚举 / 数据结构 ═══════════════════════════ */

/** 正文来源（三路加载链的命中结果，UI 可据此显示「缓存 / 本地 / 网络」） */
export enum ContentSourceKind {
  NONE = 0,
  /** service/ChapterCache 命中 */
  CACHE = 1,
  /** 本地书：book/TxtParser.readChapterContent */
  LOCAL = 2,
  /** 网络书：书源 ruleContent + rule/engine/AnalyzeRule */
  NETWORK = 3
}

/** 点击分区（一期：左 30% 上一屏 / 中间呼出菜单 / 右 30% 下一屏） */
export enum TapZone {
  PREV = 0,
  MENU = 1,
  NEXT = 2
}

/** 繁简转换档位（与 core/BookChapter 的 CHINESE_CONVERT_* 同值，供 UI 直接列举） */
export const CHINESE_CONVERT_LABELS: string[] = ['原文', '转简体', '转繁体'];

/** 字体选项（family 传空串表示用系统默认字体） */
export interface ReaderFontOption {
  id: string;
  label: string;
  family: string;
}

/** 可选字体。真机上缺字体会静默回落到系统字体，不会崩，所以这里可以放心列常见几档 */
export const READER_FONT_OPTIONS: ReaderFontOption[] = [
  { id: 'system', label: '系统默认', family: '' },
  { id: 'sans', label: '黑体', family: 'HarmonyOS Sans' },
  { id: 'serif', label: '宋体', family: 'serif' }
];

/** 段落切分结果：indented 给 UI 直接渲染，plain 用于进度换算与搜索 */
export class ParagraphText {
  /** 带段首缩进的段落（UI 逐段渲染） */
  indented: string[] = [];
  /** 不带缩进的同序段落（进度、断言、后续搜索定位用） */
  plain: string[] = [];
  /** 章内字符总数 = plain.join('\n').length（durChapterPos 的取值上限） */
  charCount: number = 0;

  isEmpty(): boolean {
    return this.indented.length === 0;
  }
}

/** 替换净化的执行结果 */
export class ReplaceOutcome {
  text: string = '';
  /** 真正改动了文本的规则名（上游 BookContent.effectiveReplaceRules 的近似） */
  appliedNames: string[] = [];
  /** 执行出错被跳过的规则（不中断整章） */
  errors: string[] = [];

  constructor(text: string) {
    this.text = text;
  }
}

/** 阅读排版设置（跨书共享，落盘成 JSON） */
export class ReaderSettings {
  fontSize: number = READER_FONT_SIZE_DEFAULT;
  /** 行距倍数，1.0 = 无额外行高 */
  lineSpacing: number = READER_LINE_SPACING_DEFAULT;
  /** 段距（vp） */
  paragraphSpacing: number = READER_PARAGRAPH_SPACING_DEFAULT;
  /** 字体 family，'' = 系统默认 */
  fontFamily: string = '';
  /** 背景档位，见 ReaderThemeMode */
  themeMode: number = ReaderThemeMode.PARCHMENT;
  /** 自定义背景色（优先于 themeMode，alpha=0 时退回 themeMode） */
  useCustomBackground: boolean = false;
  customBackgroundColor: number = 0;
  /** 繁简：CHINESE_CONVERT_NONE / T2S / S2T */
  chineseConvert: number = CHINESE_CONVERT_NONE;
  /** 全局默认是否启用替换净化（单本书的 ReadConfig.useReplaceRule 优先） */
  replaceRuleDefault: boolean = true;
  /** 字间距（fp，0 = 字库默认）：设置页 letterSpacing 同名字段 */
  letterSpacing: number = 0;
  /** 左右页边距（vp）：设置页 pagePadding 同名字段 */
  pagePadding: number = 20;
  /** 首行缩进字符数：设置页 firstLineIndent 同名字段 */
  firstLineIndent: number = 2;
  /** 翻页档位。加进来是为了 toJson 别把它写丢（设置本体认这个字段名） */
  pageFlipMode: number = PageFlipMode.COVER;

  constructor(src?: ReaderSettings) {
    if (src !== undefined) {
      this.fontSize = src.fontSize;
      this.lineSpacing = src.lineSpacing;
      this.paragraphSpacing = src.paragraphSpacing;
      this.fontFamily = src.fontFamily;
      this.themeMode = src.themeMode;
      this.chineseConvert = src.chineseConvert;
      this.replaceRuleDefault = src.replaceRuleDefault;
      this.letterSpacing = src.letterSpacing;
      this.pagePadding = src.pagePadding;
      this.firstLineIndent = src.firstLineIndent;
      this.pageFlipMode = src.pageFlipMode;
      this.useCustomBackground = src.useCustomBackground;
      this.customBackgroundColor = src.customBackgroundColor;
    }
  }

  /** 全部字段收敛到合法区间（设置文件被手改成越界值也不会让正文渲染崩掉） */
  normalize(): void {
    this.fontSize = clampNumber(Math.round(this.fontSize), READER_FONT_SIZE_MIN, READER_FONT_SIZE_MAX);
    this.lineSpacing = clampNumber(this.lineSpacing, READER_LINE_SPACING_MIN, READER_LINE_SPACING_MAX);
    this.paragraphSpacing = clampNumber(Math.round(this.paragraphSpacing),
      READER_PARAGRAPH_SPACING_MIN, READER_PARAGRAPH_SPACING_MAX);
    if (this.themeMode < 0 || this.themeMode > 5) {
      this.themeMode = ReaderThemeMode.PARCHMENT;
    }
    if (this.chineseConvert !== CHINESE_CONVERT_T2S && this.chineseConvert !== CHINESE_CONVERT_S2T) {
      this.chineseConvert = CHINESE_CONVERT_NONE;
    }
  }

  toJson(): string {
    const text: string = JSON.stringify(this);
    // 同一个存储键被两套模型共用：ReaderSettings 认 fontFamily、设置本体 AppSettings 认 fontId。
    // 只写 fontFamily 的话，设置页那侧永远读不到字体（每次都回 system）。
    if (text.length < 2) {
      return text;
    }
    const id: string = fontIdOfFamily(this.fontFamily);
    // 同理：背景色在设置本体里叫 readerThemeMode，这里叫 themeMode
    return text.substring(0, text.length - 1)
      + ',"fontId":"' + id + '"'
      + ',"readerThemeMode":' + this.themeMode + '}';
  }

  /** 解析失败返回默认实例（设置文件可能是旧版本/半截 JSON） */
  static fromJson(text: string): ReaderSettings {
    const s = new ReaderSettings();
    if (text.length === 0) {
      return s;
    }
    try {
      const o = JSON.parse(text) as Record<string, ESObject>;
      if (o === null || o === undefined) {
        return s;
      }
      if (typeof o.fontSize === 'number') {
        s.fontSize = o.fontSize as number;
      }
      if (typeof o.lineSpacing === 'number') {
        s.lineSpacing = o.lineSpacing as number;
      }
      if (typeof o.paragraphSpacing === 'number') {
        s.paragraphSpacing = o.paragraphSpacing as number;
      }
      if (typeof o.letterSpacing === 'number') {
        s.letterSpacing = o.letterSpacing as number;
      }
      if (typeof o.pagePadding === 'number') {
        s.pagePadding = o.pagePadding as number;
      }
      if (typeof o.firstLineIndent === 'number') {
        s.firstLineIndent = o.firstLineIndent as number;
      }
      if (typeof o.pageFlipMode === 'number') {
        s.pageFlipMode = o.pageFlipMode as number;
      }
      // fontId 优先：设置本体写的是 id，直接拿 family 比对是读不到的
      if (typeof o.fontId === 'string') {
        s.fontFamily = fontFamilyOf(o.fontId as string);
      } else if (typeof o.fontFamily === 'string') {
        s.fontFamily = o.fontFamily as string;
      }
      if (typeof o.readerThemeMode === 'number') {
        s.themeMode = o.readerThemeMode as number;
      } else if (typeof o.themeMode === 'number') {
        s.themeMode = o.themeMode as number;
      }
      if (typeof o.chineseConvert === 'number') {
        s.chineseConvert = o.chineseConvert as number;
      }
      if (typeof o.replaceRuleDefault === 'boolean') {
        s.replaceRuleDefault = o.replaceRuleDefault as boolean;
      }
      if (typeof o.useCustomBackground === 'boolean') {
        s.useCustomBackground = o.useCustomBackground as boolean;
      }
      if (typeof o.customBackgroundColor === 'number') {
        s.customBackgroundColor = o.customBackgroundColor as number;
      }
    } catch (e) {
      return new ReaderSettings();
    }
    s.normalize();
    return s;
  }
}

/**
 * 设置存取口。默认实现落盘（App 内），测试/预览可以换成内存实现，
 * 这样 ReadBookViewModel 的全部逻辑可以在 Node 里直接跑断言（见 tools/reader-verify）。
 */
export interface ReaderSettingsStore {
  read(): Promise<string>;
  write(text: string): Promise<void>;
}

/** 内存实现（单测 / 预览用；进程内不持久化） */
export class MemoryReaderSettingsStore implements ReaderSettingsStore {
  private text: string = '';

  async read(): Promise<string> {
    return this.text;
  }

  async write(text: string): Promise<void> {
    this.text = text;
  }
}

/** 落盘实现：<filesDir>/reader_settings.json */
export class FileReaderSettingsStore implements ReaderSettingsStore {
  private overridePath: string = '';

  /** 覆盖落盘路径（传空串回到默认位置） */
  constructor(path: string = '') {
    this.overridePath = path;
  }

  private filePath(): string {
    if (this.overridePath.length > 0) {
      return this.overridePath;
    }
    const base: string = FileUtils.filesDir();
    if (base.length === 0) {
      return '';
    }
    return FileUtils.getPath(base, [READER_SETTINGS_FILE]);
  }

  async read(): Promise<string> {
    const path: string = this.filePath();
    if (path.length === 0) {
      return '';
    }
    if (!(await FileUtils.exist(path))) {
      return '';
    }
    return await FileUtils.readText(path, 'utf-8');
  }

  async write(text: string): Promise<void> {
    const path: string = this.filePath();
    if (path.length === 0) {
      return;
    }
    await FileUtils.writeTextAtomic(path, text, 'utf-8');
  }
}

/* ═══════════════════════════ ViewModel ═══════════════════════════ */

/**
 * 阅读页 ViewModel（一期滚动模式）。
 *
 * 状态是「扁平字段」而不是嵌套对象：ArkUI 里 @State 持有 @Observed 实例时只观察它的第一层字段，
 * 嵌一层 ReaderSettings 改内层字段不会触发重绘（docs/UI-layer-verification-limits.md §3.3）。
 * 所以排版设置的每一项都在这里平铺一份，落盘时再聚成 ReaderSettings。
 */
@Observed
export class ReadBookViewModel {
  // ────────── 书 ──────────
  bookUrl: string = '';
  bookName: string = '';
  bookAuthor: string = '';
  /** 书籍封面（自定义封面优先，与播放页同一口径） */
  bookCover: string = '';
  /** 是否本地书（决定正文走 TxtParser 还是书源） */
  isLocalBook: boolean = false;
  /** 书源 URL（网络书的 AnalyzeRule 上下文；本地书为空串） */
  bookOrigin: string = '';

  // ────────── 目录 ──────────
  chapters: BookChapter[] = [];
  chapterCount: number = 0;

  // ────────── 当前章 ──────────
  chapterIndex: number = 0;
  chapterTitle: string = '';
  /** 逐段渲染的正文（已缩进） */
  paragraphs: string[] = [];
  /**
   * 正文实质是图片列表（书源 bookSourceType 标错成文本时的兜底信号）。
   * 不依赖书源元数据或规则字符串 —— 那些判据在 4000+ 源上误判率太高；
   * 只看真正取回来的正文段落，命中率准确且对未来新源同样有效。
   */
  mangaContentDetected: boolean = false;

  /**
   * 段落是否几乎全是图片地址。
   *
   * 书源把 bookSourceType 误标成 0（文本）时，书被 resync 成 TEXT，
   * 文字阅读器会把 `<img>` 标记行显示成「IMG  http://...jpg」纯文本。
   * 这里只在「至少 2 段像图片、且占比超过 70%」时才判定，避免
   * 正文里偶尔带一张插图的轻小说被误判成漫画。
   */
  static looksLikeMangaParagraphs(paragraphs: string[]): boolean {
    if (paragraphs.length < 4) {
      return false;
    }
    let urlLike: number = 0;
    for (const p of paragraphs) {
      const t: string = p.trim().toLowerCase();
      // 图片地址常被正文排版拆成多段（"IMG  http://" / "xxx.com/image/" /
      // "000.jpg!page" / "auth_key=..."），逐段识别并排除正常中文正文。
      const hasChinese: boolean = /[\u4e00-\u9fa5]/.test(t);
      const looksLikeUrl: boolean = t.startsWith('img') || t.includes('http')
        || t.includes('.jpg') || t.includes('.png') || t.includes('.webp')
        || t.includes('image') || t.includes('auth_key');
      if (!hasChinese && looksLikeUrl) {
        urlLike++;
      }
    }
    return urlLike >= 3 && urlLike * 10 >= paragraphs.length * 6;
  }
  /** 当前章纯文本字符总数 */
  chapterCharCount: number = 0;
  /** 正文来源，见 ContentSourceKind */
  contentSource: number = ContentSourceKind.NONE;

  // ────────── 进度（字符偏移，不是页号） ──────────
  durChapterPos: number = 0;
  lastReadTime: number = 0;

  // ────────── 排版设置（扁平） ──────────
  fontSize: number = READER_FONT_SIZE_DEFAULT;
  /** 字间距（fp，0 = 字库默认）—— 与设置页 letterSpacing 同名 */
  letterSpacing: number = 0;
  /** 左右页边距（vp）—— 与设置页 pagePadding 同名 */
  pagePadding: number = 20;
  /** 首行缩进字符数（0 = 不缩进）—— 与设置页 firstLineIndent 同名 */
  firstLineIndent: number = 2;
  lineSpacing: number = READER_LINE_SPACING_DEFAULT;
  paragraphSpacing: number = READER_PARAGRAPH_SPACING_DEFAULT;
  fontFamily: string = '';
  themeMode: number = ReaderThemeMode.PARCHMENT;
  useCustomBackground: boolean = false;
  customBackgroundColor: number = 0;
  chineseConvert: number = CHINESE_CONVERT_NONE;
  /**
   * 本章真正改动了文本的替换规则名（上游 BookContent.effectiveReplaceRules 的等价物）。
   * 阅读设置里「替换净化」那行用它显示角标：没有角标，用户开了净化也看不出是否起作用。
   */
  effectiveReplaceNames: string[] = [];
  /** 最近一次替换出错被跳过的规则（与 noticeText 同源） */
  effectiveReplaceErrors: string[] = [];

  /** 替换净化是否生效（全局默认 ∩ 本书 ReadConfig） */
  replaceRuleEnabled: boolean = true;
  /** 正文重新分段（本书 ReadConfig.reSegment） */
  reSegmentEnabled: boolean = false;
  /** 目录倒序（本书 ReadConfig.reverseToc） */
  reverseToc: boolean = false;
  /** 超长章节按段拆分（本书 ReadConfig.splitLongChapter） */
  splitLongChapter: boolean = true;
  /** 图片样式（本书 ReadConfig.imageStyle；FULL/SINGLE 影响正文图片排版） */
  imageStyle: string = '';
  paragraphIndent: string = DEFAULT_PARAGRAPH_INDENT;

  // ────────── 加载 / 错误状态 ──────────
  /** 打开书（书信息 + 目录）中 */
  pageLoading: boolean = false;
  /** 正文加载中 */
  chapterLoading: boolean = false;
  /** 非空即有错误，UI 直接显示 */
  errorText: string = '';
  /** 联机诊断：openBook 卡在哪一步（界面后缀直接显示） */
  debugStage: string = '-';

  /** 阶段埋点：同时更新界面字段和 hilog（真机出问题时 hilog 能直接看到走到哪） */
  private mark(stage: string): void {
    this.debugStage = stage;
    rlog('[LEGADO-STAGE] ' + stage);
  }
  /** 最近一次提示（预取失败之类的软错误，不阻塞阅读） */
  noticeText: string = '';

  // ────────── 内部状态（非 UI） ──────────
  private book: Book | null = null;
  private bookRepo: BookRepository | null = null;
  private chapterRepo: ChapterRepository | null = null;
  private ruleDao: ReplaceRuleDao | null = null;
  private sourceRepo: BookSourceRepository | null = null;
  /** 当前书的书源（正文图片取图要带它，翻页时不必反复查库） */
  private imagesSourceCache: BookSource | null = null;
  private settingsStore: ReaderSettingsStore = new FileReaderSettingsStore();
  /** 标题替换规则（打开书时按 scope 查一次） */
  private titleRules: ReplaceRuleRow[] = [];
  /** 正文替换规则（同上） */
  private contentRules: ReplaceRuleRow[] = [];
  /** 载入新章时要恢复到的字符偏移（-1 表示从头开始） */
  private pendingRestorePos: number = -1;
  /** 正在预取的章节序号，避免同一章重复下载 */
  private prefetching: number[] = [];
  private lastSaveTime: number = 0;
  /** 当前 Scroll 的累计滚动偏移（vp）。页面只喂 delta，换算全在这里（见 accumulateScrollDelta） */
  private scrollOffsetY: number = 0;
  /** 章节内容的内存小缓存（避免在 ±1 之间来回切时反复处理正文） */
  private processedCache: Map<string, ParagraphText> = new Map<string, ParagraphText>();

  /* ═════════════════ 装配 ═════════════════ */

  /** 换设置存储实现（测试 / 预览用；默认落盘） */
  useSettingsStore(store: ReaderSettingsStore): void {
    this.settingsStore = store;
  }

  /** 朗读/其它模块想拿当前书对象时用（可能为 null） */
  currentBook(): Book | null {
    return this.book;
  }

  private requireBookRepo(): BookRepository {
    this.ensureRepos();
    const repo = this.bookRepo;
    if (repo === null) {
      throw new Error('READER_NO_DB: 先 await DbProvider.init(context)');
    }
    return repo;
  }

  private requireChapterRepo(): ChapterRepository {
    this.ensureRepos();
    const repo = this.chapterRepo;
    if (repo === null) {
      throw new Error('READER_NO_DB: 先 await DbProvider.init(context)');
    }
    return repo;
  }

  private requireRuleDao(): ReplaceRuleDao {
    this.ensureRepos();
    const dao = this.ruleDao;
    if (dao === null) {
      throw new Error('READER_NO_DB: 先 await DbProvider.init(context)');
    }
    return dao;
  }

  private requireSourceRepo(): BookSourceRepository {
    this.ensureRepos();
    const repo = this.sourceRepo;
    if (repo === null) {
      throw new Error('READER_NO_DB: 先 await DbProvider.init(context)');
    }
    return repo;
  }

  /** 延迟建仓储：DbProvider 未 init 时不在这里崩，等到真正要读数据时抛明确错误 */
  private ensureRepos(): void {
    // openBook 开头已通过 awaitStore() 异步注入；这里只做防空（不再同步 getStore，
    // 避免 DB 未初始化时同步抛错卡死事件循环）
    if (this.bookRepo === null) {
      console.warn('[ReadBookViewModel] ensureRepos: repo 尚未注入（openBook 未走？）');
    }
  }

  /* ═════════════════ 打开书 ═════════════════ */

  /**
   * 打开一本书：读设置 → 书信息 → 目录 → 定位到上次阅读章节并载入正文。
   * @return 是否成功（失败原因看在 errorText）
   */
  /** 正文高亮规则（position 升序；空 = 没有规则，正文按纯文本渲染） */
  highlightRules: HighlightRule[] = [];

  /** 载入高亮规则（失败只降级：没有高亮，不影响阅读） */
  async loadHighlightRules(): Promise<void> {
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const dao: HighlightRuleDao = new HighlightRuleDao(store);
      this.highlightRules = await dao.all();
    } catch (e) {
      this.highlightRules = [];
      console.warn('[ReadBook] 载入高亮规则失败: ' + `${e}`);
    }
  }

  /**
   * 把一段正文切成带样式的片段（供阅读器用 Span 渲染）。
   * 没有规则或没有命中时返回单段，调用方走原来的纯 Text 快路径。
   */
  highlightSpansOf(paragraph: string, isFirst: boolean): HighlightSpan[] {
    if (this.highlightRules.length === 0) {
      return [new HighlightSpan(paragraph, -1)];
    }
    return splitByHighlightRules(this.paragraphText(paragraph, isFirst),
      this.highlightRules, isFirst);
  }

  async openBook(bookUrl: string): Promise<boolean> {
    this.resetAll();
    if (bookUrl.length === 0) {
      this.errorText = '缺少书籍地址';
      return false;
    }
    this.bookUrl = bookUrl;
    this.pageLoading = true;
    this.mark('0:awaitDB');
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      this.bookRepo = new BookRepository(store);
      this.chapterRepo = new ChapterRepository(store);
      this.ruleDao = new ReplaceRuleDao(store);
      this.sourceRepo = new BookSourceRepository(store);
    } catch (raw) {
      this.errorText = '数据库未就绪：' + reasonOf(raw);
      return false;
    }
    this.mark('1:loadSettings');
    try {
      await this.loadSettings();
      this.mark('2:getBook');
      const book: Book | null = await this.requireBookRepo().getBook(bookUrl);
      if (book === null) {
        this.errorText = `书不存在：${bookUrl}`;
        return false;
      }
      this.mark('3:applyBook');
      this.applyBook(book);
      this.mark('4:getChapterList');
      let list: BookChapter[] = await this.requireChapterRepo().getChapterList(bookUrl);
      /**
       * 目录是否已被「现场重拉」取代。
       *
       * 重拉成功后 this.chapters 已是真实章表，后面不能再赋成旧的占位表；
       * 但替换规则加载、阅读进度定位、加载章节、预取这些收尾必须照走。
       */
      let tocRefreshed: boolean = false;
      // 本地书目录兜底：DB 里没有目录时（导入时解析失败/书单导入的「假本地书」/
      // 旧版本遗留），现场用 LocalBookLoader 从文件重新解析并入库，自愈。
      if (list.length === 0 && book.isLocal() && book.bookUrl.length > 0) {
        try {
          const result: LocalBookTocResult = await LocalBookLoader.loadToc(book.bookUrl, this.splitLongChapter);
          if (result.error.length === 0 && result.chapters.length > 0) {
            // 直接用解析结果阅读（不入库，避免已存在的书 insert 冲突）
            list = result.chapters;
          } else {
            this.errorText = result.error.length > 0 ? result.error
              : '本地文件解析不出章节（文件缺失或格式不支持）';
          }
        } catch (e) {
          this.errorText = '本地目录解析失败：' + reasonOf(e);
        }
      }
      // 自愈：本地书目录首章是空正文（旧版把纯图片封面页当第 0 章入库），
      // 现场用修复后的解析器重解析替换目录（不入库），避免用户看到「本章正文为空」。
      if (book.isLocal() && book.bookUrl.length > 0 && list.length > 1
        && list[0].title === '封面') {
        try {
          const result: LocalBookTocResult = await LocalBookLoader.loadToc(book.bookUrl, this.splitLongChapter);
          if (result.error.length === 0 && result.chapters.length > 0) {
            list = result.chapters;
          }
        } catch (_) {
          // 自愈失败保持原目录，不影响其它逻辑
        }
      }
      this.mark('5:chapters=' + list.length);
      // P0 兜底：DB 里是旧目录（新版拆章前的「全文」单章）时，打开仍会把
      // 10MB 一次读进内存闪退。这里按字节区间即时拆一次，不入库只用于本次阅读。
      if (book.isLocal() && book.bookUrl.length > 0 && list.length > 0 && this.splitLongChapter) {
        try {
          const oversized: boolean = list.some((c: BookChapter): boolean =>
            !c.isVolume && c.end - c.start > SPLIT_CHAPTER_MIN_BYTES);
          if (oversized) {
            const charset: string = book.charset.length > 0 ? book.charset : 'utf-8';
            const tmpWarnings: string[] = [];
            const split: BookChapter[] = await TxtParser.splitLongChapters(
              book.bookUrl, list, charset, book.bookUrl, book.name, tmpWarnings);
            if (split.length > list.length) {
              this.mark('5b:split-toc ' + list.length + '->' + split.length);
              // 进度迁移：旧目录的 (durChapterIndex, durChapterPos) 是按旧章存的，
              // 拆分后章数变了。旧章 i 的正文被拆成连续几段，按「旧章内字符比例」
              // 找到落在新章的哪一段，并把 pos 折算成段内偏移 ——
              // 否则 index=0 会永远落在第 1 子章开头（用户实测「每次都是一节开头」）。
              const oldIdx: number = book.durChapterIndex >= 0
                && book.durChapterIndex < list.length ? book.durChapterIndex : 0;
              const oldCh: BookChapter = list[oldIdx];
              const oldBytes: number = Math.max(1, oldCh.end - oldCh.start);
              // 旧章的总字符数用字节数按编码估算（同章内中文比例恒定，比例映射不受影响）
              const bytesPerChar: number = ReadBookViewModel.bytesPerCharFor(charset);
              const oldChars: number = Math.max(1, Math.floor(oldBytes / bytesPerChar));
              const ratio: number = Math.max(0, Math.min(1, book.durChapterPos / oldChars));
              const targetByte: number = oldCh.start + ratio * oldBytes;
              // targetByte 正好等于最后一章 end（ratio=1）时，上面的 < 比较会落空，
              // 必须显式钳到最后一章 —— 否则又回到第 0 章开头（用户实测的现象）。
              let newIdx: number = targetByte >= split[split.length - 1].end
                ? split.length - 1 : 0;
              for (let k = 0; k < split.length; k++) {
                if (targetByte >= split[k].start && targetByte < split[k].end) {
                  newIdx = k;
                  break;
                }
              }
              const sub: BookChapter = split[newIdx];
              const subBytes: number = Math.max(1, sub.end - sub.start);
              book.durChapterIndex = newIdx;
              book.durChapterPos = Math.floor(
                ((targetByte - sub.start) / subBytes) * (subBytes / bytesPerChar));
              this.mark('5b:progress-migrated -> ' + newIdx + '@' + book.durChapterPos);
              // 一次性迁移：把拆分后的目录写回 DB，下次打开读到就是已拆的 20 章，
              // 不再触发拆分/再迁移（否则每次打开都会按旧目录重新映射一遍）。
              try {
                await this.requireChapterRepo().replaceChapterList(book.bookUrl, split);
                this.mark('5b:toc-persisted');
              } catch (e) {
                this.mark('5b:persist-skip ' + reasonOf(e));
              }
              list = split;
            }
          }
        } catch (e) {
          this.mark('5b:split-skip ' + reasonOf(e));
        }
      }
      // SPA 目录自愈：网络书的章节 URL 全等于书 URL（详情页）时，说明目录解析
      // 时静态 HTML 的章节容器为空、href 兜底成 pageUrl。用 ArkWeb 渲染后重拉。
      if (!book.isLocal() && list.length > 0 &&
        list.every((c: BookChapter): boolean => c.url.length === 0 || c.url === bookUrl)) {
        this.mark('5a:spa-toc-refresh');
        const refreshed: boolean = await this.refreshTocFromSource();
        if (refreshed) {
          return this.errorText.length === 0;
        }
      }
      // 占位章脏目录自愈：DB 里只有 1 章、且章节 URL 选项体带空数组（如
      // "ChapterSeqNo": []）——目录规则求值失败的指纹。此时正文必然取空，
      // 用户只看到标题 + `<p></p>`。联网按规则重拉真实目录（真机实测 1→1663 章）。
      // 仅当重拉确实拉到更多章才认账，避免误伤本来就是单章的合法书源。
      if (!book.isLocal() && ReadBookViewModel.isPlaceholderToc(list)) {
        this.mark('5b:placeholder-toc-refresh');
        // 自愈会先 loadChapter(this.chapterIndex) 验证新目录，此时 this.chapterIndex
        // 还是 resetAll 的 0，且 saveProgress(true) 会把 book 的进度写成第 1 章。
        // 先存真实进度，自愈成功后还原，否则下面按 durChapterIndex 定位会永远
        // 落在第 1 章（用户原进度被自愈过程自己抹掉）。
        const healIndex: number = book.durChapterIndex;
        const healPos: number = book.durChapterPos;
        const refreshed: boolean = await this.refreshTocFromSource();
        tocRefreshed = refreshed && this.chapters.length > list.length;
        if (tocRefreshed) {
          book.durChapterIndex = healIndex;
          book.durChapterPos = healPos;
        }
      }
      if (!tocRefreshed) {
        this.chapters = list;
        this.chapterCount = list.length;
        if (list.length === 0 && !book.isLocal()) {
          // DB 里没目录（导入时解析失败/SPA 书源）→ 用书源规则 + WebView 现场重拉
          const recovered: boolean = await this.refreshTocFromSource();
          if (recovered && this.chapters.length > 0) {
            tocRefreshed = true;
          }
        }
      }
      if (!tocRefreshed && this.chapters.length === 0) {
        if (this.errorText.length === 0) {
          this.errorText = '目录为空，可能是书源目录规则失效或本地文件未解析';
        }
        return false;
      }
      this.mark('6:replaceRules');
      await this.loadReplaceRules();
      // 定位到上次阅读章节（上游 durChapterIndex），章内位置延后到正文处理完再落
      const index: number = this.clampIndex(book.durChapterIndex);
      this.pendingRestorePos = book.durChapterPos;
      this.mark('7:loadChapter');
      await this.loadChapter(index, true);
      this.mark('8:done');
      this.prefetchNeighbors();
      return this.errorText.length === 0;
    } catch (raw) {
      this.errorText = '打开失败：' + reasonOf(raw);
      return false;
    } finally {
      this.pageLoading = false;
    }
  }

  /** 只重载当前章（正文拉取失败后的「重试」按钮） */
  /**
   * 切换本地书编码并重读当前章（上游 read menu 的 `charset` 动作）。
   *
   * 本地 TXT 没有响应头/meta 可判编码，导入时猜错就整本乱码；
   * 上游把这个动作限定在 isLocalBook。这里做三件事：
   * ① 改 book.charset 并**落库**（否则下次打开又回到旧编码）
   * ② 删本章磁盘缓存（缓存里存的是按旧编码解出的乱码文本）
   * ③ 重读当前章，返回新正文供调用方判乱码
   */
  /**
   * 禁用当前书源（上游 read menu 的 `disable_source`，仅非本地书适用）。
   *
   * 用途：某个书源开始返回乱码/防盗版段落/404 时，在阅读现场把它关掉，
   * 免得它继续参与搜索与发现；同时配合换源继续读这本书。
   * 只改 enabled，**不删书源**（用户可能只是想临时停用）。
   */
  async disableCurrentSource(): Promise<boolean> {
    if (this.isLocalBook || this.bookOrigin.length === 0) {
      return false;
    }
    const repo: BookSourceRepository = this.requireSourceRepo();
    const source: BookSource | null = await repo.getSource(this.bookOrigin);
    if (source === null) {
      return false;
    }
    if (!source.enabled) {
      return true; // 已经禁用了，幂等返回
    }
    source.enabled = false;
    source.lastUpdateTime = Date.now();
    await repo.updateSource(source);
    return true;
  }

  /**
   * 触发当前书源的「自定义按钮」（上游 `ReadBookViewModel.runSourceCustomButton`
   * → `SourceCallBack.CLICK_CUSTOM_BUTTON`）。
   *
   * 只有声明了 `customButton` 的书源才有这个入口（页面用 isCurrentSourceCustomButton
   * 决定菜单项是否显示）。脚本返回值 'true' 表示书源自己接管了这次点击。
   *
   * @returns 给用户看的一句话；空串表示不适用（本地书 / 非 customButton 源）
   */
  async runSourceCustomButton(): Promise<string> {
    if (this.isLocalBook || this.bookOrigin.length === 0) {
      return '';
    }
    try {
      const source: BookSource | null = await this.requireSourceRepo().getSource(this.bookOrigin);
      if (source === null || !source.customButton) {
        return '';
      }
      const chapter: BookChapter | null =
        (this.chapterIndex >= 0 && this.chapterIndex < this.chapters.length)
          ? this.chapters[this.chapterIndex] : null;
      // 上游把真实 Book 实体交给脚本；这里用当前阅读上下文拼一个等价对象
      const book: Book = new Book();
      book.bookUrl = this.bookUrl;
      book.name = this.bookName;
      book.author = this.bookAuthor;
      book.origin = this.bookOrigin;
      const handled: boolean = SourceCallback.takeOver(
        SourceCallback.CLICK_CUSTOM_BUTTON, source, book, chapter);
      return handled ? '已执行书源动作' : '书源没有响应这个动作';
    } catch (raw) {
      return '';
    }
  }

  /**
   * 当前书源是否声明了自定义按钮 —— 决定阅读器「更多」里是否出现「源自定义」。
   * 加载失败按「没有」处理（不要因为书源读不出来就多给一个点不动的按钮）。
   */
  async isCurrentSourceCustomButton(): Promise<boolean> {
    if (this.isLocalBook || this.bookOrigin.length === 0) {
      return false;
    }
    try {
      const source: BookSource | null = await this.requireSourceRepo().getSource(this.bookOrigin);
      return source !== null && source.customButton;
    } catch (raw) {
      return false;
    }
  }

  /**
   * 重新启用当前书源（disableCurrentSource 的反向操作）。
   *
   * 之前只有禁用没有启用：误点一下按钮就变成「已禁用」且再也点不动，
   * 只能退出阅读器去书源管理里手动开回来。
   */
  async enableCurrentSource(): Promise<boolean> {
    if (this.isLocalBook || this.bookOrigin.length === 0) {
      return false;
    }
    const repo: BookSourceRepository = this.requireSourceRepo();
    const source: BookSource | null = await repo.getSource(this.bookOrigin);
    if (source === null) {
      return false;
    }
    if (source.enabled) {
      return true; // 已经是启用状态，幂等返回
    }
    source.enabled = true;
    source.lastUpdateTime = Date.now();
    await repo.updateSource(source);
    return true;
  }

  /** 当前书源是否已禁用（页面据此显示「已禁用」而不是再点一次） */
  async isCurrentSourceEnabled(): Promise<boolean> {
    if (this.isLocalBook || this.bookOrigin.length === 0) {
      return false;
    }
    const source: BookSource | null = await this.requireSourceRepo().getSource(this.bookOrigin);
    if (source === null) {
      return false;
    }
    return source.enabled;
  }

  /** 当前本地书编码（页面显示用；未打开书时按 UTF-8） */
  get bookCharset(): string {
    const book = this.book;
    if (book === null || book.charset.length === 0) {
      return 'UTF-8';
    }
    return book.charset;
  }

  async changeLocalCharset(charset: string): Promise<string> {
    const book = this.book;
    if (book === null || !this.isLocalBook) {
      return '';
    }
    book.charset = charset;
    try {
      await this.requireBookRepo().updateBook(book);
    } catch (raw) {
      console.warn('[CHARSET] 保存编码失败: ' + reasonOf(raw));
    }
    await ChapterCache.removeChapter(this.bookUrl, this.clampIndex(this.chapterIndex));
    this.processedCache.clear();
    await this.loadChapter(this.chapterIndex, true);
    return this.paragraphs.join('\n');
  }

  /**
   * 重取当前章正文（上游 refresh_current）。
   *
   * 与 reloadChapter 的区别是**关键的那一步**：先把这一章的磁盘缓存删掉。
   * 不删缓存的话 loadRawContent 会原样读回旧的脏正文 —— 用户点「刷新」
   * 看到的还是同一段错字/防盗版提示，等于按钮没作用。
   * （reloadChapter 的语义是"按当前数据重新渲染"，用于重分段/换主题后，不该联网）
   */
  async refreshCurrentChapter(): Promise<boolean> {
    if (this.chapters.length === 0 || this.bookUrl.length === 0) {
      return false;
    }
    const index: number = this.clampIndex(this.chapterIndex);
    await ChapterCache.removeChapter(this.bookUrl, index);
    this.processedCache.clear();
    await this.loadChapter(index, true);
    if (this.errorText.length === 0) {
      this.contentSource = ContentSourceKind.NONE; // 下一拍由 loadRawContent 重新判定
    }
    return this.errorText.length === 0;
  }

  async reloadChapter(): Promise<boolean> {
    if (this.chapters.length === 0) {
      return false;
    }
    this.processedCache.clear();
    await this.loadChapter(this.chapterIndex, true);
    return this.errorText.length === 0;
  }

  /**
   * 刷新目录（阅读页「更新目录」）：用书源规则重新解析，触发 webView:true 的
   * ArkWeb 渲染（Nuxt/Vue SPA 站点静态 HTML 里没有章节链接）。
   * 成功后替换 chapters 并重载当前章。
   */
  /** 诊断：当前章节 URL */
  /** 指定章节标题（越界返回空串）：翻章反馈用 */
  chapterTitleAt(index: number): string {
    if (index < 0 || index >= this.chapters.length) {
      return '';
    }
    return this.chapters[index].title;
  }

  chapterUrlAt(index: number): string {
    if (index < 0 || index >= this.chapters.length) {
      return '';
    }
    return this.chapters[index].url;
  }

  /**
   * 识别「占位章脏目录」（真机实测的松鹤阅读故障）：
   *   · 网络书只有 1 章；
   *   · 该章 URL 带 `,{...}` 选项段，且 body 里含空数组 `[]`（如 `"ChapterSeqNo": []`）。
   *
   * 这是目录规则求值失败的指纹：详情页解析出书但没解析出章节列表时，
   * legado 上游会拿详情的 lastChapter 造一个「占位章」塞进目录，URL 里的
   * `{{$.serialID}}` 求值为空 → `[]`。用这种 URL 请求正文，服务端返回空 data，
   * 用户只看到标题 + 空 `<p></p>`。正确目录（all-chapter 接口）其实有 1663 章。
   *
   * 判据刻意严格（必须空数组 + 恰好单章 + 带选项段），避免误伤本来就是单章、
   * 且 body 里合法使用空数组的书源。
   */
  static isPlaceholderToc(list: BookChapter[]): boolean {
    if (list.length !== 1) {
      return false;
    }
    const url: string = list[0].url;
    const split = AnalyzeUrl.splitOption(url);
    if (!split.found || split.optionText.length === 0) {
      return false;
    }
    // 选项体里出现空数组 []（允许空白）：`ChapterSeqNo: []`
    return /\[\s*\]/.test(split.optionText);
  }

  /**
   * 两份章表是否不同（长度 / 顺序 / url / index 任一变化）。
   *
   * 决定要不要清整书正文缓存：章节没变就不该清。
   */
  private static tocChanged(oldList: BookChapter[], fresh: BookChapter[]): boolean {
    if (oldList.length !== fresh.length) {
      return true;
    }
    for (let i = 0; i < fresh.length; i++) {
      if (oldList[i].url !== fresh[i].url || oldList[i].index !== fresh[i].index) {
        return true;
      }
    }
    return false;
  }

  async refreshTocFromSource(): Promise<boolean> {
    if (this.bookUrl.length === 0 || this.bookRepo === null || this.chapterRepo === null
      || this.sourceRepo === null) {
      this.errorText = '刷新目录失败：仓储未就绪';
      return false;
    }
    const before: number = this.chapters.length;
    this.debugStage = '刷新目录中';
    try {
      const info: BookInfoViewModel = new BookInfoViewModel();
      info.attachRepositories(this.bookRepo, this.chapterRepo, this.sourceRepo);
      const opened: boolean = await info.openBook(this.bookUrl);
      if (!opened) {
        this.errorText = '刷新目录失败：' + info.loadError;
        return false;
      }
      const fresh: BookChapter[] = info.getChapters();
      if (fresh.length === 0) {
        this.errorText = '刷新目录失败：书源规则解析不出章节';
        return false;
      }
      // 先留一份旧章表，用于判断「目录到底变没变」
      const oldChapters: BookChapter[] = this.chapters;
      this.chapters = fresh;
      this.chapterCount = fresh.length;
      // 持久化到 DB：BookInfoViewModel.applyChapters 只更新内存，不写库。
      // 不落库的话占位章每次进书都要重拉一遍，且目录页看到的仍是旧章数。
      try {
        await this.requireChapterRepo().replaceChapterList(this.bookUrl, fresh);
      } catch (e) {
        this.mark('5c:persist-toc-skip ' + reasonOf(e));
      }
      this.processedCache.clear();
      // 只有章节表**真的变了**才清整书正文缓存。
      //
      // 旧缓存按 index 对应老章节（占位章 → 真实章时尤其脏），变了必须清；
      // 但目录页的「刷新目录」也走这条路径 —— 章节没变时把离线已下载正文
      // 全清掉，会让弱网下重新翻每一章都要联网。
      if (ReadBookViewModel.tocChanged(oldChapters, fresh)) {
        try {
          await ChapterCache.removeBook(this.bookUrl);
        } catch (e) {
          // 清缓存失败不阻断重拉（loadRawContent 侧还有 isBlankHtmlShell 兜底）
        }
      } else {
        this.mark('5c:toc-unchanged-keep-cache');
      }
      // 尽量保持当前章序号
      this.chapterIndex = Math.min(this.chapterIndex, fresh.length - 1);
      await this.loadChapter(this.chapterIndex, true);
      this.debugStage = `目录已刷新:${before}->${fresh.length}`;
      return true;
    } catch (raw) {
      this.errorText = '刷新目录失败：' + reasonOf(raw);
      return false;
    }
  }

  /**
   * 当前 chapterIndex 是否来自一次**成功的**章节加载。
   *
   * 为什么需要它：`resetAll()` 会把 chapterIndex 清成 0，随后 `loadChapter`
   * 才把它改成真实章节。如果这一章因为书源失效/断网/正文为空而加载失败，
   * chapterIndex 就一直停在 0 —— 此时退出阅读页，`saveProgress` 会把 0
   * 写进库，**覆盖掉上一次的正确进度**。下次进书就永远回到第 1 章。
   *
   * 现场证据（books 表）：某本书 `durChapterIndex = 0` 而
   * `durChapterTitle = 第五十九章 ...`。因为 `updateReadProgress` 只写
   * index/pos/time、不写 title（title 只在变化时整行更新），所以索引被 0
   * 覆盖了、标题还留着旧值 —— 这两列不一致就是覆盖发生的指纹。
   */
  private progressValid: boolean = false;
  /**
   * 朗读当前所在章（-1 = 这本书没在朗读）。
   *
   * 朗读和阅读共用 durChapterIndex/durChapterPos 同一组落盘字段，所以两边
   * 必须有一个"谁说了算"。朗读是连续推进的，它写进去的位置永远是最新的；
   * 阅读页内存里的 chapterIndex 可能还停在用户上次翻到的地方。朗读章与
   * 阅读页章不一致时，`saveProgress` 必须放弃写入，否则一退出阅读页就把
   * 朗读刚存好的进度覆盖回去了。
   */
  aloudChapterIndex: number = -1;

  /**
   * 正文解析时书源通过 `java.refreshContent()` 等请求的刷新动作。
   * `loadRawContent` 取走后清空；只对当前章的正文重取有意义。
   */
  /**
   * 待处理的 refresh 请求，**按章**分开记。
   *
   * 原来是一个 VM 级数组：两章正文请求同时在飞时（快速切章 / 重试），
   * A 章登记的请求会被 B 章 take 走 —— B 多跑一次网络重取，A 的请求丢失
   * （而 A 可能已经被记进 contentRefreshedChapters，之后再也不会重取）。
   */
  private pendingRefreshByChapter: Map<string, string[]> = new Map<string, string[]>();

  /**
   * 已因 `refreshContent` 重取过的章节（key = 章节 URL）。
   * 同一章只自动重取一次 —— 否则「重取 → 又请求重取」会无限循环。
   */
  private contentRefreshedChapters: Set<string> = new Set<string>();

  /** 收集解析器里挂起的刷新请求（去重） */
  private collectRefreshRequests(analyzer: AnalyzeRule, chapter: BookChapter): void {
    const kinds: string[] = analyzer.takePendingRefreshes();
    if (kinds.length === 0) {
      return;
    }
    const key: string = ReadBookViewModel.refreshKeyOf(chapter);
    const prev: string[] | undefined = this.pendingRefreshByChapter.get(key);
    const merged: string[] = prev === undefined ? [] : prev.slice();
    for (let i: number = 0; i < kinds.length; i++) {
      if (merged.indexOf(kinds[i]) < 0) {
        merged.push(kinds[i]);
      }
    }
    this.pendingRefreshByChapter.set(key, merged);
  }

  /** 章的唯一键（优先 url；本地书没有 url 时退回 index） */
  private static refreshKeyOf(chapter: BookChapter): string {
    return chapter.url.length > 0 ? chapter.url : `#${chapter.index}`;
  }

  /**
   * 判断是否要为本章重取正文（消费 `refreshContent` 请求）。
   *
   * @returns true = 调用方应清缓存后重取一次；同一章只会返回一次 true
   */
  private takeContentRefreshFlag(chapter: BookChapter): boolean {
    const key: string = ReadBookViewModel.refreshKeyOf(chapter);
    const kinds: string[] | undefined = this.pendingRefreshByChapter.get(key);
    this.pendingRefreshByChapter.delete(key);
    if (kinds === undefined || kinds.indexOf('content') < 0) {
      return false;
    }
    const guardKey: string = key;
    if (this.contentRefreshedChapters.has(guardKey)) {
      return false;
    }
    this.contentRefreshedChapters.add(guardKey);
    return true;
  }

  /** 清空状态（重开前的复位） */
  private resetAll(): void {
    this.progressValid = false;
    this.pendingRefreshByChapter.clear();
    this.contentRefreshedChapters.clear();
    this.book = null;
    this.bookUrl = '';
    this.bookName = '';
    this.bookAuthor = '';
    this.bookCover = '';
    this.isLocalBook = false;
    this.bookOrigin = '';
    this.chapters = [];
    this.chapterCount = 0;
    this.chapterIndex = 0;
    this.chapterTitle = '';
    this.paragraphs = [];
    this.chapterCharCount = 0;
    this.contentSource = ContentSourceKind.NONE;
    this.durChapterPos = 0;
    this.errorText = '';
    this.noticeText = '';
    this.pendingRestorePos = -1;
    this.prefetching = [];
    this.scrollOffsetY = 0;
    this.titleRules = [];
    this.contentRules = [];
    this.processedCache.clear();
  }

  /** 书信息落到扁平字段，并同步本书的阅读设置（寻源/本地判定也在这里决定） */
  /**
   * `@webJs` 预取：规则里有 `@webJs` 才走 WebView，否则零开销。
   * 失败不影响正文抓取（同步解析会退回老行为）。
   */
  private static async prefetchWebJs(analyzer: AnalyzeRule, source: BookSource, rule: string,
    pageUrl: string): Promise<void> {
    if (!WebJsPrefetch.has([rule])) {
      return;
    }
    try {
      const results: Map<string, string> = await WebJsPrefetch.prepare([rule], pageUrl,
        source.getHeaderMap(DEFAULT_USER_AGENT));
      if (results.size > 0) {
        analyzer.setWebJsResults(results);
      }
    } catch (raw) {
      console.warn('[ReadBookViewModel] @webJs 预取失败: ' + `${raw}`);
    }
  }

  private applyBook(book: Book): void {
    this.book = book;
    this.bookUrl = book.bookUrl;
    this.bookName = book.name;
    this.bookAuthor = book.author;
    // 与播放页同口径：用户设过自定义封面就用它
    this.bookCover = book.customCoverUrl.length > 0 ? book.customCoverUrl : book.coverUrl;
    this.isLocalBook = book.isLocal();
    this.bookOrigin = book.isLocal() ? '' : book.origin;
    const cfg: ReadConfig = book.readConfigObj();
    this.reSegmentEnabled = cfg.reSegment;
    this.replaceRuleEnabled = book.useReplaceRule(cfg.useReplaceRule !== false);
    this.reverseToc = cfg.reverseToc;
    this.splitLongChapter = cfg.splitLongChapter;
    this.imageStyle = cfg.imageStyle;
    // 上次阅读时间原样带出，保存进度时「只前进不后退」由页面控制
    this.lastReadTime = book.durChapterTime;
  }

  /** 按 scope 拉一次替换规则（标题 + 正文各一份） */
  private async loadReplaceRules(): Promise<void> {
    try {
      const dao: ReplaceRuleDao = this.requireRuleDao();
      this.titleRules = await dao.findEnabledByTitleScope(this.bookName, this.bookOrigin);
      this.contentRules = await dao.findEnabledByContentScope(this.bookName, this.bookOrigin);
    } catch (raw) {
      // 规则读不到不该影响阅读，正文按「无净化」继续
      this.titleRules = [];
      this.contentRules = [];
      this.noticeText = '替换规则读取失败：' + reasonOf(raw);
    }
  }

  /* ═════════════════ 章节加载链 ═════════════════ */

  /**
   * 载入指定章节。三路链：缓存 → 本地 → 网络（见 loadRawContent）。
   * @param restorePos true = 恢复 pendingRestorePos（打开书 / 重载），false = 从章首开始（切章）
   */
  async loadChapter(index: number, restorePos: boolean): Promise<void> {
    if (this.chapters.length === 0) {
      return;
    }
    const target: number = this.clampIndex(index);
    const chapter: BookChapter = this.chapters[target];
    this.chapterLoading = true;
    this.errorText = '';
    try {
      this.mark('7a:raw url=' + chapter.url.substring(0, 46));
      const raw: string = await this.loadRawContent(chapter);
      this.mark('7b:raw len=' + raw.length);
      // 缓存书源：正文图片取图要用它的请求头（防盗链站点必须带 Referer/Cookie）
      try {
        this.imagesSourceCache = await this.requireSourceRepo().getSource(this.bookOrigin);
      } catch (raw2) {
        this.imagesSourceCache = null;
      }
      const processed: ParagraphText | null = this.produceParagraphs(chapter, raw);
      this.mark('7c:paragraphs=' + (processed === null ? -1 : processed.indented.length));
      if (processed === null) {
        // 正文为空也算「定位成功」：章节本身是对的，只是没内容。
        // 进度要如实记到这一章，不能留在 0。
        this.chapterIndex = target;
        this.chapterTitle = chapter.title;
        this.progressValid = true;
        this.paragraphs = [];
        this.mangaContentDetected = false;
        this.chapterCharCount = 0;
        this.durChapterPos = 0;
        if (this.errorText.length === 0) {
          this.errorText = this.isLocalBook
            ? '本章正文为空：本地文件未就绪或章节区间无效'
            : '本章正文为空：书源正文规则未取到内容';
        }
        return;
      }
      this.chapterIndex = target;
      this.chapterTitle = this.displayTitleOf(chapter);
      this.progressValid = true;
      this.durChapterPos = restorePos
        ? clampNumber(this.pendingRestorePos >= 0 ? this.pendingRestorePos : this.durChapterPos,
          0, processed.charCount)
        : 0;
      this.pendingRestorePos = -1;
      this.paragraphs = processed.indented;
      this.mangaContentDetected = ReadBookViewModel.looksLikeMangaParagraphs(this.paragraphs);
      this.chapterCharCount = processed.charCount;
      this.scrollOffsetY = 0;
      await this.saveProgress(true);
    } catch (raw) {
      this.errorText = '章节加载失败：' + reasonOf(raw);
    } finally {
      this.chapterLoading = false;
    }
  }

  /**
   * 三路正文加载链（本任务的核心）：
   *   ① service/ChapterCache 命中 → 直接用，且不重复写盘；
   *   ② 本地书 → book/TxtParser.readChapterContent（按 chapter.start/end 字节区间回读）；
   *   ③ 网络书 → 书源 ruleContent + rule/engine/AnalyzeRule。
   * ②③ 拿到正文后回写缓存，下次开同一章走 ①。
   * @return 原始正文（已去重标题之前的形态）；失败返回空串并写 errorText
   */
  async loadRawContent(chapter: BookChapter, isRetry: boolean = false): Promise<string> {
    // ① 缓存
    this.mark('C1:cache-read');
    const cached: string = await ChapterCache.readContent(this.bookUrl, chapter.index, chapter.url);
    this.mark('C2:cache len=' + cached.length);
    if (cached.length > 0 && !ReadBookViewModel.isDetailPageContent(cached)
      && !ReadBookViewModel.isBlankHtmlShell(cached)) {
      this.contentSource = ContentSourceKind.CACHE;
      return cached;
    }
    // 缓存里是详情页导航（此前章节 URL 错误时写入的脏缓存）→ 视为无效，走网络重取。
    if (cached.length > 0) {
      this.processedCache.clear();
    }
    // ② 本地书
    if (this.isLocalBook) {
      const local: string = await this.readLocalContent(chapter);
      if (local.length > 0) {
        this.contentSource = ContentSourceKind.LOCAL;
        this.writeBackCache(chapter, local);
        return local;
      }
      this.contentSource = ContentSourceKind.NONE;
      return '';
    }
    // ③ 网络书
    const remote: string = await this.readNetworkContent(chapter);
    if (remote.length > 0) {
      // 书源在正文规则里调了 java.refreshContent()：本次结果是旧内容，清缓存重取一次。
      // guard 保证同一章只重取一次，避免「重取 → 又请求重取」死循环。
      if (!isRetry && this.takeContentRefreshFlag(chapter)) {
        await ChapterCache.removeChapter(this.bookUrl, chapter.index);
        this.noticeText = '书源要求重新获取本章正文，已重取一次';
        return this.loadRawContent(chapter, true);
      }
      this.contentSource = ContentSourceKind.NETWORK;
      this.writeBackCache(chapter, remote);
      return remote;
    }
    this.contentSource = ContentSourceKind.NONE;
    return '';
  }

  /** 本地书正文：LocalBookLoader 按格式分发（TXT 字节区间 / EPUB·MOBI·PDF·UMD·MD 各自定位语义） */
  private async readLocalContent(chapter: BookChapter): Promise<string> {
    const book = this.book;
    if (book === null) {
      this.errorText = '本地书实体缺失，无法定位正文文件';
      return '';
    }
    const path: string = this.localFilePath();
    if (path.length === 0) {
      this.errorText = '本地书路径为空，无法定位正文文件';
      return '';
    }
    try {
      const text: string = await LocalBookLoader.loadContent(book, chapter);
      return text;
    } catch (raw) {
      this.errorText = '本地正文读取失败：' + reasonOf(raw);
      return '';
    }
  }

  /**
   * 网络书正文：HTTP 取章节页 → AnalyzeRule 跑书源 ruleContent.content。
   * sourceRegex（正文取源正则）与 replaceRegex（正文替换）按字段语义做一次预处理，
   * 与上游 WebBook 的口径基本一致（上游对这两个字段还支持 `##` 分隔的多段写法，一期不展开）。
   */
  private async readNetworkContent(chapter: BookChapter, isRetry: boolean = false): Promise<string> {
    let source: BookSource | null = null;
    this.mark('N1:getSource');
    try {
      source = await this.requireSourceRepo().getSource(this.bookOrigin);
    } catch (raw) {
      this.errorText = '书源读取失败：' + reasonOf(raw);
      return '';
    }
    this.mark('N2:source=' + (source === null ? 'null' : 'ok'));
    if (source === null) {
      this.errorText = `书源不存在：${this.bookOrigin}`;
      return '';
    }
    const url: string = chapter.getAbsoluteURL();
    if (url.length === 0) {
      this.errorText = '章节地址为空';
      return '';
    }
    // 正文抓取用短超时（全局默认 readTimeout=60s，会让用户以为「一直加载中」），
    // 且不重试（章节正文失败应快速给出明确错误，让用户可换源/重试）
    // 接入书源并发率：预取会并发抓多章，必须按书源 limit/interval 限速，
    // 否则书源里设的 concurrentRate 形同虚设（本轮修的核心缺口）。
    let resp: StrResponse;
    const split = AnalyzeUrl.splitOption(url);
    let resolvedUrl: string = url;
    if (split.found) {
      // 章节 URL 带 `url,{"method":"POST","body":{...},"headers":{...}}` 选项段：
      // 必须走 AnalyzeUrl 才能按书源规则发出 POST/自定义头（对齐上游 WebBook 的
      // AnalyzeUrl(mUrl=chapter.url, source=bookSource) 语义）。裸 HttpRequest 会把
      // 整段选项串当 URL，API 型书源（如 QQ 阅读 all-chapter）永远取不到正文。
      // 用 getAbsoluteURL 已经把 urlPart 补成绝对地址，这里把选项段原样拼回去。
      const params: AnalyzeUrlParams = {
        page: 1,
        baseUrl: chapter.baseUrl.length > 0 ? chapter.baseUrl : source.bookSourceUrl,
        headerMap: source.getHeaderMap(DEFAULT_USER_AGENT),
        jsEvaluator: SHARED_JS_EVALUATOR,
        sourceJson: JSON.stringify(source),
        connectTimeout: 10000,
        readTimeout: 12000,
        defaultRetry: 0,
        limiterKey: source.bookSourceUrl,
        concurrentRate: source.concurrentRate,
      };
      const au = new AnalyzeUrl(url, params);
      au.parse();
      resolvedUrl = au.url;
      this.mark('N3:http start (AnalyzeUrl option)');
      // webView:true 的正文渲染给短超时：站点多数能用普通请求拿到正文，
      // WebView 卡住时快速降级，避免用户干等 15s（连尚读书实测降级后 4s 内出正文）。
      if (au.useWebView) {
        WebViewFetcher.instance().setTimeoutMs(4500);
      }
      try {
        resp = await au.send();
      } finally {
        if (au.useWebView) {
          WebViewFetcher.instance().setTimeoutMs(15000);
        }
      }
    } else {
      const req = new HttpRequest(url).setMethod(RequestMethod.GET).setTimeout(10000, 12000).setRetry(0)
        .setLimiterKey(source.bookSourceUrl).setConcurrentRate(source.concurrentRate);
      this.mark('N3:http start');
      resp = await HttpClient.request(req);
    }
    this.mark('N4:http code=' + resp.code + ' len=' + resp.body.length);
    if (!resp.ok) {
      // 时效签名过期（403/401 等）：即使 URL 特征没命中也强制重解析一次（用户无感）
      if (!isRetry && (looksTimeSensitive(url) || resp.code === 403 || resp.code === 401)) {
        const retried: string = await this.retryWithFreshChapterUrl(chapter, source);
        if (retried.length > 0) {
          return retried;
        }
      }
      this.errorText = `请求章节失败（${resp.code}）：${resp.error.length > 0 ? resp.error : url}`;
      return '';
    }
    const rule: string = source.ruleContent.content;
    if (rule.length === 0) {
      this.errorText = '书源未配置正文规则 ruleContent.content';
      return '';
    }
    let text: string = '';
    /**
     * 记下「最终产出正文的那个 analyzer」。
     *
     * 正文翻页（ruleContent.nextContentUrl）要用它的 baseUrl 与变量表去取下一页地址；
     * 重新造一个 analyzer 会丢掉 @js 段依赖的上下文（baseUrl/cookie/chapter 变量），
     * 下一页规则里带 @js 的书源就会取不到地址。
     */
    let pageAnalyzer: AnalyzeRule | null = null;
    try {
      // 注入同步 @js 求值器：不注入时正文规则里的 @js 段会被整段跳过
      const analyzer = new AnalyzeRule(SHARED_JS_EVALUATOR);
      analyzer.setVariableStore(chapter as RuleVariableStore);
      injectSourceContext(analyzer, source);
      // 书源 @js 里常用 book.name / chapter.title，不注入就是空对象
      JsObjects.inject(analyzer, source, this.book, chapter);
      await ReadBookViewModel.prefetchWebJs(analyzer, source, rule, url);
      analyzer.setContent(resp.body, url);
      text = await analyzer.getStringAsync(rule);
      pageAnalyzer = analyzer;
      // 书源可以在正文规则里调 java.refreshContent()，声明「这次取到的是旧内容」。
      // 记下来由 loadChapter 消费（清缓存重取一次）。
      this.collectRefreshRequests(analyzer, chapter);
    } catch (raw) {
      this.errorText = '正文规则解析失败：' + reasonOf(raw);
      return '';
    }
    this.mark('N5:rule len=' + text.length);
    // 规则没匹配到正文容器时 getString 可能兜底返回整页 HTML——视为没取到。
    // 同样地，模板占位符求值失败只会剩下 `<p></p>` 这类空 HTML 外壳（真机实测），
    // 必须一并判空，否则用户看到「只有标题 + 一个空标签」。
    const firstHead: string = text.substring(0, 200).toLowerCase();
    if (firstHead.indexOf('<!doctype') >= 0 || firstHead.indexOf('<html') >= 0
      || ReadBookViewModel.isBlankHtmlShell(text)) {
      text = '';
    }
    // SPA 正文兜底：静态 HTML 里正文容器为空（章节靠 JS 渲染，如连尚读书部分章节），
    // 用 ArkWeb 渲染后取 DOM 再跑一次正文规则。
    if (text.length === 0) {
      this.mark('N6:webview start');
      // 正文页渲染兜底用更短超时：站点不提供的章节（付费/下架）渲染出来也是空，
      // 15s 全量等待只会让用户以为「一直加载中」
      WebViewFetcher.instance().setTimeoutMs(8000);
      // 关键点：这里必须用去掉选项段后的真实 URL（resolvedUrl），
      // 不能把原始 `url,{'webView':true}` 交给 WebView —— 选项段不是 URL 的一部分，
      // WebView 会当成非法地址加载并一直挂到超时，正文永远取不到（连尚读书实测）。
      const wf = await WebViewFetcher.instance().fetch(resolvedUrl, source.getHeaderMap(DEFAULT_USER_AGENT));
      WebViewFetcher.instance().setTimeoutMs(15000);
      this.mark('N7:webview ok=' + wf.ok + ' len=' + wf.html.length + ' err=' + wf.error.substring(0, 24));
      if (wf.ok && wf.html.length > 0) {
        try {
          const wa = new AnalyzeRule(SHARED_JS_EVALUATOR);
          wa.setVariableStore(chapter as RuleVariableStore);
          injectSourceContext(wa, source);
          JsObjects.inject(wa, source, this.book, chapter);
          await ReadBookViewModel.prefetchWebJs(wa, source, rule, resolvedUrl);
          wa.setContent(wf.html, resolvedUrl);
          text = wa.getString(rule);
          pageAnalyzer = wa;   // 正文来自渲染后的 DOM，下一页地址也从这份文档里取
        } catch (raw) {
          text = '';
        }
      }
    }
    // 规则没匹配到正文容器时，getString 可能兜底返回整页 HTML——视为失败，
    // 绝不写进缓存（否则下次缓存命中直接显示导航，且逃过 strip）。
    const head: string = text.substring(0, 200).toLowerCase();
    if (text.length === 0 || head.indexOf('<!doctype') >= 0 || head.indexOf('<html') >= 0
      || ReadBookViewModel.isBlankHtmlShell(text)) {
      text = '';
    }
    if (text.length === 0) {
      // 请求成功但正文为空也可能是签名过期（站点返回错误页）：重解析再试一次
      if (!isRetry && looksTimeSensitive(url)) {
        const retried: string = await this.retryWithFreshChapterUrl(chapter, source);
        if (retried.length > 0) {
          return retried;
        }
      }
      this.errorText = '正文规则未取到内容（可能是付费/反爬/规则失效）';
      return '';
    }
    // 正文分页：ruleContent.nextContentUrl 指向的后续页拼到本章末尾
    // （对齐上游 BookContent 的 nextUrlList 串行翻页）
    if (pageAnalyzer !== null) {
      text = await this.appendNextContentPages(source, chapter, url, rule, pageAnalyzer, text);
      // 正文补充（ruleContent.subContent）：顺序在上游是「翻页合并之后、标题规则之前」
      text = await this.appendSubContent(source, chapter, url, pageAnalyzer, text);
    }
    return this.applyContentRulePreprocess(source, text);
  }

  /**
   * 时效签名过期时：用目录接口重解析该章最新直链，换 URL 后重试一次。
   * 返回空串表示重解析失败/无变化，调用方按原错误继续。
   */
  private async retryWithFreshChapterUrl(chapter: BookChapter, source: BookSource): Promise<string> {
    const baseUrl: string = chapter.baseUrl.length > 0 ? chapter.baseUrl : source.bookSourceUrl;
    const result: ChapterRefreshResult = await refreshChapterUrl(
      source, baseUrl, this.bookName, this.bookAuthor, this.bookUrl,
      chapter.index, chapter.title, source.getHeaderMap(DEFAULT_USER_AGENT));
    if (result.url.length === 0) {
      console.warn('[Reader] 章节直链重解析失败：' + result.reason);
      return '';
    }
    // 换成新直链并清掉该章正文缓存（缓存里可能存的是旧 URL 抓来的错误页）
    const oldUrl: string = chapter.url;
    chapter.url = result.url;
    chapter.baseUrl = baseUrl;
    // 回写 DB：chapters 主键是 url，不换主键行则冷启动又读回过期旧 URL
    if (this.chapterRepo !== null && oldUrl !== result.url) {
      try {
        await this.chapterRepo.replaceChapterUrl(this.bookUrl, chapter, oldUrl);
      } catch (raw) {
        console.warn('[Reader] 新直链回写 DB 失败（本次会话仍可读）: ' + `${raw}`);
      }
    }
    this.processedCache.clear();
    await ChapterCache.removeChapter(this.bookUrl, chapter.index);
    this.noticeText = '章节链接已过期，已自动更新后重新加载';
    return await this.readNetworkContent(chapter, true);
  }

  /**
   * 正文补充段（`ruleContent.subContent`）。
   *
   * 对齐上游 BookContent.analyzeContent：
   *   · 用 subContent 规则在当前文档上取值；
   *   · 取到的如果是 http(s) 地址，就把那个地址的内容取回来当补充段；
   *   · 否则直接把取到的文本当补充段；
   *   · 补充段非空则追加到正文末尾（上游对文本书 appendContent，对音频书存 lyric 变量）。
   *
   * 这类规则的用途：正文分两块（比如「本章正文」+ 折叠的「作者的话」/ 另一容器里的
   * 剩余段落），主规则只覆盖第一块，靠 subContent 补齐。
   *
   * 与上游的差异：音频书存 lyric 变量的分支没做（本工程没有音频正文管线），
   * 只处理文本书追加。取补充段失败时保持原文，不抛错。
   */
  private async appendSubContent(source: BookSource, chapter: BookChapter, pageUrl: string,
    analyzer: AnalyzeRule, text: string): Promise<string> {
    const subRule: string = (source.ruleContent.subContent === null
      || source.ruleContent.subContent === undefined) ? '' : source.ruleContent.subContent.trim();
    if (subRule.length === 0 || text.length === 0) {
      return text;
    }
    let raw: string = '';
    try {
      raw = (await analyzer.getStringAsync(subRule, null)).trim();
    } catch (raw0) {
      return text;
    }
    if (raw.length === 0) {
      return text;
    }
    let sub: string = raw;
    const lower: string = raw.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      try {
        const req = new HttpRequest(raw).setMethod(RequestMethod.GET).setTimeout(10000, 12000)
          .setRetry(0).setLimiterKey(source.bookSourceUrl).setConcurrentRate(source.concurrentRate);
        const resp: StrResponse = await HttpClient.request(req);
        if (!resp.ok || resp.body.trim().length === 0) {
          return text;
        }
        sub = resp.body;
      } catch (raw1) {
        return text;
      }
    }
    if (sub.trim().length === 0) {
      return text;
    }
    return text + '\n' + sub;
  }

  /**
   * 正文翻页：把 `ruleContent.nextContentUrl` 指向的后续页正文拼到本章末尾。
   *
   * 对齐上游 BookContent.analyzeContent 的 nextUrlList 那段：
   *   ① 首页解析完，用 nextContentUrl 取「下一页」地址（可能多个）；
   *   ② 顺次取页 → 用**同一套**正文规则解析 → `\n` 拼接 → 再取下一页地址；
   *   ③ 已访问地址不再取；下一页地址若等于**下一章**的地址就停
   *      （否则会把下一章正文拼进本章，读起来就是「本章末尾重复下一章开头」）。
   *
   * 与上游的差异：
   *   · 页数上限 MAX_CONTENT_PAGES（上游靠协程取消兜底，无上限）；
   *   · 多地址时串行而非并发（上游 >1 地址会并发拉，这里换取对书源更温和）。
   *
   * 单页失败不抛错：保留已拿到的部分。上游在这里会中断整章加载，
   * 但对读者来说「前半章能看」远好于「整章白屏」。
   */
  private async appendNextContentPages(source: BookSource, chapter: BookChapter, firstUrl: string,
    contentRule: string, firstAnalyzer: AnalyzeRule, firstText: string): Promise<string> {
    const nextRule: string = source.ruleContent.nextContentUrl.trim();
    if (nextRule.length === 0) {
      return firstText;
    }
    /**
     * 循环本身就地写在这里（不额外抽模块）：去重 / 页数上限 / 越界停 / 失败保留。
     * fetch 走 HttpClient，带书源并发限速（与首页正文同口径：短超时、不重试）。
     */
    const visited: Set<string> = new Set<string>();
    visited.add(firstUrl);
    const nextChapterUrl: string = this.nextChapterAbsoluteUrl(chapter);
    const queue: string[] = BookInfoViewModel.collectNextUrls(firstAnalyzer, nextRule, firstUrl);
    let out: string = firstText;
    let pages: number = 1;
    while (queue.length > 0 && pages < MAX_CONTENT_PAGES) {
      const nextUrl: string = queue.shift() as string;
      if (visited.has(nextUrl)) {
        continue;
      }
      visited.add(nextUrl);
      if (nextChapterUrl.length > 0 && nextUrl === nextChapterUrl) {
        break;
      }
      let resp: StrResponse;
      try {
        const req = new HttpRequest(nextUrl).setMethod(RequestMethod.GET).setTimeout(10000, 12000)
          .setRetry(0).setLimiterKey(source.bookSourceUrl).setConcurrentRate(source.concurrentRate);
        resp = await HttpClient.request(req);
      } catch (raw) {
        break;
      }
      if (!resp.ok) {
        break;
      }
      pages += 1;
      const pageUrl: string = resp.finalUrl.length > 0 ? resp.finalUrl : nextUrl;
      const analyzer: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
      analyzer.setVariableStore(chapter as RuleVariableStore);
      injectSourceContext(analyzer, source);
      JsObjects.inject(analyzer, source, this.book, chapter);
      await ReadBookViewModel.prefetchWebJs(analyzer, source, contentRule, pageUrl);
      analyzer.setContent(resp.body, pageUrl);
      let part: string = '';
      try {
        part = await analyzer.getStringAsync(contentRule);
      } catch (raw) {
        part = '';
      }
      if (part.length === 0) {
        break;
      }
      // 与首页同口径：规则没匹配到容器时 getString 会兜底整页 HTML，视为没取到
      const head: string = part.substring(0, 200).toLowerCase();
      if (head.indexOf('<!doctype') >= 0 || head.indexOf('<html') >= 0) {
        break;
      }
      out = out + '\n' + part;
      const more: string[] = BookInfoViewModel.collectNextUrls(analyzer, nextRule, pageUrl);
      for (let i = 0; i < more.length; i++) {
        if (!visited.has(more[i]) && queue.indexOf(more[i]) < 0) {
          queue.push(more[i]);
        }
      }
    }
    if (queue.length > 0) {
      this.noticeText = `正文已翻 ${pages} 页（上限 ${MAX_CONTENT_PAGES}），后续页未取`;
    }
    return out;
  }

  /** 下一章的绝对地址（找不到时返回空串），用于正文翻页的越界判断 */
  private nextChapterAbsoluteUrl(chapter: BookChapter): string {
    const list: BookChapter[] = this.chapters;
    if (list.length === 0) {
      return '';
    }
    let idx: number = -1;
    for (let i = 0; i < list.length; i++) {
      if (list[i].url === chapter.url) {
        idx = i;
        break;
      }
    }
    if (idx < 0 || idx + 1 >= list.length) {
      return '';
    }
    try {
      return list[idx + 1].getAbsoluteURL();
    } catch (raw) {
      return '';
    }
  }

  /** ruleContent 的 sourceRegex / replaceRegex 预处理 */
  private applyContentRulePreprocess(source: BookSource, text: string): string {
    let out: string = text;
    const sourceRegex: string = source.ruleContent.sourceRegex;
    if (sourceRegex.length > 0) {
      const re: RegExp | null = compileRuleRegex(sourceRegex);
      if (re !== null) {
        const m: RegExpExecArray | null = re.exec(out);
        if (m !== null && m.length > 0) {
          // 有捕获组就取最后一组（书源惯例：`<div id="content">(.*?)</div>` 取正文）
          out = m.length > 1 && m[1] !== undefined ? m[1] : m[0];
        }
      }
    }
    const replaceRegex: string = source.ruleContent.replaceRegex;
    if (replaceRegex.length > 0) {
      const re: RegExp | null = compileRuleRegex(replaceRegex);
      if (re !== null) {
        out = out.replace(re, '');
      }
    }
    return out;
  }

  /** 本地书正文文件路径（bookUrl 去掉 file:// 前缀；为空时退回 originName） */
  localFilePath(): string {
    const book = this.book;
    if (book === null) {
      return '';
    }
    let path: string = book.bookUrl;
    if (path.startsWith('file://')) {
      path = path.substring('file://'.length);
    }
    if (path.length === 0) {
      path = book.originName;
    }
    return path;
  }

  /** 回写章节缓存（失败只记录提示，不影响本次阅读） */
  private writeBackCache(chapter: BookChapter, text: string): void {
    if (text.length === 0) {
      return;
    }
    ChapterCache.write(this.bookUrl, chapter.index, chapter.title, chapter.url, text,
      'utf-8', this.bookName).catch((raw: ESObject) => {
      this.noticeText = '章节缓存写入失败：' + reasonOf(raw);
    });
  }

  /* ═════════════════ 章节切换 + 预取 ═════════════════ */

  /** 下一章（卷名行跳过） */
  async nextChapter(): Promise<boolean> {
    const next: number = this.nextReadableIndex(this.chapterIndex, 1);
    if (next < 0) {
      this.noticeText = '已经是最后一章';
      return false;
    }
    await this.loadChapter(next, false);
    this.prefetchNeighbors();
    return this.errorText.length === 0;
  }

  /** 上一章（卷名行跳过） */
  async prevChapter(): Promise<boolean> {
    const prev: number = this.nextReadableIndex(this.chapterIndex, -1);
    if (prev < 0) {
      this.noticeText = '已经是第一章';
      return false;
    }
    await this.loadChapter(prev, false);
    this.prefetchNeighbors();
    return this.errorText.length === 0;
  }

  /** 目录点击跳章 */
  /**
   * 跳到某章的某个字符位置（书签跳转用）。
   *
   * 只是 jumpToChapter 的定位版：先把目标位置塞进 pendingRestorePos，
   * 再走 loadChapter(index, true) —— 那条路径本来就会把 pendingRestorePos
   * 落成 durChapterPos 并算好章内比例，Scroll 重建时 initialOffset 就落在该处。
   * （直接改 durChapterPos 再跳章是不行的：loadChapter(idx, false) 会按"从章首开始"覆盖）
   */
  async jumpToChapterPos(index: number, chapterPos: number): Promise<boolean> {
    if (index < 0 || index >= this.chapters.length) {
      return false;
    }
    this.pendingRestorePos = chapterPos >= 0 ? chapterPos : 0;
    if (index === this.chapterIndex && this.paragraphs.length > 0) {
      // 同章：直接把位置落下去，交给下一次渲染的 initialOffset
      const pos: number = this.pendingRestorePos;
      this.pendingRestorePos = -1;
      this.durChapterPos = clampNumber(pos, 0, Math.max(0, this.chapterCharCount));
      return true;
    }
    await this.loadChapter(index, true);
    this.prefetchNeighbors();
    return this.errorText.length === 0;
  }

  async jumpToChapter(index: number): Promise<boolean> {
    if (index < 0 || index >= this.chapters.length) {
      return false;
    }
    if (index === this.chapterIndex) {
      return true;
    }
    await this.loadChapter(index, false);
    this.prefetchNeighbors();
    return this.errorText.length === 0;
  }

  /**
   * 从 from 出发沿 step 方向找下一个非卷名章节。
   * 卷名（isVolume）不是正文，跳过去会得到空白页；上游同样跳过。
   * @return 找不到返回 -1
   */
  nextReadableIndex(from: number, step: number): number {
    let i: number = from + step;
    while (i >= 0 && i < this.chapters.length) {
      if (!this.chapters[i].isVolume) {
        return i;
      }
      i += step;
    }
    return -1;
  }

  /** 是否还有下一章 / 上一章（UI 按钮置灰用） */
  hasNextChapter(): boolean {
    return this.nextReadableIndex(this.chapterIndex, 1) >= 0;
  }

  hasPrevChapter(): boolean {
    return this.nextReadableIndex(this.chapterIndex, -1) >= 0;
  }

  /**
   * 预取当前章 ±PREFETCH_RADIUS 的正文（只填空缓存，不碰当前章）。
   * 切章后立刻能读下一章 = 翻页手感；失败静默（网络抖动不该弹错误）。
   */
  prefetchNeighbors(): void {
    for (let d = 1; d <= PREFETCH_RADIUS; d++) {
      this.prefetchChapter(this.chapterIndex + d);
      this.prefetchChapter(this.chapterIndex - d);
    }
  }

  private prefetchChapter(index: number): void {
    if (index < 0 || index >= this.chapters.length) {
      return;
    }
    if (index === this.chapterIndex) {
      return;
    }
    if (this.prefetching.indexOf(index) >= 0) {
      return;
    }
    const chapter: BookChapter = this.chapters[index];
    if (chapter.isVolume) {
      return;
    }
    this.prefetching.push(index);
    ChapterCache.has(this.bookUrl, index).then(async (exists: boolean) => {
      try {
        if (exists) {
          return;
        }
        const text: string = await this.fetchRawForPrefetch(chapter);
        if (text.length > 0) {
          await ChapterCache.write(this.bookUrl, index, chapter.title, chapter.url, text,
            'utf-8', this.bookName);
        }
      } catch (raw) {
        // 预取失败无需打扰读者
      } finally {
        const at: number = this.prefetching.indexOf(index);
        if (at >= 0) {
          this.prefetching.splice(at, 1);
        }
      }
    });
  }

  /** 预取用的一路（不打 errorText、不改 contentSource，避免抢当前章的 UI 状态） */
  private async fetchRawForPrefetch(chapter: BookChapter): Promise<string> {
    if (this.isLocalBook) {
      const book = this.book;
      if (book === null) {
        return '';
      }
      const path: string = this.localFilePath();
      if (path.length === 0) {
        return '';
      }
      return await LocalBookLoader.loadContent(book, chapter);
    }
    const source: BookSource | null = await this.requireSourceRepo().getSource(this.bookOrigin);
    if (source === null || source.ruleContent.content.length === 0) {
      return '';
    }
    const url: string = chapter.getAbsoluteURL();
    if (url.length === 0) {
      return '';
    }
    let resp: StrResponse = await HttpClient.get(url);
    if (!resp.ok && (looksTimeSensitive(url) || resp.code === 403 || resp.code === 401)) {
      // 预取也走签名刷新：避免顺读到下一章时因过期直链静默失败（审计 P2-2）
      const base: string = chapter.baseUrl.length > 0 ? chapter.baseUrl : source.bookSourceUrl;
      const result: ChapterRefreshResult = await refreshChapterUrl(source, base,
        this.bookName, this.bookAuthor, this.bookUrl, chapter.index, chapter.title,
        source.getHeaderMap(DEFAULT_USER_AGENT));
      if (result.url.length > 0) {
        const retried: StrResponse = await HttpClient.get(result.url);
        if (retried.ok) {
          resp = retried;
        }
      }
    }
    if (!resp.ok) {
      return '';
    }
    const analyzer = new AnalyzeRule(SHARED_JS_EVALUATOR);
    analyzer.setVariableStore(chapter as RuleVariableStore);
    injectSourceContext(analyzer, source);
    analyzer.setContent(resp.body, url);
    const text: string = await analyzer.getStringAsync(source.ruleContent.content);
    // 书源在这一步要求 refreshContent（正文是旧/空内容）→ **不能把结果写进缓存**。
    //
    // loadRawContent 命中缓存就直接返回，重取分支 takeContentRefreshFlag 永远
    // 执行不到；而预取覆盖 ±1 章，正好是顺序阅读的默认路径 —— 那样这个特性
    // 只在跨章跳读时才生效，用户顺着读到的下一章仍是旧正文。
    // 返回空串即可：prefetchChapter 里 `if (text.length > 0)` 才不会写缓存。
    const pending: string[] = analyzer.takePendingRefreshes();
    if (pending.indexOf('content') >= 0) {
      return '';
    }
    return this.applyContentRulePreprocess(source, text);
  }

  /* ═════════════════ 正文处理流水线 ═════════════════ */

  /**
   * 原始正文 → 渲染段落。顺序严格照 ContentProcessor.getContent：
   *   去重复标题 → （可选）重新分段 → 繁简转换 → 替换净化 → 加标题 → 切段缩进
   * @return 空正文返回 null
   */
  /**
   * HTML 源码兜底清洗：部分书源 ruleContent.content 用 @js/整页选择器返回带标签的 HTML，
   * 若不剥离会显示「<!doctype html><html>...」整页源码（真机实测）。
   * 只在含有明显 HTML 标记时触发，避免误伤正文里的普通 < > 符号。
   */
  /**
   * 正文规则产出的「空 HTML 外壳」——模板占位符求值失败后剩下的空标签骨架。
   *
   * 典型：松鹤阅读这类 JSON 书源把正文规则写成 `<p>{{$.data.Content[0].Content}}</p>`，
   * 章节地址参数不对时服务端返回 `data:{}`，`$.data.Content[0].Content` 取不到值，
   * 但模板外壳 `<p></p>` 被原样吐出。此前判空只看 `<!doctype`/`<html` 整页标记，
   * `<p></p>` 逃过判空被当成正文写进缓存并显示——真机现象就是「只有标题 + 一个 <p></p>」。
   *
   * 判据：反复剥掉成对的空标签（p/div/span/br…）与空白实体后，若什么都不剩，
   * 就是空外壳。刻意**不**剥 `<img>`/`<video>`/`<audio>`，否则纯图片章会被误判为空。
   */
  static isBlankHtmlShell(text: string): boolean {
    if (text.length === 0) {
      return true;
    }
    // 含媒体标签 = 有可能是正文（漫画/图片章），绝不当空外壳处理
    if (/<\s*(img|video|audio|source|svg)\b/i.test(text)) {
      return false;
    }
    // 反复剥「实体/空白 → 空标签对」，直到稳定（嵌套如 <div><p>&nbsp;</p></div>）。
    // 关键顺序：必须先去实体再剥标签，否则 <p>&nbsp;</p> 的 &nbsp; 挡住标签对匹配，
    // 剥完后又只剩 <p></p>，会误判成非空。
    let s: string = text;
    for (let pass = 0; pass < 6; pass++) {
      const before: string = s;
      s = s.replace(/&nbsp;|&#160;|\u00a0|\u3000|\s/gi, '');
      s = s.replace(/<\s*(p|div|span|br|hr|h[1-6]|li|ul|ol|section|article|font|b|i|em|strong)\b[^>]*>\s*<\/\s*\1\s*>/gi, '');
      s = s.replace(/<\s*(br|hr)\s*\/?\s*>/gi, '');
      if (s === before) {
        break;
      }
    }
    return s.length === 0;
  }

  /** 识别「详情页导航被误存成正文」的脏缓存（无小说正文、全是站点框架文案） */
  private static isDetailPageContent(text: string): boolean {
    if (text.length === 0) {
      return false;
    }
    const head: string = text.substring(0, 200).toLowerCase();
    // 整页 HTML 被当成正文存进缓存（此前章节 URL 指向详情页时 stripHtmlIfNeeded
    // 没生效写入的脏数据）——正文缓存只应是文本/片段，绝不该是完整 HTML 文档。
    if (head.indexOf('<!doctype') >= 0 || head.indexOf('<html') >= 0) {
      return true;
    }
    const markers: string[] = ['作者介绍', '最新章节', '版权所有', '扫一扫', '客户端',
      '快速导航', '完结（字）', '上架', '作者'];
    let hits: number = 0;
    for (const m of markers) {
      if (text.indexOf(m) >= 0) {
        hits++;
      }
    }
    return hits >= 3 && text.length < 2000;
  }

  private stripHtmlIfNeeded(raw: string): string {
    // 触发标记要覆盖「裸闭合标签」：JSON 书源把正文包成 `<p>{{content}}</p>`，
    // content 自带 `</p>` 时，旧条件只认带空格的 `<p `，整段 strip 被跳过，
    // 用户会在正文末尾看到字面 `</p>`（真机实测）。`<p>` / `</p>` / `</div>` 都算 HTML。
    if (raw.indexOf('<html') < 0 && raw.indexOf('<div') < 0 && raw.indexOf('</div') < 0
      && raw.indexOf('<p ') < 0 && raw.indexOf('<p>') < 0 && raw.indexOf('</p>') < 0
      && raw.indexOf('<br') < 0 && raw.indexOf('<!doctype') < 0) {
      return raw;
    }
    let text: string = raw;
    // script/style 连同内容一起删（否则 JS 代码会混进正文）
    text = text.replace(/<script[\s\S]*?<\/script>/gi, '');
    text = text.replace(/<style[\s\S]*?<\/style>/gi, '');
    // 块级标签转成换行（p/div/br/h1-h6/li），保证分段
    text = text.replace(/<\/(p|div|h[1-6]|li|tr)>/gi, '\n');
    text = text.replace(/<br\s*\/?>/gi, '\n');
    // 其余标签直接去掉
    text = text.replace(/<[^>]+>/g, '');
    // HTML 实体
    text = text.replace(/&nbsp;/gi, ' ').replace(/&amp;/gi, '&')
      .replace(/&lt;/gi, '<').replace(/&gt;/gi, '>').replace(/&quot;/gi, '"')
      .replace(/&#39;/gi, "'");
    return text.trim();
  }

  private produceParagraphs(chapter: BookChapter, raw: string): ParagraphText | null {
    const cacheKey: string = `${chapter.index}|${this.contentSignature()}`;
    const hit: ParagraphText | undefined = this.processedCache.get(cacheKey);
    if (hit !== undefined) {
      // 缓存里只有切好的段落，没有"哪些规则生效过"；这里不清空也不瞎填，
      // 保留上一次的值（同一章重复渲染时值是对的；换章会重新算）
      return hit;
    }
    if (raw.length === 0) {
      return null;
    }
    // ① 先把内嵌图抽成标记段落（`\u0001IMG\u0001<url>`），让图片跟着段落流一起分页；
    //    必须在 stripHtml 之前 —— 否则 <img> 直接被当标签删掉，图就没了
    let text: string = ContentImages.inject(raw, chapter.url);
    text = this.stripHtmlIfNeeded(text);
    // ② 去重复标题（正文开头又出现一次书名/章节名，多数盗版源如此）
    text = this.removeSameTitle(text, chapter);
    // ③ 重新分段（本书 ReadConfig.reSegment）
    if (this.reSegmentEnabled) {
      text = this.reSegment(text, chapter.title);
    }
    // ④ 繁简转换
    if (this.chineseConvert === CHINESE_CONVERT_T2S) {
      text = chineseToSimplified(text);
    } else if (this.chineseConvert === CHINESE_CONVERT_S2T) {
      text = chineseToTraditional(text);
    }
    // ⑤ 替换净化
    if (!this.replaceRuleEnabled) {
      // 关掉时角标要归零，否则用户以为还在生效
      this.effectiveReplaceNames = [];
      this.effectiveReplaceErrors = [];
    }
    if (this.replaceRuleEnabled) {
      const outcome: ReplaceOutcome = this.applyReplaceRules(text);
      text = outcome.text;
      this.effectiveReplaceNames = outcome.appliedNames;
      this.effectiveReplaceErrors = outcome.errors;
      if (outcome.errors.length > 0) {
        this.noticeText = '替换净化出错：' + outcome.errors.join('；');
      }
    }
    // ⑥ 章节标题拼在最前（首段不缩进，与上游 firstUnindented = includeTitle 一致）
    const title: string = this.displayTitleOf(chapter);
    if (title.length > 0) {
      text = title + '\n' + text;
    }
    // ⑦ 切段 + 缩进
    const result: ParagraphText = this.splitParagraphs(text, this.paragraphIndent, true);
    if (result.isEmpty()) {
      return null;
    }
    this.processedCache.set(cacheKey, result);
    return result;
  }

  /**
   * 朗读专用：取某章「与阅读页完全一致」的纯文本。
   *
   * 阅读页走 loadChapter() → produceParagraphs()：去 HTML / 去重复标题 /
   * 替换净化 / 拼章标题 / 段首缩进。朗读必须复用同一条链，否则：
   *   ① TTS 会把 `<br><br>` 念成 "BRBR"（页面已清洗，用户看不到）；
   *   ② 章内偏移与页面段落坐标系错位，跟读下划线与翻页都会失准。
   *
   * 只读：不改写 chapterIndex / 阅读进度，避免干扰阅读页状态。
   */
  async processedContentOfChapter(chapterIndex: number): Promise<string> {
    if (this.chapters.length === 0 || chapterIndex < 0 || chapterIndex >= this.chapters.length) {
      return '';
    }
    const chapter: BookChapter = this.chapters[chapterIndex];
    const raw: string = await this.loadRawContent(chapter);
    if (raw.length === 0) {
      return '';
    }
    const processed: ParagraphText | null = this.produceParagraphs(chapter, raw);
    // 朗读只念文字：图片标记段整段丢掉，否则 TTS 会念出 \u0001IMG\u0001
    return processed === null ? '' : ContentImages.toPlainText(processed.indented);
  }

  /** 给正文图片加载器用的书源（取图要带 Referer/Cookie，否则防盗链全 403） */
  imagesSource(): BookSource | null {
    return this.imagesSourceCache;
  }

  /** 给图片解密脚本的 `book` 绑定 */
  imagesBookJson(): string {
    return JsObjects.bookJson(this.book);
  }

  /** 影响正文处理结果的设置指纹（设置一改，处理缓存整体失效） */
  private contentSignature(): string {
    const replaceOn: string = this.replaceRuleEnabled ? '1' : '0';
    const reSegmentOn: string = this.reSegmentEnabled ? '1' : '0';
    return `${replaceOn}${reSegmentOn}${this.chineseConvert}|${this.contentRules.length}|`
      + `${this.titleRules.length}`;
  }

  /**
   * 段落切分，等价上游 MixedContentSegments.paragraphs：
   * 逐行 trim（含全角空格），空行丢弃，非空行加段首缩进；
   * firstUnindented = true 时第一段（章节标题）不缩进。
   */
  splitParagraphs(content: string, indent: string, firstUnindented: boolean): ParagraphText {
    const result = new ParagraphText();
    const lines: string[] = content.split('\n');
    for (let i = 0; i < lines.length; i++) {
      const value: string = trimParagraph(lines[i]);
      if (value.length === 0) {
        continue;
      }
      result.plain.push(value);
      if (firstUnindented && result.indented.length === 0) {
        result.indented.push(value);
      } else {
        result.indented.push(indent + value);
      }
    }
    result.charCount = result.plain.join('\n').length;
    return result;
  }

  /**
   * 去掉正文开头重复的标题。
   * 上游正则：`^(\s|\p{P}|书名)*标题(\s)*`，第一次没命中时再用「经标题净化规则改写后的标题」试一次。
   * 这里的 \p{P} 换成显式标点类（见 TITLE_PUNCT_CLASS 的说明）。
   */
  removeSameTitle(content: string, chapter: BookChapter): string {
    if (content.length === 0) {
      return content;
    }
    const removed: string = this.tryRemoveTitle(content, chapter.title);
    if (removed.length !== content.length) {
      return removed;
    }
    if (!this.replaceRuleEnabled || this.titleRules.length === 0) {
      return content;
    }
    const replacedTitle: string = chapter.getDisplayTitle(this.titleRules, true, false,
      this.chineseConvert);
    if (replacedTitle.length === 0) {
      return content;
    }
    return this.tryRemoveTitle(content, replacedTitle);
  }

  /** 单次尝试；未命中返回原串（长度不变即可判定未命中） */
  private tryRemoveTitle(content: string, title: string): string {
    const trimmedTitle: string = title.trim();
    if (trimmedTitle.length === 0) {
      return content;
    }
    const nameAlt: string = this.bookName.length > 0 ? escapeRegex(this.bookName) : '(?!)';
    const titlePattern: string = escapeRegex(trimmedTitle).replace(LINE_SPACE_REGEX, '\\s*');
    const pattern: string = '^(?:[' + TITLE_PUNCT_CLASS + ']|' + nameAlt + ')*'
      + titlePattern + '[\\s\\u3000]*';
    try {
      const re = new RegExp(pattern);
      const m: RegExpExecArray | null = re.exec(content);
      if (m === null || m[0].length === 0) {
        return content;
      }
      // 整章都被当成标题时保留原文（否则页面上什么都不剩）
      if (m[0].length >= content.length) {
        return content;
      }
      return content.substring(m[0].length);
    } catch (e) {
      return content;
    }
  }

  /**
   * 正文重新分段（ContentHelp.reSegment 的可读子集，见文件头差异说明）：
   *   1. 每行去掉段内空白（含全角空格）；
   *   2. 上一段没有以句末标点结束时，与下一段粘合（修盗版源「一句一断行」）；
   *   3. 按引号切分对话（`”“` / `。”` / `。x` 三类上游正则）；
   *   4. `说/道/问` 后紧跟英文句点 → 补成中文句号并断段（上游同一处修正）。
   */
  reSegment(content: string, chapterTitle: string): string {
    if (content.length === 0) {
      return content;
    }
    const lines: string[] = content.split('\n');
    const glued: string[] = [];
    let buffer: string = '';
    for (let i = 0; i < lines.length; i++) {
      const line: string = lines[i].replace(LINE_SPACE_REGEX, '');
      if (line.length === 0) {
        continue;
      }
      if (buffer.length === 0) {
        buffer = line;
        continue;
      }
      if (endsWithSentenceEnd(buffer) || buffer === chapterTitle.trim()) {
        glued.push(buffer);
        buffer = line;
      } else {
        buffer += line;
      }
    }
    if (buffer.length > 0) {
      glued.push(buffer);
    }
    let text: string = glued.join('\n');
    text = text.replace(/["”“]+\s*["”“]+/g, '”\n“');
    text = text.replace(/["”“]+([？。！?!~])["”“]+/g, '”$1\n“');
    text = text.replace(/["”“]+([？。！?!~])([^"”“])/g, '”$1\n$2');
    text = text.replace(/([问说喊唱叫骂道着答])\./g, '$1。\n');
    return text;
  }

  /**
   * 替换净化。等价 ContentProcessor 里那段 forEach：
   *   先把每行 trim → 逐条规则跑（正则/纯文本），改动了文本的规则记进 appliedNames，
   *   单条规则出错只跳过它自己（不中断整章，也不停用规则 —— 停用需要回写 DB，
   *   那是规则管理页的事，阅读页只在 noticeText 里提示）。
   */
  applyReplaceRules(content: string): ReplaceOutcome {
    const outcome = new ReplaceOutcome(content);
    if (this.contentRules.length === 0) {
      return outcome;
    }
    let text: string = this.trimAllLines(content);
    for (let i = 0; i < this.contentRules.length; i++) {
      const rule: ReplaceRuleRow = this.contentRules[i];
      if (rule.pattern.length === 0 || !rule.isEnabled) {
        continue;
      }
      try {
        const before: string = text;
        if (rule.isRegex) {
          const re: RegExp | null = compileRuleRegex(rule.pattern);
          if (re === null) {
            outcome.errors.push(`${rule.name}: 正则无法编译`);
            continue;
          }
          text = text.replace(re, rule.replacement);
        } else {
          text = replaceAllLiteral(text, rule.pattern, rule.replacement);
        }
        if (text !== before) {
          outcome.appliedNames.push(rule.name);
        }
      } catch (raw) {
        outcome.errors.push(`${rule.name}: ${reasonOf(raw)}`);
      }
    }
    outcome.text = text;
    return outcome;
  }

  /** 逐行 trim（上游 trimLines） */
  private trimAllLines(content: string): string {
    const lines: string[] = content.split('\n');
    for (let i = 0; i < lines.length; i++) {
      lines[i] = trimParagraph(lines[i]);
    }
    return lines.join('\n');
  }

  /** 章节展示标题（标题繁简 + 标题净化规则） */
  displayTitleOf(chapter: BookChapter): string {
    const useReplace: boolean = this.replaceRuleEnabled && this.titleRules.length > 0;
    const title: string = chapter.getDisplayTitle(this.titleRules, useReplace, true,
      this.chineseConvert);
    return title.length > 0 ? title : chapter.title;
  }

  /* ═════════════════ 阅读进度（字符偏移） ═════════════════ */

  /**
   * 滚动位置 → 阅读进度。页面把 Scroll 的偏移与两个高度传进来，换算全在本方法里，
   * 页面不写任何公式（build() 体无法被检查，见 docs/UI-layer-verification-limits.md）。
   */
  updateScrollProgress(offsetY: number, contentHeight: number, viewportHeight: number): void {
    this.scrollOffsetY = offsetY;
    const scrollable: number = contentHeight - viewportHeight;
    if (scrollable <= 0) {
      this.durChapterPos = 0;
      return;
    }
    const ratio: number = clampNumber(offsetY / scrollable, 0, 1);
    this.durChapterPos = Math.round(ratio * this.chapterCharCount);
    this.autoSaveProgress();
  }

  /**
   * 增量式推进度：ArkUI 的 `Scroll.onScroll(xOffset, yOffset)` 给的是**本帧位移**而不是绝对偏移，
   * 所以由 ViewModel 自己累计。页面只需把 yOffset 原样传进来（一行绑定，无公式）。
   * 累计值域被 clamp 到 [0, contentHeight - viewportHeight]，越界回弹不会把进度带飞。
   */
  accumulateScrollDelta(deltaY: number, contentHeight: number, viewportHeight: number): void {
    const scrollable: number = contentHeight - viewportHeight;
    if (scrollable <= 0) {
      this.updateScrollProgress(0, contentHeight, viewportHeight);
      return;
    }
    const next: number = clampNumber(this.scrollOffsetY + SCROLL_DELTA_SIGN * deltaY, 0, scrollable);
    this.updateScrollProgress(next, contentHeight, viewportHeight);
  }

  /** 当前累计滚动偏移（vp），页面用于「同章内保存/恢复」的一致性校验 */
  currentScrollOffset(): number {
    return this.scrollOffsetY;
  }

  /** 直接设章内字符偏移（书签、朗读定位、目录跳转后的精确恢复） */
  setReadPos(pos: number): void {
    this.durChapterPos = clampNumber(Math.round(pos), 0, this.chapterCharCount);
    this.autoSaveProgress();
  }

  /** 恢复滚动用的比例（0..1），页面据此 scrollTo */
  restoreRatio(): number {
    if (this.chapterCharCount <= 0) {
      return 0;
    }
    return clampNumber(this.durChapterPos / this.chapterCharCount, 0, 1);
  }

  /**
   * 恢复滚动用的百分比字符串，直接喂给 `Scroll.initialOffset({ yOffset })`
   * （该属性只在首次布局生效，正好等于「开章时定位到上次读到的位置」）。
   */
  restoreOffsetPercent(): `${number}%` {
    return `${(this.restoreRatio() * 100).toFixed(2)}%` as `${number}%`;
  }

  /** 本章进度 0..1 */
  chapterPercent(): number {
    return this.restoreRatio();
  }

  /** 全书进度 0..1（章序号 + 章内比例） */
  bookPercent(): number {
    if (this.chapterCount <= 0) {
      return 0;
    }
    return clampNumber((this.chapterIndex + this.restoreRatio()) / this.chapterCount, 0, 1);
  }

  /** 百分比文案：保留一位小数，末章末尾显示 100.0% */
  bookPercentText(): string {
    const p: number = this.bookPercent() * 100;
    if (p >= 99.999) {
      return '100.0%';
    }
    return p.toFixed(1) + '%';
  }

  /** 「第 3/120 章」 */
  chapterPositionText(): string {
    if (this.chapterCount <= 0) {
      return '';
    }
    return `第 ${this.chapterIndex + 1}/${this.chapterCount} 章`;
  }

  /** 阅读多久没写库就自动补一次（滚动时调，内部节流；节流状态由 saveProgress 自己维护） */
  private autoSaveProgress(): void {
    const now: number = Date.now();
    if (now - this.lastSaveTime < PROGRESS_AUTOSAVE_MS) {
      return;
    }
    this.saveProgress(false).catch((raw: ESObject) => {
      this.noticeText = '进度保存失败：' + reasonOf(raw);
    });
  }

  /**
   * 保存阅读进度到 books 表（durChapterIndex / durChapterPos / durChapterTime / durChapterTitle）。
   * @param force true = 忽略节流（切章、退出页面时用）
   */
  async saveProgress(force: boolean): Promise<void> {
    const book = this.book;
    if (book === null || this.chapterCount === 0) {
      return;
    }
    // 没有一次成功的章节加载 → chapterIndex 还是 resetAll 留下的 0。
    // 这时候写库等于用「第 1 章」覆盖用户真实的阅读位置，宁可这次不存。
    if (!this.progressValid) {
      return;
    }
    // 朗读正停在别的章 → 真实阅读位置以朗读为准，这里存会把它覆盖掉
    if (this.aloudChapterIndex >= 0 && this.aloudChapterIndex !== this.chapterIndex) {
      return;
    }
    const now: number = Date.now();
    if (!force && now - this.lastSaveTime < PROGRESS_AUTOSAVE_MS) {
      return;
    }
    this.lastSaveTime = now;
    this.lastReadTime = now;
    book.durChapterIndex = this.chapterIndex;
    book.durChapterPos = this.durChapterPos;
    book.durChapterTime = now;
    const title: string = this.chapterTitle;
    const titleChanged: boolean = book.durChapterTitle !== title;
    book.durChapterTitle = title;
    const repo: BookRepository = this.requireBookRepo();
    // 热路径只写三列；章节标题变了才整行更新（整行写会把所有列都刷一遍）
    await repo.updateReadProgress(book.bookUrl, this.chapterIndex, this.durChapterPos, now);
    if (titleChanged) {
      await repo.updateBook(book);
    }
  }

  /**
   * 朗读进度落盘。
   *
   * 与阅读进度共用 `durChapterIndex` / `durChapterPos` —— 同一本书的"读到哪"
   * 只有一个位置，朗读和阅读不该各存一份。落盘走 `updateReadAloudProgress`
   * （顺带把 durChapterTitle 一起更新，阅读进度那条链路不写标题）。
   *
   * 不修改 `this.chapterIndex` / `this.durChapterPos`：阅读页的内存态由它自己
   * 的翻页流程维护，跨章的情况由阅读页决定要不要真跳过去。
   */
  async saveAloudProgress(chapterIndex: number, charOffset: number, chapterTitle: string): Promise<void> {
    const book = this.book;
    if (book === null || chapterIndex < 0 || charOffset < 0) {
      return;
    }
    if (this.chapterCount > 0 && chapterIndex >= this.chapterCount) {
      return;
    }
    const now: number = Date.now();
    const repo: BookRepository = this.requireBookRepo();
    try {
      await repo.updateReadAloudProgress(this.bookUrl, chapterIndex, charOffset, chapterTitle, now);
      this.lastReadTime = now;
    } catch (raw) {
      // 存盘失败不影响播放，但不能静默：写一条提示便于用户/日志定位
      this.noticeText = '朗读进度保存失败：' + reasonOf(raw);
    }
  }

  /* ═════════════════ 阅读设置 ═════════════════ */

  /** 读设置（openBook 会自动调一次；单独调也安全） */
  async loadSettings(): Promise<void> {
    let text: string = '';
    this.mark('1a:settings-read');
    // 与设置页共用同一份配置（preferences 的 readingSettings）：之前这里只读文件 store，
    // 导致设置页调的排版在阅读页完全不生效
    try {
      text = new PrefsSettingsStore().readString(SETTINGS_STORE_KEY);
    } catch (e) {
      text = '';
    }
    if (text.length === 0) {
      try {
        text = await this.settingsStore.read();
      } catch (e) {
        text = '';
      }
    }
    this.mark('1b:settings-parsed len=' + text.length);
    const settings: ReaderSettings = ReaderSettings.fromJson(text);
    this.mark('1c:settings-fromJson');
    this.fontSize = settings.fontSize;
    this.lineSpacing = settings.lineSpacing;
    this.paragraphSpacing = settings.paragraphSpacing;
    this.letterSpacing = settings.letterSpacing;
    this.pagePadding = settings.pagePadding;
    this.firstLineIndent = settings.firstLineIndent;
    this.fontFamily = settings.fontFamily;
    this.themeMode = settings.themeMode;
    this.useCustomBackground = settings.useCustomBackground;
    this.customBackgroundColor = settings.customBackgroundColor;
    this.chineseConvert = settings.chineseConvert;
    // 书的 ReadConfig 优先；这里只落全局默认，applyBook 会再与本书合一次
    this.replaceRuleEnabled = settings.replaceRuleDefault;
  }

  /** 当前设置快照（落盘 / 传给子组件用） */
  snapshotSettings(): ReaderSettings {
    const s = new ReaderSettings();
    s.fontSize = this.fontSize;
    s.lineSpacing = this.lineSpacing;
    s.paragraphSpacing = this.paragraphSpacing;
    s.letterSpacing = this.letterSpacing;
    s.pagePadding = this.pagePadding;
    s.firstLineIndent = this.firstLineIndent;
    s.fontFamily = this.fontFamily;
    s.themeMode = this.themeMode;
    s.useCustomBackground = this.useCustomBackground;
    s.customBackgroundColor = this.customBackgroundColor;
    s.chineseConvert = this.chineseConvert;
    s.replaceRuleDefault = this.replaceRuleEnabled;
    s.normalize();
    return s;
  }

  /** 落盘（设置变更后自动调用；失败只提示） */
  /**
   * 保存排版设置。
   *
   * 之前写的是独立的文件 store，而设置页写的是 preferences 的 readingSettings，
   * 两份配置各写各的 → 谁后写谁生效，用户看到「设置页调了阅读页不变」。
   * 现在统一写同一份 AppSettings JSON（只覆盖阅读相关的几个字段，其余保持不动）。
   */
  async saveSettings(): Promise<void> {
    try {
      const svm: SettingsViewModel = new SettingsViewModel(new PrefsSettingsStore());
      svm.load();
      // load 没读到已有配置时不能 save：那样会把其余没显式 set 的字段
      // （配色方案、深色模式、自定义背景等）统统写回默认值。
      if (svm.storeIsEmpty()) {
        console.warn('[SETTINGS] store empty on load, skip save to avoid wiping other fields');
        return;
      }
      svm.setFontSize(this.fontSize);
      svm.setLineSpacing(this.lineSpacing);
      svm.setParagraphSpacing(this.paragraphSpacing);
      svm.setLetterSpacing(this.letterSpacing);
      svm.setPagePadding(this.pagePadding);
      svm.setFirstLineIndent(this.firstLineIndent);
      svm.setChineseConvert(this.chineseConvert);
      // 字体和背景色原来漏写 —— save() 会把 load() 读到的旧值原样写回，
      // 于是字体、颜色怎么改都不落盘（字号/行距那些能存纯粹是因为这里列了）。
      svm.setFontId(fontIdOfFamily(this.fontFamily));
      svm.setReaderThemeMode(this.themeMode);
      // setReaderThemeMode 的契约是「选预设即退出自定义背景」；排版保存不是换主题，
      // 自定义背景色要原样保留（换主题由 setThemeMode 先清）。
      if (this.useCustomBackground && (this.customBackgroundColor & 0xFF000000) !== 0) {
        svm.pickCustomBackground(this.customBackgroundColor);
      }
      svm.save();
      rlog('[SETTINGS] saved fs=' + this.fontSize + ' ls=' + this.lineSpacing +
        ' ps=' + this.paragraphSpacing + ' pad=' + this.pagePadding +
        ' indent=' + this.firstLineIndent + ' ready=' + PrefsSettingsStore.isReady());
    } catch (raw) {
      console.error('[SETTINGS] save failed: ' + reasonOf(raw));
      this.noticeText = '设置保存失败：' + reasonOf(raw);
    }
  }

  /** 字号 ±step（clamp 到 [12, 40]） */
  async stepFontSize(step: number): Promise<void> {
    const next: number = clampNumber(this.fontSize + step, READER_FONT_SIZE_MIN, READER_FONT_SIZE_MAX);
    await this.setFontSize(next);
  }

  async setFontSize(size: number): Promise<void> {
    this.fontSize = clampNumber(Math.round(size), READER_FONT_SIZE_MIN, READER_FONT_SIZE_MAX);
    await this.afterLayoutChanged();
  }

  async setLineSpacing(spacing: number): Promise<void> {
    this.lineSpacing = clampNumber(spacing, READER_LINE_SPACING_MIN, READER_LINE_SPACING_MAX);
    await this.afterLayoutChanged();
  }

  async setParagraphSpacing(spacing: number): Promise<void> {
    this.paragraphSpacing = clampNumber(Math.round(spacing),
      READER_PARAGRAPH_SPACING_MIN, READER_PARAGRAPH_SPACING_MAX);
    await this.afterLayoutChanged();
  }

  async setFontFamily(family: string): Promise<void> {
    this.fontFamily = family;
    await this.afterLayoutChanged();
  }

  async setThemeMode(mode: number): Promise<void> {
    const normalized: number = mode < 0 || mode > 5 ? ReaderThemeMode.PARCHMENT : mode;
    this.themeMode = normalized;
    // 用户在阅读页显式换主题预设 → 退出自定义背景色（字体等其它改动保存时不再误清）
    this.useCustomBackground = false;
    this.customBackgroundColor = 0;
    await this.saveSettings();
  }

  /** 繁简切换：会改变正文字符数，必须重算段落（进 processedCache 之前先清缓存） */
  async setChineseConvert(type: number): Promise<void> {
    const normalized: number = type === CHINESE_CONVERT_T2S || type === CHINESE_CONVERT_S2T
      ? type : CHINESE_CONVERT_NONE;
    this.chineseConvert = normalized;
    await this.saveSettings();
    if (this.chapters.length > 0) {
      this.processedCache.clear();
      await this.loadChapter(this.chapterIndex, true);
    }
  }

  /** 替换净化开关（会改变正文内容，同样要重算；并回写本书 ReadConfig.useReplaceRule） */
  async setReplaceRuleEnabled(enabled: boolean): Promise<void> {
    this.replaceRuleEnabled = enabled;
    const book = this.book;
    if (book !== null) {
      const cfg: ReadConfig = book.readConfigObj();
      cfg.useReplaceRule = enabled;
      book.setReadConfigObj(cfg);
      try {
        await this.requireBookRepo().updateBook(book);
      } catch (raw) {
        this.noticeText = '阅读设置回写失败：' + reasonOf(raw);
      }
    }
    if (this.chapters.length > 0) {
      this.processedCache.clear();
      await this.loadChapter(this.chapterIndex, true);
    }
  }

  /** 重新分段开关（本书 ReadConfig.reSegment，兼顾落库） */
  async setReSegmentEnabled(enabled: boolean): Promise<void> {
    this.reSegmentEnabled = enabled;
    const book = this.book;
    if (book !== null) {
      const cfg: ReadConfig = book.readConfigObj();
      cfg.reSegment = enabled;
      book.setReadConfigObj(cfg);
      try {
        await this.requireBookRepo().updateBook(book);
      } catch (raw) {
        this.noticeText = '阅读设置回写失败：' + reasonOf(raw);
      }
    }
    if (this.chapters.length > 0) {
      this.processedCache.clear();
      await this.loadChapter(this.chapterIndex, true);
    }
  }

  /** 排版类变更：落盘 + 保持阅读位置（字号变了，字符偏移不变，页面按比例滚回去） */
  private async afterLayoutChanged(): Promise<void> {
    await this.saveSettings();
  }

  /** 字体选项（UI 循环渲染用） */
  fontOptions(): ReaderFontOption[] {
    return READER_FONT_OPTIONS;
  }

  /** 当前字体展示名 */
  fontFamilyLabel(): string {
    for (let i = 0; i < READER_FONT_OPTIONS.length; i++) {
      if (READER_FONT_OPTIONS[i].family === this.fontFamily) {
        return READER_FONT_OPTIONS[i].label;
      }
    }
    return READER_FONT_OPTIONS[0].label;
  }

  /* ═════════════════ 主题 / 样式取值 ═════════════════ */

  /** 当前配色（FOLLOW_APP 档在没有全局色板时会退回亮色 MD3，不会崩） */
  palette(): ReaderPalette {
    const base: ReaderPalette = ReaderTheme.palette(ReaderTheme.fromValue(this.themeMode));
    if (!this.useCustomBackground || (this.customBackgroundColor & 0xFF000000) === 0) {
      return base;
    }
    const out: ReaderPalette = base.copy();
    const dark: boolean = colorLuminance(this.customBackgroundColor) < 0.5;
    const textPalette: ReaderPalette = dark ? ReaderTheme.NIGHT : ReaderTheme.PAPER;
    out.background = this.customBackgroundColor;
    out.text = textPalette.text;
    out.titleText = textPalette.titleText;
    out.secondaryText = textPalette.secondaryText;
    out.divider = textPalette.divider;
    out.panelBackground = this.customBackgroundColor;
    out.panelForeground = textPalette.text;
    out.isDark = dark;
    return out;
  }

  /** 正文区背景色 */
  backgroundColor(): number {
    return this.palette().background;
  }

  /** 正文文字色 */
  textColor(): number {
    return this.palette().text;
  }

  /** 章节标题色 */
  titleColor(): number {
    return this.palette().titleText;
  }

  /** 次要文字色（页脚进度 / 时间） */
  secondaryColor(): number {
    return this.palette().secondaryText;
  }

  /** 菜单浮层底色 */
  panelColor(): number {
    return this.palette().panelBackground;
  }

  /** 菜单浮层前景色 */
  panelForeground(): number {
    return this.palette().panelForeground;
  }

  /** 强调色（当前章高亮） */
  accentColor(): number {
    return this.palette().accent;
  }

  /** 分隔线色 */
  dividerColor(): number {
    return this.palette().divider;
  }

  /** 是否深色档（状态栏图标 / 滚动条配色） */
  isDarkTheme(): boolean {
    return this.palette().isDark;
  }

  /** 正文字号（fp） */
  bodyFontSize(): number {
    return this.fontSize;
  }

  /** 正文行高（vp）= 字号 × 行距倍数；ArkUI 的 lineHeight 需要绝对高度而不是倍数 */
  bodyLineHeight(): number {
    return Math.round(this.fontSize * this.lineSpacing);
  }

  /**
   * 段间距（vp）。
   * 华为指南「默认行高」：段间距跟随行高线性变化，取行高的一半。
   * paragraphSpacing 为负表示用户没手动调过，此时按行高算。
   */
  paragraphGap(): number {
    if (this.paragraphSpacing >= 0) {
      return this.paragraphSpacing;
    }
    return Math.round(this.bodyLineHeight() / 2);
  }

  /** 正文左右页边距（vp）：设置页可调，限制在合理区间避免正文被挤成一条线 */
  bodyPaddingH(): number {
    return clampNumber(Math.round(this.pagePadding), 8, 64);
  }

  /**
   * 段落显示文本：按首行缩进字符数在段首补全角空格。
   * ArkUI 的 Text 没有 textIndent，用全角空格是阅读类应用的通用做法。
   */
  paragraphText(raw: string, isTitle: boolean): string {
    if (isTitle) {
      return raw;
    }
    // 图片标记段不是文字：不缩进、不加工（渲染层按标记画图）
    if (ContentImages.isMarker(raw)) {
      return raw;
    }
    const n: number = clampNumber(Math.round(this.firstLineIndent), 0, 4);
    if (n <= 0 || raw.length === 0) {
      return raw;
    }
    let pad: string = '';
    for (let i = 0; i < n; i++) {
      pad += '\u3000';
    }
    return pad + raw;
  }

  /** 正文字间距（fp）：0 = 字库默认 */
  bodyLetterSpacing(): number {
    return clampNumber(this.letterSpacing, -2, 8);
  }

  /** 章标题字号（fp）：比正文大 6，上限 40 */
  titleFontSize(): number {
    return clampNumber(this.fontSize + 6, READER_FONT_SIZE_MIN, READER_FONT_SIZE_MAX);
  }

  /** 点击分区判定：左 30% 上一屏 / 中间呼出菜单 / 右 30% 下一屏 */
  tapZoneOf(xRatio: number): TapZone {
    if (xRatio < TAP_ZONE_LEFT_MAX_RATIO) {
      return TapZone.PREV;
    }
    if (xRatio > TAP_ZONE_RIGHT_MIN_RATIO) {
      return TapZone.NEXT;
    }
    return TapZone.MENU;
  }

  /**
   * 单手模式点击判定：只有屏幕中间区域弹菜单，上/下/左/右其余位置一律翻下一页。
   * 上一页只能右滑（手势层已有右滑回退），点击不再分区回退，避免单手握持误触。
   * yRatio < 0 表示调用方没给纵坐标，此时退化为只按横向判断中央区域。
   */
  tapZoneForOneHand(xRatio: number, yRatio: number): TapZone {
    const inX: boolean = xRatio >= TAP_ZONE_CENTER_MIN_RATIO && xRatio <= TAP_ZONE_CENTER_MAX_RATIO;
    const inY: boolean = yRatio < 0
      || (yRatio >= TAP_ZONE_CENTER_MIN_RATIO && yRatio <= TAP_ZONE_CENTER_MAX_RATIO);
    return inX && inY ? TapZone.MENU : TapZone.NEXT;
  }

  /* ═════════════════ 目录 / 辅助 ═════════════════ */

  /** 章节目录项展示标题（去掉换行 + 标题替换规则） */
  chapterLabelAt(index: number): string {
    if (index < 0 || index >= this.chapters.length) {
      return '';
    }
    return this.displayTitleOf(this.chapters[index]);
  }

  /**
   * 目录窗口：只渲染当前章附近 [index-half, index+half] 的条目。
   * 一期用普通 ForEach 渲染，一次给几千行会明显拖慢弹层打开；
   * 二期换 LazyForEach + IDataSource，这里的方法签名不用变。
   */
  /** 目录第 start 章起、最多 size 章（翻页用，可浏览全部章节）；reverseToc 时按倒序展示 */
  tocPage(start: number, size: number): BookChapter[] {
    if (this.chapters.length === 0) {
      return [];
    }
    const total: number = this.chapters.length;
    const from: number = Math.max(0, Math.min(start, total - 1));
    const to: number = Math.min(total, from + size);
    if (!this.reverseToc) {
      return this.chapters.slice(from, to);
    }
    const actualFrom: number = Math.max(0, total - to);
    const actualTo: number = total - from;
    const out: BookChapter[] = this.chapters.slice(actualFrom, actualTo);
    out.reverse();
    return out;
  }

  tocWindow(half: number): BookChapter[] {
    if (this.chapters.length === 0) {
      return [];
    }
    const from: number = Math.max(0, this.chapterIndex - half);
    const to: number = Math.min(this.chapters.length - 1, this.chapterIndex + half);
    return this.chapters.slice(from, to + 1);
  }

  /** 目录窗口相对当前章的起始偏移（UI 高亮下标要用绝对 index - from） */
  tocWindowStart(half: number): number {
    return Math.max(0, this.chapterIndex - half);
  }

  /** 来源文案（调试/占位提示用） */
  contentSourceText(): string {
    switch (this.contentSource) {
      case ContentSourceKind.CACHE:
        return '缓存';
      case ContentSourceKind.LOCAL:
        return '本地';
      case ContentSourceKind.NETWORK:
        return '网络';
      default:
        return '无';
    }
  }

  /** 当前章序号收敛到合法范围 */
/** 估算编码下每个汉字平均字节数（仅用于进度比例映射，不要求精确） */
private static bytesPerCharFor(charset: string): number {
  const c: string = charset.toUpperCase().replace(/[-_]/g, '');
  if (c === 'UTF16LE' || c === 'UTF16BE' || c === 'UTF16') {
    return 2;
  }
  if (c === 'GBK' || c === 'GB2312' || c === 'BIG5' || c === 'GB18030') {
    return 2;
  }
  return 3; // UTF-8 中文
}

  private clampIndex(index: number): number {
    if (this.chapters.length === 0) {
      return 0;
    }
    if (!(index >= 0)) {
      return 0;
    }
    if (index >= this.chapters.length) {
      return this.chapters.length - 1;
    }
    return Math.trunc(index);
  }
}
